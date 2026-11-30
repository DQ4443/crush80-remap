import AppKit
import Crush80Core

let usage = """
crush80 <command>
  ui                             open the Crush80 window (also: menu bar icon > Open Crush80)
  status                         lock state, connection, permissions, active layers
  lock | unlock | toggle         the Crush80 sleep lock
  show                           print the config
  bind <key> <binding> [layer]   set what a key does, in the base layer or a named layer
  unbind <key> [layer]           back to the key itself (or to lower layers)
  macro record <name>            record a macro typed on the Crush80
  macro play <name>              run a macro now
  macro delete <name>
  light                          show the lighting (2.4 GHz dongle or USB cable only, not Bluetooth)
  light <what> <value> ...       brightness 0-9, effect <name or number>, speed 0-4, hue, sat 0-255, color <name>; not saved
  light effects                  list the effect names
  light save                     keep the current lighting through power off
  light try [first last]         step through the effects in bright green to see which ones take a colour
  reload                         re-read ~/.config/crush80-remap/config.json
  listen                         name the keys you press on the Crush80 (15 s)
  prove                          guided lock proof on the real keyboard
  agent                          run the menu bar agent (launchd does this)

Bindings: a key ("escape", "play_pause"), a combination ("cmd+shift+4"), "layer:<name>" (while held),
"toggle_layer:<name>", "macro:<name>", "none", or '{"tap":"escape","hold":"layer:nav"}'.
"""

func post(_ name: String) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFNotificationName((notifyPrefix + name) as CFString), nil, nil, true)
}

let args = Array(CommandLine.arguments.dropFirst())
// Opened from Finder or Spotlight (no arguments, started by launchd, not by a shell): show the window.
let command = args.first ?? (getppid() == 1 && isatty(1) == 0 ? "ui" : "status")

func loadConfigOrExit() -> Config {
    do { return try Config.load() } catch {
        print("Bad config at \(Config.url.path): \(error)")
        exit(2)
    }
}

func saveAndReload(_ cfg: Config) {
    do { try cfg.save() } catch { print("Not saved: \(error)"); exit(2) }
    if StateFile.readLive() != nil { post("reload"); print("Saved and reloaded.") } else { print("Saved. The agent is not running.") }
}

func parseBinding(_ raw: String) -> Binding {
    if raw.hasPrefix("{") {
        guard let b = try? JSONDecoder().decode(Binding.self, from: Data(raw.utf8)) else {
            print("Bad binding: \(raw)"); exit(2)
        }
        return b
    }
    return .text(raw)
}

switch command {
case "agent":
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // A bad config must never stop the agent from clearing a stale lock.
    var config = Config.default
    do { config = try Config.load() } catch { NSLog("crush80: bad config, using defaults: \(error)") }
    let agent: Agent
    do { agent = try Agent(config: config) } catch {
        NSLog("crush80: config rejected, using defaults: \(error)")
        agent = try! Agent(config: .default)
    }
    app.delegate = agent
    withExtendedLifetime(agent) { app.run() }

case "status":
    let cfg = loadConfigOrExit()
    if let s = StateFile.readLive() {
        print("agent:            running (pid \(s.pid))")
        print("keys:             \(s.locked ? "LOCKED" : "active")")
        let links = s.transports ?? []
        let bluetooth = links.contains { $0.lowercased().contains("bluetooth") }
        let usb = links.contains { $0.uppercased() == "USB" }
        print("connected:        \(!s.connected ? "no" : bluetooth ? "yes, over Bluetooth" : usb ? "dongle or cable plugged in (the keyboard cannot be seen through it)" : "yes")")
        print("input monitoring: \(s.inputMonitoring ? "granted" : "NOT granted")")
        let needs = (try? cfg.resolved().needsTyping) ?? false
        print("accessibility:    \(s.typing == true ? "granted" : needs ? "NOT granted (layers, combinations and macros are off)" : "not needed yet")")
        print("layers on:        \((s.layers ?? []).isEmpty ? "base only" : (s.layers ?? []).joined(separator: ", "))")
    } else {
        print("agent:            not running")
    }
    print("toggle:           \(cfg.toggleDescription)")
    print("device map size:  \(cfg.devices.map { HIDUtil.mappingCount($0) })")

case "show":
    let cfg = loadConfigOrExit()
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try! e.encode(cfg), as: UTF8.self))

case "bind":
    guard args.count == 3 || args.count == 4 else { print(usage); exit(2) }
    var cfg = loadConfigOrExit()
    let binding = parseBinding(args[2])
    if args.count == 4 { cfg.layers[args[3], default: [:]][args[1]] = binding } else { cfg.keys[args[1]] = binding }
    saveAndReload(cfg)

case "unbind":
    guard args.count == 2 || args.count == 3 else { print(usage); exit(2) }
    var cfg = loadConfigOrExit()
    if args.count == 3 { cfg.layers[args[2]]?[args[1]] = nil } else { cfg.keys[args[1]] = nil }
    saveAndReload(cfg)

case "macro":
    guard args.count == 3 else { print(usage); exit(2) }
    let name = args[2]
    switch args[1] {
    case "record": Recorder().run(config: loadConfigOrExit(), name: name)
    case "play":
        let cfg = loadConfigOrExit()
        guard cfg.macros[name] != nil else { print("No macro named \(name)."); exit(2) }
        guard StateFile.readLive() != nil else { print("Agent is not running."); exit(1) }
        try? FileManager.default.createDirectory(at: StateFile.playRequest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! name.write(to: StateFile.playRequest, atomically: true, encoding: .utf8)
        post("play")
    case "delete":
        var cfg = loadConfigOrExit()
        cfg.macros[name] = nil
        saveAndReload(cfg)
    default: print(usage); exit(2)
    }

case "ui":
    // After Quit from the menu bar icon the agent is gone; opening the window brings it back first.
    if StateFile.readLive() == nil {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", "gui/\(getuid())/com.dq4443.crush80-lock"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        for _ in 0..<20 where StateFile.readLive() == nil { usleep(250_000) }
    }
    guard StateFile.readLive() != nil else { print("Agent is not running. Run scripts/install.sh."); exit(1) }
    post("ui")

case "toggle", "lock", "reload":
    guard StateFile.readLive() != nil else { print("Agent is not running."); exit(1) }
    post(command)

case "unlock":
    // Works with or without the agent. This is the way back from the built-in keyboard.
    if StateFile.readLive() != nil {
        post("unlock")
    } else {
        // Without the agent nothing may stay silenced: plain remaps only, nothing typed by the agent.
        let cfg = (try? Config.load()) ?? .default
        let base = KeyMap.json((try? KeyMap.base(config: cfg, toggles: false)) ?? [:])
        let ok = cfg.devices.map { HIDUtil.set($0, json: base) }.allSatisfy { $0 }
        print(ok ? "Agent not running. Cleared the lock map directly." : "hidutil failed. Turn the Crush80 off and on.")
    }

case "light":
    Light.run(config: loadConfigOrExit(), args: Array(args.dropFirst()))

case "ui-selftest":
    UISelfTest.run(Array(args.dropFirst()))

case "listen":
    Listener.run(config: loadConfigOrExit())

case "prove":
    Prover(config: loadConfigOrExit()).run()

default:
    print(usage)
    exit(command == "help" || command == "--help" ? 0 : 2)
}
