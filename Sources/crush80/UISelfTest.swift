import AppKit
import Crush80Core

/// `crush80 ui-selftest [--dark] [--size WxH] [--shot out.png] [--state locked|offline|nogrant|dongle]
/// [--eval file.js]`: loads the window's real page in the real web view with a canned state and no agent,
/// no keyboard and no config file, then reports what the page asked for and any error it raised.
/// SIMULATED keyboard: this proves the page loads, talks to the bridge and renders; nothing about HID.
enum UISelfTest {
    static func run(_ args: [String]) -> Never {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        var size = NSSize(width: 1120, height: 760)
        if let s = value("--size")?.split(separator: "x").compactMap({ Double($0) }), s.count == 2 { size = NSSize(width: s[0], height: s[1]) }
        let mode = value("--state") ?? "normal"
        let script = value("--eval").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }

        var config = Config(
            toggles: [["pause"], ["left_command", "mute"], ["right_command", "mute"]],
            keys: ["caps_lock": .tapHold(tap: "escape", hold: "layer:nav"), "insert": "left_command+left_shift+4",
                   "f12": "play_pause", "print_screen": "macro:sig", "scroll_lock": "toggle_layer:nav"],
            layers: ["nav": ["h": "left", "j": "down", "k": "up", "l": "right"]],
            macros: ["sig": [MacroStep(text: "Best, David"), MacroStep(delay: 200), MacroStep(key: "return")]],
            devices: [Config.crush80])
        var light = LightState(brightness: 2, effect: 1, speed: 4, hue: 0, saturation: 195)
        var locked = mode == "locked"
        func state() -> [String: Any] {
            UIBridge.state(config: config, agent: .init(
                locked: locked, connected: mode != "offline", inputMonitoring: true, typing: mode != "nogrant",
                needsTyping: true, transports: mode == "offline" ? [] : mode == "dongle" ? ["USB"] : ["Bluetooth Low Energy"],
                activeLayers: []))
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var asked: [String] = [], errors: [String] = []
        let window = UIWindow(handler: { cmd, body, done in
            if cmd == "__error" { errors.append(body["message"] as? String ?? "?"); return done(.success([String: Any]())) }
            asked.append(cmd)
            switch cmd {
            case "state": done(.success(state()))
            case "setConfig":
                do { config = try UIBridge.config(from: body["config"], keeping: config); done(.success(state())) }
                catch let e as UIBridge.Refused { done(.failure(e)) } catch { done(.failure(.init("\(error)"))) }
            case "lock": locked = body["locked"] as? Bool ?? false; done(.success(state()))
            case "lightRead", "lightSet", "lightSave":
                guard mode == "dongle" else {
                    return cmd == "lightRead" ? done(.success(UIBridge.noLight(UIBridge.noLightChannel)))
                                              : done(.failure(.init(UIBridge.noLightChannel)))
                }
                do { light = try UIBridge.light(body, onto: light); done(.success(UIBridge.light(light))) }
                catch let e as UIBridge.Refused { done(.failure(e)) } catch { done(.failure(.init("\(error)"))) }
            case "recordStop": done(.success(["steps": [[String: Any]]()]))
            default: done(.success([String: Any]()))
            }
        }, frontChanged: { _ in }, closed: {})
        guard UIWindow.folder != nil else { print("FAIL  the page folder was not found (set CRUSH80_UI_DIR or install)"); exit(1) }
        window.showForTest(.init(size: size, dark: args.contains("--dark")))

        func finish() {
            let ok = asked.contains("state") && errors.isEmpty
            print("\(asked.contains("state") ? "PASS" : "FAIL")  the page asked for the state (asked: \(asked.joined(separator: ", ")))")
            print("\(errors.isEmpty ? "PASS" : "FAIL")  the page raised no error\(errors.isEmpty ? "" : ": " + errors.joined(separator: " | "))")
            guard let shot = value("--shot") else { exit(ok ? 0 : 1) }
            window.snapshot(to: URL(fileURLWithPath: shot)) { wrote in
                print("\(wrote ? "PASS" : "FAIL")  picture written to \(shot)")
                exit(ok && wrote ? 0 : 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            window.push(["type": "keys", "down": ["left_shift", "a"]])
            guard let script else { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { finish() } }
            window.eval(script) { result, error in
                if let error { errors.append("--eval: \(error.localizedDescription)") }
                if let result { print("eval: \(result)") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { print("FAIL  timed out"); exit(1) }
        app.run()
        exit(1)
    }
}
