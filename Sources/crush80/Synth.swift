import AppKit
import Crush80Core

/// Types keys for the agent: combinations, layer keys, media keys, macro text. Needs macOS permission to post
/// key events (Privacy & Security > Accessibility). Tracks every key it holds down so it can always let go.
final class Synth {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var held: [UInt32: Set<UInt32>] = [:]         // key -> modifiers, posted down, not yet up
    private var repeatTimer: DispatchSourceTimer?
    private var repeatingKey: UInt32?
    private let macroQueue = DispatchQueue(label: "crush80.macro")
    private let lock = NSLock()
    private var generation = 0

    static var allowed: Bool { CGPreflightPostEventAccess() }

    func press(_ mods: Set<UInt32>, _ key: UInt32) {
        post(key, mods, down: true)
        held[key] = mods
        startRepeat(key, mods)
    }

    func release(_ mods: Set<UInt32>, _ key: UInt32) {
        if repeatingKey == key { stopRepeat() }
        post(key, mods, down: false)
        held[key] = nil
    }

    /// A tap or macro key sends exactly its own modifiers, ignoring what is held, so a tap-hold key's own
    /// hold modifier never leaks into its tap.
    func tap(_ mods: Set<UInt32>, _ key: UInt32) {
        post(key, mods, down: true, physical: false)
        post(key, mods, down: false, physical: false)
    }

    /// Lets go of every key this agent holds down and cancels running macros.
    func releaseAll() {
        stopRepeat()
        for (k, m) in held { post(k, m, down: false) }
        held = [:]
        lock.lock(); generation += 1; lock.unlock()
    }

    func run(_ steps: [Step]) {
        lock.lock(); let gen = generation; lock.unlock()
        let live = { [self] () -> Bool in lock.lock(); defer { lock.unlock() }; return generation == gen }
        macroQueue.async { [self] in
            for s in steps {
                guard live() else { return }
                switch s {
                case .text(let t): typeText(t, while: live)
                case .key(.key(let u)): tap([], u)
                case .key(.combo(let m, let u)): tap(m, u)
                case .delay(let ms):
                    var left = ms
                    while left > 0, live() { usleep(UInt32(min(left, 50)) * 1000); left -= 50 }
                default: break
                }
                usleep(3000)  // a small gap so every app sees separate keystrokes
            }
        }
    }

    // MARK: posting

    private static let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift]

    private static func flag(_ u: UInt32) -> CGEventFlags {
        switch u {
        case 0xE0, 0xE4: return .maskControl
        case 0xE1, 0xE5: return .maskShift
        case 0xE2, 0xE6: return .maskAlternate
        default: return .maskCommand
        }
    }

    private func post(_ key: UInt32, _ mods: Set<UInt32>, down: Bool, autorepeat: Bool = false, physical: Bool = true) {
        if key > 0xFFFF { media(key & 0xFFFF, down: down); return }
        guard let vk = MacKeyCodes.byUsage[key],
              let e = CGEvent(keyboardEventSource: source, virtualKey: vk, keyDown: down) else {
            NSLog("crush80: a bound key has no Mac key code, so it cannot be typed")
            return
        }
        // Modifiers really held (on any keyboard) still apply, so Shift + a layer key gives the shifted key.
        var flags = physical ? CGEventSource.flagsState(.hidSystemState).intersection(Synth.modifierMask) : []
        for m in mods { flags.insert(Synth.flag(m)) }
        e.flags = flags
        if autorepeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        e.post(tap: .cghidEventTap)
    }

    private func media(_ usage: UInt32, down: Bool) {
        guard let t = MacKeyCodes.mediaNX[usage] else { NSLog("crush80: this media key cannot be typed"); return }
        let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                    modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                                    timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                    data1: (t << 16) | ((down ? 0xA : 0xB) << 8), data2: -1)
        ev?.cgEvent?.post(tap: .cghidEventTap)
    }

    /// One character per event: some apps read only the first character of a longer string.
    private func typeText(_ s: String, while live: () -> Bool) {
        for ch in s where live() {
            let units = Array(String(ch).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                e.post(tap: .cghidEventTap)
            }
            usleep(2000)
        }
    }

    // MARK: key repeat, at the user's own repeat settings

    private func startRepeat(_ key: UInt32, _ mods: Set<UInt32>) {
        stopRepeat()
        guard key <= 0xFFFF, !(0xE0...0xE7).contains(key) else { return }
        let d = UserDefaults.standard
        let initial = Double(d.object(forKey: "InitialKeyRepeat") as? Int ?? 25) * 0.015
        let every = max(Double(d.object(forKey: "KeyRepeat") as? Int ?? 6) * 0.015, 0.015)
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + initial, repeating: every)
        t.setEventHandler { [weak self] in self?.post(key, mods, down: true, autorepeat: true) }
        t.resume()
        repeatTimer = t
        repeatingKey = key
    }

    private func stopRepeat() {
        repeatTimer?.cancel()
        repeatTimer = nil
        repeatingKey = nil
    }
}
