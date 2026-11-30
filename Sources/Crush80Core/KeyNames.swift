// Key names used in config.json. A keyboard key (page 0x07) is its usage. A media key (consumer page 0x0C)
// is 0xC0000 | usage, so the two pages cannot collide.
public enum KeyNames {
    public static let table: [String: UInt32] = {
        var t: [String: UInt32] = [:]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { t[String(c)] = 0x04 + UInt32(i) }
        for (i, c) in "1234567890".enumerated() { t[String(c)] = 0x1E + UInt32(i) }
        for i in 1...12 { t["f\(i)"] = 0x3A + UInt32(i - 1) }
        for i in 13...24 { t["f\(i)"] = 0x68 + UInt32(i - 13) }
        let named: [String: UInt32] = [
            "return": 0x28, "escape": 0x29, "backspace": 0x2A, "tab": 0x2B, "space": 0x2C,
            "hyphen": 0x2D, "equal": 0x2E, "open_bracket": 0x2F, "close_bracket": 0x30,
            "backslash": 0x31, "semicolon": 0x33, "quote": 0x34, "grave": 0x35, "comma": 0x36,
            "period": 0x37, "slash": 0x38, "caps_lock": 0x39, "print_screen": 0x46,
            "scroll_lock": 0x47, "pause": 0x48, "insert": 0x49, "home": 0x4A, "page_up": 0x4B,
            "delete": 0x4C, "end": 0x4D, "page_down": 0x4E, "right": 0x4F, "left": 0x50,
            "down": 0x51, "up": 0x52, "left_control": 0xE0, "left_shift": 0xE1,
            "left_option": 0xE2, "left_command": 0xE3, "right_control": 0xE4, "right_shift": 0xE5,
            "right_option": 0xE6, "right_command": 0xE7,
            "mute": 0xC00E2, "volume_up": 0xC00E9, "volume_down": 0xC00EA, "play_pause": 0xC00CD,
            "next_track": 0xC00B5, "previous_track": 0xC00B6,
        ]
        t.merge(named) { a, _ in a }
        return t
    }()

    /// Extra spellings accepted in config.json. Names printed back always come from `table`.
    public static let aliases: [String: UInt32] = [
        "cmd": 0xE3, "command": 0xE3, "shift": 0xE1, "ctrl": 0xE0, "control": 0xE0, "opt": 0xE2, "option": 0xE2,
        "alt": 0xE2, "enter": 0x28, "esc": 0x29, "minus": 0x2D, "backtick": 0x35,
    ]

    public static func usage(_ name: String) -> UInt32? {
        let n = name.lowercased()
        if let u = table[n] ?? aliases[n] { return u }
        if n.hasPrefix("0x"), let u = UInt32(n.dropFirst(2), radix: 16),
           (0x04...0xE7).contains(u) || (0xC0001...0xC02FF).contains(u) { return u }
        return nil
    }

    /// The key a raw HID value stands for, or nil for report bookkeeping and pages the lock logic ignores.
    public static func key(page: UInt32, usage: UInt32) -> UInt32? {
        if page == 0x07, (0x04...0xE7).contains(usage) { return usage }
        if page == 0x0C, (0x001...0x2FF).contains(usage) { return 0xC0000 | usage }
        return nil
    }

    public static func name(_ usage: UInt32) -> String {
        table.first { $0.value == usage }?.key ?? String(format: usage > 0xFFFF ? "0x%05x" : "0x%02x", usage)
    }
}
