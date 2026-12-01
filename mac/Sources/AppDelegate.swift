import AppKit
import IOKit.hid
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = Settings()
    private let mouse = LogiMouse()
    private let watcher = EdgeWatcher()
    private var statusItem: NSStatusItem!
    private var awaySince: Date?
    private var permissionTimer: Timer?

    private var hasPermission: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        watcher.edge = settings.edge
        watcher.resistance = settings.resistance
        watcher.isActive = { [unowned self] in settings.enabled && mouse.isReady && mouse.currentHost != settings.targetHost }
        watcher.onTrigger = { [unowned self] in switchAway() }
        watcher.onAnyMove = { [unowned self] in noteMovement() }
        watcher.start()

        mouse.onChange = { [unowned self] in refreshIcon() }
        mouse.start()

        if !hasPermission {
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)   // shows the macOS prompt
            // While waiting for the user to grant it, check every 2s; relaunch once granted
            // (macOS only applies Input Monitoring to a freshly started process).
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [unowned self] _ in
                if hasPermission { relaunch() }
            }
        }
        enableLaunchAtLoginOnce()
        refreshIcon()
    }

    /// First run from /Applications: turn on Launch at login (can be turned off in the menu afterwards).
    private func enableLaunchAtLoginOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "loginConfigured"), Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        if (try? SMAppService.mainApp.register()) != nil { d.set(true, forKey: "loginConfigured") }
    }

    // MARK: - Switching

    private func switchAway() {
        guard mouse.switchTo(host: settings.targetHost) else { return }
        awaySince = Date()
        watcher.pause(for: 1.5)
    }

    /// The Mac only sees movement from the Lift while the Lift is connected here,
    /// so the first movement after switching away means it has come back.
    private func noteMovement() {
        if !mouse.isReady { mouse.reconnectIfNeeded() }   // throttled; the mouse may have just arrived
        guard let t = awaySince, Date().timeIntervalSince(t) > 0.7 else { return }
        awaySince = nil
        watcher.pause(for: 0.6)
        mouse.refreshHostInfo()
    }

    // MARK: - Status item

    @objc private func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            // Open the menu after this click has finished being handled. Opening it from inside
            // the button's own click handling left menu tracking sluggish (slow hover highlight).
            DispatchQueue.main.async { [self] in showMenu() }
        } else {
            toggleEnabled()
        }
    }

    private func showMenu() {
        guard let b = statusItem.button else { return }
        // The system-wide movement monitor competes with the menu for mouse events and made
        // hover highlighting lag, so it is off while the menu is open.
        watcher.stop()
        b.highlight(true)
        let below = NSPoint(x: 0, y: b.isFlipped ? b.bounds.maxY + 5 : -5)
        buildMenu().popUp(positioning: nil, at: below, in: b)
        b.highlight(false)
        watcher.start()
    }

    private func refreshIcon() {
        guard let b = statusItem?.button else { return }
        let problem = !hasPermission || !mouse.isReady
        if settings.enabled && problem {
            let img = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "FlowSwitch needs attention")
            img?.isTemplate = true
            b.image = img
        } else {
            b.image = MenuIcon.image(travelling: settings.enabled)
        }
        b.appearsDisabled = !settings.enabled
        b.toolTip = "FlowSwitch: \(settings.enabled ? "On" : "Off") — \(statusLine())\nClick to toggle · Right-click for options"
    }

    private func statusLine() -> String {
        if !hasPermission { return "Needs Input Monitoring permission" }
        if !mouse.isConnected { return "Mouse not connected to this Mac" }
        if !mouse.isReady { return "Connecting to \(mouse.name ?? "mouse")…" }
        return "\(mouse.name ?? "Mouse")\(mouse.viaReceiver ? " (USB receiver)" : "") · channel \(mouse.currentHost) of \(mouse.hostCount)"
    }

    // MARK: - Menu

    private func buildMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false

        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        m.addItem(status)
        if !hasPermission {
            m.addItem(item("Open Input Monitoring Settings…", #selector(openPrivacy)))
        }
        m.addItem(.separator())

        let toggle = item("Edge switching", #selector(toggleEnabled))
        toggle.state = settings.enabled ? .on : .off
        m.addItem(toggle)

        let now = item("Switch to channel \(settings.targetHost) now", #selector(switchNow))
        now.isEnabled = mouse.isReady && mouse.currentHost != settings.targetHost
        m.addItem(now)
        m.addItem(.separator())

        let hosts = NSMenu()
        for h in 1...max(mouse.hostCount, 3) {
            let title = "Channel \(h)" + (h == mouse.currentHost ? " (this Mac)" : "")
            let i = item(title, #selector(pickHost(_:)))
            i.tag = h
            i.state = h == settings.targetHost ? .on : .off
            i.isEnabled = h != mouse.currentHost
            hosts.addItem(i)
        }
        m.addItem(submenu("Send mouse to", hosts))

        let edges = NSMenu()
        for (n, e) in Edge.allCases.enumerated() {
            let i = item(e.title, #selector(pickEdge(_:)))
            i.tag = n
            i.state = e == settings.edge ? .on : .off
            edges.addItem(i)
        }
        m.addItem(submenu("Screen edge", edges))

        let res = NSMenu()
        for (n, r) in Resistance.allCases.enumerated() {
            let i = item(r.title, #selector(pickResistance(_:)))
            i.tag = n
            i.state = r == settings.resistance ? .on : .off
            res.addItem(i)
        }
        m.addItem(submenu("Edge resistance", res))

        let login = item("Launch at login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)

        m.addItem(.separator())
        let version = NSMenuItem(title: "FlowSwitch \(Updater.currentVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        m.addItem(version)
        let update = item(checkingForUpdates ? "Checking for updates…" : "Check for updates…", #selector(checkForUpdates))
        update.isEnabled = !checkingForUpdates
        m.addItem(update)
        m.addItem(NSMenuItem(title: "Quit FlowSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return m
    }

    // MARK: - Updates (network is used only from here, and only when clicked)

    private var checkingForUpdates = false

    @objc private func checkForUpdates() {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        Task { @MainActor in
            defer { checkingForUpdates = false }
            do {
                let release = try await Updater.fetchLatest()
                let current = Updater.currentVersion
                guard Updater.isNewer(release.version, than: current) else {
                    showAlert("You're up to date", "FlowSwitch \(current) is the latest version.")
                    return
                }
                let a = NSAlert()
                a.messageText = "FlowSwitch \(release.version) is available"
                var notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if notes.count > 1500 { notes = String(notes.prefix(1500)) + "…" }
                a.informativeText = "You have \(current).\n\n\(notes)"
                a.addButton(withTitle: "Install and Restart")
                a.addButton(withTitle: "Not Now")
                a.addButton(withTitle: "View on GitHub")
                NSApp.activate(ignoringOtherApps: true)
                switch a.runModal() {
                case .alertFirstButtonReturn:
                    let staged = try await Updater.prepare(release)
                    try Updater.install(staged)
                    Updater.relaunch()
                case .alertThirdButtonReturn:
                    NSWorkspace.shared.open(release.page)
                default:
                    break
                }
            } catch {
                showAlert("Update failed", error.localizedDescription)
            }
        }
    }

    private func showAlert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.autoenablesItems = false
        i.submenu = menu
        return i
    }

    // MARK: - Actions

    @objc private func toggleEnabled() {
        settings.enabled.toggle()
        refreshIcon()
    }

    @objc private func switchNow() { switchAway() }

    @objc private func pickHost(_ sender: NSMenuItem) {
        settings.targetHost = sender.tag
        refreshIcon()
    }

    @objc private func pickEdge(_ sender: NSMenuItem) {
        settings.edge = Edge.allCases[sender.tag]
        watcher.edge = settings.edge
    }

    @objc private func pickResistance(_ sender: NSMenuItem) {
        settings.resistance = Resistance.allCases[sender.tag]
        watcher.resistance = settings.resistance
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change Launch at login"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    @objc private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    private func relaunch() {
        permissionTimer?.invalidate()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
