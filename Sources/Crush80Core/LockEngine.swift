// The lock state machine. No IOKit here, so it can be driven by simulated key sequences.
public struct LockEngine {
    public private(set) var locked = false
    /// Keys held at the moment of locking. They keep their normal mapping until released,
    /// otherwise the OS never sees their key-up and the key repeats forever.
    public private(set) var exempt: Set<UInt32> = []
    public private(set) var pressed: Set<UInt32> = []
    /// Non-modifier keys of a toggle chord while its modifiers are held, so the chord never reaches the OS.
    /// A key stays here until released, so the OS gets neither its key-down nor its key-up.
    public private(set) var suppressed: Set<UInt32> = []
    private var armed: Set<UInt32>?
    /// Each entry is one key or chord that toggles the lock.
    public private(set) var toggles: [Set<UInt32>]

    public init(toggles: [Set<UInt32>]) { self.toggles = toggles }

    /// Config reload. Lock state and held keys carry over, so a held key keeps its exemption.
    public mutating func replaceToggles(_ new: [Set<UInt32>]) {
        toggles = new
        armed = nil
    }

    /// Each returns true when the device mapping has to be re-applied.
    public mutating func keyDown(_ usage: UInt32) -> Bool {
        pressed.insert(usage)
        if armed == nil { armed = toggles.first { $0.isSubset(of: pressed) } }
        return updateSuppressed() && !locked
    }

    public mutating func keyUp(_ usage: UInt32) -> Bool {
        pressed.remove(usage)
        var changed = false
        if locked, exempt.remove(usage) != nil { changed = true }
        if let chord = armed, chord.contains(usage) {
            armed = nil
            setLocked(!locked)
            changed = true
        }
        return (updateSuppressed() && !locked) || changed
    }

    private mutating func updateSuppressed() -> Bool {
        var next = suppressed.intersection(pressed)
        for chord in toggles where chord.count > 1 {
            let modifiers = chord.filter { (0xE0...0xE7).contains($0) }
            // A key already down has reached the OS, so its key-up must reach it too.
            if !modifiers.isEmpty, modifiers.isSubset(of: pressed) {
                next.formUnion(chord.subtracting(modifiers).subtracting(pressed))
            }
        }
        defer { suppressed = next }
        return next != suppressed
    }

    public mutating func setLocked(_ value: Bool) {
        locked = value
        exempt = value ? pressed : []
    }

    /// The board went away. Every key is up as far as anyone can know.
    public mutating func deviceGone() {
        pressed = []
        exempt = []
        suppressed = []
        armed = nil
    }
}
