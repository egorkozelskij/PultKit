import AppKit
import ApplicationServices
import Carbon
import QuartzCore
import ServiceManagement
import SwiftUI

@MainActor
final class Palette: NSPanel {
    weak var controller: Spaceboard?
    var board: Board?
    var dropZones = BoardDropZones()
    private let surface = NSView()
    private let glass = NSVisualEffectView()
    private var backgroundPanel: NSPanel?
    private var zoomedDuringPinch = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, controller?.handlePaletteKey(event, board: board) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        controller?.captureSpaceShortcut(event, board: board) == true || super.performKeyEquivalent(with: event)
    }

    override func orderOut(_ sender: Any?) {
        backgroundPanel?.orderOut(sender)
        super.orderOut(sender)
    }

    func releaseIdleSurfaces() {
        guard !isVisible else { return }
        releaseBackground()
        glass.state = .inactive
        if board?.fullDisplayLayout != nil {
            setFrame(NSRect(origin: frame.origin, size: NSSize(width: 1, height: 1)), display: false)
        }
    }

    func installBoardContent(_ content: NSView) {
        surface.wantsLayer = true
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.17).cgColor
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.frame = surface.bounds
        glass.autoresizingMask = [.width, .height]
        surface.addSubview(glass)
        surface.addGestureRecognizer(NSMagnificationGestureRecognizer(target: self,
            action: #selector(handleMagnification(_:))))
        content.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            content.topAnchor.constraint(equalTo: surface.topAnchor),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        contentView = surface
    }

    func updateSurface(fillsDisplay: Bool, blur: Bool) {
        hasShadow = !fillsDisplay
        surface.layer?.cornerRadius = fillsDisplay ? 0 : 19
        surface.layer?.borderWidth = fillsDisplay ? 0 : 0.75
        glass.material = fillsDisplay ? .fullScreenUI : .hudWindow
        glass.state = .active
        glass.isHidden = fillsDisplay && !blur
        surface.layer?.backgroundColor = glass.isHidden ? NSColor.black.withAlphaComponent(0.68).cgColor : nil
    }

    func setPresentationOpacity(_ opacity: CGFloat, animated: Bool = false) {
        if animated {
            animator().alphaValue = opacity
            backgroundPanel?.animator().alphaValue = opacity
        } else {
            alphaValue = opacity
            backgroundPanel?.alphaValue = opacity
        }
    }

    func updateBackground(on screen: NSScreen, enabled: Bool) {
        guard enabled else {
            releaseBackground()
            return
        }
        let background: NSPanel
        if let existing = backgroundPanel {
            background = existing
        } else {
            background = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            background.title = localized("Spaceboard background")
            background.isReleasedWhenClosed = false
            background.isOpaque = false
            background.backgroundColor = .clear
            background.hasShadow = false
            background.ignoresMouseEvents = true
            background.hidesOnDeactivate = false
            background.level = NSWindow.Level(rawValue: level.rawValue - 1)
            background.collectionBehavior = collectionBehavior
            background.appearance = appearance
            let blur = NSVisualEffectView()
            blur.blendingMode = .behindWindow
            blur.material = .fullScreenUI
            blur.state = .active
            background.contentView = blur
            backgroundPanel = background
        }
        if background.frame != screen.frame { background.setFrame(screen.frame, display: true) }
        background.alphaValue = alphaValue
        if !background.isVisible { background.orderFrontRegardless() }
    }

    private func releaseBackground() {
        backgroundPanel?.close()
        backgroundPanel = nil
    }

    func dropTarget(at screenPoint: NSPoint) -> BoardDropTarget? {
        guard let board, let contentView, frame.contains(screenPoint) else { return nil }
        let point = contentView.convert(convertPoint(fromScreen: screenPoint), from: nil)
        let x = point.x - contentView.bounds.minX
        let y = contentView.isFlipped ? point.y - contentView.bounds.minY : contentView.bounds.maxY - point.y
        return dropZones.target(at: CGPoint(x: x, y: y), in: board)
    }

    @objc func handleMagnification(_ gesture: NSMagnificationGestureRecognizer) {
        if gesture.state == .began { zoomedDuringPinch = false }
        guard gesture.state == .began || gesture.state == .changed || gesture.state == .ended,
              !zoomedDuringPinch, abs(gesture.magnification) >= 0.06 else { return }
        zoomedDuringPinch = true
        board?.stepZoom(by: gesture.magnification > 0 ? 1 : -1)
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
    private let displayLayouts = DisplayLayouts(file: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Spaceboard/display-layouts.json"))
    private var sharedPalette: Palette?
    private var displayPalettes: [String: Palette] = [:]
    private var displayBoards: [String: Board] = [:]
    private var connectedDisplays: Set<String> = []
    private var observedPins: [String: [Space]] = [:]
    private var returningDisplays: Set<String> = []
    private var displayUpdate: Task<Void, Never>?
    private var displayRestore: Task<Void, Never>?
    private var panelSurfaceCleanup: Task<Void, Never>?
    private var showsAllDisplays = false
    private weak var highlightedDropBoard: Board?
    private let dragFeedback = DragFeedback()
    private var activeSwipe: (device: UInt, direction: SwipeDirection)?
    private var swipeAnimation: UUID?

    private var visiblePalettes: [Palette] {
        ([sharedPalette].compactMap { $0 } + Array(displayPalettes.values)).filter(\.isVisible)
    }

    private var palette: Palette? {
        let visible = visiblePalettes
        return visible.first(where: \.isKeyWindow)
            ?? visible.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? visible.first
    }

    private var navigationBoard: Board { (NSApp.keyWindow as? Palette)?.board ?? palette?.board ?? board }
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
    private var shortcutSequence = SpaceShortcutSequence()
    private var shortcutHintFilter: ShortcutHintFilter?
    private var shortcutHintScreen: NSScreen?
    private var shortcutHintCandidates: [ShortcutHint.Candidate] = []
    private var shortcutHintPresentation: Task<Void, Never>?
    private var shortcutHintTimeout: Task<Void, Never>?
    private var shortcutHintPanel: Palette?
    private var shortcutHintContent: NSHostingView<BoardView>?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var lastReservedScroll: ContinuousClock.Instant?
    private var permissionTimer: Timer?
    private var commandReleaseTimer: Timer?
    private var tabIsDown = false
    private var controlTabIsDown = false
    private var consumedShortcutKeys: Set<UInt16> = []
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
        board.otherLayoutShortcuts = { [weak self] in self?.displayLayouts.allShortcuts ?? [] }
        connectedDisplays = Set(board.system.displays.map(\.id))
        if board.separateDisplays {
            refreshDisplayBoards()
            returningDisplays = connectedDisplays
            restoreDisplaysIfIdle()
        }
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
            case "show" where board.gestureEnabled: show(allDisplays: true)
            case "hide" where board.gestureEnabled: hide()
            default: break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        displayUpdate?.cancel()
        displayRestore?.cancel()
        panelSurfaceCleanup?.cancel()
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
            if let swipe = activeSwipe { handleSwipe(.ended(swipe.direction, completed: false), device: swipe.device) }
            return
        }
        trackpad.start { [weak self] device, event in
            DispatchQueue.main.async {
                guard let self, self.board.gestureEnabled else { return }
                self.handleSwipe(event, device: device)
            }
        } onAvailability: { [weak self] available in
            guard let self, self.board.trackpadAvailable != available else { return }
            self.board.trackpadAvailable = available
        }
    }

    private func handleSwipe(_ event: SwipeEvent, device: UInt) {
        if let swipe = activeSwipe, swipe.device != device { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        switch event {
        case .progress(let direction, let progress):
            guard !reduceMotion, !switchInProgress, !dragFeedback.isDragging else { return }
            let linear = CGFloat(progress)
            let eased = linear * linear * (3 - 2 * linear)
            // Soften the ends while keeping the fade responsive to the fingers.
            let fade = 0.2 * linear + 0.8 * eased
            let opacity = direction == .up ? fade : 1 - fade
            if activeSwipe == nil {
                guard (direction == .up) == (palette == nil) else { return }
                if direction == .up { show(allDisplays: true, swipeOpacity: opacity) }
                swipeAnimation = nil
                activeSwipe = (device, direction)
            }
            for panel in visiblePalettes { panel.setPresentationOpacity(opacity) }
        case .ended(let direction, let completed):
            guard activeSwipe != nil else {
                if reduceMotion, completed, !switchInProgress, !dragFeedback.isDragging {
                    if direction == .up, palette == nil { show(allDisplays: true) }
                    if direction == .down { hide() }
                }
                return
            }
            activeSwipe = nil
            let panels = visiblePalettes
            guard !panels.isEmpty else { return }
            let staysOpen = (direction == .up) == completed
            let opacity: CGFloat = staysOpen ? 1 : 0
            let token = UUID()
            swipeAnimation = token
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0 : 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                for panel in panels { panel.setPresentationOpacity(opacity, animated: true) }
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.swipeAnimation == token else { return }
                    self.swipeAnimation = nil
                    if staysOpen {
                        if direction == .up { self.palette?.makeKeyAndOrderFront(nil) }
                        self.refreshThumbnails(includesHiddenWindows: true)
                    } else {
                        self.hide()
                    }
                }
            }
        }
    }

    private func refreshThumbnails(includesHiddenWindows: Bool = false) {
        guard board.thumbnailsEnabled else { board.previews.clear(); return }
        let models = board.separateDisplays ? Array(displayBoards.values) : [board]
        let cards = models.flatMap { $0.matches.map(\.space) }
        board.previews.refresh(using: board.system, cards: cards, includesHiddenWindows: includesHiddenWindows)
    }

    private func refreshHistory(whileBoardIsOpen: Bool = false) {
        guard (whileBoardIsOpen || palette?.isVisible != true), !switchInProgress else { return }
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
        let resolved = AppFocus(app: app, window: window, spaceID: spaceID, windowID: board.system.windowID(for: focus))
        remember(resolved)
        rememberFocusedDisplayWindow(resolved, in: list)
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

    @objc private func openPalette() { show(allDisplays: true) }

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
                updateThumbnails: { [weak self] in self?.refreshThumbnails() },
                updateDisplayLayout: { [weak self] in self?.changeDisplayLayout() }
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

    private func show(allDisplays: Bool = false, focusDisplay: String? = nil, resetSelection: Bool = true,
                      swipeOpacity: CGFloat? = nil) {
        guard !switchInProgress else { return }
        cancelShortcutHint()
        activeSwipe = nil
        swipeAnimation = nil
        refreshAccess()
        let pointer = NSEvent.mouseLocation
        let screen = focusDisplay.flatMap { board.system.screen(for: $0) }
            ?? NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        guard let screen else { return }
        showsAllDisplays = board.separateDisplays && allDisplays
        let previouslyVisible = visiblePalettes
        var presented: [Palette] = []
        if board.separateDisplays, let display = board.system.displayID(screen) {
            refreshDisplayBoards()
            let screens = allDisplays ? NSScreen.screens : [screen]
            for monitor in screens {
                guard let id = board.system.displayID(monitor), let model = displayBoards[id] else { continue }
                let panel = displayPalettes[id] ?? makePalette(for: model)
                displayPalettes[id] = panel
                if resetSelection && !panel.isVisible { resetPalette(model) }
                panel.setPresentationOpacity(swipeOpacity ?? 1)
                resizePalette(panel, on: monitor)
                panel.orderFrontRegardless()
                presented.append(panel)
            }
            if swipeOpacity == nil { displayPalettes[display]?.makeKeyAndOrderFront(nil) }
        } else {
            if resetSelection && sharedPalette?.isVisible != true { resetPalette(board) }
            board.refresh(recentWindows: recentFocus.compactMap(\.windowID))
            let panel = sharedPalette ?? makePalette(for: board)
            sharedPalette = panel
            panel.setPresentationOpacity(swipeOpacity ?? 1)
            resizePalette(panel, on: screen)
            if swipeOpacity == nil { panel.makeKeyAndOrderFront(nil) }
            panel.orderFrontRegardless()
            presented.append(panel)
        }
        let dismissed = previouslyVisible.filter { previous in !presented.contains { $0 === previous } }
        dismissed.forEach { $0.orderOut(nil) }
        if !dismissed.isEmpty { schedulePanelSurfaceCleanup() }
        startOutsideClickMonitoring()
        if swipeOpacity == nil { refreshThumbnails(includesHiddenWindows: true) }
    }

    private func resetPalette(_ model: Board) {
        model.query = ""
        model.editing = false
        model.recording = nil
        model.selectDefaultCard()
    }

    private func makePalette(for model: Board) -> Palette {
        let panel = Palette(contentRect: NSRect(x: 0, y: 0, width: 900, height: 480),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.controller = self
        panel.board = model
        panel.title = model.displayID.flatMap { board.system.screen(for: $0) }
            .map { "Spaceboard · \($0.localizedName)" } ?? "Spaceboard"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let content = NSHostingView(rootView: BoardView(
            board: model, previews: board.previews,
            choose: { [weak self, weak model] id in
                guard let model else { return }
                self?.choose(id, from: model, allowsMissionControl: true)
            },
            close: { [weak self] in self?.hide() },
            enableKeyboard: { [weak self] in self?.setKeyboard(true) },
            openSettings: { [weak self] in self?.openSettings() },
            focusForShortcutRecording: { [weak self, weak panel] in
                self?.shortcutSequence.cancel()
                panel?.makeKey()
            },
            applyMissionControlOrder: { [weak self, weak panel] in
                if let panel { self?.applyMissionControlOrder(from: panel) }
            },
            updatePanelLayout: { [weak self, weak panel] refreshPreviews in
                guard let panel else { return }
                self?.updatePanelLayout(for: panel, refreshPreviews: refreshPreviews)
            },
            moveToDisplay: { [weak self, weak model] id, display in
                guard let model else { return }
                self?.moveToDisplay(id, from: model, display: display)
            },
            droppedOutsideBoard: { [weak self, weak panel] id in
                guard let panel else { return }
                self?.droppedOutsideBoard(id, from: panel)
            },
            trackExternalDrop: { [weak self, weak panel] id in
                guard let panel else { return }
                self?.trackExternalDrop(id, from: panel)
            },
            updateDropZones: { [weak panel] in panel?.dropZones = $0 }
        ))
        content.sizingOptions = []
        panel.installBoardContent(content)
        return panel
    }

    private func updatePanelLayout(for panel: Palette, refreshPreviews: Bool) {
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel.isVisible, let screen = panel.screen else { return }
            self.resizePalette(panel, on: screen)
            if refreshPreviews { self.refreshThumbnails(includesHiddenWindows: true) }
        }
    }

    private func applyMissionControlOrder(from panel: Palette) {
        guard !switchInProgress, let model = panel.board, let screen = panel.screen,
              let display = board.system.displayID(screen) else { return }
        guard board.system.hasAccess else {
            model.status = localized("Spaceboard needs permission to switch Spaces.")
            return
        }
        if UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "mru-spaces") == true {
            model.status = localized("Turn off automatic Space rearrangement in Desktop & Dock first.")
            return
        }
        model.refresh(recentWindows: recentFocus.compactMap(\.windowID))
        let current = board.system.missionControlOrder(on: display)
        let available = Set(current)
        var seen = Set<Int>()
        let pinned = model.placements.sorted(by: { $0.cell < $1.cell }).compactMap { placement -> Int? in
            guard let target = model.pinnedTargets[placement.spaceID], target.displayID == display,
                  available.contains(target.nativeID), seen.insert(target.nativeID).inserted else { return nil }
            return target.nativeID
        }
        guard pinned.count >= 2 else {
            model.status = localized("Pin at least two different Spaces on this display.")
            return
        }
        // Keep the slots of unpinned Spaces fixed.
        var orderedPins = pinned.makeIterator()
        let desired = current.map { seen.contains($0) ? (orderedPins.next() ?? $0) : $0 }
        guard desired != current else {
            model.status = localized("Mission Control already matches this grid.")
            return
        }
        switchInProgress = true
        Task { @MainActor in
            let applied = await board.system.applyMissionControlOrder(desired, startingAt: current, on: display)
            switchInProgress = false
            model.refresh(recentWindows: recentFocus.compactMap(\.windowID))
            model.status = localized(applied ? "Mission Control order applied." : "macOS did not confirm the requested Space order.")
            runPendingShortcut()
        }
    }

    private func resizePalette(_ panel: Palette, on screen: NSScreen) {
        guard let model = panel.board else { return }
        let visible = screen.visibleFrame
        let fillsDisplay = board.fillsDisplay
        let layout = fillsDisplay ? FullDisplayLayout(frame: screen.frame, visibleFrame: visible,
                                                      safeArea: screen.safeAreaInsets) : nil
        if model.fullDisplayLayout != layout { model.fullDisplayLayout = layout }
        let frame: CGRect
        if fillsDisplay {
            frame = screen.frame
        } else {
            let width = min(visible.width - 32, Board.compactWidth)
            let stripHeight: CGFloat = model.openCardsCollapsed ? 32 : (model.openCards.isEmpty ? 64 : model.cardHeight + 58)
            let desiredHeight = CGFloat(model.contentRows) * (model.gridCardHeight + model.gridSpacing) + 128 + stripHeight
            let height = min(visible.height - 44, max(430, min(780, desiredHeight)))
            frame = CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        }
        panel.updateSurface(fillsDisplay: fillsDisplay, blur: board.blurBackground)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.updateBackground(on: screen, enabled: board.blurBackground && !fillsDisplay)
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
        let pointer = NSEvent.mouseLocation
        if let hint = shortcutHintPanel, hint.isVisible, !hint.frame.contains(pointer) { cancelShortcutHint() }
        let panels = visiblePalettes
        guard !panels.isEmpty, !panels.contains(where: { $0.frame.contains(pointer) }) else { return }
        hide()
    }

    private func stopOutsideClickMonitoring() {
        if let externalClickMonitor { NSEvent.removeMonitor(externalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        externalClickMonitor = nil
        localClickMonitor = nil
    }

    private func schedulePanelSurfaceCleanup() {
        panelSurfaceCleanup?.cancel()
        // Keep the surfaces ready for brief interruptions, then release the display-sized backing.
        panelSurfaceCleanup = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.panelSurfaceCleanup = nil
            self.sharedPalette?.releaseIdleSurfaces()
            self.displayPalettes.values.forEach { $0.releaseIdleSurfaces() }
        }
    }

    private func hide(preservingShortcutPrefix: Bool = false) {
        if !preservingShortcutPrefix { shortcutSequence.cancel() }
        cancelShortcutHint(preservingSequence: preservingShortcutPrefix)
        let panels = visiblePalettes
        activeSwipe = nil
        swipeAnimation = nil
        clearExternalDrop()
        if !panels.isEmpty { board.previews.cancelCapture() }
        commandSession = false
        commandReleaseTimer?.invalidate()
        commandReleaseTimer = nil
        commandPaletteShown = false
        paletteTimer?.invalidate()
        paletteTimer = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
        quickReturn = nil
        showsAllDisplays = false
        stopOutsideClickMonitoring()
        for panel in panels {
            panel.board?.recording = nil
            panel.orderOut(nil)
        }
        if !panels.isEmpty { schedulePanelSurfaceCleanup() }
        restoreDisplaysIfIdle()
    }

    private func droppedOutsideBoard(_ id: String, from panel: Palette) {
        let pointer = NSEvent.mouseLocation
        guard !panel.frame.contains(pointer), let model = panel.board,
              let display = board.system.display(at: pointer), display != model.displayID else { return }
        if model.displayID != nil, let destination = displayPalettes[display], destination.isVisible,
           destination.frame.contains(pointer) {
            guard let drop = destination.dropTarget(at: pointer) else { return }
            moveToDisplay(id, from: model, display: display, drop: drop)
        } else {
            moveToDisplay(id, from: model, display: display)
        }
    }

    private func clearExternalDrop() {
        updateDropHighlight(board: nil, target: nil)
        if dragFeedback.isDragging { dragFeedback.hide() }
    }

    private func updateDropHighlight(board: Board?, target: BoardDropTarget?) {
        if highlightedDropBoard === board {
            if board?.incomingDrop != target { board?.incomingDrop = target }
            return
        }
        highlightedDropBoard?.incomingDrop = nil
        highlightedDropBoard = board
        board?.incomingDrop = target
    }

    private func trackExternalDrop(_ id: String?, from panel: Palette) {
        let pointer = NSEvent.mouseLocation
        guard let id, let space = panel.board?.spaces.first(where: { $0.id == id }),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) else {
            clearExternalDrop()
            return
        }
        let destinationDisplay = board.system.displayID(screen)
        let canTransfer = panel.board?.displayID != nil || (space.windowTarget == nil && panel.board?.editing == false)
        let crossDisplay = canTransfer && destinationDisplay != nil && destinationDisplay != space.displayID
        dragFeedback.update(space: space, thumbnail: { self.board.previews.image(for: space.id) },
                            pointer: pointer, screen: screen, outlinesScreen: crossDisplay)
        guard crossDisplay, let destinationDisplay, let destination = displayPalettes[destinationDisplay],
              destination !== panel, destination.isVisible,
              let model = destination.board, let drop = destination.dropTarget(at: pointer) else {
            updateDropHighlight(board: nil, target: nil)
            return
        }
        if case .cell(let cell) = drop, !model.canPinTransferredSpace(space, to: cell) {
            updateDropHighlight(board: nil, target: nil)
            return
        }
        updateDropHighlight(board: model, target: drop)
    }

    private func moveToDisplay(_ id: String, from model: Board, display: String, drop: BoardDropTarget? = nil) {
        guard !switchInProgress, let space = model.spaces.first(where: { $0.id == id }),
              space.displayID != display else { return }
        let destination = displayBoards[display]
        var replacingHiddenPin: String?
        if case .cell(let cell) = drop {
            guard destination?.canPinTransferredSpace(space, to: cell) == true else {
                model.status = localized("Choose an empty cell on the destination display.")
                return
            }
            replacingHiddenPin = destination?.hiddenPin(at: cell)?.spaceID
        }
        guard board.system.hasAccess else {
            model.status = localized("Spaceboard needs permission to switch Spaces.")
            return
        }
        switchInProgress = true
        model.recording = nil
        destination?.recording = nil
        model.status = nil
        clearExternalDrop()
        Task { @MainActor in
            defer { runPendingShortcut() }
            do {
                let moved = try await board.system.moveToDisplay(space, displayID: display)
                let saved: Bool
                if model.displayID != nil {
                    saved = displayLayouts.recordManualMove(from: space, of: moved, to: display, drop: drop,
                        connected: Set(board.system.displays.map(\.id)), replacingHiddenPin: replacingHiddenPin)
                } else {
                    board.keepPlacement(of: id, afterMoving: moved)
                    saved = true
                }
                let focused = await board.system.focusMovedSpace(moved)
                if !saved {
                    model.status = localized("Spaceboard could not save the layout.")
                } else if !focused {
                    (destination ?? model).status = localized("The Space was moved. Click its card to focus it.")
                }
                switchInProgress = false
                refreshHistory(whileBoardIsOpen: true)
                if board.separateDisplays {
                    refreshDisplayBoards()
                } else {
                    board.refresh(recentWindows: recentFocus.compactMap(\.windowID))
                }
                refreshThumbnails()
            } catch {
                switchInProgress = false
                model.status = error.localizedDescription
                model.selectSpace(id)
            }
        }
    }

    private func choose(_ id: String, from model: Board? = nil, allowsMissionControl: Bool = false,
                        showsFailure: Bool = true, preservingShortcutPrefix: Bool = false) {
        guard !switchInProgress else { return }
        let model = model ?? navigationBoard
        let allDisplays = showsAllDisplays
        model.status = nil
        guard board.system.hasAccess else {
            model.status = localized("Spaceboard needs permission to switch Spaces.")
            if showsFailure { show(allDisplays: allDisplays, focusDisplay: model.displayID) }
            return
        }
        let target = model.target(for: id)
        if target == nil, id.hasPrefix("pin:") || id.hasPrefix("app:") {
            model.status = localized("This Space is currently unavailable.")
            if showsFailure { show(allDisplays: allDisplays, focusDisplay: model.displayID) }
            return
        }
        let destinationID = target?.id ?? id
        let windowTarget = target?.windowTarget
        switchInProgress = true
        hide(preservingShortcutPrefix: preservingShortcutPrefix)
        Task { @MainActor in
            defer { runPendingShortcut() }
            let failure: String?
            if let windowTarget {
                failure = await board.system.activate(windowTarget, allowsMissionControl: allowsMissionControl)
                    ? nil : localized("This Space is currently unavailable.")
            } else {
                failure = await board.system.activate(destinationID, allowsMissionControl: allowsMissionControl)
            }
            hide(preservingShortcutPrefix: preservingShortcutPrefix)
            switchInProgress = false
            model.status = failure
            if failure == nil, windowTarget == nil, activeSpace != destinationID {
                lastSpace = activeSpace
                activeSpace = destinationID
            }
            if failure == nil { refreshHistory() }
            if failure != nil, showsFailure, pendingShortcut == nil {
                show(allDisplays: allDisplays, focusDisplay: model.displayID)
                model.selectSpace(id)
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
        if let target = quickReturn, !commandPaletteShown || navigationBoard.query.isEmpty { returnToApp(target) }
        else if commandPaletteShown, let selected = navigationBoard.selected { choose(selected) }
        else if let lastSpace { choose(lastSpace) }
        else { hide() }
    }

    private func commandTab(backward: Bool) {
        guard !switchInProgress else { return }
        if commandSession {
            showCommandPalette()
            quickReturn = nil
            navigationBoard.stepTab(backward: backward)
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
        show(focusDisplay: board.separateDisplays ? focusedDisplay() : nil)
        commandPaletteShown = true
        let board = navigationBoard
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
        let native = board.system.snapshot()
        let display = board.separateDisplays ? focusedDisplay(in: native) : nil
        for model in boardsForShortcuts(focusedDisplay: display) {
            guard let pin = model.placements.first(where: { $0.shortcut?.matches(shortcut) == true }),
                  let binding = pin.shortcut else { continue }
            model.refresh(recentWindows: recentFocus.compactMap(\.windowID), onlyWindowFor: binding, nativeSpaces: native)
            if model.target(for: pin.selectionID) != nil {
                choose(pin.selectionID, from: model, showsFailure: false, preservingShortcutPrefix: true)
                return
            }
        }
    }

    private func boardsForShortcuts(focusedDisplay display: String?) -> [Board] {
        guard board.separateDisplays else { return [board] }
        let screens = board.system.displays.map(\.id)
        let ordered = (display.map { [$0] } ?? []) + screens.filter { $0 != display }
        return ordered.compactMap { displayBoards[$0] }
    }

    private func runPendingShortcut() {
        if let shortcut = pendingShortcut {
            pendingShortcut = nil
            openShortcut(shortcut)
        }
        restoreDisplaysIfIdle()
    }

    func captureSpaceShortcut(_ event: NSEvent, board: Board?) -> Bool {
        guard event.type == .keyDown, let board, board.recording != nil else { return false }
        if !event.isARepeat {
            recordSpaceKey(event.keyCode, flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)),
                           characters: event.charactersIgnoringModifiers ?? "", in: board)
        }
        return true
    }

    private func recordSpaceKey(_ code: UInt16, flags: CGEventFlags, characters: String, in board: Board) {
        if code == 53 {
            let placement = board.editing && board.shortcutDraft == nil && board.status == nil
                ? board.placements.first { $0.spaceID == board.recording } : nil
            board.recording = nil
            board.status = nil
            if let placement { board.removePin(placement) }
        } else {
            board.setShortcut(code: code, flags: flags, characters: characters)
        }
    }

    func handlePaletteKey(_ event: NSEvent, board: Board?) -> Bool {
        if captureSpaceShortcut(event, board: board) { return true }
        if event.keyCode == 53 {
            if !event.isARepeat { hide() }
            return true
        }
        if board?.editing == true { return false }
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        if event.keyCode == 43, flags.intersection(Shortcut.mask) == .maskCommand {
            openSettings()
            return true
        }
        return navigate(code: event.keyCode, flags: flags)
    }

    private func navigate(code: UInt16, flags: CGEventFlags) -> Bool {
        if [36, 48, 76, 123, 124, 125, 126].contains(code) { quickReturn = nil }
        let board = navigationBoard
        switch code {
        case 36, 76:
            if let selected = board.selected { choose(selected, from: board) }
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
        shortcutSequence.cancel()
        cancelShortcutHint()
        consumedShortcutKeys.removeAll()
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
            updateShortcutHintModifiers(flags)
            if (code == 54 || code == 55), !flags.contains(.maskCommand) {
                DispatchQueue.main.async { [weak self] in self?.finishCommandSession() }
            }
            return false
        }
        if type == .keyUp {
            if consumedShortcutKeys.remove(code) != nil { return true }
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
        if repeats, consumedShortcutKeys.contains(code) { return true }
        if board.recordingBoardShortcut || (NSApp.keyWindow as? Palette)?.board?.recording != nil {
            cancelShortcutHint()
            return captureGlobalShortcut(event, code: code, repeats: repeats)
        }
        if code == 53, shortcutHintPanel?.isVisible == true || shortcutHintTimeout != nil {
            cancelShortcutHint()
            consumedShortcutKeys.insert(code)
            return true
        }
        if code == 53, commandSession || palette != nil {
            if !repeats { DispatchQueue.main.async { [weak self] in self?.hide() } }
            return true
        }
        if board.boardShortcutEnabled, board.boardShortcut.matches(code: code, flags: flags) {
            cancelShortcutHint()
            shortcutSequence.cancel()
            if !repeats { DispatchQueue.main.async { [weak self] in self?.show() } }
            return true
        }
        if board.keyboardEnabled, code == 48, flags == [.maskCommand] || flags == [.maskCommand, .maskShift] {
            cancelShortcutHint()
            shortcutSequence.cancel()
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
        if !repeats, board.spaceShortcutsEnabled, handleSpaceShortcut(code: code, flags: flags) {
            consumedShortcutKeys.insert(code)
            return true
        }
        if !repeats { cancelShortcutHint() }
        if board.controlTabEnabled, code == 48, flags == .maskControl {
            if !repeats { controlTabIsDown = true }
            return true
        }
        return false
    }

    private func captureGlobalShortcut(_ event: CGEvent, code: UInt16, repeats: Bool) -> Bool {
        let model = (NSApp.keyWindow as? Palette)?.board ?? (palette?.isKeyWindow == true ? palette?.board : nil)
        let spaceID = model?.recording
        let recordsBoard = settingsWindow?.isKeyWindow == true && board.recordingBoardShortcut
        guard spaceID != nil || recordsBoard else { return false }
        guard !repeats else { return true }
        let flags = event.flags.intersection(Shortcut.mask)
        let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""

        // Consume the event before AppKit or the system can act on its key equivalent.
        consumedShortcutKeys.insert(code)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if recordsBoard, self.settingsWindow?.isKeyWindow == true {
                if code == 53 { self.board.cancelBoardShortcutRecording() }
                else { self.board.setBoardShortcut(code: code, flags: flags, characters: characters) }
            } else if let model, let spaceID, model.recording == spaceID {
                self.recordSpaceKey(code, flags: flags, characters: characters, in: model)
            }
        }
        return true
    }
}

extension Spaceboard {
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        cancelShortcutHint()
        clearExternalDrop()
        let current = Set(board.system.displays.map(\.id))
        if board.separateDisplays {
            for id in connectedDisplays.subtracting(current) {
                displayLayouts.rememberDisconnected(id, targets: observedPins.removeValue(forKey: id) ?? [])
                displayPalettes.removeValue(forKey: id)?.orderOut(nil)
                displayBoards[id] = nil
            }
            returningDisplays.formUnion(current.subtracting(connectedDisplays))
            returningDisplays.formIntersection(current)
        }
        connectedDisplays = current
        displayUpdate?.cancel()
        displayUpdate = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self, !Task.isCancelled else { return }
            self.displayUpdate = nil
            if !self.switchInProgress, self.palette != nil || self.showsAllDisplays {
                self.show(allDisplays: self.showsAllDisplays, focusDisplay: self.palette?.board?.displayID,
                          resetSelection: false)
            } else if self.board.separateDisplays {
                self.refreshDisplayBoards()
            }
            self.restoreDisplaysIfIdle()
        }
    }

    private func changeDisplayLayout() {
        hide()
        if board.separateDisplays {
            connectedDisplays = Set(board.system.displays.map(\.id))
            refreshDisplayBoards()
        } else {
            returningDisplays.removeAll()
            observedPins.removeAll()
            displayPalettes.removeAll()
            displayBoards.removeAll()
        }
    }

    private func refreshDisplayBoards(nativeSpaces: [Space]? = nil) {
        guard board.separateDisplays else { return }
        let displays = board.system.displays.map(\.id)
        guard let primary = displays.first else { return }
        let native = nativeSpaces ?? board.system.snapshot()
        let windows = native.isEmpty ? [] : board.system.openWindows(in: native)
        let recent = recentFocus.compactMap(\.windowID)
        if !displayLayouts.hasGrids {
            board.refresh(recentWindows: recent, nativeSpaces: native, openWindows: windows)
            var grids = Dictionary(uniqueKeysWithValues: displays.map {
                ($0, DisplayLayout(zoom: board.gridZoom.rawValue, openCardsCollapsed: board.openCardsCollapsed))
            })
            for pin in board.placements {
                let monitor = board.pinnedTargets[pin.spaceID]?.displayID
                let destination = monitor.flatMap { grids[$0] == nil ? nil : $0 } ?? primary
                grids[destination]?.placements.append(pin)
            }
            if !displayLayouts.seed(grids) {
                board.status = localized("The saved layout could not be read. The original file was kept.")
            }
        }
        let cardOwners = displayLayouts.reconcileConnectedGrids(on: displays, for: windows)
        for id in displays {
            let model: Board
            if let existing = displayBoards[id] {
                model = existing
                model.syncSettings(from: board)
                model.useSavedPlacements(displayLayouts.layout(for: id).placements)
            } else {
                model = Board(displayID: id, layout: displayLayouts.layout(for: id), shared: board,
                              canEdit: displayLayouts.canWrite) { [weak self] layout in
                    guard let self, self.displayLayouts.save(layout, for: id) else { return false }
                    self.rememberPins(on: id)
                    return true
                }
                displayBoards[id] = model
            }
            model.refresh(recentWindows: recent, nativeSpaces: native, openWindows: windows, cardOwners: cardOwners)
            rememberPins(on: id)
        }
    }

    private func rememberPins(on id: String) {
        guard let model = displayBoards[id] else { return }
        observedPins[id] = model.placements.compactMap { model.pinnedTargets[$0.spaceID] }
    }

    private func rememberFocusedDisplayWindow(_ focus: AppFocus, in native: [Space]) {
        guard board.separateDisplays, Set(board.system.displays.map(\.id)) == connectedDisplays,
              let bundle = focus.app.bundleIdentifier, let windowID = focus.windowID,
              let space = board.system.space(of: focus, in: native) else { return }
        let display = space.displayID
        let target = Space(id: space.id, nativeID: space.nativeID, displayID: display,
                           displayName: space.displayName, ordinal: space.ordinal, name: space.name,
                           app: focus.app, bundleID: bundle, current: space.current, windowID: windowID)
        guard let identity = target.windowIdentity else { return }
        for id in Array(observedPins.keys) where id != display {
            observedPins[id]?.removeAll { $0.windowIdentity == identity }
        }
        if displayBoards[display]?.placements.contains(where: { $0.bundleID == bundle }) == true {
            observedPins[display, default: []].removeAll { $0.bundleID == bundle }
            observedPins[display, default: []].append(target)
        }
    }

    private func focusedDisplay(in native: [Space]? = nil) -> String? {
        let spaces = native ?? board.system.snapshot()
        if let focus = recentFocus.first,
           focus.app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let focused = board.system.space(of: focus, in: spaces) { return focused.displayID }
        let id = board.system.activeID(in: spaces)
        return spaces.first(where: { $0.id == id })?.displayID ?? board.system.display(at: NSEvent.mouseLocation)
    }

    private func handleSpaceShortcut(code: UInt16, flags: CGEventFlags) -> Bool {
        let models = board.separateDisplays ? Array(displayBoards.values) : [board]
        let bindings = models.lazy.flatMap { $0.placements.lazy.compactMap(\.shortcut) }
        let guides = canShowShortcutHint
        switch shortcutSequence.receive(code: code, flags: flags, at: .now, bindings: bindings, defersSingle: guides) {
        case .unhandled:
            return false
        case .waitForSecond(let stroke):
            if guides {
                shortcutHintTimeout?.cancel()
                shortcutHintTimeout = nil
                scheduleShortcutHint(.firstStroke(stroke), delay: .zero)
            }
            return true
        case .activate(let binding):
            cancelShortcutHint(preservingSequence: true)
            DispatchQueue.main.async { [weak self] in self?.openShortcut(binding) }
            return true
        }
    }

    private var canShowShortcutHint: Bool {
        board.shortcutHintsEnabled && board.spaceShortcutsEnabled && !board.recordingBoardShortcut &&
            !switchInProgress && !commandSession && palette == nil
    }

    private func updateShortcutHintModifiers(_ flags: CGEventFlags) {
        guard canShowShortcutHint else { cancelShortcutHint(); return }
        if case .firstStroke = shortcutHintFilter {
            switch shortcutSequence.modifiersChanged(to: flags, at: .now) {
            case .activate(let shortcut):
                cancelShortcutHint()
                DispatchQueue.main.async { [weak self] in self?.openShortcut(shortcut) }
                return
            case .startTimeout:
                finishShortcutAfterRelease()
            case .unchanged:
                break
            }
            if flags.isEmpty {
                hideShortcutHintPanel()
            } else if shortcutHintPanel?.isVisible != true, shortcutHintPresentation == nil, let filter = shortcutHintFilter {
                scheduleShortcutHint(filter, delay: .milliseconds(130))
            }
            return
        }
        let filter = ShortcutHintFilter.modifiers(flags)
        guard filter != shortcutHintFilter else { return }
        let models = board.separateDisplays ? Array(displayBoards.values) : [board]
        guard !flags.isEmpty, models.contains(where: { model in
            model.placements.contains { $0.shortcut.map(filter.includes) == true }
        }) else { cancelShortcutHint(); return }
        // Most ordinary shortcuts and ⌘Tab are entered before this delay expires.
        scheduleShortcutHint(filter, delay: .milliseconds(130))
    }

    private func finishShortcutAfterRelease() {
        guard shortcutHintTimeout == nil, let filter = shortcutHintFilter else { return }
        shortcutHintTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Shortcut.sequenceTimeout)
            guard let self, !Task.isCancelled, self.shortcutHintFilter == filter else { return }
            let fallback = self.shortcutSequence.takeFallback()
            let shouldActivate = self.canShowShortcutHint
            self.cancelShortcutHint()
            if shouldActivate, let fallback { self.openShortcut(fallback) }
        }
    }

    private func scheduleShortcutHint(_ filter: ShortcutHintFilter, delay: Duration) {
        shortcutHintFilter = filter
        shortcutHintPresentation?.cancel()
        shortcutHintPresentation = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled, self.shortcutHintFilter == filter else { return }
            self.shortcutHintPresentation = nil
            if self.canShowShortcutHint { self.presentShortcutHint(filter) }
        }
    }

    private func presentShortcutHint(_ filter: ShortcutHintFilter) {
        if shortcutHintScreen == nil {
            let native = board.system.snapshot()
            let display = focusedDisplay(in: native)
            shortcutHintScreen = display.flatMap { board.system.screen(for: $0) } ?? NSScreen.main
            if board.separateDisplays { refreshDisplayBoards(nativeSpaces: native) }
            else { board.refresh(recentWindows: recentFocus.compactMap(\.windowID), nativeSpaces: native) }
            for model in boardsForShortcuts(focusedDisplay: display) {
                for placement in model.placements.sorted(by: { $0.cell < $1.cell }) {
                    guard let shortcut = placement.shortcut else { continue }
                    let space = model.pinnedTargets[placement.spaceID]
                    let candidate = ShortcutHint.Candidate(placement: placement, shortcut: shortcut, space: space)
                    if let index = shortcutHintCandidates.firstIndex(where: { $0.shortcut.matches(shortcut) }) {
                        if shortcutHintCandidates[index].space == nil, space != nil { shortcutHintCandidates[index] = candidate }
                    } else {
                        shortcutHintCandidates.append(candidate)
                    }
                }
            }
        }
        let matches = shortcutHintCandidates.filter { filter.includes($0.shortcut) }
        guard let screen = shortcutHintScreen, !matches.isEmpty else { return }
        let visible = screen.visibleFrame
        let columns = min(matches.count, max(1, Int((min(visible.width - 32, Board.compactWidth) - 32) / 160)))
        let rows = (matches.count + columns - 1) / columns
        let width = min(visible.width - 32, CGFloat(columns) * 168 + 32)
        let height = min(visible.height - 44, CGFloat(rows) * (board.cardHeight + board.gridSpacing) + 77)
        let frame = CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        let view = BoardView(board: board, previews: board.previews, choose: { _ in }, close: {}, enableKeyboard: {},
                             shortcutHint: ShortcutHint(filter: filter, candidates: matches, columns: columns),
                             chooseHint: { [weak self] shortcut in
                                 self?.cancelShortcutHint()
                                 self?.openShortcut(shortcut)
                             })
        let panel: Palette
        if let existing = shortcutHintPanel, let content = shortcutHintContent {
            panel = existing
            content.rootView = view
        } else {
            panel = Palette(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = localized("Space shortcuts")
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.becomesKeyOnlyIfNeeded = true
            panel.hidesOnDeactivate = false
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let content = NSHostingView(rootView: view)
            content.sizingOptions = []
            panel.installBoardContent(content)
            panel.updateSurface(fillsDisplay: false, blur: false)
            shortcutHintPanel = panel
            shortcutHintContent = content
        }
        panel.setFrame(frame, display: true)
        if !panel.isVisible {
            panel.orderFrontRegardless()
            startOutsideClickMonitoring()
            if board.thumbnailsEnabled {
                board.previews.refresh(using: board.system, cards: shortcutHintCandidates.compactMap(\.space),
                                       includesHiddenWindows: true)
            }
        }
    }

    private func hideShortcutHintPanel() {
        shortcutHintPresentation?.cancel()
        shortcutHintPresentation = nil
        guard let panel = shortcutHintPanel, panel.isVisible else { return }
        panel.orderOut(nil)
        if palette == nil {
            board.previews.cancelCapture()
            stopOutsideClickMonitoring()
        }
    }

    private func cancelShortcutHint(preservingSequence: Bool = false) {
        guard shortcutHintFilter != nil else { return }
        if !preservingSequence { shortcutSequence.cancel() }
        shortcutHintFilter = nil
        shortcutHintTimeout?.cancel()
        shortcutHintTimeout = nil
        hideShortcutHintPanel()
        shortcutHintPanel?.close()
        shortcutHintPanel = nil
        shortcutHintContent = nil
        shortcutHintScreen = nil
        shortcutHintCandidates.removeAll()
    }

    private func updateMovedDesktop(_ id: String, to moved: Space) {
        board.keepPlacement(of: id, afterMoving: moved)
        for model in displayBoards.values { model.keepPlacement(of: id, afterMoving: moved) }
        displayLayouts.replaceDesktop(id, with: moved)
    }

    private func restoreDisplaysIfIdle() {
        guard board.separateDisplays, !returningDisplays.isEmpty, !switchInProgress,
              palette == nil, displayUpdate == nil, displayRestore == nil, board.authorized else { return }
        let displays = returningDisplays.sorted()
        let pending = displays.flatMap { destination in
            displayLayouts.pendingReturns(to: destination, connected: connectedDisplays).map { (destination, $0) }
        }
        guard !pending.isEmpty else {
            returningDisplays.subtract(displays)
            return
        }
        displayRestore = Task { @MainActor [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.board.separateDisplays, !self.switchInProgress, self.palette == nil else {
                self.displayRestore = nil
                return
            }
            self.returningDisplays.subtract(displays)
            defer {
                self.displayRestore = nil
                self.switchInProgress = false
                if self.board.separateDisplays { self.refreshDisplayBoards() }
                self.runPendingShortcut()
            }
            self.switchInProgress = true
            for (destination, target) in pending {
                if self.pendingShortcut != nil {
                    self.returningDisplays.formUnion(displays)
                    break
                }
                guard !Task.isCancelled, self.board.separateDisplays,
                      self.connectedDisplays.contains(destination) else { continue }
                let native = self.board.system.snapshot()
                let spaces = target.window == nil ? native : self.board.system.openWindows(in: native)
                guard let space = spaces.first(where: target.matches) else { continue }
                if space.displayID != destination {
                    guard let moved = try? await self.board.system.moveToDisplay(space, displayID: destination) else { continue }
                    if moved.id != space.id, space.bundleID == nil { self.updateMovedDesktop(space.id, to: moved) }
                }
                self.displayLayouts.finishReturn(target, to: destination)
            }
        }
    }
}
