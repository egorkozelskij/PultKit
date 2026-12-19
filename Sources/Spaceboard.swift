import AppKit
import ApplicationServices
import Carbon
import ServiceManagement
import SwiftUI

@MainActor
final class Palette: NSPanel {
    weak var controller: Spaceboard?
    private var zoomedDuringPinch = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, controller?.handlePaletteKey(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        controller?.captureSpaceShortcut(event) == true || super.performKeyEquivalent(with: event)
    }

    @objc func handleMagnification(_ gesture: NSMagnificationGestureRecognizer) {
        if gesture.state == .began { zoomedDuringPinch = false }
        guard gesture.state == .began || gesture.state == .changed || gesture.state == .ended,
              !zoomedDuringPinch, abs(gesture.magnification) >= 0.06 else { return }
        zoomedDuringPinch = true
        controller?.stepGridZoom(by: gesture.magnification > 0 ? 1 : -1)
    }
}

@MainActor
final class SettingsWindow: NSWindow {
    weak var board: Board?
    var refreshSettings: (() -> Void)?

    override func becomeKey() {
        super.becomeKey()
        refreshSettings?()
    }

    override func sendEvent(_ event: NSEvent) {
        if !captureBoardShortcut(event) { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if captureBoardShortcut(event) { return true }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers == "m" {
            performMiniaturize(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func captureBoardShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let board, board.recordingBoardShortcut else { return false }
        if event.keyCode == 53 {
            board.cancelBoardShortcutRecording()
        } else if !event.isARepeat {
            board.setBoardShortcut(code: event.keyCode,
                                   flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)),
                                   characters: event.charactersIgnoringModifiers ?? "")
        }
        return true
    }

    override func resignKey() {
        board?.cancelBoardShortcutRecording()
        super.resignKey()
    }
}

@main
@MainActor
final class Spaceboard: NSObject, NSApplicationDelegate {
    private let board = Board()
    private let trackpad = TrackpadSwipe()
    private var palette: Palette?
    private var settingsWindow: SettingsWindow?
    private var statusItem: NSStatusItem?
    private var externalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var lastSpace: String?
    private var activeSpace: String?
    private var recentFocus: [AppFocus] = []
    private var quickReturn: AppFocus?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var windowObserver: AXObserver?
    private var observedPID: pid_t?
    private var commandSession = false
    private var commandPaletteShown = false
    private var paletteTimer: Timer?
    private var switchInProgress = false
    private var pendingShortcut: Shortcut?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var lastReservedScroll: ContinuousClock.Instant?
    private var permissionTimer: Timer?
    private var commandReleaseTimer: Timer?
    private var tabIsDown = false
    private var controlTabIsDown = false
    private var recordedKeysDown: Set<UInt16> = []
    private var repeatTimer: Timer?

    static func main() {
        if CommandLine.arguments.contains("--list-spaces") {
            let entries = Spaces().snapshot()
            for item in entries {
                print("\(item.displayName)\t\(item.ordinal)\t\(item.current ? "*" : "-")\t\(item.name)")
            }
            return
        }

        let application = NSApplication.shared
        if let index = CommandLine.arguments.firstIndex(of: "--render-demo"),
           CommandLine.arguments.indices.contains(index + 1) {
            do {
                try DemoArtwork.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]),
                                       arguments: Array(CommandLine.arguments.dropFirst(index + 2)))
            } catch {
                FileHandle.standardError.write(Data("Could not render demo: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            return
        }
        let handler = Spaceboard()
        application.setActivationPolicy(.accessory)
        application.delegate = handler
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchEvent = NSAppleEventManager.shared().currentAppleEvent
        let openedDirectly = launchEvent == nil || (launchEvent?.eventID == kAEOpenApplication &&
            launchEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "square.grid.3x3", accessibilityDescription: "Spaceboard")
            button.image?.isTemplate = true
            button.toolTip = "Spaceboard"
        }
        let defaults = UserDefaults.standard
        let firstLaunch = !defaults.bool(forKey: "hasLaunched")
        if firstLaunch {
            defaults.set(true, forKey: "hasLaunched")
            if SMAppService.mainApp.status == .notRegistered { setLogin(true) }
        }
        refreshLogin()
        configureStatusMenu()
        workspaceObservers = [NSWorkspace.didActivateApplicationNotification,
                              NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated {
                    guard let self else { return }
                    if name != NSWorkspace.activeSpaceDidChangeNotification { self.refreshAccess() }
                    self.refreshHistory()
                    if name == NSWorkspace.activeSpaceDidChangeNotification, self.palette?.isVisible != true {
                        self.refreshThumbnails()
                    }
                    if name == NSWorkspace.didWakeNotification { self.trackpad?.refreshDevices() }
                }
            }
        }
        refreshAccess()
        refreshHistory()
        refreshTrackpad()
        refreshThumbnails()
        if openedDirectly { openSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "spaceboard" {
            switch url.host {
            case "settings": openSettings()
            case "show" where board.gestureEnabled: show()
            case "hide" where board.gestureEnabled: hide()
            default: break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        commandReleaseTimer?.invalidate()
        repeatTimer?.invalidate()
        paletteTimer?.invalidate()
        trackpad?.stop()
        board.previews.clear()
        stopOutsideClickMonitoring()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        stopObservingWindow()
        stopTap()
    }

    private func refreshAccess() {
        let permission = board.system.hasAccess
        if permission != board.authorized {
            board.authorized = permission
            if !permission {
                stopTap()
                stopObservingWindow()
                if commandSession { hide() }
            }
        }
        if permission && eventTap == nil { startTap() }
    }

    private func waitForKeyboardPermission() {
        permissionTimer?.invalidate()
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let wasAvailable = self.board.keyboardAvailable
                self.refreshAccess()
                if !wasAvailable, self.board.keyboardAvailable { self.refreshHistory() }
                if self.board.keyboardAvailable || ProcessInfo.processInfo.systemUptime >= deadline {
                    self.permissionTimer?.invalidate()
                    self.permissionTimer = nil
                }
            }
        }
        timer.tolerance = 0.3
        permissionTimer = timer
    }

    private func refreshTrackpad() {
        guard board.gestureEnabled, let trackpad else {
            lastReservedScroll = nil
            trackpad?.stop()
            return
        }
        trackpad.start { [weak self] direction in
            Task { @MainActor in
                guard let self, self.board.gestureEnabled else { return }
                switch direction {
                case .up where self.palette?.isVisible != true: self.show()
                case .down where self.palette?.isVisible == true: self.hide()
                default: break
                }
            }
        } onAvailability: { [weak self] available in
            guard let self, self.board.trackpadAvailable != available else { return }
            self.board.trackpadAvailable = available
        }
    }

    private func refreshThumbnails(includesHiddenWindows: Bool = false) {
        guard board.thumbnailsEnabled else { board.previews.clear(); return }
        let cards = board.matches.map(\.space)
        board.previews.refresh(using: board.system, cards: cards, includesHiddenWindows: includesHiddenWindows)
    }

    private func refreshHistory() {
        guard palette?.isVisible != true, !switchInProgress else { return }
        let list = board.system.snapshot()
        if let id = board.system.activeID(in: list), id != activeSpace {
            lastSpace = activeSpace
            activeSpace = id
        }
        guard board.authorized, let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular else { return }
        observeWindow(of: app)
        let window = board.system.focusedWindow(of: app)
        // Some apps briefly report no window while activating or changing Spaces.
        if window == nil, recentFocus.first?.app.processIdentifier == app.processIdentifier,
           recentFocus.first?.window != nil { return }
        let focus = AppFocus(app: app, window: window, spaceID: activeSpace)
        let spaceID = board.system.space(of: focus, in: list)?.id ?? activeSpace
        remember(AppFocus(app: app, window: window, spaceID: spaceID, windowID: board.system.windowID(for: focus)))
    }

    private func remember(_ focus: AppFocus) {
        if let first = recentFocus.first, first.matches(focus), first.spaceID == focus.spaceID { return }
        recentFocus.removeAll { $0.app.isTerminated || $0.matches(focus) }
        recentFocus.insert(focus, at: 0)
        if recentFocus.count > 64 { recentFocus.removeLast() }
    }

    private func observeWindow(of app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard observedPID != pid else { return }
        stopObservingWindow()
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let controller = Unmanaged<Spaceboard>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { controller.refreshHistory() }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.1)
        guard AXObserverAddNotification(observer, root, kAXFocusedWindowChangedNotification as CFString,
                                        Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        windowObserver = observer
        observedPID = pid
    }

    private func stopObservingWindow() {
        if let windowObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(windowObserver), .commonModes)
        }
        windowObserver = nil
        observedPID = nil
    }

    private func recentAppTarget() -> AppFocus? {
        board.system.recentAppTarget(from: recentFocus,
                                     frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                     activeID: activeSpace, in: board.system.snapshot())
    }

    @objc private func openPalette() { show() }

    func stepGridZoom(by offset: Int) { board.stepZoom(by: offset) }

    @objc private func openAccess() {
        board.system.requestAccess()
        waitForKeyboardPermission()
    }

    private func setKeyboard(_ enabled: Bool) {
        board.keyboardEnabled = enabled
        if enabled { requestKeyboardAccess() }
        else if commandSession { hide() }
    }

    private func requestKeyboardAccess() {
        refreshAccess()
        if !board.authorized {
            openAccess()
        } else if eventTap == nil {
            _ = CGRequestListenEventAccess()
            waitForKeyboardPermission()
        }
    }

    private func setLogin(_ enabled: Bool) {
        board.loginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            if !enabled || SMAppService.mainApp.status != .requiresApproval {
                board.loginError = localized("macOS could not update the login item.")
            }
        }
        refreshLogin()
    }

    private func refreshLogin() {
        let status = SMAppService.mainApp.status
        if board.loginStatus != status { board.loginStatus = status }
    }

    @objc private func openSettings() {
        hide()
        if settingsWindow == nil {
            let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 430),
                                        styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                        backing: .buffered, defer: false)
            window.title = localized("Spaceboard Settings")
            window.board = board
            window.refreshSettings = { [weak self] in
                self?.refreshLogin()
                self?.refreshAccess()
                self?.board.previews.updatePermission()
            }
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(
                board: board,
                previews: board.previews,
                setKeyboard: { [weak self] enabled in self?.setKeyboard(enabled) },
                setLogin: { [weak self] enabled in self?.setLogin(enabled) },
                requestControlAccess: { [weak self] in self?.openAccess() },
                requestKeyboardAccess: { [weak self] in self?.requestKeyboardAccess() },
                updateGestures: { [weak self] in self?.refreshTrackpad() },
                updateThumbnails: { [weak self] in self?.refreshThumbnails() }
            ))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.refreshSettings?()
    }

    private func configureStatusMenu() {
        let menu = NSMenu()
        let show = NSMenuItem(title: localized("Open board"), action: #selector(openPalette), keyEquivalent: "")
        let settings = NSMenuItem(title: localized("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        let quit = NSMenuItem(title: localized("Quit Spaceboard"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        show.target = self
        settings.target = self
        quit.target = NSApp
        for (item, symbol) in [(show, "square.grid.3x3"), (settings, "gearshape"),
                               (quit, "rectangle.portrait.and.arrow.right")] {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.image?.isTemplate = true
            menu.addItem(item)
        }
        statusItem?.menu = menu
    }

    private func show() {
        guard !switchInProgress else { return }
        refreshAccess()
        if palette?.isVisible != true {
            board.query = ""
            board.editing = false
            board.recording = nil
            board.selected = nil
        }
        board.refresh(recentWindows: recentFocus.compactMap(\.windowID))
        if palette == nil {
            let panel = Palette(contentRect: NSRect(x: 0, y: 0, width: 900, height: 480),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.controller = self
            panel.title = "Spaceboard"
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let content = NSHostingView(rootView: BoardView(
                board: board, previews: board.previews,
                choose: { [weak self] id in self?.choose(id, allowsMissionControl: true) },
                close: { [weak self] in self?.hide() },
                enableKeyboard: { [weak self] in self?.setKeyboard(true) },
                openSettings: { [weak self] in self?.openSettings() },
                updatePanelLayout: { [weak self] refreshPreviews in
                    self?.updatePanelLayout(refreshPreviews: refreshPreviews)
                },
                moveToDisplay: { [weak self] id, display in self?.moveToDisplay(id, display: display) },
                droppedOutsideBoard: { [weak self] id in self?.droppedOutsideBoard(id) }
            ))
            content.sizingOptions = []
            let glass = NSVisualEffectView()
            glass.blendingMode = .behindWindow
            glass.material = .hudWindow
            glass.state = .active
            glass.wantsLayer = true
            glass.layer?.cornerRadius = 19
            glass.layer?.cornerCurve = .continuous
            glass.layer?.masksToBounds = true
            glass.layer?.borderWidth = 0.75
            glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.17).cgColor
            glass.addGestureRecognizer(NSMagnificationGestureRecognizer(target: panel,
                action: #selector(Palette.handleMagnification(_:))))
            content.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                content.topAnchor.constraint(equalTo: glass.topAnchor),
                content.bottomAnchor.constraint(equalTo: glass.bottomAnchor)
            ])
            panel.contentView = glass
            palette = panel
        }

        let pointer = NSEvent.mouseLocation
        let display = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        if let display { resizePalette(on: display) }
        palette?.makeKeyAndOrderFront(nil)
        palette?.orderFrontRegardless()
        startOutsideClickMonitoring()
        refreshThumbnails(includesHiddenWindows: true)
    }

    private func updatePanelLayout(refreshPreviews: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let palette = self.palette, palette.isVisible, let screen = palette.screen else { return }
            self.resizePalette(on: screen)
            if refreshPreviews { self.refreshThumbnails(includesHiddenWindows: true) }
        }
    }

    private func resizePalette(on screen: NSScreen) {
        let frame = screen.visibleFrame
        let width = min(frame.width - 32, 1040)
        let hasStrip = board.editing || !board.openCards.isEmpty
        let stripHeight: CGFloat = hasStrip ? (board.openCardsCollapsed ? 32 : board.cardHeight + 58) : 0
        let desiredHeight = CGFloat(board.rows) * (board.cardHeight + board.gridSpacing) + 128 + stripHeight
        let height = min(frame.height - 44, max(430, min(780, desiredHeight)))
        palette?.setFrame(NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                                 width: width, height: height), display: true)
    }

    private func startOutsideClickMonitoring() {
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if externalClickMonitor == nil {
            externalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissOutsideClick() }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
                self?.dismissOutsideClick()
                return event
            }
        }
    }

    private func dismissOutsideClick() {
        guard let palette, palette.isVisible, !palette.frame.contains(NSEvent.mouseLocation) else { return }
        hide()
    }

    private func stopOutsideClickMonitoring() {
        if let externalClickMonitor { NSEvent.removeMonitor(externalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        externalClickMonitor = nil
        localClickMonitor = nil
    }

    private func hide() {
        if palette?.isVisible == true { board.previews.cancelCapture() }
        commandSession = false
        commandReleaseTimer?.invalidate()
        commandReleaseTimer = nil
        commandPaletteShown = false
        paletteTimer?.invalidate()
        paletteTimer = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
        quickReturn = nil
        board.recording = nil
        stopOutsideClickMonitoring()
        palette?.orderOut(nil)
    }

    private func droppedOutsideBoard(_ id: String) {
        let pointer = NSEvent.mouseLocation
        guard palette?.frame.contains(pointer) == false, let target = board.system.display(at: pointer) else { return }
        moveToDisplay(id, display: target)
    }

    private func moveToDisplay(_ id: String, display: String) {
        guard !switchInProgress, let space = board.spaces.first(where: { $0.id == id }),
              space.windowTarget == nil, space.displayID != display else { return }
        guard board.system.hasAccess else {
            board.status = localized("Spaceboard needs permission to switch Spaces.")
            return
        }
        switchInProgress = true
        hide()
        Task { @MainActor in
            defer { runPendingShortcut() }
            do {
                let moved = try await board.system.moveToDisplay(id, displayID: display)
                board.keepPlacement(of: id, afterMoving: moved)
                board.refresh(recentWindows: recentFocus.compactMap(\.windowID))
                if !moved.current { _ = await board.system.activate(moved.id, allowsMissionControl: false) }
                board.status = nil
                switchInProgress = false
                refreshHistory()
                refreshThumbnails()
            } catch {
                switchInProgress = false
                board.status = error.localizedDescription
                show()
                board.selectSpace(id)
            }
        }
    }

    private func choose(_ id: String, allowsMissionControl: Bool = false, showsFailure: Bool = true) {
        guard !switchInProgress else { return }
        board.status = nil
        guard board.system.hasAccess else {
            board.status = localized("Spaceboard needs permission to switch Spaces.")
            if showsFailure { show() }
            return
        }
        let target = board.target(for: id)
        if target == nil, id.hasPrefix("pin:") || id.hasPrefix("app:") {
            board.status = localized("This Space is currently unavailable.")
            if showsFailure { show() }
            return
        }
        let destinationID = target?.id ?? id
        let windowTarget = target?.windowTarget
        switchInProgress = true
        hide()
        Task { @MainActor in
            defer { runPendingShortcut() }
            let failure: String?
            if let windowTarget {
                failure = await board.system.activate(windowTarget, allowsMissionControl: allowsMissionControl)
                    ? nil : localized("This Space is currently unavailable.")
            } else {
                failure = await board.system.activate(destinationID, allowsMissionControl: allowsMissionControl)
            }
            hide()
            switchInProgress = false
            board.status = failure
            if failure == nil, windowTarget == nil, activeSpace != destinationID {
                lastSpace = activeSpace
                activeSpace = destinationID
            }
            if failure == nil { refreshHistory() }
            if failure != nil, showsFailure, pendingShortcut == nil {
                show()
                board.selectSpace(id)
            }
        }
    }

    private func startTabRepeat(backward: Bool) {
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.43, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.commandSession, self.tabIsDown else { return }
                self.commandTab(backward: backward)
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard self.commandSession, self.tabIsDown else {
                            self.repeatTimer?.invalidate()
                            self.repeatTimer = nil
                            return
                        }
                        self.commandTab(backward: CGEventSource.flagsState(.combinedSessionState).contains(.maskShift))
                    }
                }
            }
        }
    }

    private func finishCommandSession() {
        guard commandSession else { return }
        if let target = quickReturn, !commandPaletteShown || board.query.isEmpty { returnToApp(target) }
        else if commandPaletteShown, let selected = board.selected { choose(selected) }
        else if let lastSpace { choose(lastSpace) }
        else { hide() }
    }

    private func commandTab(backward: Bool) {
        guard !switchInProgress else { return }
        if commandSession {
            showCommandPalette()
            quickReturn = nil
            board.stepTab(backward: backward)
            return
        }
        refreshHistory()
        commandSession = true
        // Recover a missed modifier-up event only during an active switcher session.
        commandReleaseTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) {
                    self?.finishCommandSession()
                }
            }
        }
        if backward {
            showCommandPalette(backward: true)
        } else {
            quickReturn = recentAppTarget()
            paletteTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.showCommandPalette() }
            }
        }
    }

    private func showCommandPalette(backward: Bool = false) {
        guard commandSession, !commandPaletteShown else { return }
        show()
        commandPaletteShown = true
        if let activeSpace { board.selectSpace(activeSpace) }
        let recentSpace = quickReturn.flatMap { focus in
            let window = board.system.windowID(for: focus).flatMap { id in
                board.spaces.first { $0.windowID == id && $0.app?.processIdentifier == focus.app.processIdentifier }
            }
            return (window ?? board.system.space(of: focus, in: board.spaces.filter { $0.windowTarget == nil }))?.id
        }
        if backward || (recentSpace ?? lastSpace).map({ board.selectSpace($0) }) != true {
            board.stepTab(backward: backward)
        }
    }

    private func returnToApp(_ target: AppFocus) {
        guard !switchInProgress else { return }
        hide()
        switchInProgress = true
        Task { @MainActor in
            _ = await board.system.activate(target)
            switchInProgress = false
            refreshHistory()
            runPendingShortcut()
        }
    }

    private func openShortcut(_ shortcut: Shortcut) {
        guard board.spaceShortcutsEnabled else { return }
        if switchInProgress {
            pendingShortcut = shortcut
            return
        }
        board.refresh(recentWindows: recentFocus.compactMap(\.windowID), onlyWindowFor: shortcut)
        if let id = board.placements.first(where: { $0.shortcut == shortcut })?.selectionID {
            choose(id, showsFailure: false)
        }
    }

    private func runPendingShortcut() {
        guard let shortcut = pendingShortcut else { return }
        pendingShortcut = nil
        openShortcut(shortcut)
    }

    func captureSpaceShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, board.recording != nil else { return false }
        if event.keyCode == 53 {
            board.recording = nil
            board.status = nil
        } else if !event.isARepeat {
            board.setShortcut(code: event.keyCode,
                              flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)),
                              characters: event.charactersIgnoringModifiers ?? "")
        }
        return true
    }

    func handlePaletteKey(_ event: NSEvent) -> Bool {
        if captureSpaceShortcut(event) { return true }
        if event.keyCode == 53 {
            hide()
            return true
        }
        if board.editing { return false }
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        if event.keyCode == 43, flags.intersection(Shortcut.mask) == .maskCommand {
            openSettings()
            return true
        }
        return navigate(code: event.keyCode, flags: flags)
    }

    private func navigate(code: UInt16, flags: CGEventFlags) -> Bool {
        if [36, 48, 76, 123, 124, 125, 126].contains(code) { quickReturn = nil }
        switch code {
        case 36, 76:
            if let selected = board.selected { choose(selected) }
        case 48: board.stepTab(backward: flags.contains(.maskShift))
        case 123: board.step(row: 0, column: -1)
        case 124: board.step(row: 0, column: 1)
        case 125: board.step(row: 1, column: 0)
        case 126: board.step(row: -1, column: 0)
        default: return false
        }
        return true
    }

    private func startTap() {
        guard eventTap == nil, board.authorized else { return }
        let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .scrollWheel]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let reference = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, reference in
            guard let reference else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<Spaceboard>.fromOpaque(reference).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated { controller.handleGlobal(type, event) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mask, callback: callback, userInfo: reference)
            ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                 eventsOfInterest: mask, callback: callback, userInfo: reference)
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        eventTap = port
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        board.keyboardAvailable = true
    }

    private func stopTap() {
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        tapSource = nil
        eventTap = nil
        lastReservedScroll = nil
        if board.keyboardAvailable { board.keyboardAvailable = false }
    }

    private func reserveTrackpadScroll(_ event: CGEvent) -> Bool {
        guard board.gestureEnabled, board.trackpadAvailable,
              event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return false }
        let now = ContinuousClock.now
        let recent = lastReservedScroll.map { $0.duration(to: now) < .milliseconds(150) } ?? false
        let momentum = CGMomentumScrollPhase(rawValue: UInt32(truncatingIfNeeded:
            event.getIntegerValueField(.scrollWheelEventMomentumPhase)))
        if let momentum, momentum != .none {
            lastReservedScroll = recent && momentum != .end ? now : nil
            return recent
        }

        let phase = CGScrollPhase(rawValue: UInt32(truncatingIfNeeded:
            event.getIntegerValueField(.scrollWheelEventScrollPhase)))
        if phase == .began || phase == .mayBegin || phase == .cancelled { lastReservedScroll = nil }
        let vertical = abs(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        let horizontal = abs(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
        guard phase == .began || phase == .changed, vertical > horizontal,
              trackpad?.isScrollingWithFourFingers(
                  allowDown: palette?.isVisible == true || (recent && phase == .changed), at: now) == true else {
            if phase == .changed { lastReservedScroll = nil }
            return false
        }
        lastReservedScroll = now
        return true
    }

    private func handleGlobal(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Spaces.navigationEventTag else { return false }
        if type == .scrollWheel { return reserveTrackpadScroll(event) }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection(Shortcut.mask)
        if type == .flagsChanged {
            if (code == 54 || code == 55), !flags.contains(.maskCommand) {
                DispatchQueue.main.async { [weak self] in self?.finishCommandSession() }
            }
            return false
        }
        if type == .keyUp {
            if recordedKeysDown.remove(code) != nil { return true }
            if code == 48, controlTabIsDown {
                controlTabIsDown = false
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.switchInProgress else { return }
                    self.refreshHistory()
                    if let target = self.recentAppTarget() { self.returnToApp(target) }
                }
                return true
            }
            if code == 48, tabIsDown {
                tabIsDown = false
                repeatTimer?.invalidate()
                repeatTimer = nil
                return true
            }
            return false
        }
        guard type == .keyDown else { return false }
        let repeats = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if repeats, recordedKeysDown.contains(code) { return true }
        if board.recording != nil || board.recordingBoardShortcut {
            return captureGlobalShortcut(event, code: code, repeats: repeats)
        }
        if code == 53, !board.editing, commandSession || palette?.isVisible == true {
            if !repeats { DispatchQueue.main.async { [weak self] in self?.hide() } }
            return true
        }
        if board.boardShortcutEnabled, board.boardShortcut.matches(code: code, flags: flags) {
            if !repeats { DispatchQueue.main.async { [weak self] in self?.show() } }
            return true
        }
        if board.keyboardEnabled, code == 48, flags == [.maskCommand] || flags == [.maskCommand, .maskShift] {
            if !repeats {
                tabIsDown = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let backward = flags.contains(.maskShift)
                    self.commandTab(backward: backward)
                    if self.tabIsDown { self.startTabRepeat(backward: backward) }
                }
            }
            return true
        }
        if commandSession, [36, 53, 76, 123, 124, 125, 126].contains(code) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if code == 53 { self.hide() }
                else {
                    self.showCommandPalette()
                    _ = self.navigate(code: code, flags: flags)
                }
            }
            return true
        }
        if board.spaceShortcutsEnabled, let shortcut = board.placements.lazy.compactMap(\.shortcut)
            .first(where: { $0.matches(code: code, flags: flags) }) {
            if !repeats {
                DispatchQueue.main.async { [weak self] in
                    self?.openShortcut(shortcut)
                }
            }
            return true
        }
        if board.controlTabEnabled, code == 48, flags == .maskControl {
            if !repeats { controlTabIsDown = true }
            return true
        }
        return false
    }

    private func captureGlobalShortcut(_ event: CGEvent, code: UInt16, repeats: Bool) -> Bool {
        let spaceID = palette?.isKeyWindow == true ? board.recording : nil
        let recordsBoard = settingsWindow?.isKeyWindow == true && board.recordingBoardShortcut
        guard spaceID != nil || recordsBoard else { return false }
        guard !repeats else { return true }
        guard let key = NSEvent(cgEvent: event) else { return false }

        // Consume the event before AppKit or the system can act on its key equivalent.
        recordedKeysDown.insert(code)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if recordsBoard, self.settingsWindow?.isKeyWindow == true {
                _ = self.settingsWindow?.captureBoardShortcut(key)
            } else if let spaceID, self.board.recording == spaceID, self.palette?.isKeyWindow == true {
                _ = self.captureSpaceShortcut(key)
            }
        }
        return true
    }
}
