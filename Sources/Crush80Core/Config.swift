import Foundation

public struct DeviceID: Codable, Equatable {
    public var vendorID: Int
    public var productID: Int
    public init(vendorID: Int, productID: Int) { self.vendorID = vendorID; self.productID = productID }
    public var hidutilMatching: String { "{\"VendorID\":\(vendorID),\"ProductID\":\(productID)}" }
}

public struct Config: Codable, Equatable {
    /// Any of these toggles the lock. Each is one key, or several held together. Fires on release.
    public var toggles: [[String]]
    /// Base layer: key name to binding.
    public var keys: [String: Binding]
    /// Named layers: key name to binding. Keys a layer does not name fall through to lower layers.
    public var layers: [String: [String: Binding]]
    public var macros: [String: [MacroStep]]
    public var devices: [DeviceID]

    public static let crush80 = DeviceID(vendorID: 0x245A, productID: 0x8276)
    public static let `default` = Config(
        toggles: [["pause"], ["left_command", "mute"], ["right_command", "mute"]], devices: [crush80])

    public init(toggles: [[String]], keys: [String: Binding] = [:], layers: [String: [String: Binding]] = [:],
                macros: [String: [MacroStep]] = [:], devices: [DeviceID]) {
        self.toggles = toggles; self.keys = keys; self.layers = layers; self.macros = macros; self.devices = devices
    }

    enum CodingKeys: String, CodingKey { case toggles, keys, layers, macros, devices, remaps, toggle }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        if c.contains(.remaps) { throw ConfigError.renamed("remaps", "keys") }
        if c.contains(.toggle) { throw ConfigError.renamed("toggle", "toggles") }
        toggles = try c.decodeIfPresent([[String]].self, forKey: .toggles) ?? Config.default.toggles
        keys = try c.decodeIfPresent([String: Binding].self, forKey: .keys) ?? [:]
        layers = try c.decodeIfPresent([String: [String: Binding]].self, forKey: .layers) ?? [:]
        macros = try c.decodeIfPresent([String: [MacroStep]].self, forKey: .macros) ?? [:]
        devices = try c.decodeIfPresent([DeviceID].self, forKey: .devices) ?? [Config.crush80]
    }

    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(toggles, forKey: .toggles)
        try c.encode(keys, forKey: .keys)
        try c.encode(layers, forKey: .layers)
        try c.encode(macros, forKey: .macros)
        try c.encode(devices, forKey: .devices)
    }

    /// For prompts and status, such as "pause or left_command + mute".
    public var toggleDescription: String {
        toggles.map { $0.joined(separator: " + ") }.joined(separator: " or ")
    }

    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/crush80-remap/config.json")
    }

    public enum ConfigError: Error, CustomStringConvertible {
        case unknownKey(String), emptyToggle, noDevices, renamed(String, String), unknownLayer(String),
             unknownMacro(String), bad(String)
        public var description: String {
            switch self {
            case .unknownKey(let k): return "unknown key name: \(k)"
            case .emptyToggle: return "toggles must list at least one key or chord, and no empty ones"
            case .noDevices: return "devices must list at least one keyboard"
            case .renamed(let a, let b): return "\"\(a)\" is now \"\(b)\" in config.json"
            case .unknownLayer(let n): return "no layer named \(n)"
            case .unknownMacro(let n): return "no macro named \(n)"
            case .bad(let m): return m
            }
        }
    }

    public func toggleUsages() throws -> [Set<UInt32>] {
        guard !toggles.isEmpty else { throw ConfigError.emptyToggle }
        return try toggles.map { chord in
            guard !chord.isEmpty else { throw ConfigError.emptyToggle }
            return Set(try chord.map { name in
                guard let u = KeyNames.usage(name) else { throw ConfigError.unknownKey(name) }
                return u
            })
        }
    }

    public func resolved() throws -> Resolved {
        func usage(_ name: String) throws -> UInt32 {
            guard let u = KeyNames.usage(name) else { throw ConfigError.unknownKey(name) }
            return u
        }
        func named(_ context: String, _ body: () throws -> Void) throws {
            do { try body() } catch let e as BindingError { throw ConfigError.bad("\(context): \(e)") }
        }
        var r = Resolved()
        for (k, b) in keys { try named("keys.\(k)") { r.base[try usage(k)] = try b.action() } }
        for (name, map) in layers {
            var m: [UInt32: Action] = [:]
            for (k, b) in map { try named("layers.\(name).\(k)") { m[try usage(k)] = try b.action() } }
            r.layers[name] = m
        }
        for (name, steps) in macros {
            try named("macros.\(name)") { r.macros[name] = try steps.map { try $0.resolved() } }
        }
        func check(_ a: Action) throws {
            switch a {
            case .layer(let n), .toggleLayer(let n): guard layers[n] != nil else { throw ConfigError.unknownLayer(n) }
            case .macro(let n): guard macros[n] != nil else { throw ConfigError.unknownMacro(n) }
            case .tapHold(let t, let h): try check(t); try check(h)
            default: break
            }
        }
        for a in r.base.values { try check(a) }
        for m in r.layers.values { for a in m.values { try check(a) } }
        for m in r.layers.values { r.taken.formUnion(m.keys) }
        for (k, a) in r.base {
            switch a {
            case .combo, .layer, .toggleLayer, .macro: r.taken.insert(k)
            case .tapHold(_, .layer): r.taken.insert(k)
            default: break
            }
        }
        // Every output the agent types must have a Mac key code or a media key type.
        func typeable(_ a: Action, _ context: String) throws {
            switch a {
            case .key(let u), .combo(_, let u):
                guard MacKeyCodes.canType(u) else {
                    throw ConfigError.bad("\(context): the agent cannot type \(KeyNames.name(u)); use it only as a plain remap of a key that is in no layer")
                }
            case .tapHold(let t, _): try typeable(t, context)
            default: break
            }
        }
        for k in r.taken {
            if let a = r.base[k] { try typeable(a, "keys.\(KeyNames.name(k))") }
            for (name, m) in r.layers { if let a = m[k] { try typeable(a, "layers.\(name).\(KeyNames.name(k))") } }
        }
        for (k, a) in r.base { if case .tapHold = a { try typeable(a, "keys.\(KeyNames.name(k))") } }
        for (name, steps) in r.macros {
            for s in steps { if case .key(let a) = s { try typeable(a, "macros.\(name)") } }
        }
        // A single-key lock toggle cannot also be bound, or one press would do two things.
        for chord in try toggleUsages() where chord.count == 1 {
            let k = chord.first!
            if r.base[k] != nil || r.layers.values.contains(where: { $0[k] != nil }) {
                throw ConfigError.bad("\(KeyNames.name(k)) is a lock toggle, so it cannot also be bound")
            }
        }
        // A key that toggles a layer must not be overridden inside that layer, or the layer could not be left.
        for (k, a) in r.base {
            if case .toggleLayer(let n) = a, r.layers[n]?[k] != nil {
                throw ConfigError.bad("\(KeyNames.name(k)) turns layer \(n) on, so layer \(n) cannot rebind it")
            }
        }
        // A typed modifier would not modify real key presses, so a taken key may not send a bare modifier.
        for k in r.taken {
            let actions = [r.base[k]].compactMap { $0 } + r.layers.values.compactMap { $0[k] }
            for a in actions {
                var bad = false
                if case .key(let u) = a, (0xE0...0xE7).contains(u) { bad = true }
                if case .tapHold(_, .key) = a { bad = true }
                if bad {
                    throw ConfigError.bad("\(KeyNames.name(k)) is used in a layer or typed by the agent, so it cannot send a bare modifier")
                }
            }
        }
        return r
    }

    public func validated() throws -> Config {
        _ = try toggleUsages(); _ = try resolved()
        guard !devices.isEmpty else { throw ConfigError.noDevices }
        return self
    }

    public static let settings: Set<String> = ["toggles", "keys", "layers", "macros", "devices"]

    public static func load() throws -> Config {
        guard FileManager.default.fileExists(atPath: url.path) else { return .default }
        return try parse(Data(contentsOf: url))
    }

    /// Rejects unknown top-level settings, so a typo such as "layer" is an error, not silently ignored.
    public static func parse(_ data: Data) throws -> Config {
        if let top = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for k in top.keys where !settings.contains(k) && k != "remaps" && k != "toggle" {
                throw ConfigError.bad("unknown setting \"\(k)\" in config.json")
            }
        }
        return try JSONDecoder().decode(Config.self, from: data).validated()
    }

    public func save() throws {
        _ = try validated()
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: Config.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(self).write(to: Config.url, options: .atomic)
    }
}
