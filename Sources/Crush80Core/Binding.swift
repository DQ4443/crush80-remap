import Foundation

/// What a key does. Parsed from config.json bindings.
public indirect enum Action: Equatable {
    case key(UInt32)                                  // one key or media key, by KeyNames value
    case combo(mods: Set<UInt32>, key: UInt32)        // modifiers held while the key is pressed
    case layer(String)                                // layer on while held
    case toggleLayer(String)                          // layer on until pressed again
    case macro(String)
    case none                                         // the key does nothing
    case tapHold(tap: Action, hold: Action)           // tap: key, combo or macro; hold: layer or modifier
}

public enum BindingError: Error, CustomStringConvertible {
    case bad(String)
    public var description: String { switch self { case .bad(let m): return m } }
}

/// A binding as written in config.json: a string such as "escape", "cmd+shift+4", "layer:nav",
/// "toggle_layer:nav", "macro:sig", "none", or {"tap": "escape", "hold": "layer:nav"}.
public enum Binding: Codable, Equatable, ExpressibleByStringLiteral {
    case text(String)
    case tapHold(tap: String, hold: String)

    public init(stringLiteral v: String) { self = .text(v) }

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .text(s); return }
        let o = try c.decode([String: String].self)
        guard let t = o["tap"], let h = o["hold"], o.count == 2 else {
            throw BindingError.bad("a binding is a string or {\"tap\": ..., \"hold\": ...}")
        }
        self = .tapHold(tap: t, hold: h)
    }

    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .tapHold(let t, let h): try c.encode(["tap": t, "hold": h])
        }
    }

    public func action() throws -> Action {
        switch self {
        case .text(let s): return try Binding.parse(s)
        case .tapHold(let t, let h):
            let tap = try Binding.parse(t), hold = try Binding.parse(h)
            switch tap {
            case .key, .combo, .macro: break
            default: throw BindingError.bad("tap must be a key, a combination or a macro: \(t)")
            }
            switch hold {
            case .layer: break
            case .key(let u) where (0xE0...0xE7).contains(u): break
            default: throw BindingError.bad("hold must be layer:<name> or a modifier key: \(h)")
            }
            return .tapHold(tap: tap, hold: hold)
        }
    }

    public static func parse(_ raw: String) throws -> Action {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let lower = s.lowercased()
        if lower == "none" { return .none }
        let named: [(String, (String) -> Action)] = [("layer:", Action.layer), ("toggle_layer:", Action.toggleLayer),
                                                    ("macro:", Action.macro)]
        for (prefix, make) in named where lower.hasPrefix(prefix) {
            let name = String(s.dropFirst(prefix.count))
            guard !name.isEmpty else { throw BindingError.bad("missing name after \(prefix)") }
            return make(name)
        }
        let parts = s.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var keys: [UInt32] = []
        for p in parts {
            guard let u = KeyNames.usage(p) else {
                throw BindingError.bad(p.isEmpty ? "empty key name in \(raw)" : "unknown key name: \(p)")
            }
            keys.append(u)
        }
        if keys.count == 1 { return .key(keys[0]) }
        let last = keys.removeLast()
        guard keys.allSatisfy({ (0xE0...0xE7).contains($0) }) else {
            throw BindingError.bad("in \(raw), every key but the last must be a modifier")
        }
        guard last <= 0xFFFF else { throw BindingError.bad("a media key cannot take modifiers: \(raw)") }
        return .combo(mods: Set(keys), key: last)
    }
}

/// One macro step: exactly one of text, key or delay (milliseconds).
public struct MacroStep: Codable, Equatable {
    public var text: String?
    public var key: String?
    public var delay: Int?
    public init(text: String? = nil, key: String? = nil, delay: Int? = nil) {
        self.text = text; self.key = key; self.delay = delay
    }

    public func resolved() throws -> Step {
        switch (text, key, delay) {
        case (let t?, nil, nil): return .text(t)
        case (nil, let k?, nil):
            let a = try Binding.parse(k)
            switch a {
            case .key, .combo: return .key(a)
            default: throw BindingError.bad("a macro key step must be a key or a combination: \(k)")
            }
        case (nil, nil, let ms?):
            guard (0...10_000).contains(ms) else { throw BindingError.bad("a macro delay is 0 to 10000 ms") }
            return .delay(ms)
        default: throw BindingError.bad("a macro step has exactly one of text, key, delay")
        }
    }
}

extension MacroStep {
    /// Recorded key presses (time, key, down) become key steps with the modifiers held at the time;
    /// pauses of half a second or more become delays, rounded to 100 ms.
    public static func recorded(from events: [(Double, UInt32, Bool)]) -> [MacroStep] {
        var mods: [UInt32] = []
        var out: [MacroStep] = []
        var lastT: Double?
        for (t, key, down) in events {
            if (0xE0...0xE7).contains(key) {
                if down { if !mods.contains(key) { mods.append(key) } } else { mods.removeAll { $0 == key } }
                continue
            }
            guard down else { continue }
            if let l = lastT, t - l >= 0.5 { out.append(MacroStep(delay: min(Int(((t - l) * 10).rounded()) * 100, 10_000))) }
            let names = (key > 0xFFFF ? [] : mods.sorted()).map(KeyNames.name) + [KeyNames.name(key)]
            out.append(MacroStep(key: names.joined(separator: "+")))
            lastT = t
        }
        return out
    }
}

public enum Step: Equatable { case text(String), key(Action), delay(Int) }

/// Bindings with names turned into usages, checked for dangling references.
public struct Resolved: Equatable {
    public var base: [UInt32: Action] = [:]
    public var layers: [String: [UInt32: Action]] = [:]
    public var macros: [String: [Step]] = [:]
    /// Keys the agent types for itself: always mapped to nothing at the HID layer while typing is allowed.
    public var taken: Set<UInt32> = []
    public init() {}

    /// True when a binding needs the agent to type, so macOS must allow it to post key events.
    public var needsTyping: Bool {
        !taken.isEmpty || base.values.contains { if case .tapHold = $0 { return true }; return false }
    }
}
