import Foundation

/// One VIA request and its reply. The real link is the raw-HID interface of the 2.4 GHz dongle or a USB cable;
/// the tests use a simulated board.
public protocol LightLink {
    /// Sends one request (up to 32 bytes) and returns the reply, or nil when none came.
    func ask(_ request: [UInt8]) -> [UInt8]?
}

public struct LightState: Equatable, CustomStringConvertible {
    public var brightness, effect, speed, hue, saturation: UInt8
    public init(brightness: UInt8, effect: UInt8, speed: UInt8, hue: UInt8, saturation: UInt8) {
        self.brightness = brightness; self.effect = effect; self.speed = speed; self.hue = hue; self.saturation = saturation
    }
    public var description: String {
        let name = Lighting.effects.indices.contains(Int(effect)) ? " (\(Lighting.effects[Int(effect)]))" : ""
        return "brightness \(brightness) of \(Lighting.maxBrightness), effect \(effect)\(name), "
            + "speed \(speed) of \(Lighting.maxSpeed), hue \(hue), saturation \(saturation)"
    }
}

public enum LightError: Error, Equatable, CustomStringConvertible {
    case noAnswer, refused(String), bad(String)
    public var description: String {
        switch self {
        case .noAnswer: return "The keyboard did not answer. Press a key to wake it, and check it is on 2.4 GHz (hold Fn+4) or on a cable."
        case .refused(let what): return "The keyboard refused: \(what)."
        case .bad(let m): return m
        }
    }
}

/// VIA lighting (protocol 11) on the QMK RGB matrix channel. Writes are not kept through a power cycle
/// until `save`. Packet building, parsing and the read, write, read-back flow; no HID in here.
public enum Lighting {
    public static let channel: UInt8 = 3
    static let setValue: UInt8 = 0x07, getValue: UInt8 = 0x08, saveValues: UInt8 = 0x09, unhandled: UInt8 = 0xFF
    static let idBrightness: UInt8 = 1, idEffect: UInt8 = 2, idSpeed: UInt8 = 3, idColor: UInt8 = 4

    /// Ranges and effect names from Wobkey's VIA definition for the RGB Crush 80 (wired and 2.4G list the same
    /// menu; research/wobkey-via-json). The effect number is the position in this list.
    public static let maxBrightness: UInt8 = 9, maxSpeed: UInt8 = 4
    public static let effects = [
        "off", "wave", "colour_cloud", "vortex", "mix_colour", "breathe", "light", "slowly_off", "stone", "laser",
        "starry", "flowers_open", "traverse", "wave_bar", "meteor", "rain", "scan", "trigger_colour", "center_spread",
    ]

    /// An effect by number or by name ("light", "LIGHT_MODE", "wave-bar").
    public static func effect(_ raw: String) -> UInt8? {
        if let n = UInt8(raw) { return Int(n) < effects.count ? n : nil }
        var name = raw.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: "color", with: "colour")
        if name.hasSuffix("_mode") { name.removeLast(5) }
        return effects.firstIndex(of: name).map(UInt8.init)
    }

    /// Hue on the QMK 0 to 255 wheel. White is saturation 0.
    public static let colors: [(name: String, hue: UInt8)] = [
        ("red", 0), ("orange", 21), ("yellow", 43), ("green", 85), ("cyan", 128), ("blue", 170),
        ("purple", 191), ("magenta", 213), ("pink", 234),
    ]

    /// `brightness 120 color green effect 3` applied onto the current state.
    public static func parse(_ args: [String], onto current: LightState) throws -> LightState {
        guard !args.isEmpty, args.count % 2 == 0 else {
            throw LightError.bad("Give pairs: brightness 0 to \(maxBrightness), effect <name or number>, speed 0 to \(maxSpeed), hue or sat 0 to 255, color <name>.")
        }
        var s = current
        for i in stride(from: 0, to: args.count, by: 2) {
            let what = args[i].lowercased(), raw = args[i + 1].lowercased()
            if what == "color" || what == "colour" {
                if raw == "white" { s.saturation = 0; continue }
                guard let c = colors.first(where: { $0.name == raw }) else {
                    throw LightError.bad("Unknown colour \(raw). Use: \(colors.map(\.name).joined(separator: ", ")), white.")
                }
                s.hue = c.hue; s.saturation = 255
                continue
            }
            if what == "effect" {
                guard let e = effect(raw) else {
                    throw LightError.bad("Unknown effect \(args[i + 1]). Use 0 to \(effects.count - 1) or: \(effects.joined(separator: ", ")).")
                }
                s.effect = e
                continue
            }
            if what == "brightness", raw.hasSuffix("%"), let p = Int(raw.dropLast()), (0...100).contains(p) {
                s.brightness = UInt8((p * Int(maxBrightness) + 50) / 100)
                continue
            }
            let top: UInt8
            switch what {
            case "brightness": top = maxBrightness
            case "speed": top = maxSpeed
            case "hue", "sat", "saturation": top = 255
            default: throw LightError.bad("Unknown setting \(what). Use brightness, effect, speed, hue, sat or color.")
            }
            guard let value = UInt8(raw), value <= top else {
                throw LightError.bad("\(what) takes 0 to \(top), got \(args[i + 1]).")
            }
            switch what {
            case "brightness": s.brightness = value
            case "speed": s.speed = value
            case "hue": s.hue = value
            default: s.saturation = value
            }
        }
        return s
    }

    /// The set requests that turn `old` into `new`, effect first so the colour lands on the new effect.
    public static func requests(from old: LightState, to new: LightState) -> [[UInt8]] {
        var out: [[UInt8]] = []
        if new.effect != old.effect { out.append([setValue, channel, idEffect, new.effect]) }
        if new.speed != old.speed { out.append([setValue, channel, idSpeed, new.speed]) }
        if new.hue != old.hue || new.saturation != old.saturation {
            out.append([setValue, channel, idColor, new.hue, new.saturation])
        }
        if new.brightness != old.brightness { out.append([setValue, channel, idBrightness, new.brightness]) }
        return out
    }

    private static func exchange(_ request: [UInt8], _ link: LightLink, echo: Int, what: String) throws -> [UInt8] {
        guard let reply = link.ask(request), !reply.isEmpty else { throw LightError.noAnswer }
        if reply[0] == unhandled { throw LightError.refused(what) }
        guard reply.count >= echo, Array(reply.prefix(echo)) == Array(request.prefix(echo)) else { throw LightError.noAnswer }
        return reply
    }

    public static func read(_ link: LightLink) throws -> LightState {
        func get(_ id: UInt8, _ what: String) throws -> [UInt8] {
            let r = try exchange([getValue, channel, id], link, echo: 3, what: "reading \(what)")
            guard r.count >= 5 else { throw LightError.noAnswer }
            return r
        }
        let b = try get(idBrightness, "brightness"), e = try get(idEffect, "effect")
        let s = try get(idSpeed, "speed"), c = try get(idColor, "colour")
        return LightState(brightness: b[3], effect: e[3], speed: s[3], hue: c[3], saturation: c[4])
    }

    /// Sends the changes, then reads the board again. The caller compares the result with what it asked for.
    public static func write(_ new: LightState, from old: LightState, _ link: LightLink) throws -> LightState {
        for r in requests(from: old, to: new) { _ = try exchange(r, link, echo: 3, what: "a lighting change") }
        return try read(link)
    }

    /// Every set request for `state`, whatever the board holds now.
    public static func allRequests(for s: LightState) -> [[UInt8]] {
        [[setValue, channel, idEffect, s.effect], [setValue, channel, idSpeed, s.speed],
         [setValue, channel, idColor, s.hue, s.saturation], [setValue, channel, idBrightness, s.brightness]]
    }

    /// Puts `old` back without trusting any earlier read: sends every value, then reads the board again.
    /// A failed request does not stop the others; the first failure is thrown after all were tried.
    public static func restore(_ old: LightState, _ link: LightLink) throws -> LightState {
        var first: Error?
        for r in allRequests(for: old) {
            do { _ = try exchange(r, link, echo: 3, what: "putting the lighting back") } catch { first = first ?? error }
        }
        if let first { throw first }
        return try read(link)
    }

    /// Keeps the current lighting through a power cycle.
    public static func save(_ link: LightLink) throws {
        _ = try exchange([saveValues, channel], link, echo: 2, what: "saving")
    }

    /// What the board kept differently from what was asked, in words; empty when all of it took.
    public static func differences(asked: LightState, got: LightState) -> [String] {
        var out: [String] = []
        if asked.brightness != got.brightness { out.append("brightness is \(got.brightness), not \(asked.brightness)") }
        if asked.effect != got.effect { out.append("effect is \(got.effect), not \(asked.effect)") }
        if asked.speed != got.speed { out.append("speed is \(got.speed), not \(asked.speed)") }
        if asked.hue != got.hue { out.append("hue is \(got.hue), not \(asked.hue)") }
        if asked.saturation != got.saturation { out.append("saturation is \(got.saturation), not \(asked.saturation)") }
        return out
    }
}
