import AppKit
import ApplicationServices
import Carbon
import QuartzCore
import ServiceManagement
import SwiftUI

@MainActor
final class Palette: NSPanel {
    weak var controller: PultKit?
    var board: Board?
    var dropZones = BoardDropZones()
    var showsBackdrop = true
    private let surface = NSView()
    private let glass = NSVisualEffectView()
    private var backgroundPanel: NSPanel?
    private var transferBacking: NSPanel?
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
        releaseBackground()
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
            background.title = localized("PultKit background")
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

    // Keep the existing live blur and grid stationary. The temporary opaque
    // window underneath them isolates just this display from Dock's animation.
    func freezeBackdrop(on screen: NSScreen, preview: NSImage?) {
        guard isVisible, showsBackdrop, board?.blurBackground == true,
              backgroundPanel?.isVisible == true || board?.fillsDisplay == true else { return }
        thawBackdrop()
        let backing = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        backing.isReleasedWhenClosed = false
        backing.ignoresMouseEvents = true
        backing.hidesOnDeactivate = false
        backing.hasShadow = false
        backing.animationBehavior = .none
        backing.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backing.level = NSWindow.Level(rawValue: level.rawValue - 2)
        backing.backgroundColor = NSColor(white: 0.13, alpha: 1)
        backing.isOpaque = true
        if let preview {
            let view = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.imageScaling = .scaleAxesIndependently
            view.image = preview
            backing.contentView = view
        }
        transferBacking = backing
        backing.orderFrontRegardless()
        backing.displayIfNeeded()
    }

    func thawBackdrop() {
        transferBacking?.close()
        transferBacking = nil
    }

    private func releaseBackground() {
        thawBackdrop()
        let background = backgroundPanel
        backgroundPanel = nil
        background?.close()
    }

    func dropTarget(at screenPoint: NSPoint) -> Cell? {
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
        Toolkit.shared.actions.cancel()
        board?.cancelBoardShortcutRecording()
        super.resignKey()
    }
}

#if !PULTKIT_TEST
@main
#endif
@MainActor
final class PultKit: NSObject, NSApplicationDelegate {
    private let kit = Toolkit.shared
    private var newDisplays: Set<String> = []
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
    private var fullScreenDetection: Task<Void, Never>?
    private var knownFullScreenSpaces: Set<String> = []
    private var missionControlOrderPending = false
    private var lastSpaceOrder: [String: [Int]] = [:]
    private var missionControlOrderTask: Task<Void, Never>?
    private var panelSurfaceCleanup: Task<Void, Never>?
    private var showsAllDisplays = false
    private weak var highlightedDropBoard: Board?
    private let dragFeedback = DragFeedback()
    private var activeSwipe: (device: UInt, direction: SwipeDirection)?
    private var swipeAnimation: UUID?

    private var allPalettes: [Palette] { [sharedPalette].compactMap { $0 } + Array(displayPalettes.values) }

    private var visiblePalettes: [Palette] { allPalettes.filter(\.isVisible) }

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
    private var displayHistory = DisplaySpaceHistory()
    private var transferCleanup: Task<Void, Never>?
    private var lastSpace: String?
    private var activeSpace: String?
    private var recentFocus: [AppFocus] = []
    private static let switcherHoldMilliseconds = 180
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
        if let identifier = Bundle.main.bundleIdentifier,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
            running.activate()
            return
        }
        let handler = PultKit()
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
            button.image = Bundle.main.url(forResource: "PultStatus", withExtension: "png").flatMap(NSImage.init(contentsOf:))
                ?? NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "PultKit")
            button.image?.size = NSSize(width: 17, height: 17)
            button.setAccessibilityLabel("PultKit")
            button.image?.isTemplate = true
            button.toolTip = "PultKit"
        }
        let defaults = UserDefaults.standard
        let firstLaunch = !defaults.bool(forKey: "hasLaunched")
        if firstLaunch {
            defaults.set(true, forKey: "hasLaunched")
            if SMAppService.mainApp.status == .notRegistered { setLogin(true) }
        }
        refreshLogin()
        configureToolkit()
        workspaceObservers = [NSWorkspace.didActivateApplicationNotification,
                              NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated {
                    guard let self else { return }
                    if name != NSWorkspace.activeSpaceDidChangeNotification { self.refreshAccess() }
                    if name == NSWorkspace.activeSpaceDidChangeNotification, self.palette != nil,
                       !self.switchInProgress {
                        let native = self.board.system.snapshot()
                        self.displayHistory.observe(native)
                        if !self.dragFeedback.isDragging && !self.commandSession {
                            if self.board.separateDisplays { self.refreshDisplayBoards(nativeSpaces: native) }
                            else { self.board.refresh(recentWindows: self.recentFocus.compactMap(\.windowID), nativeSpaces: native) }
                            self.restoreMissingPalettes()
                            for panel in self.visiblePalettes {
                                guard let grid = panel.board, !grid.editing, grid.query.isEmpty else { continue }
                                grid.selectDefaultCard()
                            }
                        }
                    } else {
                        self.refreshHistory()
                    }
                    if name == NSWorkspace.activeSpaceDidChangeNotification {
                        self.scheduleFullScreenRestore()
                        if self.palette?.isVisible != true { self.refreshThumbnails() }
                    }
                    if name == NSWorkspace.didWakeNotification { self.trackpad?.refreshDevices() }
                }
            }
        }
        refreshAccess()
        refreshHistory()
        refreshTrackpad()
        board.otherLayoutShortcuts = { [weak self] in (self?.displayLayouts.allShortcuts ?? []) + Array(self?.kit.actions.bindings.values ?? [:].values) }
        board.gridDidChange = { [weak self] in self?.requestMissionControlOrder() }
        connectedDisplays = Set(board.system.displays.map(\.id))
        if kit.enabled(.board), board.separateDisplays {
            let native = board.system.snapshot()
            knownFullScreenSpaces = Set(native.filter { $0.fullscreenTileCount != nil && $0.windowID != nil }.map(\.id))
            refreshDisplayBoards(nativeSpaces: native)
            returningDisplays = connectedDisplays
            restoreDisplaysIfIdle()
        }
        requestMissionControlOrder()
        refreshThumbnails()
        if !openedDirectly, defaults.bool(forKey:"restoreWorkspace"), kit.enabled(.board) {
            kit.profiles.apply(launch: defaults.bool(forKey:"launchWorkspaceApps"))
        }
        if openedDirectly { openSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "pultkit" || url.scheme == "spaceboard" {
            switch url.host {
            case "settings": openSettings()
            case "show" where board.gestureEnabled: show(allDisplays: true)
            case "hide" where board.gestureEnabled: hide()
            default: break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        kit.stop()
        displayUpdate?.cancel()
        displayRestore?.cancel()
        fullScreenDetection?.cancel()
        missionControlOrderTask?.cancel()
        panelSurfaceCleanup?.cancel()
        transferCleanup?.cancel()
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
            if permission {
                scheduleMissionControlOrder()
            } else {
                stopTap()
                stopObservingWindow()
                if commandSession { hide() }
            }
        }
        if !kit.enabled(.board) && !kit.enabled(.shortcuts) { stopTap(); return }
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
        guard kit.enabled(.board) || kit.actions.gesture != .grid, board.gestureEnabled, let trackpad else {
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
        if palette == nil && activeSwipe == nil,kit.actions.gesture != .grid {
            if case .ended(.up,completed:true)=event,!kit.actions.skips {
                kit.run(kit.actions.gesture)
            }
            return
        }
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
                        self.restoreMissingPalettes()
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
        guard kit.enabled(.board), board.thumbnailsEnabled else { board.previews.clear(); return }
        let models = board.separateDisplays ? Array(displayBoards.values) : [board]
        let cards = models.flatMap { $0.matches.map(\.space) }
        board.previews.refresh(using: board.system, cards: cards, includesHiddenWindows: includesHiddenWindows)
    }

    private func refreshHistory(whileBoardIsOpen: Bool = false) {
        guard kit.enabled(.board), (whileBoardIsOpen || palette?.isVisible != true), !switchInProgress else { return }
        let list = board.system.snapshot()
        displayHistory.observe(list)
        if board.syncMissionControlOrder {
            // Reuse the history snapshot. Ordinary focus changes need no window scan.
            let order = Dictionary(grouping: list, by: \.displayID).mapValues { $0.map(\.nativeID) }
            if order != lastSpaceOrder {
                lastSpaceOrder = order
                requestMissionControlOrder()
            }
        }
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
        let target = board.system.space(of: focus, in: list)
        let resolved = AppFocus(app: app, window: window, spaceID: target?.id ?? activeSpace,
                                windowID: board.system.windowID(for: focus))
        remember(resolved)
        if let target { rememberFocusedDisplayWindow(resolved, in: target) }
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
            let controller = Unmanaged<PultKit>.fromOpaque(context).takeUnretainedValue()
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
        if recentFocus.isEmpty { refreshHistory() }
        return board.system.recentAppTarget(from: recentFocus,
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
            window.title = localized("PultKit Settings")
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
                updateDisplayLayout: { [weak self] in self?.changeDisplayLayout() },
                updateMissionControlSync: { [weak self] in self?.updateMissionControlSync() }
            ))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.refreshSettings?()
    }

    private func configureToolkit() {
        kit.openGrid = { [weak self] in self?.openPalette() }
        kit.openSettings = { [weak self] in self?.openSettings() }
        kit.profiles.capture = { [weak self] in
            guard let self else { return Workspace(layouts: [:], separate: false) }
            let layout = DisplayLayout(placements: board.placements, zoom: board.gridZoom.rawValue)
            return Workspace(layouts: board.separateDisplays ? displayLayouts.profile : ["shared": layout],
                             separate: board.separateDisplays)
        }
        kit.profiles.restore = { [weak self] profile in
            guard let self, kit.enabled(.board), profile.valid else { return false }
            if profile.separate {
                guard displayLayouts.apply(profile.layouts) else { return false }
            } else if let shared = profile.layouts["shared"] {
                guard board.applyProfile(shared) else { return false }
            }
            board.separateDisplays = profile.separate
            changeDisplayLayout()

            return true
        }
        kit.actions.conflicts = { [weak self] key in
            guard let self else { return true }
            return board.boardShortcut.matches(code: key.code,flags: CGEventFlags(rawValue:key.flags))
                || (board.placements.compactMap(\.shortcut)+displayLayouts.allShortcuts).contains { $0.matches(key) }
        }
        kit.changed = { [weak self] in
            guard let self else { return }
            if !kit.enabled(.board) {
                hide()
                stopObservingWindow()
                board.previews.clear()
                displayRestore?.cancel()
                fullScreenDetection?.cancel()
                missionControlOrderTask?.cancel()
            } else if board.separateDisplays && displayBoards.isEmpty {
                refreshDisplayBoards()
            }
            cancelShortcutHint()
            refreshTrackpad()
            refreshAccess()
            refreshHistory()
        }
        if let button = statusItem?.button { kit.start(button) }
    }

    private func show(allDisplays: Bool = false, focusDisplay: String? = nil, resetSelection: Bool = true,
                      swipeOpacity: CGFloat? = nil, showsBackdrop: Bool = true) {
        guard kit.enabled(.board) else { return }
        kit.popover.close()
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
                if resetSelection && displayPalettes[id]?.isVisible != true { resetPalette(model) }
                let panel = presentPalette(for: model, on: monitor, reusing: displayPalettes[id],
                                           opacity: swipeOpacity ?? 1, showsBackdrop: showsBackdrop)
                displayPalettes[id] = panel
                presented.append(panel)
            }
            if swipeOpacity == nil { displayPalettes[display]?.makeKeyAndOrderFront(nil) }
        } else {
            if resetSelection && sharedPalette?.isVisible != true { resetPalette(board) }
            board.refresh(recentWindows: recentFocus.compactMap(\.windowID))
            let panel = presentPalette(for: board, on: screen, reusing: sharedPalette,
                                       opacity: swipeOpacity ?? 1, showsBackdrop: showsBackdrop)
            sharedPalette = panel
            if swipeOpacity == nil { panel.makeKeyAndOrderFront(nil) }
            presented.append(panel)
        }
        let dismissed = previouslyVisible.filter { previous in !presented.contains { $0 === previous } }
        dismissed.forEach { $0.orderOut(nil) }
        if !dismissed.isEmpty { schedulePanelSurfaceCleanup() }
        startOutsideClickMonitoring()
        if swipeOpacity == nil {
            DispatchQueue.main.async { [weak self] in self?.restoreMissingPalettes() }
            refreshThumbnails(includesHiddenWindows: true)
        }
    }

    private func resetPalette(_ model: Board) {
        model.query = ""
        model.editing = false
        model.recording = nil
        model.selectDefaultCard()
    }

    private func presentPalette(for model: Board, on screen: NSScreen, reusing cached: Palette?,
                                opacity: CGFloat, showsBackdrop: Bool) -> Palette {
        let panel = cached ?? makePalette(for: model, on: screen)
        panel.showsBackdrop = showsBackdrop
        panel.setPresentationOpacity(opacity)
        resizePalette(panel, on: screen)
        panel.orderFrontRegardless()
        // A retained window can lose its Space when a full-screen Space moves
        // to another display. Rebuild only that window, keeping the board model.
        if cached != nil && (!panel.isOnActiveSpace || panel.screen != screen) {
            panel.orderOut(nil)
            return presentPalette(for: model, on: screen, reusing: nil, opacity: opacity, showsBackdrop: showsBackdrop)
        }
        panel.updateBackground(on: screen, enabled: panel.isOnActiveSpace && board.blurBackground &&
                               showsBackdrop && !board.fillsDisplay)
        return panel
    }

    // WindowServer can detach a visible NSPanel from every Space. Check at
    // transition boundaries only, never on every frame of the gesture.
    private func restoreMissingPalettes() {
        guard showsAllDisplays, activeSwipe == nil, !switchInProgress else { return }
        for screen in NSScreen.screens {
            guard let id = board.system.displayID(screen), let model = displayBoards[id],
                  let panel = displayPalettes[id] else { continue }
            if panel.isVisible && panel.isOnActiveSpace && panel.screen == screen,
               let number = CGWindowID(exactly: panel.windowNumber) {
                let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, number)
                    as? [[String: Any]]
                if info?.first?[kCGWindowIsOnscreen as String] as? Bool == true {
                    panel.updateBackground(on: screen, enabled: board.blurBackground && panel.showsBackdrop && !board.fillsDisplay)
                    continue
                }
            }
            let wasKey = panel.isKeyWindow
            panel.orderOut(nil)
            let replacement = presentPalette(for: model, on: screen, reusing: nil,
                                             opacity: 1, showsBackdrop: panel.showsBackdrop)
            displayPalettes[id] = replacement
            if wasKey { replacement.makeKeyAndOrderFront(nil) }
        }
    }

    private func makePalette(for model: Board, on screen: NSScreen) -> Palette {
        let panel = Palette(contentRect: NSRect(x: screen.frame.midX - 450, y: screen.frame.midY - 240, width: 900, height: 480),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.controller = self
        panel.board = model
        panel.title = model.displayID.flatMap { board.system.screen(for: $0) }
            .map { "PultKit · \($0.localizedName)" } ?? "PultKit"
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
            focusForShortcutRecording: { [weak self, weak panel] in
                self?.shortcutSequence.cancel()
                panel?.makeKey()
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
            guard let self, let panel, panel.isVisible,
                  let screen = panel.board?.displayID.flatMap({ self.board.system.screen(for: $0) }) ?? panel.screen else { return }
            self.resizePalette(panel, on: screen)
            if refreshPreviews { self.refreshThumbnails(includesHiddenWindows: true) }
            self.scheduleMissionControlOrder()
        }
    }

    private func updateMissionControlSync() {
        board.missionControlOrderStatus = nil
        if board.syncMissionControlOrder {
            requestMissionControlOrder()
        } else {
            missionControlOrderPending = false
            lastSpaceOrder.removeAll()
            missionControlOrderTask?.cancel()
        }
    }

    private func requestMissionControlOrder() {
        guard kit.enabled(.board) else { return }
        guard board.syncMissionControlOrder else { return }
        missionControlOrderPending = true
        scheduleMissionControlOrder()
    }

    private var canApplyMissionControlOrder: Bool {
        board.syncMissionControlOrder && board.authorized && !switchInProgress && !commandSession &&
            displayUpdate == nil && displayRestore == nil && !dragFeedback.isDragging &&
            !visiblePalettes.contains { $0.board?.editing == true }
    }

    private func scheduleMissionControlOrder() {
        guard kit.enabled(.board) else { return }
        guard missionControlOrderPending, missionControlOrderTask == nil, canApplyMissionControlOrder else { return }
        missionControlOrderTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self else { return }
            defer {
                self.missionControlOrderTask = nil
                self.scheduleMissionControlOrder()
            }
            guard !Task.isCancelled, self.canApplyMissionControlOrder else { return }
            self.missionControlOrderPending = false
            await self.syncMissionControlOrder()
        }
    }

    private func syncMissionControlOrder() async {
        if UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "mru-spaces") == true {
            board.missionControlOrderStatus = localized("Turn off automatic Space rearrangement in Desktop & Dock first.")
            return
        }
        board.missionControlOrderStatus = nil
        let displays = board.system.displays.map(\.id)
        let models = board.separateDisplays ? displays.compactMap { displayBoards[$0] } : [board]
        guard models.contains(where: { !$0.placements.isEmpty }) else { return }
        let native = board.system.snapshot()
        let windows = board.system.openWindows(in: native)
        let recent = recentFocus.compactMap(\.windowID)
        for model in models {
            model.refresh(recentWindows: recent, nativeSpaces: native, openWindows: windows)
        }
        switchInProgress = true
        defer {
            switchInProgress = false
            runPendingShortcut()
        }
        for display in displays {
            guard !Task.isCancelled else { return }
            if pendingShortcut != nil || displayUpdate != nil {
                requestMissionControlOrder()
                return
            }
            guard let model = board.separateDisplays ? displayBoards[display] : board else { continue }
            let current = board.system.missionControlOrder(on: display)
            let desired = model.missionControlOrder(from: current, on: display)
            lastSpaceOrder[display] = current
            guard desired != current else { continue }
            let applied = await board.system.applyMissionControlOrder(desired, startingAt: current, on: display)
            guard !Task.isCancelled else { return }
            if applied {
                lastSpaceOrder[display] = desired
            } else {
                // A failed move should not cause retries on every application activation.
                lastSpaceOrder[display] = board.system.missionControlOrder(on: display)
                board.missionControlOrderStatus = localized("macOS did not confirm the requested Space order.")
            }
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
            let height = min(visible.height - 44, model.preferredPanelHeight)
            frame = CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        }
        let blur = board.blurBackground && panel.showsBackdrop
        panel.updateSurface(fillsDisplay: fillsDisplay, blur: blur)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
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

    private func endBoardInteraction(preservingShortcutPrefix: Bool) {
        if !preservingShortcutPrefix { shortcutSequence.cancel() }
        cancelShortcutHint(preservingSequence: preservingShortcutPrefix)
        activeSwipe = nil
        swipeAnimation = nil
        clearExternalDrop()
        board.previews.cancelCapture()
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
        for panel in allPalettes { panel.board?.recording = nil }
    }

    private func hide(preservingShortcutPrefix: Bool = false) {
        let panels = allPalettes
        let wasVisible = panels.contains(where: \.isVisible)
        endBoardInteraction(preservingShortcutPrefix: preservingShortcutPrefix)
        for panel in panels { panel.orderOut(nil) }
        if wasVisible { schedulePanelSurfaceCleanup() }
        restoreDisplaysIfIdle()
        scheduleMissionControlOrder()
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
        if dragFeedback.isDragging {
            dragFeedback.hide()
            scheduleMissionControlOrder()
        }
    }

    private func updateDropHighlight(board: Board?, target: Cell?) {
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
        if !model.canPinTransferredSpace(space, to: drop, asWindow: panel.board?.needsWindowPin(space) == true) {
            updateDropHighlight(board: nil, target: nil)
            return
        }
        updateDropHighlight(board: model, target: drop)
    }

    private func freezeTransfer(on displays: Set<String>, in spaces: [Space]) {
        transferCleanup?.cancel()
        for panel in visiblePalettes {
            panel.thawBackdrop()
            guard let screen = panel.screen, let id = board.system.displayID(screen), displays.contains(id) else { continue }
            let current = spaces.first { $0.displayID == id && $0.current }
            panel.freezeBackdrop(on: screen, preview: current.flatMap { board.previews.image(for: $0.id) })
        }
        CATransaction.flush()
    }

    private func finishTransfer(on displays: Set<String>) {
        transferCleanup = Task { @MainActor [weak self] in
            guard let self else { return }
            await board.system.waitForTransferAnimation(on: displays)
            guard !Task.isCancelled else { return }
            allPalettes.forEach { $0.thawBackdrop() }
            restoreMissingPalettes()
            transferCleanup = nil
        }
    }

    private func moveToDisplay(_ id: String, from model: Board, display: String, drop: Cell? = nil) {
        guard !switchInProgress, let space = model.spaces.first(where: { $0.id == id }),
              space.displayID != display else { return }
        let destination = displayBoards[display]
        let asWindow = model.needsWindowPin(space)
        var replacingHiddenPin: String?
        if let cell = drop {
            guard destination?.canPinTransferredSpace(space, to: cell, asWindow: asWindow) == true else {
                model.status = localized("Choose an empty cell on the destination display.")
                return
            }
            replacingHiddenPin = destination?.hiddenPin(at: cell)?.spaceID
        }
        guard board.system.hasAccess else {
            model.status = localized("PultKit needs permission to switch Spaces.")
            return
        }
        switchInProgress = true
        model.recording = nil
        destination?.recording = nil
        model.status = nil
        clearExternalDrop()
        Task { @MainActor in
            var previous: Space?
            var covered: Set<String> = []
            if space.windowTarget == nil {
                let live = board.system.snapshot()
                displayHistory.observe(live)
                previous = displayHistory.replacement(for: space, in: live)
                if board.blurBackground {
                    covered.insert(display)
                    if previous != nil { covered.insert(space.displayID) }
                    freezeTransfer(on: covered, in: live)
                }
            }
            defer {
                if !covered.isEmpty { finishTransfer(on: covered) }
                runPendingShortcut()
            }
            do {
                let moved = try await board.system.moveToDisplay(space, displayID: display, manual: true,
                                                                 previous: previous, recent: recentFocus)
                let saved: Bool
                if model.displayID != nil {
                    saved = displayLayouts.recordManualMove(from: space, of: moved, to: display, drop: drop,
                        connected: Set(board.system.displays.map(\.id)), replacingHiddenPin: replacingHiddenPin, asWindow: asWindow)
                } else {
                    board.keepPlacement(of: id, afterMoving: moved)
                    saved = true
                }
                if let previous, !(await board.system.focusTransferredSpace(previous, recent: recentFocus, restoringSource: true)) {
                    model.status = localized("The Space moved, but macOS could not restore the previous Space.")
                }
                let focused = await board.system.focusTransferredSpace(moved, recent: recentFocus)
                if !saved {
                    model.status = localized("PultKit could not save the layout.")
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
                for grid in [model, destination].compactMap({ $0 }) where !grid.editing && grid.query.isEmpty {
                    grid.selectDefaultCard()
                }
                if saved { requestMissionControlOrder() }
                refreshThumbnails()
            } catch {
                switchInProgress = false
                model.status = error.localizedDescription
                model.selectSpace(id)
            }
        }
    }

    private func choose(_ id: String, from model: Board? = nil, allowsMissionControl: Bool = false,
                        showsFailure: Bool = true, preservingShortcutPrefix: Bool = false, target resolvedTarget: Space? = nil) {
        guard !switchInProgress else { return }
        let model = model ?? navigationBoard
        let allDisplays = showsAllDisplays
        model.status = nil
        let target = resolvedTarget ?? model.target(for: id)
        let application = target.flatMap { model.canOpenApplication(for: $0, cardID: id) ? $0.app : nil }
        let permissionMessage = localized("PultKit needs permission to switch Spaces.")
        let hasAccess = board.system.hasAccess
        guard application != nil || hasAccess else {
            model.status = permissionMessage
            if showsFailure { show(allDisplays: allDisplays, focusDisplay: model.displayID) }
            return
        }
        if target == nil, id.hasPrefix("pin:") || id.hasPrefix("app:") {
            model.status = localized("This Space is currently unavailable.")
            if showsFailure { show(allDisplays: allDisplays, focusDisplay: model.displayID) }
            return
        }
        let destinationID = target?.id ?? id
        let focus = target?.activationFocus
        switchInProgress = true
        endBoardInteraction(preservingShortcutPrefix: preservingShortcutPrefix)
        for panel in visiblePalettes { panel.setPresentationOpacity(1) }
        Task { @MainActor in
            defer { runPendingShortcut() }
            let failure: String?
            if hasAccess, let focus {
                let success = await board.system.activateQuickly(focus, selection: allowsMissionControl ? .card : .shortcut)
                failure = success ? nil : localized("This Space is currently unavailable.")
            } else if let application, await board.system.openApplication(application) {
                failure = nil
            } else if !hasAccess {
                failure = permissionMessage
            } else if let target, await board.system.activateDesktop(target, recent: recentFocus) {
                failure = nil
            } else {
                failure = await board.system.activate(destinationID, allowsMissionControl: allowsMissionControl)
            }
            // Keep the backdrop until macOS confirms focus, then remove both in the same turn.
            hide(preservingShortcutPrefix: preservingShortcutPrefix)
            switchInProgress = false
            model.status = failure
            if failure == nil, application == nil, target?.windowTarget == nil, activeSpace != destinationID {
                lastSpace = activeSpace
                activeSpace = destinationID
            }
            if failure == nil { refreshHistory() }
            if failure != nil, showsFailure, pendingShortcut == nil {
                show(allDisplays: allDisplays, focusDisplay: model.displayID, showsBackdrop: false)
                model.status = failure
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
        commandSession = true
        // Recover a missed modifier-up event only during an active switcher session.
        commandReleaseTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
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
            let delay = TimeInterval(Self.switcherHoldMilliseconds) / 1000
            paletteTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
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

    private func returnToApp(_ target: AppFocus, shortcut: Bool = false) {
        guard !switchInProgress else { return }
        switchInProgress = true
        hide(preservingShortcutPrefix: shortcut)
        Task { @MainActor in
            _ = await board.system.activateQuickly(target, selection: shortcut ? .shortcut : .recent)
            switchInProgress = false
            refreshHistory()
            runPendingShortcut()
        }
    }

    private func openShortcut(_ shortcut: Shortcut) {
        if let action = kit.actions.active.first(where: { $0.value.matches(shortcut) })?.key {
            kit.run(action)
            return
        }
        guard kit.enabled(.board), board.spaceShortcutsEnabled else { return }
        if switchInProgress {
            pendingShortcut = shortcut
            return
        }
        let native = board.system.snapshot()
        // Only ambiguous bindings need an AX lookup to prioritize the focused display.
        var matches = boardsForShortcuts(focusedDisplay: nil).compactMap { model in
            model.placements.first { $0.shortcut?.matches(shortcut) == true }.map { (model, $0) }
        }
        if matches.count > 1, let display = focusedDisplay(in: native),
           let index = matches.firstIndex(where: { $0.0.displayID == display }) {
            matches.swapAt(0, index)
        }
        let recent = recentFocus.compactMap(\.windowID)
        for (model, pin) in matches {
            guard let target = model.shortcutTarget(for: pin, nativeSpaces: native, recentWindows: recent)
            else { continue }
            if let focus = target.activationFocus {
                returnToApp(focus, shortcut: true)
            } else {
                // A desktop has no application window to reopen.
                choose(pin.selectionID, from: model, showsFailure: false, preservingShortcutPrefix: true, target: target)
            }
            return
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
        scheduleMissionControlOrder()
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
                ? board.placements.first { $0.selectionID == board.recording } : nil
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
            let controller = Unmanaged<PultKit>.fromOpaque(reference).takeUnretainedValue()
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
        if type == .scrollWheel { return kit.enabled(.board) && reserveTrackpadScroll(event) }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection(Shortcut.mask)
        if type == .flagsChanged {
            if (code == 54 || code == 55), !flags.contains(.maskCommand) {
                DispatchQueue.main.async { [weak self] in self?.finishCommandSession() }
            }
            updateShortcutHintModifiers(flags)
            return false
        }
        if type == .keyUp {
            if consumedShortcutKeys.remove(code) != nil { return true }
            if code == 48, controlTabIsDown {
                controlTabIsDown = false
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.switchInProgress else { return }
                    if let target = self.recentAppTarget() { self.returnToApp(target) }
                }
                return true
            }
            if code == 48, tabIsDown {
                tabIsDown = false
                repeatTimer?.invalidate()
                repeatTimer = nil
                if !flags.contains(.maskCommand) {
                    DispatchQueue.main.async { [weak self] in self?.finishCommandSession() }
                }
                return true
            }
            return false
        }
        guard type == .keyDown else { return false }
        let repeats = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if repeats, consumedShortcutKeys.contains(code) { return true }
        if kit.actions.recording != nil {
            if !repeats { kit.actions.record(event, code:code) }
            consumedShortcutKeys.insert(code)
            return true
        }
        if kit.actions.skips { return false }
        if board.recordingBoardShortcut || (NSApp.keyWindow as? Palette)?.board?.recording != nil {
            cancelShortcutHint()
            return captureGlobalShortcut(event, code: code, repeats: repeats)
        }
        if code == 53, shortcutHintPanel?.isVisible == true || shortcutHintTimeout != nil || shortcutSequencePending {
            cancelShortcutHint()
            consumedShortcutKeys.insert(code)
            return true
        }
        if code == 53, commandSession || palette != nil {
            if !repeats { DispatchQueue.main.async { [weak self] in self?.hide() } }
            return true
        }
        if kit.enabled(.board), kit.enabled(.shortcuts), board.boardShortcutEnabled, board.boardShortcut.matches(code: code, flags: flags) {
            cancelShortcutHint()
            shortcutSequence.cancel()
            if !repeats { DispatchQueue.main.async { [weak self] in self?.show() } }
            return true
        }
        if kit.enabled(.board), kit.enabled(.shortcuts), board.keyboardEnabled, code == 48, flags == [.maskCommand] || flags == [.maskCommand, .maskShift] {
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
        if !repeats, kit.enabled(.shortcuts), handleSpaceShortcut(code: code, flags: flags) {
            consumedShortcutKeys.insert(code)
            return true
        }
        if !repeats { cancelShortcutHint() }
        if kit.enabled(.board), kit.enabled(.shortcuts), board.controlTabEnabled, code == 48, flags == .maskControl {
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

extension PultKit {
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        cancelShortcutHint()
        clearExternalDrop()
        let current = Set(board.system.displays.map(\.id))
        if current != connectedDisplays { displayHistory.observe(board.system.snapshot()) }
        if kit.enabled(.board),board.separateDisplays {
            for id in connectedDisplays.subtracting(current) {
                displayLayouts.rememberDisconnected(id, targets: observedPins.removeValue(forKey: id) ?? [])
                displayPalettes.removeValue(forKey: id)?.orderOut(nil)
                displayBoards[id] = nil
            }
            returningDisplays.formUnion(current.subtracting(connectedDisplays))
            returningDisplays.formIntersection(current)
        }
        newDisplays.formUnion(current.subtracting(connectedDisplays))
        newDisplays.formIntersection(current)
        connectedDisplays = current
        displayUpdate?.cancel()
        displayUpdate = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self, !Task.isCancelled else { return }
            self.displayUpdate = nil
            let added = self.newDisplays
            self.newDisplays.removeAll()
            if !added.isEmpty, self.kit.enabled(.displays), self.kit.displays.automatic {
                self.kit.displays.applyProfile()
            }
            for id in added {
                self.kit.actions.fire(.display, self.board.system.screen(for:id)?.localizedName ?? id)
            }
            guard self.kit.enabled(.board) else { return }
            if !self.switchInProgress, self.palette != nil || self.showsAllDisplays {
                self.show(allDisplays: self.showsAllDisplays, focusDisplay: self.palette?.board?.displayID,
                          resetSelection: false)
            } else if self.board.separateDisplays {
                self.refreshDisplayBoards()
            }
            self.restoreDisplaysIfIdle()
            self.requestMissionControlOrder()
        }
    }

    private func changeDisplayLayout() {
        hide()
        displayBoards.removeAll()
        displayPalettes.removeAll()
        fullScreenDetection?.cancel()
        fullScreenDetection = nil
        if kit.enabled(.board), board.separateDisplays {
            connectedDisplays = Set(board.system.displays.map(\.id))
            let native = board.system.snapshot()
            knownFullScreenSpaces = Set(native.filter { $0.fullscreenTileCount != nil && $0.windowID != nil }.map(\.id))
            refreshDisplayBoards(nativeSpaces: native)
        } else {
            knownFullScreenSpaces.removeAll()
            returningDisplays.removeAll()
            observedPins.removeAll()
        }
        requestMissionControlOrder()
    }

    private func refreshDisplayBoards(nativeSpaces: [Space]? = nil) {
        guard kit.enabled(.board),board.separateDisplays else { return }
        let displays = board.system.displays.map(\.id)
        guard let primary = displays.first else { return }
        let native = nativeSpaces ?? board.system.snapshot()
        let windows = native.isEmpty ? [] : board.system.openWindows(in: native)
        let recent = recentFocus.compactMap(\.windowID)
        if !displayLayouts.hasGrids {
            board.refresh(recentWindows: recent, nativeSpaces: native, openWindows: windows)
            var grids = Dictionary(uniqueKeysWithValues: displays.map {
                ($0, DisplayLayout(zoom: board.gridZoom.rawValue))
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
                model.gridDidChange = { [weak self] in
                    self?.reconcileGridEdits()
                    self?.requestMissionControlOrder()
                }
                displayBoards[id] = model
            }
            model.refresh(recentWindows: recent, nativeSpaces: native, openWindows: windows, cardOwners: cardOwners)
            rememberPins(on: id)
        }
        refreshConnectedPinnedApps()
    }

    private func reconcileGridEdits() {
        let displays = board.system.displays.map(\.id)
        let live = displayBoards.values.flatMap(\.spaces)
        let owners = displayLayouts.reconcileConnectedGrids(on: displays, for: live)
        for (id, model) in displayBoards {
            model.useSavedPlacements(displayLayouts.layout(for: id).placements, owners: owners)
        }
        refreshConnectedPinnedApps()
        for id in displays { rememberPins(on: id) }
    }

    private func refreshConnectedPinnedApps() {
        let models = displayBoards.values
        let bundles = Set(models.flatMap { $0.placements.filter { $0.kind != .window }.compactMap(\.bundleID) })
        let windows = Set(models.flatMap { $0.placements.filter { $0.kind == .window }.compactMap(\.windowIdentity) })
        for model in models {
            let local = model.placements.filter { $0.kind == .window }.compactMap(\.windowIdentity)
            model.useConnectedPinnedApps(bundles, otherWindows: windows.subtracting(local))
        }
    }

    private func rememberPins(on id: String) {
        guard let model = displayBoards[id] else { return }
        observedPins[id] = model.placements.compactMap { model.pinnedTargets[$0.spaceID] }
    }

    private func rememberFocusedDisplayWindow(_ focus: AppFocus, in space: Space) {
        guard board.separateDisplays, Set(board.system.displays.map(\.id)) == connectedDisplays,
              let bundle = focus.app.bundleIdentifier, let windowID = focus.windowID else { return }
        let display = space.displayID
        let target = Space(id: space.id, nativeID: space.nativeID, displayID: display,
                           displayName: space.displayName, ordinal: space.ordinal, name: space.name,
                           app: focus.app, bundleID: bundle, current: space.current, windowID: windowID)
        guard let identity = target.windowIdentity else { return }
        for id in Array(observedPins.keys) where id != display {
            observedPins[id]?.removeAll { $0.windowIdentity == identity }
        }
        if displayBoards[display]?.placements.contains(where: { $0.kind != .window && $0.bundleID == bundle }) == true {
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
        guard !flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty else {
            shortcutSequence.cancel()
            return false
        }
        let enabledModels = kit.enabled(.board) && board.spaceShortcutsEnabled ? models : []
        let guides = canShowShortcutHint
        let boardKeys = enabledModels.lazy.flatMap { $0.placements.lazy.compactMap(\.shortcut) }
        let action: SpaceShortcutSequence.Action
        if kit.actions.bindings.isEmpty {
            action = shortcutSequence.receive(code: code, flags: flags, at: .now, bindings: boardKeys, defersSingle: guides)
        } else {
            action = shortcutSequence.receive(code: code, flags: flags, at: .now,
                bindings: Array(boardKeys) + kit.actions.active.values, defersSingle: guides)
        }
        switch action {
        case .unhandled:
            return false
        case .waitForSecond(let stroke):
            if guides {
                shortcutHintTimeout?.cancel()
                shortcutHintTimeout = nil
                // Filter an existing guide immediately. A quick chord should never build one.
                scheduleShortcutHint(.firstStroke(stroke))
            }
            return true
        case .activate(let binding):
            cancelShortcutHint(preservingSequence: true)
            DispatchQueue.main.async { [weak self] in self?.openShortcut(binding) }
            return true
        }
    }

    private var shortcutSequencePending: Bool {
        if case .firstStroke = shortcutHintFilter { return true }
        return false
    }

    private var canShowShortcutHint: Bool {
        kit.enabled(.shortcuts) && !kit.actions.skips && board.shortcutHintsEnabled && (board.spaceShortcutsEnabled || !kit.actions.active.isEmpty) && !board.recordingBoardShortcut &&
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
                scheduleShortcutHint(filter)
            }
            return
        }
        let filter = ShortcutHintFilter.modifiers(flags)
        guard filter != shortcutHintFilter else { return }
        let models = board.separateDisplays ? Array(displayBoards.values) : [board]
        guard !flags.isEmpty, kit.actions.active.values.contains(where:filter.includes) || (kit.enabled(.board) && board.spaceShortcutsEnabled && models.contains(where: { model in
            model.placements.contains { $0.shortcut.map(filter.includes) == true }
        })) else { cancelShortcutHint(); return }
        // Most ordinary shortcuts and ⌘Tab are entered before this delay expires.
        scheduleShortcutHint(filter)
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

    private func scheduleShortcutHint(_ filter: ShortcutHintFilter) {
        let delay: Duration = shortcutHintPanel?.isVisible == true ? .zero : .milliseconds(Self.switcherHoldMilliseconds)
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
            for (action, binding) in kit.actions.active.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                let key = "command-" + action.id
                let pin = Placement(spaceID:key, bundleID:nil, name:action.name, cell:Cell(row:0,column:0),shortcut:binding)
                let item = Space(id:key,nativeID:0,displayID:"",displayName:"PultKit",ordinal:0,name:action.name,
                                 app:nil,bundleID:nil,current:false,previewSymbol:action.tool.symbol)
                shortcutHintCandidates.append(.init(placement:pin,shortcut:binding,space:item))
            }
            for model in boardsForShortcuts(focusedDisplay: display) where kit.enabled(.board) && board.spaceShortcutsEnabled {
                for placement in model.placements.sorted(by: { $0.cell < $1.cell }) {
                    guard let shortcut = placement.shortcut else { continue }
                    let space = model.shortcutPreview(for: placement)
                    guard space != nil || model.showsInactiveCards else { continue }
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
        guard let screen = shortcutHintScreen, !matches.isEmpty else {
            hideShortcutHintPanel()
            return
        }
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

    private func scheduleFullScreenRestore() {
        guard kit.enabled(.board) else { return }
        guard board.separateDisplays, !switchInProgress else { return }
        fullScreenDetection?.cancel()
        fullScreenDetection = Task { @MainActor [weak self] in
            // Let macOS finish assigning the new Space its window and display.
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.fullScreenDetection = nil
            await self.restoreNewFullScreenSpace()
        }
    }

    private func restoreNewFullScreenSpace() async {
        guard board.separateDisplays else { return }
        let native = board.system.snapshot()
        let fullScreen = native.filter { $0.fullscreenTileCount != nil && $0.windowID != nil }
        let newSpaces = fullScreen.filter { !knownFullScreenSpaces.contains($0.id) }
        knownFullScreenSpaces = Set(fullScreen.map(\.id))
        guard !switchInProgress, palette == nil, displayUpdate == nil, board.authorized,
              let front = NSWorkspace.shared.frontmostApplication else { return }
        let candidates = newSpaces.filter { $0.current && $0.app?.processIdentifier == front.processIdentifier }
        let activeID = board.system.activeID(in: native)
        guard let candidate = candidates.first(where: { $0.id == activeID }) ?? (candidates.count == 1 ? candidates.first : nil),
              let destination = displayLayouts.fullScreenDestination(for: candidate, in: native, connected: connectedDisplays)
        else { return }
        if destination == candidate.displayID {
            displayLayouts.rememberFullScreenWindow(candidate, on: destination)
            requestMissionControlOrder()
            return
        }
        switchInProgress = true
        defer {
            switchInProgress = false
            refreshHistory()
            runPendingShortcut()
        }
        guard let moved = try? await board.system.moveToDisplay(candidate, displayID: destination) else { return }
        displayLayouts.rememberFullScreenWindow(moved, on: destination)
        requestMissionControlOrder()
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier {
            _ = await board.system.focusMovedSpace(moved)
        }
    }

    private func restoreDisplaysIfIdle() {
        guard kit.enabled(.board) else { return }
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
                self.scheduleMissionControlOrder()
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
                let replacement = native.first { space in
                    DisplayReturn.key(for: space) == target.key &&
                        self.displayLayouts.fullScreenDestination(for: space, in: native, connected: self.connectedDisplays) == destination
                }
                guard let space = spaces.first(where: target.matches) ?? replacement else { continue }
                if space.displayID != destination {
                    guard let moved = try? await self.board.system.moveToDisplay(space, displayID: destination) else { continue }
                    if moved.id != space.id, space.bundleID == nil { self.updateMovedDesktop(space.id, to: moved) }
                    if moved.fullscreenTileCount == 1 { self.displayLayouts.rememberFullScreenWindow(moved, on: destination) }
                }
                self.displayLayouts.finishReturn(target, to: destination)
            }
        }
    }
}
