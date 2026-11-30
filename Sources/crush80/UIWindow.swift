import AppKit
import WebKit
import Crush80Core

/// The Crush80 window: a local page (ui/index.html in the app's Resources) in a web view, talking to the agent
/// through one message handler. Nothing is served over the network and the page can load nothing but itself.
final class UIWindow: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, NSWindowDelegate {
    /// A command from the page. `done` takes the reply object, or throws the sentence shown to the user.
    typealias Handler = (_ cmd: String, _ body: [String: Any], _ done: @escaping (Result<Any, UIBridge.Refused>) -> Void) -> Void

    private var window: NSWindow?
    private var web: WKWebView?
    private let handler: Handler
    private let frontChanged: (Bool) -> Void
    private let closed: () -> Void

    init(handler: @escaping Handler, frontChanged: @escaping (Bool) -> Void, closed: @escaping () -> Void) {
        self.handler = handler; self.frontChanged = frontChanged; self.closed = closed
    }

    /// The page's folder: inside the installed app, or CRUSH80_UI_DIR for a build run from the source tree.
    static var folder: URL? {
        var candidates: [URL] = []
        // The installed app only ever shows the page that was signed with it.
        if !Bundle.main.bundlePath.hasSuffix(".app"), let dev = ProcessInfo.processInfo.environment["CRUSH80_UI_DIR"] {
            candidates.append(URL(fileURLWithPath: dev))
        }
        if let res = Bundle.main.resourceURL { candidates.append(res.appendingPathComponent("ui")) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("index.html").path) }
    }

    var isOpen: Bool { window != nil }
    var isFront: Bool { window?.isKeyWindow ?? false }

    /// For `crush80 ui-selftest`: the page's own errors are reported to the handler as "__error", and the
    /// window is drawn off screen without taking focus.
    struct Test { var size: NSSize; var dark: Bool }
    private var test: Test?

    func showForTest(_ t: Test) {
        test = t
        build()
        window?.appearance = NSAppearance(named: t.dark ? .darkAqua : .aqua)
        window?.setContentSize(t.size)
        window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window?.orderBack(nil)
    }

    func eval(_ js: String, then: @escaping (Any?, Error?) -> Void) {
        guard let web else { return then(nil, nil) }
        web.evaluateJavaScript(js, completionHandler: then)
    }

    func snapshot(to url: URL, then: @escaping (Bool) -> Void) {
        guard let web else { return then(false) }
        web.takeSnapshot(with: nil) { image, _ in
            guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return then(false) }
            then((try? png.write(to: url)) != nil)
        }
    }

    func show() {
        if window == nil { build() }
        // A menu bar agent has no Dock icon; while its window is open it is an ordinary app (Cmd+Tab, menus).
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = UIWindow.menu(target: self)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Crush80"
        w.contentMinSize = NSSize(width: 900, height: 620)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        if test == nil { w.setFrameAutosaveName("Crush80Window") }

        guard let folder = UIWindow.folder else {
            let label = NSTextField(wrappingLabelWithString:
                "The window's page is missing from this app. Run scripts/install.sh in the crush80-remap folder again.")
            label.alignment = .center
            label.frame = NSRect(x: 40, y: 340, width: 1040, height: 60)
            label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
            w.contentView?.addSubview(label)
            window = w
            return
        }
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "crush80")
        if test != nil {
            let hook = """
            (function () {
              const tell = m => window.webkit.messageHandlers.crush80.postMessage({ cmd: "__error", message: String(m) }).catch(() => {});
              window.addEventListener("error", e => tell(e.message + " (line " + e.lineno + ")"));
              window.addEventListener("unhandledrejection", e => tell("unhandled: " + (e.reason && e.reason.message || e.reason)));
              const old = console.error; console.error = function () { tell("console.error: " + Array.from(arguments).join(" ")); old.apply(console, arguments); };
            })();
            """
            cfg.userContentController.addUserScript(WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let view = WKWebView(frame: w.contentView?.bounds ?? .zero, configuration: cfg)
        view.autoresizingMask = [.width, .height]
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")  // no white flash before the page paints in dark mode
        if test != nil, #available(macOS 13.3, *) { view.isInspectable = true }
        w.contentView?.addSubview(view)
        view.loadFileURL(folder.appendingPathComponent("index.html"), allowingReadAccessTo: folder)
        web = view
        window = w
    }

    /// Sends one message to the page: window.crush80.push(message). Dropped when the window is closed.
    func push(_ message: [String: Any]) {
        guard let web, JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.crush80 && window.crush80.push && window.crush80.push(\(json));", completionHandler: nil)
    }

    // MARK: page to agent

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        // Only the app's own page may ask for anything.
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
              let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else {
            replyHandler(nil, "That request could not be read.")
            return
        }
        handler(cmd, body) { result in
            switch result {
            case .success(let reply): replyHandler(reply, nil)
            case .failure(let refused): replyHandler(nil, refused.reason)
            }
        }
    }

    /// The page is one local file. Anything else (a link, a redirect, a remote frame) is not loaded.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let own = url?.isFileURL == true && UIWindow.folder.map { url!.path.hasPrefix($0.path + "/") } == true
        decisionHandler(own || url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    // MARK: window

    func windowDidBecomeKey(_ n: Notification) { frontChanged(true) }
    func windowDidResignKey(_ n: Notification) { frontChanged(false) }

    func windowWillClose(_ n: Notification) {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "crush80", contentWorld: .page)
        web?.removeFromSuperview()
        web = nil
        let closing = window
        window = nil
        DispatchQueue.main.async { _ = closing }  // let AppKit finish closing it before it is released
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
        frontChanged(false)
        closed()
    }

    @objc func closeWindow() { window?.performClose(nil) }

    /// While a macro is being recorded or played into the window, Cmd+W, Cmd+Q and Cmd+H typed as part of
    /// it must not close or hide the window.
    func setShortcuts(enabled: Bool) {
        guard window != nil, test == nil else { return }
        NSApp.mainMenu = enabled ? UIWindow.menu(target: self) : nil
    }

    /// Cmd+Q closes the window, it never quits the agent: the lock must outlive the window. Quit is in the
    /// menu bar icon. The Edit menu is what makes copy and paste work in the page's text fields.
    private static func menu(target: UIWindow) -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        for (title, key) in [("Close Crush80 Window", "q"), ("Close Window", "w")] {
            let item = NSMenuItem(title: title, action: #selector(closeWindow), keyEquivalent: key)
            item.target = target
            app.addItem(item)
        }
        app.addItem(NSMenuItem(title: "Hide Crush80", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let appItem = NSMenuItem(); appItem.submenu = app; main.addItem(appItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)
        return main
    }
}
