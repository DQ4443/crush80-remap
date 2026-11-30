import Foundation
import IOKit.hid
import Crush80Core

/// The VIA raw-HID interface (usage page 0xFF60) of a configured device: the 2.4 GHz dongle or a USB cable.
/// Opened non-exclusively, so the agent keeps working. Bluetooth has no such interface.
final class HIDLightLink: LightLink {
    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    private var replies: [[UInt8]] = []
    private let sending = NSLock()
    private var closed = false
    private let runLoop: CFRunLoop

    /// Replies arrive on the calling thread's run loop, so one link is made, used and closed on one thread.
    init?(devices: [DeviceID]) {
        runLoop = CFRunLoopGetCurrent()
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = devices.map {
            [kIOHIDVendorIDKey: $0.vendorID, kIOHIDProductIDKey: $0.productID, kIOHIDPrimaryUsagePageKey: 0xFF60] as CFDictionary
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        _ = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard let d = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            buffer.deallocate()
            return nil
        }
        device = d
        IOHIDDeviceRegisterInputReportCallback(d, buffer, 32, { ctx, _, _, _, _, report, length in
            Unmanaged<HIDLightLink>.fromOpaque(ctx!).takeUnretainedValue()
                .replies.append(Array(UnsafeBufferPointer(start: report, count: length)))
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(d, runLoop, CFRunLoopMode.defaultMode.rawValue)
    }

    deinit { if closed { buffer.deallocate() } }  // an open link's callback may still write to it

    /// For a long-lived process (the window): lets go of the device. The link must not be used afterwards.
    func close() {
        sending.lock(); closed = true; sending.unlock()
        IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 32, nil, nil)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func rawSend(_ request: [UInt8]) -> Bool {
        var out = [UInt8](repeating: 0, count: 32)
        for (i, b) in request.prefix(32).enumerated() { out[i] = b }
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, out, 32) == kIOReturnSuccess
    }

    func ask(_ request: [UInt8]) -> [UInt8]? {
        for _ in 0..<2 {  // every request here is safe to repeat
            replies = []
            sending.lock()
            let sent = !closed && rawSend(request)
            sending.unlock()
            guard sent else { return nil }
            let end = Date().addingTimeInterval(1.0)
            while Date() < end {
                // The reply to this request echoes its command byte, or is 0xFF for "not handled".
                if let r = replies.first(where: { $0.first == request.first || $0.first == 0xFF }) { return r }
                CFRunLoopRunInMode(.defaultMode, 0.02, true)
            }
        }
        return nil
    }

    var isClosed: Bool { sending.lock(); defer { sending.unlock() }; return closed }

    /// For the interrupt path, from another thread while the main thread may be mid-request: sends these
    /// without waiting for replies, and lets nothing else out afterwards. True when every send was accepted.
    func closeAfterSending(_ requests: [[UInt8]]) -> Bool {
        sending.lock(); defer { sending.unlock() }
        closed = true
        var ok = true
        for r in requests { ok = rawSend(r) && ok; usleep(30_000) }
        return ok
    }
}

enum Light {
    static let unsavedNote = "Not saved: the keyboard goes back to its saved lighting when it powers off. Keep it with: crush80 light save"
    static let powerCycle = "Turn the keyboard off and on to get its saved lighting back."

    static func run(config: Config, args: [String]) -> Never {
        guard let link = HIDLightLink(devices: config.devices) else {
            print("No lighting channel found. Lighting works through the 2.4 GHz dongle or a USB cable, not Bluetooth.")
            print("Plug the dongle in, hold Fn+4 on the Crush80, and check the dongle is in \"devices\" in the config.")
            exit(1)
        }
        if args.first == "effects" {
            for (i, name) in Lighting.effects.enumerated() { print("\(i)\t\(name)") }
            exit(0)
        }
        do {
            let now = try Lighting.read(link)
            switch args.first {
            case nil, "read":
                print(now)
            case "save":
                try Lighting.save(link)
                print("Saved to the keyboard: \(now)")
            case "try":
                let first = args.count > 1 ? UInt8(args[1]) : 1, last = args.count > 2 ? UInt8(args[2]) : UInt8(Lighting.effects.count - 1)
                guard let first, let last, first <= last, args.count <= 3 else {
                    print("crush80 light try [first last], effect numbers 0 to 255"); exit(2)
                }
                tryEffects(link, old: now, range: first...last)
            default:
                let wanted = try Lighting.parse(args, onto: now)
                let got = try Lighting.write(wanted, from: now, link)
                print("Now: \(got)")
                for d in Lighting.differences(asked: wanted, got: got) { print("The keyboard kept its own value: \(d).") }
                print(unsavedNote)
            }
        } catch {
            print(error)
            exit(1)
        }
        exit(0)
    }

    /// Steps through effect numbers in bright green so the one that shows a steady colour can be named by eye.
    /// Puts the old lighting back at the end, on q, on a failed write and on Ctrl-C. Saves nothing.
    private static func tryEffects(_ link: HIDLightLink, old: LightState, range: ClosedRange<UInt8>) {
        print("Now: \(old)")
        print("Each effect shows in bright green. Look at the keyboard, then answer here:")
        print("  Return = not a steady green   y = all keys one steady green   q = stop\n")
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        interrupt.setEventHandler {
            // The main thread is blocked on the prompt or mid-request; this closes the link behind the restore.
            let sent = link.closeAfterSending(Lighting.allRequests(for: old))
            print(sent ? "\nStopped. Old lighting sent back, not read back. Check with: crush80 light"
                       : "\nStopped. The old lighting could not be sent back. \(powerCycle)")
            exit(130)
        }
        interrupt.resume()

        var current = old, steady: [UInt8] = [], refused: [UInt8] = []
        var failure: Error?
        sweep: for id in range {
            var want = current
            want.effect = id; want.brightness = Lighting.maxBrightness; want.hue = 85; want.saturation = 255
            do { current = try Lighting.write(want, from: current, link) } catch {
                while link.isClosed { sleep(1) }  // Ctrl-C took the link over; its handler restores and exits
                failure = error; break
            }
            if current.effect != id { refused.append(id); continue }
            let name = Lighting.effects.indices.contains(Int(id)) ? " (\(Lighting.effects[Int(id)]))" : ""
            print("effect \(id)\(name): ", terminator: ""); fflush(stdout)
            switch readLine()?.trimmingCharacters(in: .whitespaces).lowercased() {
            case "y", "yes": steady.append(id)
            case "q", nil: break sweep
            default: break
            }
        }
        if let failure { print("\nStopped early: \(failure)") }
        do {
            // Every value is sent again: after a failed write the last read of the board cannot be trusted.
            let back = try Lighting.restore(old, link)
            print(back == old ? "\nOld lighting put back: \(back)" : "\nNot all of the old lighting went back. Now: \(back). \(powerCycle)")
        } catch {
            print("\nThe old lighting could not be put back (\(error)) \(powerCycle)")
        }
        if !refused.isEmpty { print("Not taken by the keyboard: effect \(refused.map(String.init).joined(separator: ", ")).") }
        if steady.isEmpty {
            print("No effect marked as a steady colour.")
        } else {
            print("Steady colour on effect \(steady.map(String.init).joined(separator: ", ")). Set it with: crush80 light effect \(steady[0]) color blue brightness 6")
        }
    }
}
