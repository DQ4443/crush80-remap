import AppKit
import IOKit.hid
import Crush80Core

/// Listens to the raw Crush80 reports (non-exclusive, so normal typing never passes through us), keeps the
/// device's UserKeyMapping, and types bound keys itself. Logs state changes only, never key identities.
final class Agent: NSObject, NSApplicationDelegate {
    private var config: Config
    private var resolved: Resolved
    private var engine: LockEngine
    private var router: Router
    private let synth = Synth()
    private var typing = false
    private var askedForTyping = false
    private var manager: IOHIDManager?
    private var devices = Set<IOHIDDevice>()
    private var managerOpen = false
    private var lastApplyFailed = false
    private var lastApplied: [UInt64: UInt64] = [:]
    private var pinned = Set<UInt32>()        // held keys still on the previous map until released
    private var timebase = mach_timebase_info_data_t()
    private var statusItem: NSStatusItem!
    private let stateLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let layerLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var signalSources: [DispatchSourceSignal] = []
    private lazy var ui: UIWindow = UIWindow(
        handler: { [weak self] cmd, body, done in self?.uiCommand(cmd, body, done) },
        frontChanged: { [weak self] front in if !front { self?.ui.push(["type": "keys", "down": [String]()]) } },
        closed: { [weak self] in self?.stopRecording(push: false); self?.lastPushedState = "" })
    private var lastPushedState = ""
    private var recording: [(Double, UInt32, Bool)]?   // a macro being recorded for the window, never logged
    private var recordHeld = Set<UInt32>()
    private var recordBegan = 0.0
    private var recordLast: Double?
    private var recordTimer: Timer?
    private var lastRecorded: [MacroStep] = []         // what the last recording ended with, for a late Stop
    private var pendingLight: [String: Any] = [:]      // lighting values asked for and not yet sent
    private var pendingLightDone: [(Result<Any, UIBridge.Refused>) -> Void] = []
    private var shortcutsBack: DispatchWorkItem?
    private let lightQueue = DispatchQueue(label: "com.dq4443.crush80.light")
    private var quitting = false

    init(config: Config) throws {
        self.config = config
        self.resolved = try config.resolved()
        self.engine = LockEngine(toggles: try config.toggleUsages())
        self.router = Router(resolved)
        super.init()
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        // A fresh agent always starts unlocked. That is what makes a crash restart safe.
        refreshTyping()
        apply()
        startHID()
        listenForCommands()
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Re-assert in case the service was rebuilt quietly, or the last hidutil call failed.
            if self.engine.locked || self.lastApplyFailed { self.apply() }
        }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.managerOpen { self.openManager() }
            self.refreshTyping()
            self.publish()
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.releaseHeld()
        }
        ws.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            self?.quitting = true  // logging out or shutting down must not be held up by an open window
        }
        publish()
    }

    func applicationWillTerminate(_ note: Notification) { shutdownUnlock() }

    /// With the window open the agent has a Dock icon, and Quit there would take the lock away with it
    /// (launchd does not restart a clean exit). So only the menu bar icon's Quit, or logging out, quits;
    /// anything else just closes the window.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting || !ui.isOpen { return .terminateNow }
        ui.closeWindow()
        return .terminateCancel
    }

    /// Opening Crush80Lock from Finder or Spotlight while the agent runs shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    /// Leaves the board fully usable without the agent: unlocked, and no key silenced for the agent to type.
    private func shutdownUnlock() {
        releaseHeld()
        engine.setLocked(false)
        apply(forExit: true)
    }

    private func releaseHeld() {
        perform(router.reset())
        synth.releaseAll()
    }

    /// Keys the agent types are silenced only while macOS lets it type, so a missing grant never kills a key.
    private func refreshTyping() {
        let now = Synth.allowed
        if !now, !askedForTyping, resolved.needsTyping {
            askedForTyping = true
            _ = CGRequestPostEventAccess()  // shows the macOS prompt once
        }
        guard now != typing else { return }
        if !now { releaseHeld() }
        typing = now
        NSLog("crush80: typing \(now ? "allowed" : "not allowed")")
        apply()
        publish()
    }

    // MARK: map

    private func apply(forExit: Bool = false) {
        do {
            let t = typing && !forExit
            var map = engine.locked
                ? try KeyMap.locked(config: config, exempt: engine.exempt, suppressed: engine.suppressed, typing: t)
                : try KeyMap.base(config: config, suppressed: engine.suppressed, typing: t)
            if !forExit {
                (map, pinned) = KeyMap.pinning(map, previous: lastApplied, held: engine.pressed)
            } else {
                pinned = []
            }
            lastApplied = map
            let json = KeyMap.json(map)
            lastApplyFailed = !config.devices.map { HIDUtil.set($0, json: json) }.allSatisfy { $0 }
            if lastApplyFailed { NSLog("crush80: hidutil failed, will retry") }
        } catch {
            lastApplyFailed = true
            NSLog("crush80: map error: \(error)")
        }
    }

    private func setLocked(_ value: Bool) {
        guard engine.locked != value else { return }
        if value { releaseHeld() }
        engine.setLocked(value)
        apply()
        NSLog("crush80: \(value ? "locked" : "unlocked")")
        publish()
    }

    private var transports: [String] {
        Set(devices.compactMap { IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String }).sorted()
    }

    private func publish() {
        let layers = router.activeLayers
        StateFile.write(AgentState(locked: engine.locked, connected: !devices.isEmpty,
                                   inputMonitoring: managerOpen, pid: getpid(),
                                   updated: Date().timeIntervalSince1970, typing: typing, layers: layers,
                                   links: devices.count, transports: transports))
        pushState()
        let symbol = engine.locked ? "lock.fill" : "keyboard"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: engine.locked ? "Crush80 locked" : "Crush80 active")
        var line = engine.locked ? "Crush80 keys: LOCKED" : "Crush80 keys: active"
        if devices.isEmpty { line += " (keyboard not connected)" }
        if !managerOpen { line = "Needs Input Monitoring" }
        stateLine.title = line
        if resolved.needsTyping && !typing {
            layerLine.title = "Needs Accessibility for layers and macros"
        } else {
            layerLine.title = layers.isEmpty ? "Layer: base" : "Layer: " + layers.joined(separator: ", ")
        }
    }

    // MARK: menu

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        stateLine.isEnabled = false
        layerLine.isEnabled = false
        menu.addItem(stateLine)
        menu.addItem(layerLine)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Crush80…", action: #selector(menuOpen), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let toggle = NSMenuItem(title: "Toggle lock", action: #selector(menuToggle), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        let quit = NSMenuItem(title: "Quit", action: #selector(menuQuit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc private func menuToggle() { setLocked(!engine.locked) }
    @objc private func menuOpen() { showWindow() }
    @objc private func menuQuit() { quitting = true; NSApp.terminate(nil) }

    // MARK: commands and signals

    private func listenForCommands() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        for name in ["toggle", "lock", "unlock", "reload", "play", "ui"] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), ctx, { _, observer, cfName, _, _ in
                guard let observer, let cfName else { return }
                let me = Unmanaged<Agent>.fromOpaque(observer).takeUnretainedValue()
                let command = (cfName.rawValue as String).replacingOccurrences(of: notifyPrefix, with: "")
                DispatchQueue.main.async { me.handle(command) }
            }, (notifyPrefix + name) as CFString, nil, .deliverImmediately)
        }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { [weak self] in
                self?.shutdownUnlock()
                exit(0)
            }
            s.resume()
            signalSources.append(s)
        }
    }

    private func handle(_ command: String) {
        switch command {
        case "toggle": setLocked(!engine.locked)
        case "lock": setLocked(true)
        case "unlock": setLocked(false)
        case "reload": reload()
        case "ui": showWindow()
        case "play":
            if let name = try? String(contentsOf: StateFile.playRequest, encoding: .utf8) {
                try? FileManager.default.removeItem(at: StateFile.playRequest)
                runMacro(name.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        default: break
        }
    }

    private func reload() {
        do {
            var new = try Config.load()
            if new.devices != config.devices {
                NSLog("crush80: the devices list changed; restart the agent to use it")
                new.devices = config.devices
            }
            let newResolved = try new.resolved()
            engine.replaceToggles(try new.toggleUsages())
            releaseHeld()
            config = new
            resolved = newResolved
            router = Router(newResolved)
            askedForTyping = false
            refreshTyping()
            apply()
            NSLog("crush80: config reloaded")
        } catch { NSLog("crush80: reload rejected: \(error)") }
        publish()
    }

    private func runMacro(_ name: String) {
        guard typing, !engine.locked, let steps = resolved.macros[name] else {
            NSLog("crush80: macro not run (no typing permission, locked, or unknown name)")
            return
        }
        synth.run(steps)
    }

    private func perform(_ effects: [Effect]) {
        for e in effects {
            switch e {
            case .press(let m, let k): synth.press(m, k)
            case .release(let m, let k): synth.release(m, k)
            case .tap(let m, let k): synth.tap(m, k)
            case .macro(let n): runMacro(n)
            case .layersChanged: publish()
            }
        }
    }

    // MARK: HID

    private func startHID() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        let matches = config.devices.map { [kIOHIDVendorIDKey: $0.vendorID, kIOHIDProductIDKey: $0.productID] as CFDictionary }
        IOHIDManagerSetDeviceMatchingMultiple(m, matches as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { c, _, _, d in
            Unmanaged<Agent>.fromOpaque(c!).takeUnretainedValue().deviceArrived(d)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { c, _, _, d in
            Unmanaged<Agent>.fromOpaque(c!).takeUnretainedValue().deviceLeft(d)
        }, ctx)
        IOHIDManagerRegisterInputValueCallback(m, { c, _, _, v in
            Unmanaged<Agent>.fromOpaque(c!).takeUnretainedValue().value(v)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)  // shows the macOS prompt once
        }
        openManager()
    }

    private func openManager() {
        guard let m = manager else { return }
        managerOpen = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess
    }

    private func deviceArrived(_ device: IOHIDDevice) {
        devices.insert(device)
        // The event service that holds the mapping can appear after the device, so apply a few times.
        for delay in [0.0, 0.3, 1.0, 3.0, 6.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.apply() }
        }
        NSLog("crush80: keyboard connected")
        publish()
    }

    private func deviceLeft(_ device: IOHIDDevice) {
        devices.remove(device)
        releaseHeld()
        engine.deviceGone()
        NSLog("crush80: keyboard disconnected")
        publish()
    }

    private func value(_ v: IOHIDValue) {
        let e = IOHIDValueGetElement(v)
        // nil skips rollover and array bookkeeping values
        guard let key = KeyNames.key(page: IOHIDElementGetUsagePage(e), usage: IOHIDElementGetUsage(e)) else { return }
        let down = IOHIDValueGetIntegerValue(v) != 0
        // The report's own time, so a busy main thread cannot turn a tap into a hold.
        if timebase.denom == 0 { mach_timebase_info(&timebase) }
        let ticks = IOHIDValueGetTimeStamp(v)
        let t = ticks == 0 ? ProcessInfo.processInfo.systemUptime
            : Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        let wasLocked = engine.locked
        var changed = down ? engine.keyDown(key) : engine.keyUp(key)
        if !down && pinned.contains(key) { changed = true }  // its key-up went through on the old map; now move on
        if engine.locked && !wasLocked { releaseHeld() }
        if typing {
            if !wasLocked && !engine.locked {
                perform(down ? router.down(key, at: t) : router.up(key, at: t))
            } else if !down {
                perform(router.up(key, at: t))
            }
        }
        if changed {
            apply()
            if engine.locked != wasLocked {
                NSLog("crush80: \(engine.locked ? "locked" : "unlocked")")
                publish()
            }
        }
        if recording != nil { noteRecorded(key, down, t) }
        // The picture lights up held keys, only while the window is the one in front.
        if ui.isFront { ui.push(["type": "keys", "down": engine.pressed.map(KeyNames.name).sorted()]) }
    }

    // MARK: window

    private func showWindow() {
        ui.show()
        publish()
    }

    private func uiState() -> [String: Any] {
        // The page shows the file, which is what the agent runs; a file with an error shows what runs instead.
        UIBridge.state(config: (try? Config.load()) ?? config,
                       agent: .init(locked: engine.locked, connected: !devices.isEmpty, inputMonitoring: managerOpen,
                                    typing: typing, needsTyping: resolved.needsTyping, transports: transports,
                                    activeLayers: router.activeLayers))
    }

    private func stateKey(_ state: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Tells the page when something changed outside it. publish() runs every 5 s, so unchanged state is skipped.
    private func pushState() {
        guard ui.isOpen else { return }
        let state = uiState(), key = stateKey(state)
        guard key != lastPushedState else { return }
        lastPushedState = key
        ui.push(["type": "state", "state": state])
    }

    private func uiCommand(_ cmd: String, _ body: [String: Any], _ done: @escaping (Result<Any, UIBridge.Refused>) -> Void) {
        func refuse(_ reason: String) { done(.failure(UIBridge.Refused(reason))) }
        func replyState() {
            let state = uiState()
            lastPushedState = stateKey(state)
            done(.success(state))
        }
        switch cmd {
        case "state":
            replyState()
        case "setConfig":
            do {
                let onDisk: Config
                do { onDisk = try Config.load() } catch {
                    throw UIBridge.Refused("config.json has an error, so the window will not save over it: \(error). Fix or remove the file first.")
                }
                let new = try UIBridge.config(from: body["config"], keeping: onDisk)
                do { try new.save() } catch { throw UIBridge.Refused("Could not save: \(error)") }
                reload()
                replyState()
            } catch let e as UIBridge.Refused { done(.failure(e)) } catch { refuse("\(error)") }
        case "lock":
            guard let locked = body["locked"] as? Bool else { return refuse("That request could not be read.") }
            setLocked(locked)
            replyState()
        case "playMacro":
            guard let name = body["name"] as? String, resolved.macros[name] != nil else {
                return refuse("There is no saved macro with that name.")
            }
            guard typing else { return refuse("Macros need the Accessibility grant for Crush80Lock.") }
            guard !engine.locked else { return refuse("The keyboard is locked. Unlock it to play a macro.") }
            // The macro is typed into this window (its try-it box): its own Cmd+W or Cmd+Q must not close it.
            let steps = resolved.macros[name] ?? []
            let seconds = steps.reduce(1.5) { total, s in
                switch s {
                case .delay(let ms): return total + Double(ms) / 1000
                case .text(let t): return total + Double(t.count) * 0.03
                case .key: return total + 0.05
                }
            }
            ui.setShortcuts(enabled: false)
            shortcutsBack?.cancel()
            let back = DispatchWorkItem { [weak self] in if self?.recording == nil { self?.ui.setShortcuts(enabled: true) } }
            shortcutsBack = back
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: back)
            runMacro(name)
            done(.success([String: Any]()))
        case "recordStart":
            guard managerOpen else { return refuse("Recording needs the Input Monitoring grant for Crush80Lock.") }
            guard !devices.isEmpty else { return refuse("The keyboard is not connected.") }
            startRecording()
            done(.success([String: Any]()))
        case "recordStop":
            // After a recording that already stopped by itself, Stop still answers with what it recorded.
            let steps = recording != nil ? stopRecording(push: false) : lastRecorded
            done(.success(["steps": UIBridge.json(steps)]))
        case "lightRead", "lightSet", "lightSave":
            light(cmd, body, done)
        case "openSettings":
            let anchors = ["accessibility": "Privacy_Accessibility", "inputMonitoring": "Privacy_ListenEvent"]
            guard let anchor = anchors[body["pane"] as? String ?? ""],
                  let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
                return refuse("That settings page is not known.")
            }
            NSWorkspace.shared.open(url)
            done(.success([String: Any]()))
        default:
            refuse("Unknown request: \(cmd).")
        }
    }

    /// Lighting talks to the keyboard for up to a few seconds, so it runs off the main thread, one request
    /// at a time, each with its own link (made, used and closed on that thread).
    private func light(_ cmd: String, _ body: [String: Any], _ done: @escaping (Result<Any, UIBridge.Refused>) -> Void) {
        let devices = config.devices
        // A dragged slider sends many values; only the newest of each is sent to the keyboard.
        var mine: [(Result<Any, UIBridge.Refused>) -> Void] = [done]
        if cmd == "lightSet" {
            pendingLight.merge(body) { _, new in new }
            pendingLightDone.append(done)
            guard pendingLightDone.count == 1 else { return }
        }
        lightQueue.async {
            var body = body
            if cmd == "lightSet" {
                DispatchQueue.main.sync {
                    body = self.pendingLight; mine = self.pendingLightDone
                    self.pendingLight = [:]; self.pendingLightDone = []
                }
            }
            var result: Result<Any, UIBridge.Refused>
            if let link = HIDLightLink(devices: devices) {
                defer { link.close() }
                do {
                    var now = try Lighting.read(link)
                    if cmd == "lightSet" { now = try Lighting.write(try UIBridge.light(body, onto: now), from: now, link) }
                    if cmd == "lightSave" { try Lighting.save(link) }
                    result = .success(UIBridge.light(now))
                } catch let e as UIBridge.Refused {
                    result = .failure(e)
                } catch {
                    result = cmd == "lightRead" ? .success(UIBridge.noLight("\(error)")) : .failure(UIBridge.Refused("\(error)"))
                }
            } else {
                result = cmd == "lightRead" ? .success(UIBridge.noLight(UIBridge.noLightChannel))
                                            : .failure(UIBridge.Refused(UIBridge.noLightChannel))
            }
            DispatchQueue.main.async { for d in mine { d(result) } }
        }
    }

    // MARK: macro recording for the window

    private func startRecording() {
        lastRecorded = []
        ui.setShortcuts(enabled: false)
        recording = []
        recordHeld = []
        recordLast = nil
        recordBegan = ProcessInfo.processInfo.systemUptime
        recordTimer?.invalidate()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.recording != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            // Same rule as `crush80 macro record`: 3 s after the last key, 30 s with no key at all, 60 s at most.
            let idle = self.recordLast.map { self.recordHeld.isEmpty && now - $0 > 3 } ?? (now - self.recordBegan > 30)
            if idle || now - self.recordBegan > 60 { self.stopRecording(push: true) }
        }
    }

    private func noteRecorded(_ key: UInt32, _ down: Bool, _ t: Double) {
        recording?.append((t, key, down))
        if down { recordHeld.insert(key) } else { recordHeld.remove(key) }
        recordLast = ProcessInfo.processInfo.systemUptime
        ui.push(["type": "record", "steps": UIBridge.json(MacroStep.recorded(from: recording ?? [])), "done": false])
    }

    @discardableResult
    private func stopRecording(push: Bool) -> [MacroStep] {
        guard let events = recording else { return [] }
        recording = nil
        recordTimer?.invalidate()
        recordTimer = nil
        let steps = MacroStep.recorded(from: events)
        lastRecorded = steps
        ui.setShortcuts(enabled: true)
        if push { ui.push(["type": "record", "steps": UIBridge.json(steps), "done": true]) }
        return steps
    }
}
