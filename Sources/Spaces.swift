import AppKit
import ApplicationServices
import Carbon
import Darwin

struct Space: Identifiable {
    let id: String
    let nativeID: Int
    let displayID: String
    let displayName: String
    let ordinal: Int
    let name: String
    let app: NSRunningApplication?
    let bundleID: String?
    let current: Bool
    var windowID: CGWindowID? = nil
    var previewSymbol: String? = nil
    var previewIcon: NSImage? = nil
    var windowTarget: AppFocus? = nil
    var windowTitle: String? = nil

    var windowIdentity: WindowIdentity? {
        guard let app, let windowID, let launchedAt = app.launchDate else { return nil }
        return WindowIdentity(id: windowID, pid: app.processIdentifier, launchedAt: launchedAt)
    }
}

struct WindowIdentity: Codable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let launchedAt: Date

}

struct AppFocus {
    let app: NSRunningApplication
    let window: AXUIElement?
    let spaceID: String?
    var windowID: CGWindowID? = nil

    func matches(_ other: AppFocus) -> Bool {
        guard app.processIdentifier == other.app.processIdentifier else { return false }
        if let windowID, let otherID = other.windowID { return windowID == otherID }
        if let window, let otherWindow = other.window { return CFEqual(window, otherWindow) }
        return window == nil && other.window == nil && spaceID == other.spaceID
    }
}

enum SpaceMoveError: LocalizedError {
    case unavailable
    case lastDesktop

    var errorDescription: String? {
        switch self {
        case .unavailable: localized("macOS did not move this Space to the selected display.")
        case .lastDesktop: localized("Each display needs at least one desktop.")
        }
    }
}

@MainActor
final class Spaces {
    static let navigationEventTag: Int64 = 0x5350_4143_4542
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private let connection: MainConnection?
    private let copySpaces: CopySpaces?
    private let activeSpace: (@convention(c) (Int32) -> UInt64)?
    private let copyWindowSpaces: (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?)?
    private let windowNumber: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)?
    private let activateWindow: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError)?
    private let processSerial: (@convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus)?

    init() {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
        let library = dlopen(path, RTLD_LAZY | RTLD_LOCAL)
        let main = library.flatMap { dlsym($0, "SLSMainConnectionID") }
        let copy = library.flatMap { dlsym($0, "SLSCopyManagedDisplaySpaces") }
        connection = main.map { unsafeBitCast($0, to: MainConnection.self) }
        copySpaces = copy.map { unsafeBitCast($0, to: CopySpaces.self) }
        activeSpace = library.flatMap { dlsym($0, "SLSGetActiveSpace") }.map {
            unsafeBitCast($0, to: (@convention(c) (Int32) -> UInt64).self)
        }
        copyWindowSpaces = library.flatMap { dlsym($0, "SLSCopySpacesForWindows") }.map {
            unsafeBitCast($0, to: (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
        }
        let processSymbols = dlopen(nil, RTLD_LAZY)
        windowNumber = dlsym(processSymbols, "_AXUIElementGetWindow").map {
            unsafeBitCast($0, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
        }
        activateWindow = library.flatMap { dlsym($0, "_SLPSSetFrontProcessWithOptions") }.map {
            unsafeBitCast($0, to: (@convention(c) (
                UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32
            ) -> CGError).self)
        }
        processSerial = dlsym(processSymbols, "GetProcessForPID").map {
            unsafeBitCast($0, to: (@convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus).self)
        }
    }

    func activeID(in spaces: [Space]) -> String? {
        if let connection, let activeSpace, let native = Int(exactly: activeSpace(connection())),
           let live = spaces.first(where: { $0.nativeID == native }) { return live.id }
        let focus = NSScreen.main.flatMap(displayID)
        return spaces.first { $0.current && $0.displayID == focus }?.id
            ?? spaces.first(where: \.current)?.id
    }

    static func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func displayID(_ screen: NSScreen) -> String? {
        guard let id = Self.screenID(screen),
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil, uuid) else { return nil }
        return (text as String).uppercased()
    }

    func screen(for id: String) -> NSScreen? {
        if id == "MAIN" {
            return NSScreen.screens.first
        }
        return NSScreen.screens.first { displayID($0) == id }
    }

    var displays: [(id: String, name: String)] {
        NSScreen.screens.compactMap { screen in displayID(screen).map { ($0, screen.localizedName) } }
    }

    func display(at point: NSPoint) -> String? {
        NSScreen.screens.first { $0.frame.contains(point) }.flatMap(displayID)
    }

    func snapshot() -> [Space] {
        let displays = managedDisplays()

        let primaryID = NSScreen.screens.first.flatMap(displayID)
        let ordered = displays.sorted { first, second in
            let lhs = (first["Display Identifier"] as? String ?? "").uppercased()
            let rhs = (second["Display Identifier"] as? String ?? "").uppercased()
            if lhs == primaryID { return rhs != primaryID }
            if rhs == primaryID { return false }
            return lhs < rhs
        }

        var spaces: [Space] = []
        var desktopNumber = 0
        for (index, display) in ordered.enumerated() {
            let identifier = (display["Display Identifier"] as? String ?? "MAIN").uppercased()
            let name = screen(for: identifier)?.localizedName ?? localized("Display %d", index + 1)
            let entries = display["Spaces"] as? [[String: Any]] ?? []
            let current = Self.nativeID(display["Current Space"] as? [String: Any] ?? [:])
            var ordinal = 0
            for entry in entries {
                guard let native = Self.nativeID(entry), let type = entry["type"] as? Int,
                      type == 0 || type == 4 else { continue }
                let tiles = entry["TileLayoutManager"] as? [String: Any]
                let firstTile = (tiles?["TileSpaces"] as? [[String: Any]])?.first
                let pid = (entry["pid"] as? NSNumber ?? firstTile?["pid"] as? NSNumber)?.int32Value
                let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
                let bundle = app?.bundleIdentifier
                let uuid = (entry["uuid"] as? String).flatMap { UUID(uuidString: $0) }?.uuidString
                let windowID = (firstTile?["TileWindowID"] as? NSNumber ?? entry["fs_wid"] as? NSNumber)?.uint32Value

                let title: String
                if type == 0 {
                    desktopNumber += 1
                    title = localized("Desktop %d", desktopNumber)
                } else {
                    title = app.map(appName) ?? firstTile?["appName"] as? String ?? localized("Full-screen window")
                }
                spaces.append(Space(id: uuid ?? "session:\(native)", nativeID: native,
                                    displayID: identifier, displayName: name, ordinal: ordinal,
                                    name: title, app: app, bundleID: bundle,
                                    current: current == native, windowID: windowID))
                ordinal += 1
            }
        }
        var seen = Set<String>()
        return spaces.filter { seen.insert($0.id).inserted }
    }

    private static func nativeID(_ item: [String: Any]) -> Int? {
        item["ManagedSpaceID"] as? Int ?? item["id64"] as? Int
    }

    private func managedDisplays() -> [[String: Any]] {
        guard let connection, let copySpaces else { return [] }
        return copySpaces(connection())?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    private func isVisible(_ space: Space) -> Bool {
        managedDisplays().contains { display in
            let id = (display["Display Identifier"] as? String ?? "MAIN").uppercased()
            return id == space.displayID &&
                Self.nativeID(display["Current Space"] as? [String: Any] ?? [:]) == space.nativeID
        }
    }

    var hasAccess: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

    func requestAccess() {
        let key = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(page)
        }
    }

    func focusedWindow(of app: NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.1)
        return attribute(root, kAXFocusedWindowAttribute).flatMap {
            CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeDowncast($0, to: AXUIElement.self) : nil
        }
    }

    func openWindows(in spaces: [Space], matching bundle: String? = nil) -> [Space] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != nil &&
                $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                (bundle == nil || $0.bundleIdentifier == bundle)
        }
        let byPID = Dictionary(uniqueKeysWithValues: apps.map { ($0.processIdentifier, $0) })
        let front = NSWorkspace.shared.frontmostApplication
        let focusedID = front.flatMap { focusedWindow(of: $0) }.flatMap { id(of: $0) }
        let fullscreenIDs = Set(spaces.compactMap(\.windowID))
        let desktops = spaces.filter { $0.app == nil && $0.windowID == nil }
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        var titles: [CGWindowID: String] = [:]
        var regular: [Space] = []
        for window in windows {
            guard let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            let title = window[kCGWindowName as String] as? String
            if fullscreenIDs.contains(id) {
                titles[id] = title
                continue
            }
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let app = byPID[pid], (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 160, frame.height >= 100
            else { continue }
            let memberships = spaceIDs(of: id)
            let display = screen(overlapping: frame).flatMap(displayID)
            let matching = desktops.filter { memberships.contains($0.nativeID) }
            let desktop = matching.first(where: { $0.displayID == display && $0.current })
                ?? matching.first(where: { $0.displayID == display }) ?? matching.first
            // Some window tabs have a WindowServer window but no independent Space membership.
            guard desktop != nil || (title?.isEmpty == false &&
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 1) else { continue }
            let target = AppFocus(app: app, window: nil, spaceID: desktop?.id, windowID: id)
            let screenName = display.flatMap { screen(for: $0)?.localizedName } ?? ""
            regular.append(Space(id: "window:\(pid):\(id)", nativeID: desktop?.nativeID ?? 0,
                                 displayID: desktop?.displayID ?? display ?? "",
                                 displayName: desktop?.displayName ?? screenName, ordinal: desktop?.ordinal ?? 0,
                                 name: appName(app), app: app, bundleID: app.bundleIdentifier,
                                 current: desktop?.current != false && app.isActive && focusedID == id, windowID: id,
                                 windowTarget: target, windowTitle: title))
        }
        return spaces.map { space in
            var space = space
            space.windowTitle = space.windowID.flatMap { titles[$0] }
            return space
        } + regular
    }

    private func appName(_ app: NSRunningApplication) -> String {
        // The Codex app's bundle still declares ChatGPT as its display name.
        if app.bundleIdentifier == "com.openai.codex" { return "Codex" }
        return app.localizedName ?? localized("Full-screen window")
    }

    func recentAppTarget(from history: [AppFocus], frontPID: pid_t?, activeID: String?,
                         in spaces: [Space]) -> AppFocus? {
        guard let lastApp = history.first(where: { !$0.app.isTerminated && $0.app.processIdentifier != frontPID })
        else { return nil }
        let windows = history.lazy.filter { $0.app.processIdentifier == lastApp.app.processIdentifier }
        let previous = windows.first(where: { hasWindow($0) }) ?? lastApp
        let current = history.first { $0.app.processIdentifier == frontPID }.flatMap { space(of: $0, in: spaces) }
            ?? spaces.first { $0.id == activeID }
        // Prefer a remembered local window when the last window is already visible elsewhere.
        if let current, let last = space(of: previous, in: spaces), last.current, last.displayID != current.displayID,
           let local = windows.first(where: { focus in
               guard let space = space(of: focus, in: spaces), space.displayID == current.displayID else { return false }
               return hasWindow(focus) || space.app?.processIdentifier == focus.app.processIdentifier
           }) {
            return local
        }
        return previous
    }

    private func hasWindow(_ focus: AppFocus) -> Bool {
        focus.window.map { attribute($0, kAXRoleAttribute) != nil } ?? false
    }

    func windowID(for focus: AppFocus) -> CGWindowID? {
        focus.windowID ?? focus.window.flatMap { id(of: $0) }
    }

    func space(of focus: AppFocus, in spaces: [Space]) -> Space? {
        guard let window = focus.window else { return spaces.first { $0.id == focus.spaceID } }
        let nativeIDs = spaceIDs(of: window)
        let candidates = spaces.filter { nativeIDs.contains($0.nativeID) }
        let screen = screen(of: window)
        let display = screen.flatMap(displayID)
        if candidates.count == 1 { return candidates.first }
        return candidates.first { $0.displayID == display && $0.current }
            ?? candidates.first { $0.id == focus.spaceID }
            ?? candidates.first
            ?? spaces.first { $0.id == focus.spaceID && (display == nil || $0.displayID == display) }
            ?? spaces.first { $0.current && $0.displayID == display }
    }

    private func id(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let windowNumber, windowNumber(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    private func spaceIDs(of window: AXUIElement) -> Set<Int> {
        id(of: window).map { spaceIDs(of: $0) } ?? []
    }

    private func spaceIDs(of id: CGWindowID) -> Set<Int> {
        guard let connection, let copyWindowSpaces,
              let numbers = copyWindowSpaces(connection(), 0x7, [NSNumber(value: id)] as CFArray)?
                .takeRetainedValue() as? [NSNumber] else { return [] }
        return Set(numbers.map(\.intValue))
    }

    private func screen(of window: AXUIElement) -> NSScreen? {
        guard let position = axPoint(window), let size = axSize(window) else { return nil }
        return screen(overlapping: CGRect(origin: position, size: size))
    }

    private func screen(overlapping frame: CGRect) -> NSScreen? {
        return NSScreen.screens.compactMap { screen -> (NSScreen, CGFloat)? in
            guard let id = Self.screenID(screen) else { return nil }
            let overlap = frame.intersection(CGDisplayBounds(id))
            return overlap.isNull || overlap.isEmpty ? nil : (screen, overlap.width * overlap.height)
        }.max { $0.1 < $1.1 }?.0
    }

    private func appWindows(_ app: NSRunningApplication) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.1)
        return attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    private func window(for space: Space, in app: NSRunningApplication) -> AXUIElement? {
        let windows = appWindows(app)
        if let id = space.windowID { return windows.first { self.id(of: $0) == id } }
        return windows.first { spaceIDs(of: $0).contains(space.nativeID) }
    }

    private func activateExactWindow(_ id: CGWindowID, in app: NSRunningApplication) -> Bool {
        guard let activateWindow, let processSerial else { return false }
        var process = ProcessSerialNumber()
        guard processSerial(app.processIdentifier, &process) == noErr else { return false }
        // Flag 0x200 identifies an activation requested by the user.
        return activateWindow(&process, id, 0x200) == .success
    }

    private func raise(_ window: AXUIElement) {
        AXUIElementSetMessagingTimeout(window, 0.1)
        if attribute(window, kAXMinimizedAttribute) as? Bool == true {
            _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    private func focusWindow(_ windowID: CGWindowID, in app: NSRunningApplication, on space: Space?,
                             accessibilityWindow: AXUIElement? = nil) async -> Bool {
        func isFocused() -> Bool {
            guard app.isActive, space.map(isVisible) != false, let window = focusedWindow(of: app)
            else { return false }
            guard id(of: window) == windowID else { return false }
            if space != nil { return true }
            let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]] ?? []
            return (windows.first?[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true
        }
        func waitForFocus(_ intervals: [Int64]) async -> Bool {
            for delay in intervals {
                if isFocused() { return true }
                try? await Task.sleep(for: .milliseconds(delay))
            }
            return isFocused()
        }

        if isFocused() { return true }
        if activateExactWindow(windowID, in: app), await waitForFocus([20, 40, 80]) { return true }
        if space.map(isVisible) == false { return false }
        let focused = focusedWindow(of: app)
        let exactFocus = focused.flatMap { id(of: $0) == windowID ? $0 : nil }
        guard let window = accessibilityWindow ?? exactFocus ?? appWindows(app).first(where: { id(of: $0) == windowID })
        else { return false }
        raise(window)
        // A minimized window may only accept exact activation after it has been restored.
        if !isFocused() { _ = activateExactWindow(windowID, in: app) }
        return await waitForFocus([20, 50, 100])
    }

    func activate(_ focus: AppFocus, allowsMissionControl: Bool = false) async -> Bool {
        let app = focus.app
        guard !app.isTerminated else { return false }
        let live = snapshot()
        let target = space(of: focus, in: live)
        guard let windowID = windowID(for: focus) else {
            if focus.window != nil { return false }
            if let target, target.app?.processIdentifier == app.processIdentifier {
                return await activate(target.id, allowsMissionControl: allowsMissionControl) == nil
            }
            return app.activate()
        }
        if await focusWindow(windowID, in: app, on: target, accessibilityWindow: focus.window) { return true }
        guard let target, await navigate(to: target, allowsMissionControl: allowsMissionControl) else { return false }
        return await focusWindow(windowID, in: app, on: target, accessibilityWindow: focus.window)
    }

    func activate(_ id: String, allowsMissionControl: Bool) async -> String? {
        guard hasAccess else { return localized("Allow Spaceboard to control your Mac in Privacy & Security.") }
        guard let target = snapshot().first(where: { $0.id == id })
        else { return localized("This Space is currently unavailable.") }

        if let app = target.app {
            let exact = target.windowID ?? window(for: target, in: app).flatMap { self.id(of: $0) }
            if let exact {
                if await focusWindow(exact, in: app, on: target) { return nil }
                if await navigate(to: target, allowsMissionControl: allowsMissionControl),
                   await focusWindow(exact, in: app, on: target) {
                    return nil
                }
            }
        } else {
            if await navigate(to: target, allowsMissionControl: allowsMissionControl) { return nil }
        }

        if !allowsMissionControl {
            return localized("Could not switch directly. Click the card to try with Mission Control.")
        }
        return localized("macOS did not confirm the switch to “%@”. Try again.", target.name)
    }

    private func navigate(to target: Space, allowsMissionControl: Bool) async -> Bool {
        if isVisible(target) { return true }
        if await waitForReleasedModifiers() {
            if await moveWithSwipe(to: target) { return true }
            if await moveWithKeyboard(to: target) { return true }
        }
        if isVisible(target) { return true }
        guard allowsMissionControl else { return false }
        return await selectInMissionControl(target)
    }

    private func moveWithSwipe(to target: Space) async -> Bool {
        guard #available(macOS 27.0, *), display(at: NSEvent.mouseLocation) == target.displayID else { return false }
        let live = snapshot().filter { $0.displayID == target.displayID }
        guard let current = live.first(where: \.current),
              let destination = live.first(where: { $0.id == target.id }) else { return false }
        let offset = destination.ordinal - current.ordinal
        if offset == 0 { return true }

        // Queue the complete transition before the Dock can focus an intermediate app.
        for _ in 0..<abs(offset) {
            guard SpaceSwipe.post(towardHigherOrdinal: offset > 0) else { return false }
        }
        guard await waitUntilVisible(destination, attempts: 13) else { return false }
        try? await Task.sleep(for: .milliseconds(180))
        return isVisible(destination)
    }

    private func moveWithKeyboard(to target: Space) async -> Bool {
        let live = snapshot()
        guard focusedDisplay(in: live) == target.displayID,
              let start = live.first(where: { $0.displayID == target.displayID && $0.current }),
              let destination = live.first(where: { $0.id == target.id && $0.displayID == target.displayID })
        else { return false }
        let offset = destination.ordinal - start.ordinal
        if offset == 0 { return true }
        guard abs(offset) == 1, await postSpaceShortcut(right: offset > 0) else { return false }
        return await waitUntilVisible(destination, attempts: 13)
    }

    private func waitForReleasedModifiers() async -> Bool {
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        for _ in 0..<24 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty
    }

    private func focusedDisplay(in spaces: [Space]) -> String? {
        let id = activeID(in: spaces)
        return spaces.first { $0.id == id }?.displayID
    }

    private func postSpaceShortcut(right: Bool) async -> Bool {
        let shortcuts = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        let binding = shortcuts?[right ? "81" : "79"] as? [String: Any]
        guard binding?["enabled"] as? Bool != false else { return false }
        let value = binding?["value"] as? [String: Any]
        let keys = value?["parameters"] as? [NSNumber] ?? []
        let key = keys.count == 3 ? keys[1].uint16Value : (right ? 124 : 123)
        var flags = keys.count == 3 ? CGEventFlags(rawValue: keys[2].uint64Value) : [.maskControl, .maskSecondaryFn]
        if key == 123 || key == 124 { flags.insert(.maskNumericPad) }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            else { return false }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.navigationEventTag)
            event.post(tap: .cghidEventTap)
            if down { try? await Task.sleep(for: .milliseconds(30)) }
        }
        return true
    }

    private func waitUntilVisible(_ target: Space, attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            if isVisible(target) { return true }
            try? await Task.sleep(for: .milliseconds(65))
        }
        return isVisible(target)
    }

    private func selectInMissionControl(_ target: Space) async -> Bool {
        let live = snapshot()
        guard let space = live.first(where: { $0.id == target.id }),
              let screen = screen(for: space.displayID),
              let display = Self.screenID(screen),
              let launcher = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher")
        else { return false }
        let expected = live.filter { $0.displayID == space.displayID }.count
        let frame = CGDisplayBounds(display)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let openedHere = missionControlDisplays().isEmpty
        if openedHere {
            _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: configuration)
        }

        for _ in 0..<24 {
            if isVisible(space) { return true }
            if let strip = missionControlStrip(over: frame) {
                let buttons = strip.tiles
                if buttons.count == expected && buttons.indices.contains(space.ordinal) {
                    let result = AXUIElementPerformAction(buttons[space.ordinal], kAXPressAction as CFString)
                    if result == .success || result == .cannotComplete {
                        if await waitUntilVisible(space, attempts: 20) { return true }
                        break
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(40))
        }

        if openedHere && !missionControlDisplays().isEmpty {
            _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: configuration)
        }
        return await waitUntilVisible(space, attempts: 4)
    }

    func moveToDisplay(_ id: String, displayID destination: String) async throws -> Space {
        let live = snapshot()
        guard hasAccess, let space = live.first(where: { $0.id == id }), space.displayID != destination,
              let sourceFrame = displayFrame(space.displayID), let targetFrame = displayFrame(destination),
              let launcher = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher")
        else { throw SpaceMoveError.unavailable }
        if space.app == nil && space.windowID == nil,
           live.filter({ $0.displayID == space.displayID && $0.app == nil && $0.windowID == nil }).count < 2 {
            throw SpaceMoveError.lastDesktop
        }

        let openedHere = missionControlDisplays().isEmpty
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        if openedHere { _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: configuration) }
        let moved = await dragThroughMissionControl(space, from: sourceFrame, to: targetFrame, destination: destination,
                                                  sourceCount: live.filter { $0.displayID == space.displayID }.count,
                                                  targetCount: live.filter { $0.displayID == destination }.count)
        if openedHere && !missionControlDisplays().isEmpty {
            _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: configuration)
            for _ in 0..<12 {
                if missionControlDisplays().isEmpty { break }
                try? await Task.sleep(for: .milliseconds(65))
            }
        }
        guard let moved else { throw SpaceMoveError.unavailable }
        return moved
    }

    private func dragThroughMissionControl(_ space: Space, from sourceFrame: CGRect, to targetFrame: CGRect,
                                           destination: String, sourceCount: Int, targetCount: Int) async -> Space? {
        let pointer = CGEvent(source: nil)?.location
        var lastPosition: CGPoint?
        defer {
            if let pointer, let lastPosition, let current = CGEvent(source: nil)?.location,
               hypot(current.x - lastPosition.x, current.y - lastPosition.y) < 3 {
                CGWarpMouseCursorPosition(pointer)
            }
        }

        for attempt in 0..<24 {
            if let from = missionControlStrip(over: sourceFrame), from.tiles.count == sourceCount,
               from.frame.height > 100,
               from.tiles.indices.contains(space.ordinal),
               let origin = tileFrame(from.tiles[space.ordinal], in: from.frame), origin.height > 32,
               let to = missionControlStrip(over: targetFrame), to.tiles.count == targetCount,
               to.frame.height > 100,
               let first = to.tiles.first.flatMap({ tileFrame($0, in: to.frame) }), first.height > 32 {
                let start = CGPoint(x: origin.midX, y: origin.midY)
                let second = to.tiles.dropFirst().first.flatMap { tileFrame($0, in: to.frame) }
                let gap = second.map { (first.maxX + $0.minX) / 2 } ?? (first.maxX + 12)
                let end = CGPoint(x: min(gap, targetFrame.maxX - 18), y: first.midY)
                guard sourceFrame.contains(start), targetFrame.contains(end) else {
                    try? await Task.sleep(for: .milliseconds(85))
                    continue
                }
                lastPosition = end
                await dragSpace(from: start, to: end, sourceFrame: sourceFrame, targetFrame: targetFrame)
                for _ in 0..<25 {
                    if let moved = snapshot().first(where: {
                        $0.displayID == destination && ($0.id == space.id ||
                            (space.windowID != nil && $0.windowID == space.windowID && $0.bundleID == space.bundleID))
                    }) { return moved }
                    try? await Task.sleep(for: .milliseconds(90))
                }
                break
            }
            if attempt == 3 || attempt == 10 || attempt == 16 {
                let frame = attempt == 10 ? targetFrame : sourceFrame
                let hover = CGPoint(x: frame.midX, y: frame.minY + 16)
                CGWarpMouseCursorPosition(hover)
                postMouse(.mouseMoved, at: hover)
                lastPosition = hover
            }
            try? await Task.sleep(for: .milliseconds(85))
        }
        return nil
    }

    private func displayFrame(_ id: String) -> CGRect? {
        screen(for: id).flatMap(Self.screenID).map(CGDisplayBounds)
    }

    private func missionControlStrip(over frame: CGRect) -> (frame: CGRect, tiles: [AXUIElement])? {
        let displays = missionControlDisplays()
        let display = displays.first { element in
            guard let bounds = bounds(of: element) else { return false }
            let overlap = bounds.intersection(frame)
            return overlap.width > frame.width * 0.8 && overlap.height > frame.height * 0.8
        } ?? (displays.count == 1 && NSScreen.screens.count == 1 ? displays.first : nil)
        guard let display, let strip = children(display).first(where: { identifier($0) == "mc.spaces" }),
              let list = children(strip).first(where: { identifier($0) == "mc.spaces.list" }),
              let frame = bounds(of: list) else { return nil }
        let tiles = children(list).filter { (attribute($0, kAXRoleAttribute) as? String) == kAXButtonRole }
        return (frame, tiles)
    }

    private func tileFrame(_ element: AXUIElement, in strip: CGRect) -> CGRect? {
        guard let reported = bounds(of: element) else { return nil }
        // Some WindowManager releases report the thumbnail center as its AX position.
        if reported.maxY > strip.maxY + 2 {
            return reported.offsetBy(dx: -reported.width / 2, dy: -reported.height / 2)
        }
        return reported
    }

    private func bounds(of element: AXUIElement) -> CGRect? {
        guard let origin = axPoint(element), let size = axSize(element) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func postMouse(_ type: CGEventType, at point: CGPoint) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.eventSourceUserData, value: Self.navigationEventTag)
        if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
        event?.post(tap: .cghidEventTap)
    }

    private func dragSpace(from start: CGPoint, to end: CGPoint, sourceFrame: CGRect, targetFrame: CGRect) async {
        postMouse(.mouseMoved, at: start)
        try? await Task.sleep(for: .milliseconds(85))
        postMouse(.leftMouseDown, at: start)
        defer { postMouse(.leftMouseUp, at: end) }
        try? await Task.sleep(for: .milliseconds(85))
        var path = [start]
        let top = max(sourceFrame.minY, targetFrame.minY), bottom = min(sourceFrame.maxY, targetFrame.maxY)
        let left = max(sourceFrame.minX, targetFrame.minX), right = min(sourceFrame.maxX, targetFrame.maxX)
        // Cross at the shared edge when the monitors' top edges do not line up.
        if bottom > top && right <= left {
            let y = min(max(start.y, top + 1), bottom - 1)
            path += [CGPoint(x: start.x, y: y), CGPoint(x: end.x, y: y)]
        } else if right > left && bottom <= top {
            let x = min(max(start.x, left + 1), right - 1)
            path += [CGPoint(x: x, y: start.y), CGPoint(x: x, y: end.y)]
        }
        path.append(end)
        for (start, end) in zip(path, path.dropFirst()) where start != end {
            for step in 1...10 {
                let fraction = CGFloat(step) / 10
                let point = CGPoint(x: start.x + (end.x - start.x) * fraction,
                                    y: start.y + (end.y - start.y) * fraction)
                postMouse(.leftMouseDragged, at: point)
                try? await Task.sleep(for: .milliseconds(24))
            }
        }
        try? await Task.sleep(for: .milliseconds(600))
    }

    private func missionControlDisplays() -> [AXUIElement] {
        for bundle in ["com.apple.WindowManager", "com.apple.dock"] {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                .first?.processIdentifier else { continue }
            let root = AXUIElementCreateApplication(pid)
            let direct = children(root)
            let groups = direct + direct.filter { identifier($0) == "mc" }.flatMap { children($0) }
            let displays = groups.filter { identifier($0) == "mc.display" }
            if !displays.isEmpty { return displays }
        }
        return []
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success
            ? result : nil
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func identifier(_ element: AXUIElement) -> String? {
        attribute(element, kAXIdentifierAttribute) as? String
    }

    private func axPoint(_ element: AXUIElement) -> CGPoint? {
        guard let raw = attribute(element, kAXPositionAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    private func axSize(_ element: AXUIElement) -> CGSize? {
        guard let raw = attribute(element, kAXSizeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }
}
