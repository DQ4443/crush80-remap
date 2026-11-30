import AppKit
import IOKit.hid
import Crush80Core

/// `crush80 macro record <name>`: records what is typed on the Crush80 as macro steps, then saves the macro.
/// Only runs while the user is recording; nothing is kept but the saved macro.
final class Recorder {
    private struct Ev { let t: Double; let key: UInt32; let down: Bool }
    private var events: [Ev] = []
    private var held = Set<UInt32>()
    private let lock = NSLock()
    private var saved = termios()

    func run(config: Config, name: String) -> Never {
        tcgetattr(0, &saved)
        var t = saved
        t.c_lflag &= ~tcflag_t(ECHO | ICANON)
        tcsetattr(0, TCSANOW, &t)
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = config.devices.map { [kIOHIDVendorIDKey: $0.vendorID, kIOHIDProductIDKey: $0.productID] as CFDictionary }
        IOHIDManagerSetDeviceMatchingMultiple(m, matches as CFArray)
        IOHIDManagerRegisterInputValueCallback(m, { c, _, _, v in
            let me = Unmanaged<Recorder>.fromOpaque(c!).takeUnretainedValue()
            let e = IOHIDValueGetElement(v)
            guard let key = KeyNames.key(page: IOHIDElementGetUsagePage(e), usage: IOHIDElementGetUsage(e)) else { return }
            me.note(key, down: IOHIDValueGetIntegerValue(v) != 0)
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            finish("This terminal has no Input Monitoring grant.", code: 2)
        }
        print("Recording macro \"\(name)\". Type it on the CRUSH80 now.")
        print("Recording stops 3 seconds after your last key (60 seconds at most). Keys typed here are thrown away.")
        let start = ProcessInfo.processInfo.systemUptime
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [self] _ in
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock(); let last = events.last?.t; let anyHeld = !held.isEmpty; lock.unlock()
            if last == nil, now - start > 30 { finish("Nothing typed on the Crush80 in 30 s. Nothing saved.", code: 1) }
            if let last, (!anyHeld && now - last > 3) || now - start > 60 { save(config: config, name: name) }
        }
        RunLoop.main.run()
        fatalError()
    }

    private func note(_ key: UInt32, down: Bool) {
        lock.lock(); defer { lock.unlock() }
        if down { held.insert(key) } else { held.remove(key) }
        events.append(Ev(t: ProcessInfo.processInfo.systemUptime, key: key, down: down))
    }

    private func save(config: Config, name: String) -> Never {
        lock.lock(); let evs = events; lock.unlock()
        let steps = MacroStep.recorded(from: evs.map { ($0.t, $0.key, $0.down) })
        guard !steps.isEmpty else { finish("Only modifiers were pressed. Nothing saved.", code: 1) }
        var cfg = config
        cfg.macros[name] = steps
        do { try cfg.save() } catch { finish("Could not save: \(error)", code: 2) }
        if StateFile.readLive() != nil { post("reload") }
        let shown = steps.map { s in s.key ?? s.delay.map { "wait \($0) ms" } ?? s.text ?? "" }.joined(separator: ", ")
        finish("Saved macro \"\(name)\" (\(steps.count) steps): \(shown)\nBind it with: crush80 bind <key> macro:\(name)", code: 0)
    }

    private func finish(_ message: String, code: Int32) -> Never {
        tcflush(0, TCIFLUSH)
        tcsetattr(0, TCSANOW, &saved)
        print(message)
        exit(code)
    }
}
