import AppKit
import IOKit.hid
import Crush80Core

/// Guided proof on the REAL keyboard. Compares raw Crush80 reports (the board really sent keys)
/// with events the OS delivered. Records counts only, never which keys.
final class Prover {
    private let lock = NSLock()
    private var raw = 0, os = 0, rawDown: Set<UInt32> = []
    private var results: [[String: Any]] = []
    private let config: Config
    private var manager: IOHIDManager!
    private var tap: CFMachPort?
    private var saved = termios()
    private var tapDisabled = 0
    private var interrupt: DispatchSourceSignal?

    init(config: Config) { self.config = config }

    func run() -> Never {
        guard let s = StateFile.readLive() else { die("Agent is not running. Run scripts/install.sh first.") }
        guard s.inputMonitoring else { die("Agent has no Input Monitoring grant yet. See README, step 2.") }
        guard s.connected else { die("Crush80 is not connected.") }
        guard !s.locked else { die("Crush80 is locked. Press the toggle, then run this again.") }
        setUpInput()
        signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { [self] in
            restore()
            post("unlock")
            print("\nStopped. Crush80 unlocked. No result saved.")
            exit(130)
        }
        source.resume()
        interrupt = source
        Thread.detachNewThread { [self] in phases() }
        RunLoop.main.run()
        fatalError()
    }

    private func die(_ m: String) -> Never { print("ABORT: \(m)"); exit(2) }

    private func setUpInput() {
        tcgetattr(0, &saved)
        var t = saved
        t.c_lflag &= ~tcflag_t(ECHO | ICANON)
        tcsetattr(0, TCSANOW, &t)

        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = config.devices.map { [kIOHIDVendorIDKey: $0.vendorID, kIOHIDProductIDKey: $0.productID] as CFDictionary }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { c, _, _, v in
            Unmanaged<Prover>.fromOpaque(c!).takeUnretainedValue().rawValue(v)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            restore(); die("This terminal has no Input Monitoring grant.")
        }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue) | (1 << 14 /* NX_SYSDEFINED */)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                eventsOfInterest: mask, callback: { _, type, e, c in
            let me = Unmanaged<Prover>.fromOpaque(c!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                // A blind tap would make "OS saw nothing" pass falsely, so this voids the run.
                me.noteTapDisabled()
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
            } else if type.rawValue == 14 {
                // Subtype 8 is media and system keys. Other subtypes come from the mouse.
                if NSEvent(cgEvent: e)?.subtype.rawValue == 8 { me.bump() }
            } else if type == .keyDown || type == .keyUp || type == .flagsChanged {
                me.bump()
            }
            return Unmanaged.passUnretained(e)
        }, userInfo: ctx)
        guard let tap else { restore(); die("Could not create the listen-only event tap.") }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    private func restore() {
        tcflush(0, TCIFLUSH)
        tcsetattr(0, TCSANOW, &saved)
    }

    private func bump() { lock.lock(); os += 1; lock.unlock() }
    private func noteTapDisabled() { lock.lock(); tapDisabled += 1; lock.unlock() }

    private func rawValue(_ v: IOHIDValue) {
        let e = IOHIDValueGetElement(v)
        let page = IOHIDElementGetUsagePage(e), usage = IOHIDElementGetUsage(e)
        let on = IOHIDValueGetIntegerValue(v) != 0
        lock.lock(); defer { lock.unlock() }
        if page == 0x07, (0x04...0xE7).contains(usage) {
            if on { raw += 1; rawDown.insert(usage) } else { rawDown.remove(usage) }
        } else if page == 0x0C, usage != 0xFFFFFFFF, on {
            raw += 1
        }
    }

    private func counts() -> (Int, Int) { lock.lock(); defer { lock.unlock() }; return (raw, os) }
    private func anyDown() -> Bool { lock.lock(); defer { lock.unlock() }; return !rawDown.isEmpty }

    private func window(_ seconds: Int) -> (raw: Int, os: Int) {
        let (r0, o0) = counts()
        for left in stride(from: seconds, to: 0, by: -1) {
            print("  \(left)...", terminator: ""); fflush(stdout)
            Thread.sleep(forTimeInterval: 1)
        }
        print("")
        let (r1, o1) = counts()
        return (r1 - r0, o1 - o0)
    }

    private func record(_ name: String, _ pass: Bool?, _ raw: Int?, _ os: Int?, _ note: String = "") {
        let verdict = pass.map { $0 ? "PASS" : "FAIL" } ?? "NOT RUN"
        var line = "\(verdict)  \(name)"
        if let raw, let os { line += "  (Crush80 raw presses: \(raw), OS key events: \(os))" }
        if !note.isEmpty { line += "  \(note)" }
        print(line + "\n")
        var r: [String: Any] = ["phase": name, "verdict": verdict]
        if let raw { r["crush80_raw_presses"] = raw }
        if let os { r["os_key_events"] = os }
        if !note.isEmpty { r["note"] = note }
        results.append(r)
    }

    private func state() -> AgentState? { StateFile.readLive() }

    private func wait(_ timeout: Double, _ what: (AgentState) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let s = state(), what(s) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func phases() {
        let toggle = config.toggleDescription
        print("""

        Crush80 lock proof. REAL keyboard, not simulated.
        Keep this window focused. Input here is thrown away. Only counts are recorded.
        Toggle: \(toggle)
        Control-C stops at any time and unlocks the Crush80.

        Press Return on the BUILT-IN keyboard to begin.
        """)
        var byte: UInt8 = 0
        while read(0, &byte, 1) == 1, byte != 10, byte != 13 {}
        tcflush(0, TCIFLUSH)

        print("1. Type on the CRUSH80 until the countdown ends.")
        let a = window(6)
        record("unlocked: Crush80 keys reach the OS", a.raw > 0 && a.os > 0, a.raw, a.os)

        print("2. Press the toggle on the CRUSH80 once: \(toggle)")
        if !wait(30, { $0.locked }) {
            record("toggle locks", false, nil, nil, "no lock within 30 s. Find the key name with: crush80 listen")
            finish()
        }
        record("toggle locks", true, nil, nil)

        print("3. Mash the CRUSH80: letters, Shift, Cmd, Ctrl, F keys, media keys. Do not touch the built-in keyboard.")
        settle()
        let b = window(6)
        record("locked: Crush80 keys do nothing", b.raw > 0 && b.os == 0, b.raw, b.os)

        print("4. Type on the BUILT-IN keyboard. Do not touch the Crush80.")
        let c = window(6)
        record("locked: built-in keyboard still types", c.raw == 0 && c.os > 0, c.raw, c.os)

        print("5. Make the Crush80 drop and come back. On Bluetooth: turn it off, then on again.")
        print("   On 2.4 GHz: unplug the dongle, then plug it back in. You have 90 s. Waiting...")
        // Interfaces, not "connected": a plugged-in dongle stays present while the Bluetooth link drops.
        func links(_ s: AgentState) -> Int { s.links ?? (s.connected ? 1 : 0) }
        let before = state().map(links) ?? 1
        let wentAway = wait(45) { links($0) < before }
        let cameBack = wentAway && wait(45) { links($0) >= before }
        if cameBack {
            Thread.sleep(forTimeInterval: 4)
            let stillLocked = state()?.locked == true
            print("6. Mash the CRUSH80 again.")
            let d = window(6)
            record("reconnect: lock survives", stillLocked && d.raw > 0 && d.os == 0, d.raw, d.os)
        } else {
            record("reconnect: lock survives", nil, nil, nil, "the keyboard did not go away and come back in time")
        }

        print("7. Press the toggle on the CRUSH80 once: \(toggle)")
        if !wait(30, { !$0.locked }) {
            record("toggle unlocks", false, nil, nil, "no unlock within 30 s")
            finish()
        }
        record("toggle unlocks", true, nil, nil)

        print("8. Type on the CRUSH80 again.")
        settle()
        let e = window(6)
        record("unlocked again: Crush80 keys reach the OS", e.raw > 0 && e.os > 0, e.raw, e.os)

        print("9. Hold the X key on the CRUSH80 down. While holding it, press the toggle once. Keep holding for 3 s, then let go.")
        if wait(30, { $0.locked }) {
            let end = Date().addingTimeInterval(20)
            Thread.sleep(forTimeInterval: 0.5)
            let wasHeld = anyDown()
            while anyDown(), Date() < end { Thread.sleep(forTimeInterval: 0.05) }
            Thread.sleep(forTimeInterval: 0.5)
            print("   Let go detected. Touch nothing.")
            let f = window(3)
            if wasHeld {
                record("held key: no stuck repeat after release", f.os == 0, f.raw, f.os)
            } else {
                record("held key: no stuck repeat after release", nil, f.raw, f.os, "no key was held when the lock engaged")
            }
            print("10. Mash the CRUSH80 once more.")
            let g = window(5)
            record("held key: lock is complete after release", g.raw > 0 && g.os == 0, g.raw, g.os)
            print("11. Press the toggle to finish: \(toggle)")
            _ = wait(30) { !$0.locked }
        } else {
            record("held key: no stuck repeat after release", nil, nil, nil, "toggle was not pressed in time")
        }
        finish()
    }

    /// Lets the OS drain the toggle's own events before a counted window begins.
    private func settle() { Thread.sleep(forTimeInterval: 0.7) }

    private func finish() -> Never {
        restore()
        post("unlock")  // a failed or timed-out run must never leave the board locked
        lock.lock(); let tapLost = tapDisabled; lock.unlock()
        if tapLost > 0 { record("OS event tap stayed live", false, nil, nil, "disabled \(tapLost) times, so OS counts are not trustworthy") }
        let failed = results.contains { $0["verdict"] as? String == "FAIL" }
        let notRun = results.contains { $0["verdict"] as? String == "NOT RUN" }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("proofs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("real-\(f.string(from: Date())).json")
        let doc: [String: Any] = ["kind": "real keyboard", "toggles": config.toggles, "results": results]
        if let d = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: out) }
        print(failed ? "RESULT: FAILED" : notRun ? "RESULT: INCOMPLETE, some phases did not run" : "RESULT: ALL PASS (real keyboard)")
        print("Saved: \(out.path)")
        exit(failed ? 1 : notRun ? 3 : 0)
    }
}

/// `crush80 listen`: names keys the user presses on purpose, to help pick a toggle.
final class Listener {
    static var last = ""
    static func run(config: Config) -> Never {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = config.devices.map { [kIOHIDVendorIDKey: $0.vendorID, kIOHIDProductIDKey: $0.productID] as CFDictionary }
        IOHIDManagerSetDeviceMatchingMultiple(m, matches as CFArray)
        IOHIDManagerRegisterInputValueCallback(m, { _, _, _, v in
            let e = IOHIDValueGetElement(v)
            guard let key = KeyNames.key(page: IOHIDElementGetUsagePage(e), usage: IOHIDElementGetUsage(e)),
                  IOHIDValueGetIntegerValue(v) != 0 else { return }
            print(KeyNames.name(key))
        }, nil)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            print("This terminal has no Input Monitoring grant."); exit(2)
        }
        print("Press the key on the Crush80. Its config name prints here. Stops by itself after 15 seconds.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { print("Done."); exit(0) }
        CFRunLoopRun()
        exit(0)
    }
}
