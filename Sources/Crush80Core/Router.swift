/// Decides what the agent types for each raw key event. Pure, so simulated key sequences can drive it.
/// Each key keeps the action it had when pressed until it is released, whatever layers change meanwhile.
public enum Effect: Equatable {
    case press(mods: Set<UInt32>, key: UInt32)
    case release(mods: Set<UInt32>, key: UInt32)
    case tap(mods: Set<UInt32>, key: UInt32)
    case macro(String)
    case layersChanged
}

public struct Router {
    /// A tap-hold key released within this many seconds, with no other key pressed meanwhile, is a tap.
    public static let tapTerm = 0.2
    public let resolved: Resolved
    private var momentary: [String] = []        // held layers, newest last, once per key holding it
    public private(set) var toggled: [String] = []
    private var held: [UInt32: Held] = [:]
    private struct Held { let action: Action; let at: Double; var interrupted = false }

    public init(_ r: Resolved) { resolved = r }

    /// Active layers, highest priority first.
    public var activeLayers: [String] {
        var seen = Set<String>()
        return (momentary.reversed() + toggled.reversed()).filter { seen.insert($0).inserted }
    }

    func resolve(_ k: UInt32) -> Action? {
        for name in activeLayers { if let a = resolved.layers[name]?[k] { return a } }
        if resolved.taken.contains(k) { return resolved.base[k] ?? .key(k) }
        if let a = resolved.base[k], case .tapHold = a { return a }
        return nil
    }

    public mutating func down(_ k: UInt32, at t: Double) -> [Effect] {
        for key in held.keys where key != k { held[key]!.interrupted = true }
        guard held[k] == nil, let a = resolve(k) else { return [] }
        held[k] = Held(action: a, at: t)
        switch a {
        case .key(let u): return [.press(mods: [], key: u)]
        case .combo(let m, let u): return [.press(mods: m, key: u)]
        case .layer(let n): momentary.append(n); return [.layersChanged]
        case .toggleLayer(let n):
            if let i = toggled.firstIndex(of: n) { toggled.remove(at: i) } else { toggled.append(n) }
            return [.layersChanged]
        case .macro(let n): return [.macro(n)]
        case .tapHold(_, let hold):
            if case .layer(let n) = hold { momentary.append(n); return [.layersChanged] }
            return []
        case .none: return []
        }
    }

    public mutating func up(_ k: UInt32, at t: Double) -> [Effect] {
        guard let h = held.removeValue(forKey: k) else { return [] }
        var fx: [Effect] = []
        switch h.action {
        case .key(let u): fx.append(.release(mods: [], key: u))
        case .combo(let m, let u): fx.append(.release(mods: m, key: u))
        case .layer(let n): pop(n); fx.append(.layersChanged)
        case .tapHold(let tap, let hold):
            if case .layer(let n) = hold { pop(n); fx.append(.layersChanged) }
            if !h.interrupted, t - h.at < Router.tapTerm {
                switch tap {
                case .key(let u): fx.append(.tap(mods: [], key: u))
                case .combo(let m, let u): fx.append(.tap(mods: m, key: u))
                case .macro(let n): fx.append(.macro(n))
                default: break
                }
            }
        default: break
        }
        return fx
    }

    /// Lock, disconnect, sleep or reload: let go of everything held. Toggled layers stay on.
    public mutating func reset() -> [Effect] {
        var fx: [Effect] = []
        for h in held.values {
            switch h.action {
            case .key(let u): fx.append(.release(mods: [], key: u))
            case .combo(let m, let u): fx.append(.release(mods: m, key: u))
            default: break
            }
        }
        held = [:]
        if !momentary.isEmpty { momentary = []; fx.append(.layersChanged) }
        return fx
    }

    private mutating func pop(_ n: String) {
        if let i = momentary.lastIndex(of: n) { momentary.remove(at: i) }
    }
}
