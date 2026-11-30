import Foundation

/// What the window's page and the agent say to each other, as plain JSON values. No AppKit, no HID in here,
/// so the simulated checks cover it. The page never edits the config file itself: it sends a whole config,
/// and this decides whether it is accepted.
public enum UIBridge {
    public struct Refused: Error, Equatable, CustomStringConvertible {
        public let reason: String
        public init(_ reason: String) { self.reason = reason }
        public var description: String { reason }
    }

    /// What the agent knows at the moment, for the page's status strip.
    public struct AgentFacts: Equatable {
        public var locked, connected, inputMonitoring, typing, needsTyping: Bool
        public var transports: [String]
        public var activeLayers: [String]
        public init(locked: Bool, connected: Bool, inputMonitoring: Bool, typing: Bool, needsTyping: Bool,
                    transports: [String], activeLayers: [String]) {
            self.locked = locked; self.connected = connected; self.inputMonitoring = inputMonitoring
            self.typing = typing; self.needsTyping = needsTyping
            self.transports = transports; self.activeLayers = activeLayers
        }
    }

    /// "dongle" covers a USB cable too: both carry the lighting channel, Bluetooth never does.
    public static func transport(_ transports: [String]) -> String {
        if transports.contains(where: { $0.uppercased() == "USB" }) { return "dongle" }
        if transports.contains(where: { $0.lowercased().contains("bluetooth") }) { return "bluetooth" }
        return transports.isEmpty ? "none" : "dongle"
    }

    /// Every key name a binding may use, and whether the agent can type it (combinations, macros, layers).
    public static func keyNames() -> [[String: Any]] {
        KeyNames.table.sorted { $0.key < $1.key }.map { ["name": $0.key, "typeable": MacKeyCodes.canType($0.value)] }
    }

    public static func json(_ config: Config) -> Any {
        let data = (try? JSONEncoder().encode(config)) ?? Data("{}".utf8)
        return (try? JSONSerialization.jsonObject(with: data)) ?? [String: Any]()
    }

    public static func state(config: Config, agent a: AgentFacts) -> [String: Any] {
        ["config": json(config),
         "agent": ["locked": a.locked, "connected": a.connected, "transport": transport(a.transports),
                   "inputMonitoring": a.inputMonitoring, "typing": a.typing, "needsTyping": a.needsTyping,
                   "activeLayers": a.activeLayers] as [String: Any],
         "keyNames": keyNames()]
    }

    /// The config the page sent, checked like config.json itself. The devices list is never the page's to
    /// change, so it is taken from `current`.
    public static func config(from sent: Any?, keeping current: Config) throws -> Config {
        guard var dict = sent as? [String: Any] else { throw Refused("The window sent no settings.") }
        dict["devices"] = (json(current) as? [String: Any])?["devices"]
        guard JSONSerialization.isValidJSONObject(dict), let data = try? JSONSerialization.data(withJSONObject: dict) else {
            throw Refused("The window sent settings that cannot be read.")
        }
        do { return try Config.parse(data) } catch let e as Config.ConfigError {
            throw Refused(sentence(e.description))
        } catch let e as BindingError {
            throw Refused(sentence(e.description))
        } catch is DecodingError {
            throw Refused("A binding or a macro step is not in a form this tool knows.")
        } catch {
            throw Refused("These settings cannot be read: \(error.localizedDescription)")
        }
    }

    /// A macro's steps as the page gets them: one of text, key or delay each, nothing else.
    public static func json(_ steps: [MacroStep]) -> [[String: Any]] {
        steps.map { s in
            if let t = s.text { return ["text": t] }
            if let k = s.key { return ["key": k] }
            return ["delay": s.delay ?? 0]
        }
    }

    // MARK: lighting

    public static func light(_ s: LightState) -> [String: Any] {
        ["available": true, "brightness": Int(s.brightness), "effect": Int(s.effect), "speed": Int(s.speed),
         "hue": Int(s.hue), "saturation": Int(s.saturation), "maxBrightness": Int(Lighting.maxBrightness),
         "maxSpeed": Int(Lighting.maxSpeed), "effects": Lighting.effects]
    }

    public static func noLight(_ reason: String) -> [String: Any] { ["available": false, "reason": reason] }

    public static let noLightChannel =
        "Lighting needs the 2.4 GHz dongle or a USB cable. Bluetooth has no lighting channel."

    /// The lighting the page asked for, on top of what the keyboard has now. Same ranges as `crush80 light`.
    public static func light(_ fields: [String: Any], onto current: LightState) throws -> LightState {
        var s = current
        let tops: [(String, UInt8, WritableKeyPath<LightState, UInt8>)] = [
            ("brightness", Lighting.maxBrightness, \.brightness), ("effect", UInt8(Lighting.effects.count - 1), \.effect),
            ("speed", Lighting.maxSpeed, \.speed), ("hue", 255, \.hue), ("saturation", 255, \.saturation),
        ]
        for (name, top, path) in tops {
            guard let raw = fields[name] else { continue }
            // A bool is an NSNumber too; it is not a lighting value.
            guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue == n.doubleValue.rounded(), (0...Double(top)).contains(n.doubleValue) else {
                throw Refused("\(name.prefix(1).uppercased() + name.dropFirst()) takes 0 to \(top).")
            }
            s[keyPath: path] = UInt8(n.intValue)
        }
        return s
    }

    private static func sentence(_ s: String) -> String {
        guard let first = s.first else { return s }
        let body = first.uppercased() + s.dropFirst()
        return body.hasSuffix(".") ? body : body + "."
    }
}
