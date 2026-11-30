import Foundation

// Builds hidutil UserKeyMapping payloads. Source and destination are (usage page << 32) | usage.
public enum KeyMap {
    public static let noEvent: UInt64 = 0x7_0000_0000

    /// hidutil source or destination for a key from KeyNames.
    public static func kb(_ key: UInt32) -> UInt64 {
        key > 0xFFFF ? (UInt64(key >> 16) << 32) | UInt64(key & 0xFFFF) : 0x7_0000_0000 | UInt64(key)
    }

    /// Every source the Crush80 report descriptor can emit that the mapping layer can address:
    /// keyboard page, consumer page (report 2, 0...0x2FF) and system control (report 3).
    public static let lockUniverse: [UInt64] = {
        var u: [UInt64] = []
        u += (0x04...0xA4).map { kb($0) }
        u += (0xB0...0xDD).map { kb($0) }
        u += (0xE0...0xE7).map { kb($0) }
        u += (0x001...0x2FF).map { 0xC_0000_0000 | UInt64($0) }
        u += (0x81...0x83).map { 0x1_0000_0000 | UInt64($0) }
        return u
    }()

    /// Normal typing: plain remaps, keys that do nothing, single-key toggles silenced, and, while the agent may
    /// type, every key it types for itself silenced so only its own output reaches the Mac.
    /// This map changes only with the lock, the toggle chord, typing permission and config reloads.
    /// `toggles: false` is for running without the agent: then a single-key toggle must work as a normal key.
    public static func base(config: Config, suppressed: Set<UInt32> = [], typing: Bool = false,
                            toggles: Bool = true) throws -> [UInt64: UInt64] {
        let r = try config.resolved()
        var m: [UInt64: UInt64] = [:]
        for (src, a) in r.base {
            switch a {
            case .key(let d): m[kb(src)] = kb(d)
            case .tapHold(_, .key(let mod)): m[kb(src)] = kb(mod)
            case .none: m[kb(src)] = noEvent
            default: break
            }
        }
        if typing { for k in r.taken { m[kb(k)] = noEvent } }
        if toggles { for chord in try config.toggleUsages() where chord.count == 1 { m[kb(chord.first!)] = noEvent } }
        for key in suppressed { m[kb(key)] = noEvent }
        return m
    }

    /// Everything goes nowhere, except keys held when the lock engaged.
    public static func locked(config: Config, exempt: Set<UInt32>, suppressed: Set<UInt32> = [],
                              typing: Bool = false) throws -> [UInt64: UInt64] {
        let baseMap = try base(config: config, suppressed: suppressed, typing: typing)
        let exemptSources = Set(exempt.map { kb($0) })
        var m: [UInt64: UInt64] = [:]
        for src in lockUniverse where !exemptSources.contains(src) { m[src] = noEvent }
        for src in exemptSources { if let d = baseMap[src] { m[src] = d } }
        return m
    }

    /// A key that went down under one map must come up under the same one, or the OS never sees its key-up.
    /// Returns the new map with each held key's previous mapping kept, and the keys that were kept.
    public static func pinning(_ new: [UInt64: UInt64], previous: [UInt64: UInt64],
                               held: Set<UInt32>) -> (map: [UInt64: UInt64], pinned: Set<UInt32>) {
        var m = new
        var pinned = Set<UInt32>()
        for k in held {
            let s = kb(k)
            if m[s] != previous[s] { m[s] = previous[s]; pinned.insert(k) }
        }
        return (m, pinned)
    }

    public static func json(_ map: [UInt64: UInt64]) -> String {
        let items = map.keys.sorted().map {
            "{\"HIDKeyboardModifierMappingSrc\":\($0),\"HIDKeyboardModifierMappingDst\":\(map[$0]!)}"
        }
        return "{\"UserKeyMapping\":[\(items.joined(separator: ","))]}"
    }
}
