import AppKit
import ApplicationServices
import Carbon
import ServiceManagement
import SwiftUI

@MainActor
final class Palette: NSPanel {
    weak var controller: Spaceboard?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, controller?.handlePaletteKey(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        controller?.captureSpaceShortcut(event) == true || super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class SettingsWindow: NSWindow {
    weak var board: Board?

    override func sendEvent(_ event: NSEvent) {
        if !captureBoardShortcut(event) { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        captureBoardShortcut(event) || super.performKeyEquivalent(with: event)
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
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var poll: Timer?
    private var tabIsDown = false
    private var controlTabIsDown = false
    private var recordedKeysDown: Set<UInt16> = []
    private var repeatTimer: Timer?

    static func main() {
        let adapter = Spaces()
        if CommandLine.arguments.contains("--list-spaces") {
            let entries = adapter.snapshot()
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
                                       support: CommandLine.arguments.contains("--support"))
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
        updateMenu()
        workspaceObservers = [NSWorkspace.didActivateApplicationNotification,
                              NSWorkspace.activeSpaceDidChangeNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.refreshHistory() }
            }
        }
        refreshHistory()
        startTap()
        poll = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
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
        poll?.invalidate()
        repeatTimer?.invalidate()
        paletteTimer?.invalidate()
        stopOutsideClickMonitoring()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        stopObservingWindow()
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let eventTap { CFMachPortInvalidate(eventTap) }
    }

    private func tick() {
        refreshHistory()
        let permission = board.system.hasAccess
        if permission != board.authorized { board.authorized = permission }
        if permission && eventTap == nil { startTap() }
        if !permission && commandSession { hide() }
        if settingsWindow?.isVisible == true { refreshLogin() }
        if commandSession && !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) {
            finishCommandSession()
        }
    }

    private func refreshHistory() {
        guard palette?.isVisible != true, !switchInProgress else { return }
        let list = board.system.snapshot()
        if let id = board.system.activeID(in: list), id != activeSpace {
            lastSpace = activeSpace
            activeSpace = id
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular else { return }
        observeWindow(of: app)
        let window = board.system.focusedWindow(of: app)
        // Some apps briefly report no window while activating or changing Spaces.
        if window == nil, recentFocus.first?.app.processIdentifier == app.processIdentifier,
           recentFocus.first?.window != nil { return }
        let focus = AppFocus(app: app, window: window, spaceID: activeSpace)
        let spaceID = board.system.space(of: focus, in: list)?.id ?? activeSpace
        remember(AppFocus(app: app, window: window, spaceID: spaceID))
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
    @objc private func openAccess() { board.system.requestAccess() }

    @objc private func toggleKeyboard() {
        setKeyboard(!board.keyboardEnabled)
    }

    private func setKeyboard(_ enabled: Bool) {
        board.keyboardEnabled = enabled
        if enabled { requestKeyboardAccess() }
        else if commandSession { hide() }
        updateMenu()
    }

    private func requestKeyboardAccess() {
        startTap()
        if !board.authorized {
            openAccess()
        } else if eventTap == nil {
            _ = CGRequestListenEventAccess()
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
        refreshLogin()
        board.authorized = board.system.hasAccess
        if settingsWindow == nil {
            let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 430),
                                        styleMask: [.titled, .closable, .resizable],
                                        backing: .buffered, defer: false)
            window.title = localized("Spaceboard Settings")
            window.board = board
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(
                board: board,
                setKeyboard: { [weak self] enabled in self?.setKeyboard(enabled) },
                setLogin: { [weak self] enabled in self?.setLogin(enabled) },
                requestKeyboardAccess: { [weak self] in self?.requestKeyboardAccess() }
            ))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func updateMenu() {
        let menu = NSMenu()
        let show = NSMenuItem(title: localized("Open board"), action: #selector(openPalette), keyEquivalent: "")
        let keyboard = NSMenuItem(title: localized("Use ⌘Tab for Spaces"),
                                  action: #selector(toggleKeyboard), keyEquivalent: "")
        keyboard.state = board.keyboardEnabled ? .on : .off
        let settings = NSMenuItem(title: localized("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        for item in [show, settings, keyboard] {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: localized("Quit Spaceboard"),
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        statusItem?.menu = menu
    }

    private func show() {
        guard !switchInProgress else { return }
        if palette?.isVisible != true {
            board.query = ""
            board.editing = false
            board.recording = nil
            board.selected = nil
        }
        board.refresh()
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
                board: board, choose: { [weak self] id in self?.choose(id, allowsMissionControl: true) },
                close: { [weak self] in self?.hide() },
                enableKeyboard: { [weak self] in self?.setKeyboard(true) },
                openSettings: { [weak self] in self?.openSettings() }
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
        if let display {
            let frame = display.visibleFrame
            let width = min(frame.width - 32, 1040)
            let height = min(frame.height - 44, max(430, min(780, CGFloat(board.rows * 92 + 124))))
            palette?.setFrame(NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                                     width: width, height: height), display: true)
        }
        palette?.makeKeyAndOrderFront(nil)
        palette?.orderFrontRegardless()
        startOutsideClickMonitoring()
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
        commandSession = false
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

    private func choose(_ id: String, allowsMissionControl: Bool = false, showsFailure: Bool = true) {
        guard !switchInProgress else { return }
        board.status = nil
        guard board.system.hasAccess else {
            board.status = localized("Spaceboard needs permission to switch Spaces.")
            if showsFailure { show() }
            return
        }
        switchInProgress = true
        hide()
        Task { @MainActor in
            let failure = await board.system.activate(id, allowsMissionControl: allowsMissionControl)
            // AppKit and Mission Control can complete on different run-loop turns.
            // A late verification must not bring the dismissed board back.
            hide()
            switchInProgress = false
            board.status = failure
            if failure == nil, activeSpace != id {
                lastSpace = activeSpace
                activeSpace = id
            }
            if failure == nil { refreshHistory() }
            if failure != nil, !allowsMissionControl, showsFailure {
                // Keep the destination available for an explicit click if the direct switch failed.
                show()
                board.selected = id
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
        if let activeSpace, board.matches.contains(where: { $0.id == activeSpace }) {
            board.selected = activeSpace
        }
        let recentSpace = quickReturn.flatMap { board.system.space(of: $0, in: board.spaces)?.id }
        if !backward, let id = recentSpace ?? lastSpace, board.matches.contains(where: { $0.id == id }) {
            board.selected = id
        } else {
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
        }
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
        guard eventTap == nil, board.system.hasAccess else { return }
        let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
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

    private func handleGlobal(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Spaces.navigationEventTag else { return false }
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
        if board.spaceShortcutsEnabled,
           board.placements.contains(where: { $0.shortcut?.matches(code: code, flags: flags) == true }) {
            if !repeats {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    board.refresh()
                    if let id = board.placements.first(where: {
                        $0.shortcut?.matches(code: code, flags: flags) == true
                    })?.spaceID { choose(id, showsFailure: false) }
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
