import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    /// The menu, shown on a right-click on Mochi (a left-click opens the island).
    private var statusMenu: NSMenu?
    /// Keeps the menu bar item in step with the placement (Mochi inside it ↔ the static icon).
    private var placementWatch: AnyCancellable?
    private(set) var islandController: IslandWindowController?
    private var demoMenuItem: NSMenuItem?
    #if !APPSTORE
    /// "Update Coucou to 0.6.0…", shown only when a new version is out.
    private var updateMenuItem: NSMenuItem?
    private var updateMenuSeparator: NSMenuItem?
    /// The menu bar Mochi turns blue while a new version waits (MacUpdater.hintActive).
    private var updateHintWatch: AnyCancellable?
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        #if !APPSTORE
        NoteTaker.shared.shutdown()
        // A dictation still listening never leaves the Mac muted.
        SystemMute.shared.releaseNow()
        // The GOWA gateway Coucou started never outlives it.
        WhatsAppGOWAProcess.shared.stopNow()
        #endif
        DemoEngine.shared.stop()
        HotKeyCenter.shared.unregisterAll()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ignore SIGPIPE — prevents crash when nb-hook closes socket before we write response
        signal(SIGPIPE, SIG_IGN)
        #if !APPSTORE
        // Before anything writes its settings: a first launch (the onboarding)? Then: did Coucou
        // just update itself? (What's new, once.)
        OnboardingCenter.shared.noteLaunch()
        WhatsNewCenter.shared.noteLaunch()
        #endif
        // Warm up Keychain cache on main thread BEFORE any poller or view touches it
        _ = KeychainStore.shared
        #if APPSTORE
        NSApp.setActivationPolicy(.accessory)
        #else
        // In the Dock like a regular app (Coucou → Settings → Flow), or only in the menu bar.
        NSApp.setActivationPolicy(FlowHubController.showInDock ? .regular : .accessory)
        #endif
        setupMenuBarItem()
        setupIsland()
        MachineVitals.shared.start()
        #if !APPSTORE
        // A first launch: the onboarding, after Mochi's greeting in the notch (it opens Coucou at the end).
        OnboardingCenter.shared.showAfterGreeting()
        // Opened by hand (Finder, Dock, Spotlight): the Coucou window shows. Not at login.
        if FlowHubController.openAtLaunch && !FlowHubController.launchedAtLogin() && !OnboardingCenter.shared.showAtLaunch {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                FlowHubController.shared.show()
            }
        }
        #endif
        #if DEBUG
        let debugMenu = NSMenu(title: "Debug")
        debugMenu.addItem(NSMenuItem(title: "Render recap image", action: #selector(renderRecapImage), keyEquivalent: ""))
        let debugMenuItem = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        debugMenuItem.submenu = debugMenu
        NSApp.mainMenu?.addItem(debugMenuItem)
        #endif
        #if PHONE_LINK
        CloudProbe.shared.startIfEnabled()
        #endif
        #if !APPSTORE
        // Coucou for Android (off unless the user turned it on in Settings)
        AndroidLinkService.shared.startIfEnabled()
        // Botan, the little screen with a button (off unless the user turned it on in Settings)
        BotanLinkService.shared.startIfEnabled()
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if APPSTORE
        openIsland()
        #else
        // A click on the Dock icon: the Coucou window.
        FlowHubController.shared.show()
        #endif
        return true
    }

    #if !APPSTORE
    /// Right-click on the Dock icon.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add(String(localized: "hub.page.dictation"), #selector(openFlowHub))
        add(String(localized: "hub.page.notes"), #selector(openNotes))
        add(NoteTaker.shared.isRecording ? String(localized: "notes.stop") : String(localized: "hub.record-call"),
            #selector(toggleCallRecording))
        menu.addItem(.separator())
        add(String(localized: "Open Coucou"), #selector(openIsland))
        add(NSLocalizedString("Settings…", comment: ""), #selector(openSettings))
        return menu
    }

    @objc private func openNotes() {
        FlowHubController.shared.show(.notes)
    }

    @objc private func toggleCallRecording() {
        let taker = NoteTaker.shared
        if taker.isRecording {
            taker.stop()
        } else {
            FlowHubController.shared.show(.notes)
            Task { await taker.start() }
        }
    }
    #endif

    // MARK: - Menu bar

    private func setupMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else {
            // Seen on some systems when the item is created before the bar is ready: retry
            // once on the next tick instead of staying invisible for the whole session.
            appendAppLog("nb.log", "[MenuBar] status item button is nil, retry in 1 s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.statusItem?.button == nil else { return }
                    NSStatusBar.system.removeStatusItem(self.statusItem!)
                    self.setupMenuBarItem()
                }
            }
            return
        }
        appendAppLog("nb.log", "[MenuBar] item created, button ok")
        button.image = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Coucou")
        button.image?.size = NSSize(width: 24, height: 18)
        button.image?.accessibilityDescription = "Coucou"
        button.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self
        #if !APPSTORE
        // A new version: the first line of the menu, shown only when one is out.
        let updateItem = NSMenuItem(title: "", action: #selector(openUpdate), keyEquivalent: "")
        updateItem.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
        updateItem.isHidden = true
        updateMenuItem = updateItem
        menu.addItem(updateItem)
        let updateSeparator = NSMenuItem.separator()
        updateSeparator.isHidden = true
        updateMenuSeparator = updateSeparator
        menu.addItem(updateSeparator)
        #endif
        let demoItem = NSMenuItem(title: NSLocalizedString("Demo mode", comment: ""), action: #selector(toggleDemoMode), keyEquivalent: "")
        demoMenuItem = demoItem
        menu.addItem(demoItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Open Coucou", comment: ""), action: #selector(openIsland), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Weekly recap", comment: ""), action: #selector(openWeeklyRecap), keyEquivalent: "")
        #if !APPSTORE
        menu.addItem(withTitle: String(localized: "hub.menu"), action: #selector(openFlowHub), keyEquivalent: "")
        #endif
        menu.addItem(withTitle: NSLocalizedString("Settings…", comment: ""), action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Quit", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        statusItem?.menu = nil
        statusMenu = menu
        // A click: the island opens under Mochi (left), the menu shows (right). The system
        // reserves the item a real slot in the bar, so the icons shift around him.
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        syncMenuBarMochi()
        // A health check: on some launches (the bar hidden — a fullscreen space, the screen
        // asleep) the item's window comes up with zero height and never wakes: the item then
        // renders nothing and takes no room. Recreate the item a few times if it stays flat.
        if menuBarFixTicks.isEmpty { menuBarFixTicks = [2, 6, 12, 20, 30, 45] }
        scheduleMenuBarFixCheck()
        placementWatch = AppState.shared.$islandPlacement
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.syncMenuBarMochi() }
            }

        #if !APPSTORE
        updateHintWatch = MacUpdater.shared.$hintActive
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] on in
                MainActor.assumeIsolated { self?.setMenuBarUpdateHint(on) }
            }
        #endif
    }

    /// In the menu bar placement Mochi lives INSIDE this item — the system reserves him a real
    /// slot, so the other icons shift around him and the usual ⌘-drag sorts them. Everywhere
    /// else the item is the usual static icon.
    private func syncMenuBarMochi() {
        guard let statusItem, let button = statusItem.button else {
            appendAppLog("nb.log", "[MenuBar] sync skipped: item or button nil (placement \(AppState.shared.islandPlacement.rawValue))")
            return
        }
        if AppState.shared.islandPlacement == .menuBar {
            let side = NSStatusBar.system.thickness + 4
            if statusItem.length != side { statusItem.length = side }
            button.image = nil
            if !(button.subviews.first is MochiStatusBarHostView) {
                button.subviews.forEach { $0.removeFromSuperview() }
                let host = MochiStatusBarHostView(rootView: MochiStatusBarView(state: AppState.shared))
                host.frame = NSRect(x: 0, y: 0, width: side, height: NSStatusBar.system.thickness)
                host.autoresizingMask = [.width, .height]
                button.addSubview(host)
                appendAppLog("nb.log", "[MenuBar] Mochi hosted in the item (\(Int(side))×\(Int(NSStatusBar.system.thickness)), subviews \(button.subviews.count), window \(button.window?.frame ?? .zero))")
            }
        } else {
            appendAppLog("nb.log", "[MenuBar] static icon (placement \(AppState.shared.islandPlacement.rawValue))")
            if button.subviews.first is MochiStatusBarHostView {
                button.subviews.forEach { $0.removeFromSuperview() }
            }
            if statusItem.length != NSStatusItem.variableLength {
                statusItem.length = NSStatusItem.variableLength
            }
            if button.image == nil {
                let icon = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Coucou")
                icon?.size = NSSize(width: 24, height: 18)
                icon?.isTemplate = true
                icon?.accessibilityDescription = "Coucou"
                button.image = icon
            }
        }
    }

    @objc private func statusItemClicked() {
        guard let statusItem else { return }
        if statusItem.menu != nil { return }   // the synthetic click while the menu shows
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp, let statusMenu {
            statusItem.menu = statusMenu
            statusItem.button?.performClick(nil)
            DispatchQueue.main.async { statusItem.menu = nil }
        } else {
            islandController?.toggleFromStatusBar()
        }
    }

    /// The right edge of the item Mochi lives in, when the system exposes it as a window (the
    /// open island drops under it). nil on systems that draw the bar themselves; the saved
    /// inset anchors the island then.
    var statusItemAnchorX: CGFloat? { statusItem?.button?.window?.frame.maxX }

    /// Remaining health-check moments (seconds after the item was installed): a flat item
    /// (window of zero height) is recreated at each of them until it stands up.
    private var menuBarFixTicks: [Double] = []

    private func scheduleMenuBarFixCheck() {
        guard let delay = menuBarFixTicks.first else { return }
        menuBarFixTicks.removeFirst()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.menuBarHealthCheck() }
        }
    }

    private func menuBarHealthCheck() {
        guard let item = statusItem, let button = item.button else { return }
        let frame = button.window?.frame
        let flat = frame == nil || frame?.height == 0 || frame?.width == 0
        appendAppLog("nb.log", "[MenuBar] check: window \(frame.map { "\($0.origin.x),\($0.origin.y) \($0.size.width)x\($0.size.height)" } ?? "nil"), length \(item.length)\(flat ? " — FLAT, recreating" : "")")
        guard flat, let old = statusItem else { return }
        NSStatusBar.system.removeStatusItem(old)
        setupMenuBarItem()
    }

    #if !APPSTORE
    /// Blue Mochi in the menu bar while a new Coucou waits, like the one in the notch; the usual
    /// template icon (black or white with the menu bar) otherwise. Skipped while the live Mochi
    /// sits in the item (menu bar placement): he turns blue on his own through his state.
    private func setMenuBarUpdateHint(_ on: Bool) {
        guard let button = statusItem?.button else { return }
        guard !(button.subviews.first is MochiStatusBarHostView) else { return }
        let size = NSSize(width: 24, height: 18)
        guard on, let base = NSImage(named: "MenuBarIcon"),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            let icon = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Coucou")
            icon?.size = size
            icon?.isTemplate = true
            icon?.accessibilityDescription = "Coucou"
            button.image = icon
            return
        }
        rep.size = size
        let rect = NSRect(origin: .zero, size: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        base.draw(in: rect)
        NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1).set()   // #3B82F6, Mochi's update blue
        rect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        let blue = NSImage(size: size)
        blue.addRepresentation(rep)
        blue.isTemplate = false
        blue.accessibilityDescription = "Coucou"
        button.image = blue
    }
    #endif

    // MARK: - Actions

    @objc private func toggleDemoMode() {
        if DemoEngine.shared.isActive { DemoEngine.shared.stop() }
        else { DemoEngine.shared.start() }
    }

    /// Also sent from the menu bar pill's right-click menu (the placement hides this icon).
    @objc func openIsland() {
        islandController?.fsm.openedExternally()
        islandController?.expand(to: .overview)
    }

    @objc private func openWeeklyRecap() {
        islandController?.expand(to: .recap)
    }

    #if !APPSTORE
    @objc private func openUpdate() {
        MacUpdater.shared.show()
    }

    @objc private func openFlowHub() {
        if AppState.shared.mode == .expanded { islandController?.collapse() }
        FlowHubController.shared.show(.dictation)
    }
    #endif

    private var settingsWindow: NSWindow?

    @objc private func openSettingsFromNotification(_ notification: Notification) {
        if let section = notification.object as? String {
            UserDefaults.standard.set(section, forKey: "settingsSection")
        }
        openSettings()
    }

    @objc func openSettings() {
        // The island floats above every window; fold it away so it can't cover Settings.
        if AppState.shared.mode == .expanded { islandController?.collapse() }
        #if !APPSTORE
        // Everything in one place: Settings are the notch's pages of the Coucou window.
        let section = UserDefaults.standard.string(forKey: "settingsSection") ?? "general"
        FlowHubController.shared.show(HubPage.forSettings(section))
        #else

        if let w = settingsWindow, w.isVisible {
            placeBelowIsland(w)
            w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = String(localized: "settings.window.title")
        let host = NSHostingView(rootView: SettingsView())
        host.sizingOptions = [.minSize]
        win.contentView = host
        win.contentMinSize = NSSize(width: 640, height: 420)
        win.isReleasedWhenClosed = false
        placeBelowIsland(win)
        settingsWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        #endif
    }

    /// Centres the window horizontally and keeps its title bar clear of the island panel
    /// (320 pt tall at the top of the island screen), shrinking it to fit if needed.
    private func placeBelowIsland(_ win: NSWindow) {
        let screen = IslandWindowController.islandScreen()
        let visible = screen.visibleFrame
        let islandBottom = screen.frame.maxY - 320 - 12   // island panel height + margin
        let top = min(visible.maxY, islandBottom)
        var frame = win.frame
        frame.size.height = min(frame.height, max(top - visible.minY - 12, win.minSize.height))
        frame.origin.x = visible.midX - frame.width / 2
        frame.origin.y = max(visible.minY + 12, top - frame.height)
        win.setFrame(frame, display: true)
    }

    // MARK: - Debug helpers

    #if DEBUG
    @objc func renderRecapImage() {
        let summary = RecapStore.shared.weeklySummary() ?? WeeklySummary(
            weekStart: Date(), weekEnd: Date(),
            totalMinutes: 300, sessionCount: 6,
            filesChanged: 31, linesAdded: 1217, linesRemoved: 312,
            commandsRun: 54, questionsAnswered: 11,
            permissionsAllowed: 4, permissionsDenied: 1,
            topAgent: "Claude Code", topProject: "coucou",
            busiestDay: "Friday", longestSessionMinutes: 300
        )
        let view = RecapShareImageView(summary: summary, hideProjects: false)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: 1080, height: 1920)
        renderer.scale = 1
        guard let cg = renderer.cgImage else { return }
        let img = NSImage(cgImage: cg, size: NSSize(width: 1080, height: 1920))
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/coucou-recap-debug.png")
        if let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
            NSWorkspace.shared.open(url)
        }
    }
    #endif

    // MARK: - Weekly recap trigger

    /// On Monday ≥ 8 am, show the recap card once (if there is activity to display).
    /// Called from greetComplete, SessionStart/UserPromptSubmit hooks, and on wake.
    func checkMondayRecap() {
        let cal = Calendar(identifier: .iso8601)
        let now = Date()
        // weekday in ISO 8601 calendar: 2 = Monday
        guard cal.component(.weekday, from: now) == 2,
              cal.component(.hour,    from: now) >= 8 else { return }
        // Don't interrupt a pending approval or question
        let s = AppState.shared
        guard s.pendingApproval == nil, s.pendingQuestion == nil else { return }
        let weekYear = cal.component(.yearForWeekOfYear, from: now)
        let weekNum  = cal.component(.weekOfYear,        from: now)
        let weekKey  = weekYear * 100 + weekNum
        let lastShown = UserDefaults.standard.integer(forKey: "recapLastShownWeek")
        guard weekKey != lastShown else { return }
        guard RecapStore.shared.weeklySummary() != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            let s = AppState.shared
            guard s.pendingApproval == nil, s.pendingQuestion == nil else { return }
            self?.islandController?.expand(to: .recap)
            UserDefaults.standard.set(weekKey, forKey: "recapLastShownWeek")
        }
    }

    // MARK: - Island setup

    private func setupIsland() {
        islandController = IslandWindowController()
        islandController?.showWindow(nil)
        islandController?.fsm.launch()
        HookServer.shared.start()
        #if !APPSTORE
        _ = VoiceEngine.shared  // registers system observers; starts mic only if the user enabled voice
        FlowDictation.shared.start()  // watches the dictation key only if Flow dictation is on
        #endif
        N8nPoller.shared.start()
        VercelPoller.shared.start()
        ResendPoller.shared.start()
        GithubPoller.shared.start()
        StripePoller.shared.start()
        CalcomPoller.shared.start()
        NotionPoller.shared.start()
        NotificationCenter.default.addObserver(self, selector: #selector(openSettingsFromNotification(_:)),
                                               name: .openFullSettings, object: nil)
        // After the greeting ends, fly Mochi back to the desktop if it was there at last quit
        NotificationCenter.default.addObserver(forName: .greetComplete, object: nil, queue: .main) { [weak self] _ in
            DesktopMochiController.shared.launchFlyIfNeeded()
            self?.checkMondayRecap()
        }
        // Check for Monday recap on wake and when a new session/prompt arrives
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.checkMondayRecap()
        }
        NotificationCenter.default.addObserver(forName: .checkMondayRecap, object: nil, queue: .main) { [weak self] _ in
            self?.checkMondayRecap()
        }
        #if !APPSTORE
        _ = MusicController.shared
        _ = SpotifyController.shared
        MailController.shared.start()
        WhatsAppController.shared.start()
        MacUpdater.shared.start()
        ClaudeDesktopChatWatcher.shared.start()
        MochiCenter.shared.start()
        #endif
        CryptoController.shared.start()
        CoucoudoroController.shared.start()
        PortfolioController.shared.start()
    }
}

// MARK: - NSMenuDelegate

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        demoMenuItem?.title = DemoEngine.shared.isActive
            ? NSLocalizedString("demo.stop", comment: "")
            : NSLocalizedString("Demo mode", comment: "")
        #if !APPSTORE
        if let r = MacUpdater.shared.latest, MacUpdate.isNewer(r.version, than: MacUpdater.currentVersion) {
            updateMenuItem?.title = String(format: String(localized: "update.menu %@"), r.version)
            updateMenuItem?.isHidden = false
            updateMenuSeparator?.isHidden = false
        } else {
            updateMenuItem?.isHidden = true
            updateMenuSeparator?.isHidden = true
        }
        #endif
    }
}

// MARK: - Live Mochi in the menu bar item

/// The live Mochi inside the menu bar item (IslandPlacement.menuBar): the same canvas the
/// notch draws — his eyes follow the cursor, his state colours him, an agent's badge shows.
/// Drawn straight on the bar, like a template icon; best on a dark bar (Mochi is cream).
struct MochiStatusBarView: View {
    @ObservedObject var state: AppState

    var body: some View {
        // Fixed canvas (a GeometryReader once collapsed to zero inside the status button):
        // the bot takes the middle of the bar's height, like a menu bar icon.
        BotCanvasView(state: state, particleOverhang: 0, paused: state.mochiOnDesktop)
            .frame(width: 32, height: 32)
            .frame(height: NSStatusBar.system.thickness, alignment: .center)
            .clipped()
    }
}

/// The AppKit host the status item's button keeps; rebuilt only when the placement changes.
final class MochiStatusBarHostView: NSHostingView<MochiStatusBarView> {}
