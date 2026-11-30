// SIMULATED: drives the lock logic with synthetic key sequences. No real or virtual HID device.
// This proves the state machine and the map contents only. The real-keyboard proof is `crush80 prove`.
import Foundation
import Crush80Core

var failures = 0
func check(_ cond: Bool, _ name: String) {
    print("\(cond ? "PASS" : "FAIL")  \(name)")
    if !cond { failures += 1 }
}

let pause = KeyNames.usage("pause")!
let a = KeyNames.usage("a")!
let lctrl = KeyNames.usage("left_control")!
let esc = KeyNames.usage("escape")!

do { // single key toggles on release, not press
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(pause); check(!e.locked, "toggle does not fire on key-down")
    check(e.keyUp(pause), "key-up requests a map change")
    check(e.locked, "single key locks on release")
    _ = e.keyDown(pause); _ = e.keyUp(pause); check(!e.locked, "same key unlocks")
}
do { // other keys never toggle, and do not disarm
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(a); _ = e.keyUp(a); check(!e.locked, "other key does nothing")
    _ = e.keyDown(pause); _ = e.keyDown(a); _ = e.keyUp(a); _ = e.keyUp(pause)
    check(e.locked, "toggle still fires with another key rolled over")
}
do { // chord
    var e = LockEngine(toggles: [[lctrl, esc]])
    _ = e.keyDown(esc); _ = e.keyUp(esc); check(!e.locked, "half a chord does nothing")
    _ = e.keyDown(lctrl); _ = e.keyDown(esc); _ = e.keyUp(esc)
    check(e.locked, "chord fires on first release")
    check(e.exempt == [lctrl], "chord key still held stays exempt until released")
    _ = e.keyUp(lctrl); check(e.locked && e.exempt.isEmpty, "releasing it clears the exemption, no second toggle")
}
do { // a key held at lock time
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(a); _ = e.keyDown(pause); _ = e.keyUp(pause)
    check(e.locked && e.exempt == [a], "held key is exempt at lock")
    check(e.keyUp(a), "releasing held key re-applies the map")
    check(e.exempt.isEmpty, "exemption ends on release")
}
do { // reconnect keeps the lock, clears held state
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(pause); _ = e.keyUp(pause); _ = e.keyDown(a)
    e.deviceGone()
    check(e.locked, "lock survives device loss")
    check(e.pressed.isEmpty, "held keys cleared on device loss")
    _ = e.keyDown(pause); _ = e.keyUp(pause); check(!e.locked, "toggle works after reconnect")
}
do { // a toggle pressed before device loss must not fire afterwards
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(pause); e.deviceGone(); _ = e.keyUp(pause)
    check(!e.locked, "toggle armed before loss does not fire after it")
}
do { // CLI lock with a key held
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(a); e.setLocked(true); check(e.exempt == [a], "CLI lock exempts held keys")
    e.setLocked(false); check(e.exempt.isEmpty, "unlock clears exemptions")
}
do { // config reload while locked with a key held
    var e = LockEngine(toggles: [[pause]])
    _ = e.keyDown(a); e.setLocked(true)
    e.replaceToggles([[esc]])
    check(e.locked && e.exempt == [a] && e.pressed == [a], "reload keeps lock and held-key exemption")
    _ = e.keyDown(esc); _ = e.keyUp(esc); check(!e.locked, "new toggle works after reload")
}
do { // several toggles: Pause, or either Command with F13
    let lcmd = KeyNames.usage("left_command")!, rcmd = KeyNames.usage("right_command")!, f13 = KeyNames.usage("f13")!
    let all: [Set<UInt32>] = [[pause], [lcmd, f13], [rcmd, f13]]
    var e = LockEngine(toggles: all)
    _ = e.keyDown(f13); _ = e.keyUp(f13); check(!e.locked, "F13 alone does not toggle")
    _ = e.keyDown(lcmd); _ = e.keyUp(lcmd); check(!e.locked, "Command alone does not toggle")
    _ = e.keyDown(lcmd); _ = e.keyDown(f13); _ = e.keyUp(f13)
    check(e.locked && e.exempt == [lcmd], "left Command + F13 locks, Command exempt until released")
    _ = e.keyUp(lcmd); check(e.locked && e.exempt.isEmpty, "releasing Command does not toggle again")
    _ = e.keyDown(rcmd); _ = e.keyDown(f13); _ = e.keyUp(f13); _ = e.keyUp(rcmd)
    check(!e.locked, "right Command + F13 unlocks")
    _ = e.keyDown(pause); _ = e.keyUp(pause); check(e.locked, "Pause still toggles")
    _ = e.keyDown(lcmd); _ = e.keyDown(f13); _ = e.keyUp(lcmd); _ = e.keyUp(f13)
    check(!e.locked, "Command released first still toggles, once")
    var both = LockEngine(toggles: all)
    _ = both.keyDown(lcmd); _ = both.keyDown(rcmd); _ = both.keyDown(f13); _ = both.keyUp(f13)
    _ = both.keyUp(rcmd); _ = both.keyUp(lcmd)
    check(both.locked, "both Commands + F13 toggles exactly once")
}
do { // a media key as part of the toggle
    let lcmd = KeyNames.usage("left_command")!, mute = KeyNames.usage("mute")!
    check(KeyNames.key(page: 0x0C, usage: 0xE2) == mute, "raw consumer Mute is the config key mute")
    check(KeyNames.key(page: 0x07, usage: 0xE2) == KeyNames.usage("left_option"), "keyboard 0xE2 stays left option")
    check(KeyNames.key(page: 0x0C, usage: 0xFFFFFFFF) == nil, "bookkeeping values are ignored")
    check(KeyNames.name(mute) == "mute", "listen names mute")
    var e = LockEngine(toggles: [[lcmd, mute]])
    _ = e.keyDown(mute); _ = e.keyUp(mute); check(!e.locked, "plain Mute does not toggle")
    _ = e.keyDown(lcmd); _ = e.keyDown(mute); _ = e.keyUp(mute)
    check(e.locked && e.exempt == [lcmd], "Command + Mute locks")
    _ = e.keyUp(lcmd); _ = e.keyDown(lcmd); _ = e.keyDown(mute); _ = e.keyUp(mute); _ = e.keyUp(lcmd)
    check(!e.locked, "Command + Mute unlocks")
    let cfg = Config(toggles: [["left_command", "mute"]], devices: [Config.crush80])
    check(try! KeyMap.base(config: cfg).isEmpty, "plain Mute keeps working while unlocked")
    let heldMute = try! KeyMap.locked(config: cfg, exempt: [mute])
    check(heldMute[0xC_0000_00E2] == nil, "held Mute is exempt on the consumer page, not the keyboard page")
    check(heldMute[0x7_0000_00E2] == KeyMap.noEvent, "keyboard 0xE2 is still silenced")
    let single = Config(toggles: [["mute"]], devices: [Config.crush80])
    check(try! KeyMap.base(config: single) == [0xC_0000_00E2: KeyMap.noEvent], "single-key media toggle maps the consumer source")
}
do { // Command + Mute must never reach the OS as Mute
    let lcmd = KeyNames.usage("left_command")!, rcmd = KeyNames.usage("right_command")!, mute = KeyNames.usage("mute")!
    let all: [Set<UInt32>] = [[pause], [lcmd, mute], [rcmd, mute]]
    var e = LockEngine(toggles: all)
    check(e.keyDown(lcmd) && e.suppressed == [mute], "Command down blocks Mute before it is pressed")
    check(!e.keyDown(mute), "Mute down needs no further map change")
    _ = e.keyUp(mute)
    check(e.locked && e.suppressed == [mute], "lock fires and Mute stays blocked while Command is held")
    check(e.keyUp(lcmd) && e.suppressed.isEmpty, "Command up clears the block")
    check(!e.keyDown(rcmd) && e.suppressed == [mute], "while locked, Command down needs no map change")
    _ = e.keyDown(mute); _ = e.keyUp(mute)
    check(!e.locked && e.suppressed == [mute], "unlock leaves Mute blocked until Command is released")
    check(e.keyUp(rcmd) && e.suppressed.isEmpty, "unlocked, Command up restores Mute")

    var early = LockEngine(toggles: all)
    _ = early.keyDown(lcmd); _ = early.keyDown(mute); _ = early.keyUp(lcmd)
    check(early.locked && early.suppressed == [mute], "Command released first: Mute stays blocked so its key-up is hidden too")
    check(early.keyUp(mute) && early.suppressed.isEmpty, "Mute up clears the block")

    var first = LockEngine(toggles: all)
    _ = first.keyDown(mute); _ = first.keyDown(lcmd)
    check(first.suppressed.isEmpty, "Mute already down is not blocked, so the OS still gets its key-up")

    var plain = LockEngine(toggles: all)
    check(!plain.keyDown(mute) && plain.suppressed.isEmpty, "plain Mute is never blocked")
    _ = plain.keyUp(mute)
    var lost = LockEngine(toggles: all)
    _ = lost.keyDown(lcmd); lost.deviceGone(); check(lost.suppressed.isEmpty, "device loss clears the block")

    let cfg = Config.default
    let muteSrc: UInt64 = 0xC_0000_00E2
    check(try! KeyMap.base(config: cfg, suppressed: [mute])[muteSrc] == KeyMap.noEvent, "blocked Mute maps to nothing")
    check(try! KeyMap.base(config: cfg)[muteSrc] == nil, "unblocked Mute is left alone")
    check(try! KeyMap.locked(config: cfg, exempt: [mute], suppressed: [mute])[muteSrc] == KeyMap.noEvent, "held blocked Mute stays silent through a lock")
}
do { // bindings
    func u(_ n: String) -> UInt32 { KeyNames.usage(n)! }
    check((try? Binding.parse("escape")) == .key(u("escape")), "binding: a key")
    check((try? Binding.parse("cmd+shift+4")) == .combo(mods: [u("left_command"), u("left_shift")], key: u("4")), "binding: a combination with aliases")
    check((try? Binding.parse("a+b")) == nil, "binding: a non-modifier before the last key is rejected")
    check((try? Binding.parse("cmd+mute")) == nil, "binding: a media key with modifiers is rejected")
    check((try? Binding.parse("layer:Nav")) == .layer("Nav"), "binding: layer names keep their case")
    check((try? Binding.parse("toggle_layer:nav")) == .toggleLayer("nav"), "binding: toggled layer")
    check((try? Binding.parse("macro:sig")) == .macro("sig"), "binding: macro")
    check((try? Binding.parse("NONE")) == Action.none, "binding: none")
    check((try? Binding.parse("cmd++a")) == nil, "binding: empty key name rejected")
    check((try? Binding.tapHold(tap: "escape", hold: "a").action()) == nil, "tap-hold: hold must be a layer or a modifier")
    check((try? Binding.tapHold(tap: "layer:x", hold: "left_control").action()) == nil, "tap-hold: tap cannot be a layer")
    check((try? MacroStep(text: "x", key: "a").resolved()) == nil, "macro step: two fields rejected")
    check((try? MacroStep(delay: 20_000).resolved()) == nil, "macro step: delay over 10 s rejected")
    check((try? MacroStep(key: "layer:nav").resolved()) == nil, "macro step: a layer is not a key")
    check(KeyNames.name(u("cmd")) == "left_command", "names print canonically, not as aliases")
}
do { // resolution, the static map, and the router
    func u(_ n: String) -> UInt32 { KeyNames.usage(n)! }
    let cfg = Config(toggles: [["pause"], ["left_command", "mute"]],
                     keys: ["caps_lock": .tapHold(tap: "escape", hold: "layer:nav"), "f13": "cmd+shift+4",
                            "right_option": "layer:nav", "a": "b", "tab": .tapHold(tap: "escape", hold: "left_control"),
                            "scroll_lock": "toggle_layer:nav", "insert": "none"],
                     layers: ["nav": ["h": "left", "j": "macro:sig", "k": "cmd+z"]],
                     macros: ["sig": [MacroStep(text: "Best, D"), MacroStep(key: "return")]],
                     devices: [Config.crush80])
    let r = try! cfg.resolved()
    check(r.taken == [u("caps_lock"), u("f13"), u("right_option"), u("scroll_lock"), u("h"), u("j"), u("k")], "taken keys: layer keys, combos, layer triggers")
    check(r.needsTyping, "typing is needed")
    func src(_ k: UInt32) -> UInt64 { k > 0xFFFF ? (UInt64(k >> 16) << 32) | UInt64(k & 0xFFFF) : 0x7_0000_0000 | UInt64(k) }
    let on = try! KeyMap.base(config: cfg, typing: true)
    check(on[src(u("h"))] == KeyMap.noEvent && on[src(u("caps_lock"))] == KeyMap.noEvent, "typing on: taken keys are silenced")
    check(on[src(u("a"))] == src(u("b")) && on[src(u("tab"))] == src(u("left_control")), "plain remap and modifier tap-hold stay in hidutil")
    check(on[src(u("insert"))] == KeyMap.noEvent, "none silences the key")
    let off = try! KeyMap.base(config: cfg, typing: false)
    check(off[src(u("h"))] == nil && off[src(u("caps_lock"))] == nil, "typing off: no key is silenced for the agent")
    check(off[src(u("a"))] == src(u("b")), "typing off: plain remaps still work")

    var x = Router(r)
    check(x.down(u("h"), at: 0) == [.press(mods: [], key: u("h"))], "base: a taken key types itself")
    check(x.up(u("h"), at: 0.05) == [.release(mods: [], key: u("h"))], "base: and lets go")
    check(x.down(u("right_option"), at: 1) == [.layersChanged] && x.activeLayers == ["nav"], "hold layer key: layer on")
    check(x.down(u("h"), at: 1.1) == [.press(mods: [], key: u("left"))], "layer: h types left")
    check(x.up(u("right_option"), at: 1.2) == [.layersChanged] && x.activeLayers.isEmpty, "layer key up: layer off")
    check(x.up(u("h"), at: 1.3) == [.release(mods: [], key: u("left"))], "h keeps its press-time action: releases left, not h")
    _ = x.down(u("right_option"), at: 2)
    check(x.down(u("j"), at: 2.1) == [.macro("sig")], "layer: j runs the macro")
    check(x.down(u("k"), at: 2.2) == [.press(mods: [u("left_command")], key: u("z"))], "layer: k types cmd+z")
    _ = x.up(u("k"), at: 2.3); _ = x.up(u("j"), at: 2.3); _ = x.up(u("right_option"), at: 2.4)
    check(x.down(u("caps_lock"), at: 3) == [.layersChanged], "tap-hold: layer on at press")
    check(x.up(u("caps_lock"), at: 3.1) == [.layersChanged, .tap(mods: [], key: u("escape"))], "tap-hold: quick lone release taps escape")
    _ = x.down(u("caps_lock"), at: 4)
    check(x.up(u("caps_lock"), at: 4.5) == [.layersChanged], "tap-hold: slow release is not a tap")
    _ = x.down(u("caps_lock"), at: 5); _ = x.down(u("h"), at: 5.05); _ = x.up(u("h"), at: 5.08)
    check(x.up(u("caps_lock"), at: 5.1) == [.layersChanged], "tap-hold: used as a layer, no tap")
    _ = x.down(u("caps_lock"), at: 6); _ = x.down(u("z"), at: 6.05)
    check(x.up(u("caps_lock"), at: 6.1) == [.layersChanged], "tap-hold: any other key, even an unbound one, cancels the tap")
    _ = x.up(u("z"), at: 6.2)
    check(x.down(u("tab"), at: 7) == [] && x.up(u("tab"), at: 7.1) == [.tap(mods: [], key: u("escape"))], "modifier tap-hold: the agent adds only the tap")
    check(x.down(u("f13"), at: 8) == [.press(mods: [u("left_command"), u("left_shift")], key: u("4"))], "combo key")
    _ = x.up(u("f13"), at: 8.1)
    _ = x.down(u("scroll_lock"), at: 9); _ = x.up(u("scroll_lock"), at: 9.1)
    check(x.activeLayers == ["nav"] && x.down(u("h"), at: 9.2) == [.press(mods: [], key: u("left"))], "toggled layer stays on")
    check(x.reset() == [.release(mods: [], key: u("left"))] && x.activeLayers == ["nav"], "reset lets go of held keys, toggled layer stays")
    check(x.up(u("h"), at: 9.3) == [], "after reset, a release does nothing")
    _ = x.down(u("scroll_lock"), at: 10); _ = x.up(u("scroll_lock"), at: 10.1)
    check(x.activeLayers.isEmpty && x.down(u("h"), at: 10.2) == [.press(mods: [], key: u("h"))], "toggled layer off again")
    check(x.down(u("q"), at: 11) == [], "unbound key: the agent does nothing")

    let bad1 = Config(toggles: [["pause"]], keys: ["a": "layer:nope"], devices: [Config.crush80])
    check((try? bad1.resolved()) == nil, "unknown layer rejected")
    let bad2 = Config(toggles: [["pause"]], keys: ["a": "macro:nope"], devices: [Config.crush80])
    check((try? bad2.resolved()) == nil, "unknown macro rejected")
    let bad3 = Config(toggles: [["pause"]], keys: ["h": "left_shift"], layers: ["nav": ["h": "left"]], devices: [Config.crush80])
    check((try? bad3.resolved()) == nil, "a layer key cannot also send a bare modifier")

    let json = #"{"toggles":[["pause"]],"keys":{"caps_lock":{"tap":"escape","hold":"layer:nav"}},"layers":{"nav":{"h":"left"}},"macros":{"m":[{"text":"hi"},{"delay":100},{"key":"cmd+s"}]}}"#
    let decoded = try? JSONDecoder().decode(Config.self, from: Data(json.utf8))
    check(decoded?.devices == [Config.crush80], "config: devices default to the Crush80")
    let again = decoded.flatMap { try? JSONEncoder().encode($0) }.flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    check(decoded != nil && again == decoded, "config: round trip")
    check((try? JSONDecoder().decode(Config.self, from: Data(#"{"toggles":[["pause"]],"remaps":{}}"#.utf8))) == nil, "config: old remaps key is refused, not silently dropped")

    let rec = MacroStep.recorded(from: [(0, u("left_shift"), true), (0.1, u("h"), true), (0.15, u("h"), false),
                                        (0.2, u("left_shift"), false), (0.3, u("i"), true), (0.35, u("i"), false),
                                        (1.5, u("mute"), true)])
    check(rec == [MacroStep(key: "left_shift+h"), MacroStep(key: "i"), MacroStep(delay: 1200), MacroStep(key: "mute")], "recording: modifiers fold in, long pauses become delays")
    check(rec.allSatisfy { (try? $0.resolved()) != nil }, "recording: every recorded step is valid")
}
do { // verifier fixes
    func u(_ n: String) -> UInt32 { KeyNames.usage(n)! }
    let h = u("h"), hs = KeyMap.kb(u("h")), a = KeyMap.kb(u("a"))
    let (m1, p1) = KeyMap.pinning([hs: KeyMap.noEvent, a: KeyMap.noEvent], previous: [:], held: [h])
    check(m1[hs] == nil && m1[a] == KeyMap.noEvent && p1 == [h], "held key keeps its old mapping when the map changes")
    let (m2, p2) = KeyMap.pinning([hs: KeyMap.noEvent], previous: [hs: KeyMap.noEvent], held: [h])
    check(m2[hs] == KeyMap.noEvent && p2.isEmpty, "unchanged held key is not pinned")
    let (m3, p3) = KeyMap.pinning([:], previous: [hs: KeyMap.kb(u("left"))], held: [h])
    check(m3[hs] == KeyMap.kb(u("left")) && p3 == [h], "a mapping being removed stays until release")

    let cfg = Config(toggles: [["pause"]], devices: [Config.crush80])
    check(try! KeyMap.base(config: cfg)[KeyMap.kb(u("pause"))] == KeyMap.noEvent, "with the agent, Pause sends nothing")
    check(try! KeyMap.base(config: cfg, toggles: false).isEmpty, "without the agent, Pause works as a normal key")

    func rejects(_ c: Config) -> Bool { (try? c.resolved()) == nil }
    check(rejects(Config(toggles: [["pause"]], keys: ["h": "print_screen"], layers: ["n": ["h": "left"]], devices: [Config.crush80])), "a taken key bound to a key the agent cannot type is rejected")
    check(rejects(Config(toggles: [["pause"]], macros: ["m": [MacroStep(key: "pause")]], devices: [Config.crush80])), "a macro key the agent cannot type is rejected")
    check(rejects(Config(toggles: [["pause"]], keys: ["caps_lock": .tapHold(tap: "f21", hold: "left_control")], devices: [Config.crush80])), "a tap the agent cannot type is rejected")
    check(!rejects(Config(toggles: [["pause"]], keys: ["caps_lock": "print_screen"], devices: [Config.crush80])), "a plain remap to any key is fine")
    check(rejects(Config(toggles: [["pause"]], keys: ["pause": "a"], devices: [Config.crush80])), "a single-key lock toggle cannot be bound")
    check(rejects(Config(toggles: [["pause"]], keys: ["scroll_lock": "toggle_layer:n"], layers: ["n": ["scroll_lock": "a"]], devices: [Config.crush80])), "a layer cannot rebind the key that turns it on")
    check((try? Config.parse(Data(#"{"toggles":[["pause"]],"layer":{}}"#.utf8))) == nil, "unknown setting rejected")
    check((try? Config.parse(Data(#"{"keys":{"caps_lock":"escape"}}"#.utf8)))?.toggles == Config.default.toggles, "missing toggles fall back to the defaults")
}
do { // map contents
    let cfg = Config(toggles: [["pause"]], keys: ["caps_lock": "escape"], devices: [Config.crush80])
    let base = try KeyMap.base(config: cfg)
    let caps = 0x7_0000_0000 | UInt64(KeyNames.usage("caps_lock")!)
    let escU = 0x7_0000_0000 | UInt64(esc)
    let pauseU = 0x7_0000_0000 | UInt64(pause)
    let aU = 0x7_0000_0000 | UInt64(a)
    check(base[caps] == escU, "base map holds the remap")
    check(base[pauseU] == KeyMap.noEvent, "single-key toggle sends nothing to the OS")
    check(base[aU] == nil, "unremapped key is left alone")

    let full = try KeyMap.locked(config: cfg, exempt: [])
    check(full[aU] == KeyMap.noEvent, "locked map silences letters")
    check(full[caps] == KeyMap.noEvent, "locked map overrides remaps")
    for mod in 0xE0...0xE7 {
        check(full[0x7_0000_0000 | UInt64(mod)] == KeyMap.noEvent, String(format: "locked map silences modifier 0x%02x", mod))
    }
    check(full[0xC_0000_00E9] == KeyMap.noEvent, "locked map silences consumer volume up")
    check(full[0x1_0000_0082] == KeyMap.noEvent, "locked map silences system sleep")

    let held = try KeyMap.locked(config: cfg, exempt: [a, KeyNames.usage("caps_lock")!])
    check(held[aU] == nil, "exempt key keeps its identity")
    check(held[caps] == escU, "exempt remapped key keeps its remap, so its key-up matches")

    let multi = Config.default
    let multiBase = try KeyMap.base(config: multi)
    check(multiBase == [pauseU: KeyMap.noEvent], "only the single-key toggle is silenced, F13 and Command stay normal")
    let chord = Config(toggles: [["left_control", "escape"]], devices: [Config.crush80])
    check(try KeyMap.base(config: chord).isEmpty, "chord toggle leaves its keys working when unlocked")
    check(KeyMap.json([1: 2]).contains("\"HIDKeyboardModifierMappingSrc\":1"), "json shape")
} catch { check(false, "map section threw: \(error)") }
do { // config validation
    check((try? Config(toggles: [["nope"]], devices: [Config.crush80]).validated()) == nil, "unknown key rejected")
    check((try? Config(toggles: [[]], devices: [Config.crush80]).validated()) == nil, "empty chord rejected")
    check((try? Config(toggles: [], devices: [Config.crush80]).validated()) == nil, "empty toggle rejected")
    check((try? Config(toggles: [["pause"]], devices: []).validated()) == nil, "no devices rejected")
}

do { // lighting: VIA requests against a simulated board. No dongle, no LEDs.
    final class FakeBoard: LightLink {
        var state = LightState(brightness: 2, effect: 1, speed: 4, hue: 0, saturation: 195)
        var saved: LightState?
        var log: [[UInt8]] = []
        var silent = false, refuse = false, wrongEcho = false, maxEffect: UInt8 = 255
        func ask(_ r: [UInt8]) -> [UInt8]? {
            log.append(r)
            if silent { return nil }
            var out = [UInt8](repeating: 0, count: 32)
            if refuse || r.count < 2 || r[1] != 3 { out[0] = 0xFF; return out }
            for (i, b) in r.enumerated() { out[i] = b }
            switch (r[0], r.count > 2 ? r[2] : 0) {
            case (0x08, 1): out[3] = state.brightness
            case (0x08, 2): out[3] = state.effect
            case (0x08, 3): out[3] = state.speed
            case (0x08, 4): out[3] = state.hue; out[4] = state.saturation
            case (0x07, 1): state.brightness = r[3]
            case (0x07, 2): if r[3] <= maxEffect { state.effect = r[3] }
            case (0x07, 3): state.speed = r[3]
            case (0x07, 4): state.hue = r[3]; state.saturation = r[4]
            case (0x09, _): saved = state
            default: out[0] = 0xFF
            }
            if wrongEcho { out[2] ^= 0x7 }
            return out
        }
    }
    let start = LightState(brightness: 2, effect: 1, speed: 4, hue: 0, saturation: 195)
    let board = FakeBoard()
    check((try? Lighting.read(board)) == start, "light: read returns brightness, effect, speed, hue and saturation")
    check(board.log == [[0x08, 3, 1], [0x08, 3, 2], [0x08, 3, 3], [0x08, 3, 4]], "light: read only sends get requests")

    let green = try? Lighting.parse(["color", "green"], onto: start)
    check(green == LightState(brightness: 2, effect: 1, speed: 4, hue: 85, saturation: 255), "light: a colour name sets hue and full saturation only")
    let tinted = LightState(brightness: 9, effect: 5, speed: 7, hue: 170, saturation: 200)
    let white = try? Lighting.parse(["colour", "white"], onto: tinted)
    check(white == LightState(brightness: 9, effect: 5, speed: 7, hue: 170, saturation: 0), "light: white is saturation 0 and changes nothing else")
    check((try? Lighting.parse(["brightness", "50%"], onto: start))?.brightness == 5, "light: brightness takes a percentage of its 0 to 9 range")
    check((try? Lighting.parse(["brightness", "100%"], onto: start))?.brightness == 9, "light: 100% is the top brightness step")
    let many = try? Lighting.parse(["brightness", "7", "effect", "3", "speed", "3", "hue", "170", "sat", "200"], onto: start)
    check(many == LightState(brightness: 7, effect: 3, speed: 3, hue: 170, saturation: 200), "light: several settings in one command")
    check((try? Lighting.parse(["effect", "light"], onto: start))?.effect == 6, "light: an effect by the board's name")
    check((try? Lighting.parse(["effect", "LIGHT_MODE"], onto: start))?.effect == 6, "light: an effect by the name as Wobkey's file spells it")
    check((try? Lighting.parse(["effect", "trigger-color"], onto: start))?.effect == 17, "light: effect names take a hyphen and the American spelling")
    check((try? Lighting.parse(["effect", "19"], onto: start)) == nil, "light: an effect number past the board's list is rejected")
    check((try? Lighting.parse(["effect", "sparkle"], onto: start)) == nil, "light: an unknown effect name is rejected")
    check((try? Lighting.parse(["brightness", "10"], onto: start)) == nil, "light: brightness above 9 is rejected")
    check((try? Lighting.parse(["speed", "5"], onto: start)) == nil, "light: speed above 4 is rejected")
    check(Lighting.effects.count == 19 && start.description == "brightness 2 of 9, effect 1 (wave), speed 4 of 4, hue 0, saturation 195",
          "light: the state reads with its ranges and the effect's name")
    check((try? Lighting.parse(["hue", "300"], onto: start)) == nil, "light: a value above 255 is rejected")
    check((try? Lighting.parse(["speed", "50%"], onto: start)) == nil, "light: a percentage is for brightness only")
    check((try? Lighting.parse(["hue"], onto: start)) == nil, "light: a setting without a value is rejected")
    check((try? Lighting.parse([], onto: start)) == nil, "light: no settings is rejected")
    check((try? Lighting.parse(["glow", "3"], onto: start)) == nil, "light: an unknown setting is rejected")
    check((try? Lighting.parse(["color", "mauve"], onto: start)) == nil, "light: an unknown colour is rejected")

    check(Lighting.requests(from: start, to: start).isEmpty, "light: no change sends nothing")
    var hueOnly = start; hueOnly.hue = 85
    check(Lighting.requests(from: start, to: hueOnly) == [[0x07, 3, 4, 85, 195]], "light: a hue change carries the current saturation")
    check(Lighting.requests(from: start, to: many!) == [[0x07, 3, 2, 3], [0x07, 3, 3, 3], [0x07, 3, 4, 170, 200], [0x07, 3, 1, 7]],
          "light: the effect is set before the colour, brightness last")

    board.log = []
    let got = try? Lighting.write(many!, from: start, board)
    check(got == many && board.state == many, "light: a write lands on the board and reads back")
    check(!board.log.contains { $0.first == 0x09 } && board.saved == nil, "light: a write never saves")
    check(Lighting.differences(asked: many!, got: got!).isEmpty, "light: nothing differs when all of it took")
    check((try? Lighting.save(board)) != nil && board.saved == many && board.log.last == [0x09, 3], "light: save sends one save request for the channel")

    let clamp = FakeBoard(); clamp.maxEffect = 18
    var high = start; high.effect = 40
    let kept = try? Lighting.write(high, from: start, clamp)
    check(kept?.effect == 1 && Lighting.differences(asked: high, got: kept!) == ["effect is 1, not 40"], "light: an effect the board does not take is reported, not assumed")

    func failure(_ body: () throws -> Void) -> LightError? { do { try body(); return nil } catch { return error as? LightError } }
    let quiet = FakeBoard(); quiet.silent = true
    check(failure { _ = try Lighting.read(quiet) } == .noAnswer, "light: no reply is reported as no answer")
    let no = FakeBoard(); no.refuse = true
    check(failure { _ = try Lighting.read(no) } == .refused("reading brightness"), "light: a not-handled reply is reported as refused")
    check(failure { try Lighting.save(no) } == .refused("saving"), "light: a refused save is reported")
    let stale = FakeBoard(); stale.wrongEcho = true
    check(failure { _ = try Lighting.read(stale) } == .noAnswer, "light: a reply for another value is not trusted")
    check(failure { _ = try Lighting.write(many!, from: start, quiet) } == .noAnswer, "light: a write with no reply fails")

    // The sweep's failure case: the sets landed but the read-back was lost, so the caller's idea of the board is stale.
    final class DeafOnce: LightLink {
        let board = FakeBoard()
        var dropNextGet = true
        func ask(_ r: [UInt8]) -> [UInt8]? {
            if r.first == 0x08, dropNextGet { dropNextGet = false; board.log.append(r); return nil }
            return board.ask(r)
        }
    }
    let deaf = DeafOnce()
    check(failure { _ = try Lighting.write(many!, from: start, deaf) } == .noAnswer && deaf.board.state == many, "light: sets can land while the read-back is lost")
    let back = try? Lighting.restore(start, deaf)
    check(back == start && deaf.board.state == start, "light: restore sends every value even when the caller thinks nothing changed")
    check(Lighting.allRequests(for: start).count == 4 && !Lighting.allRequests(for: start).contains { $0.first == 0x09 }, "light: restore is four sets and no save")
    let half = FakeBoard(); half.state = many!
    final class FailFirst: LightLink {
        let inner: LightLink; var failed = false
        init(_ inner: LightLink) { self.inner = inner }
        func ask(_ r: [UInt8]) -> [UInt8]? { if !failed { failed = true; return nil }; return inner.ask(r) }
    }
    check(failure { _ = try Lighting.restore(start, FailFirst(half)) } == .noAnswer && half.state.brightness == 2 && half.state.hue == 0,
          "light: a failed restore request is reported, and the other values are still put back")
}

do { // window: what the page and the agent say to each other. No web view, no HID.
    func refused(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch let e as UIBridge.Refused { return e.reason } catch { return "other: \(error)" }
    }
    let dongle = DeviceID(vendorID: 0x320F, productID: 0x5088)
    let current = Config(toggles: [["pause"]], keys: ["caps_lock": "escape"], layers: ["nav": ["h": "left"]],
                         macros: ["sig": [MacroStep(text: "Best"), MacroStep(delay: 200), MacroStep(key: "return")]],
                         devices: [Config.crush80, dongle])
    let facts = UIBridge.AgentFacts(locked: true, connected: true, inputMonitoring: true, typing: false,
                                    needsTyping: true, transports: ["Bluetooth Low Energy"], activeLayers: ["nav"])
    let state = UIBridge.state(config: current, agent: facts)
    let agent = state["agent"] as? [String: Any]
    check(JSONSerialization.isValidJSONObject(state), "window: the state is plain JSON")
    check(agent?["locked"] as? Bool == true && agent?["typing"] as? Bool == false && agent?["needsTyping"] as? Bool == true
          && agent?["activeLayers"] as? [String] == ["nav"], "window: the state carries the lock, the grants and the active layers")
    check(agent?["transport"] as? String == "bluetooth", "window: Bluetooth is reported as bluetooth")
    check(UIBridge.transport(["USB"]) == "dongle" && UIBridge.transport(["Bluetooth Low Energy", "USB"]) == "dongle"
          && UIBridge.transport([]) == "none", "window: a USB link is the dongle, no link is none")
    let cfg = state["config"] as? [String: Any]
    check((cfg?["keys"] as? [String: Any])?["caps_lock"] as? String == "escape"
          && ((cfg?["layers"] as? [String: Any])?["nav"] as? [String: Any])?["h"] as? String == "left",
          "window: the state carries the bindings as written")
    let names = UIBridge.keyNames()
    func typeable(_ n: String) -> Bool? { names.first { $0["name"] as? String == n }?["typeable"] as? Bool }
    check(typeable("a") == true && typeable("mute") == true && typeable("print_screen") == false,
          "window: key names say which keys the agent can type")
    check(names.count == KeyNames.table.count, "window: every key name is offered")

    // an edit comes back as a whole config
    var edit = cfg!
    var keys = edit["keys"] as! [String: Any]
    keys["insert"] = "left_command+left_shift+4"
    keys["tab"] = ["tap": "tab", "hold": "layer:nav"]
    edit["keys"] = keys
    let accepted = try? UIBridge.config(from: edit, keeping: current)
    check(accepted?.keys["insert"] == .text("left_command+left_shift+4")
          && accepted?.keys["tab"] == .tapHold(tap: "tab", hold: "layer:nav") && accepted?.keys["caps_lock"] == "escape",
          "window: an edited config is accepted with the new and the old bindings")
    edit["devices"] = [["vendorID": 1, "productID": 2]]
    check((try? UIBridge.config(from: edit, keeping: current))?.devices == [Config.crush80, dongle],
          "window: the page cannot change the devices list")
    edit["devices"] = nil
    check((try? UIBridge.config(from: edit, keeping: current))?.devices == [Config.crush80, dongle],
          "window: a config sent without devices keeps them")

    // what is refused, and that the reason is a sentence
    var bad = cfg!
    bad["keys"] = ["a": "layer:gone"]
    check(refused { _ = try UIBridge.config(from: bad, keeping: current) } == "No layer named gone.",
          "window: a binding to a missing layer is refused with the reason")
    bad["keys"] = ["a": "macro:gone"]
    check(refused { _ = try UIBridge.config(from: bad, keeping: current) } == "No macro named gone.",
          "window: a binding to a missing macro is refused")
    var gone = cfg!
    gone["macros"] = [String: Any]()
    gone["keys"] = ["f5": "macro:sig"]
    check(refused { _ = try UIBridge.config(from: gone, keeping: current) } == "No macro named sig.",
          "window: deleting a macro that a key still runs is refused")
    bad["keys"] = ["pause": "escape"]
    check(refused { _ = try UIBridge.config(from: bad, keeping: current) }?.contains("lock toggle") == true,
          "window: binding the single-key lock toggle is refused")
    bad["keys"] = ["a": "not_a_key"]
    check(refused { _ = try UIBridge.config(from: bad, keeping: current) }?.contains("not_a_key") == true,
          "window: an unknown key name is refused by name")
    bad["keys"] = ["a": ["tap": "a"]]
    check(refused { _ = try UIBridge.config(from: bad, keeping: current) } != nil, "window: half a tap-hold is refused")
    bad["keys"] = [String: Any]()
    bad["extra"] = 1
    check(refused { _ = try UIBridge.config(from: bad, keeping: current) }?.contains("extra") == true,
          "window: an unknown setting is refused")
    check(refused { _ = try UIBridge.config(from: nil, keeping: current) } != nil
          && refused { _ = try UIBridge.config(from: "x", keeping: current) } != nil, "window: a missing config is refused")
    check(refused { _ = try UIBridge.config(from: ["keys": ["a": Date()]], keeping: current) } != nil,
          "window: a config that is not JSON is refused, not a crash")

    let steps = UIBridge.json(current.macros["sig"]!)
    check(steps.count == 3 && steps[0]["text"] as? String == "Best" && steps[1]["delay"] as? Int == 200
          && steps[2]["key"] as? String == "return" && steps.allSatisfy { $0.count == 1 },
          "window: macro steps go to the page with exactly one field each")

    // lighting requests from the page
    let now = LightState(brightness: 2, effect: 1, speed: 4, hue: 0, saturation: 195)
    let lit = UIBridge.light(now)
    check(lit["available"] as? Bool == true && lit["brightness"] as? Int == 2 && lit["maxBrightness"] as? Int == 9
          && lit["maxSpeed"] as? Int == 4 && (lit["effects"] as? [String])?.count == 19 && JSONSerialization.isValidJSONObject(lit),
          "window: lighting goes to the page with its ranges and effect names")
    let asked = try? UIBridge.light(["effect": 6, "hue": 85, "saturation": 255, "brightness": 9], onto: now)
    check(asked == LightState(brightness: 9, effect: 6, speed: 4, hue: 85, saturation: 255),
          "window: a lighting request changes what it names and keeps the rest")
    check((try? UIBridge.light([:], onto: now)) == now, "window: an empty lighting request changes nothing")
    check(refused { _ = try UIBridge.light(["brightness": 10], onto: now) } == "Brightness takes 0 to 9."
          && refused { _ = try UIBridge.light(["speed": 5], onto: now) } == "Speed takes 0 to 4."
          && refused { _ = try UIBridge.light(["effect": 19], onto: now) } == "Effect takes 0 to 18."
          && refused { _ = try UIBridge.light(["hue": 256], onto: now) } != nil
          && refused { _ = try UIBridge.light(["saturation": -1], onto: now) } != nil,
          "window: lighting values out of range are refused with the range")
    check(refused { _ = try UIBridge.light(["brightness": 2.5], onto: now) } != nil
          && refused { _ = try UIBridge.light(["brightness": true], onto: now) } != nil
          && refused { _ = try UIBridge.light(["brightness": "9"], onto: now) } != nil,
          "window: a lighting value that is not a whole number is refused")
    let none = UIBridge.noLight(UIBridge.noLightChannel)
    check(none["available"] as? Bool == false && (none["reason"] as? String)?.contains("Bluetooth") == true,
          "window: no lighting channel is reported with the reason")
}

print(failures == 0 ? "\nALL PASS (simulated key sequences, no HID device involved)" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
