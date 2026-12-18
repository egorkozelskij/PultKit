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
    let importKey: String?
    let current: Bool
    var windowID: CGWindowID? = nil
    var previewSymbol: String? = nil
    var previewIcon: NSImage? = nil
}

struct AppFocus {
    let app: NSRunningApplication
    let window: AXUIElement?
    let spaceID: String?

    func matches(_ other: AppFocus) -> Bool {
        guard app.processIdentifier == other.app.processIdentifier else { return false }
        if let window, let otherWindow = other.window { return CFEqual(window, otherWindow) }
        return window == nil && other.window == nil && spaceID == other.spaceID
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

    func snapshot() -> [Space] {
        guard let connection, let copySpaces,
              let displays = copySpaces(connection())?.takeRetainedValue() as? [[String: Any]]
        else { return [] }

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
        var appOccurrences: [String: Int] = [:]
        for (index, display) in ordered.enumerated() {
            let identifier = (display["Display Identifier"] as? String ?? "MAIN").uppercased()
            let name = screen(for: identifier)?.localizedName ?? localized("Display %d", index + 1)
            let entries = display["Spaces"] as? [[String: Any]] ?? []
            let current = Self.nativeID(display["Current Space"] as? [String: Any] ?? [:])
            var desktopOnDisplay = 0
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
                let importKey: String?
                if type == 0 {
                    desktopNumber += 1
                    title = localized("Desktop %d", desktopNumber)
                    importKey = "desktop:\(identifier):\(desktopOnDisplay)"
                    desktopOnDisplay += 1
                } else {
                    title = app?.localizedName ?? firstTile?["appName"] as? String ?? localized("Full-screen window")
                    if let bundle {
                        let occurrence = appOccurrences[bundle, default: 0]
                        appOccurrences[bundle] = occurrence + 1
                        importKey = "fs:\(bundle):\(occurrence)"
                    } else {
                        importKey = nil
                    }
                }
                spaces.append(Space(id: uuid ?? "session:\(native)", nativeID: native,
                                    displayID: identifier, displayName: name, ordinal: ordinal,
                                    name: title, app: app, bundleID: bundle, importKey: importKey,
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
        let frame = CGRect(origin: position, size: size)
        return NSScreen.screens.compactMap { screen -> (NSScreen, CGFloat)? in
            guard let id = Self.screenID(screen) else { return nil }
            let overlap = frame.intersection(CGDisplayBounds(id))
            return overlap.isNull || overlap.isEmpty ? nil : (screen, overlap.width * overlap.height)
        }.max { $0.1 < $1.1 }?.0
    }

    private func window(for space: Space, in app: NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.1)
        let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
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

    private func raise(_ window: AXUIElement, in app: NSRunningApplication) -> Bool {
        AXUIElementSetMessagingTimeout(window, 0.1)
        if attribute(window, kAXMinimizedAttribute) as? Bool == true {
            _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else { return false }
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        return app.isActive || app.activate()
    }

    private func focusWindow(_ window: AXUIElement, in app: NSRunningApplication) async -> Bool {
        guard raise(window, in: app) else { return false }
        for attempt in 0..<4 {
            if app.isActive, let focused = focusedWindow(of: app), CFEqual(focused, window) { return true }
            try? await Task.sleep(for: .milliseconds(45))
            if attempt == 0 { _ = raise(window, in: app) }
        }
        return app.isActive && focusedWindow(of: app).map { CFEqual($0, window) } == true
    }

    func activate(_ focus: AppFocus) async -> Bool {
        let app = focus.app
        guard !app.isTerminated else { return false }
        let live = snapshot()
        let target = space(of: focus, in: live)
        guard let window = focus.window, hasWindow(focus) else {
            if let target, target.app?.processIdentifier == app.processIdentifier {
                return await activate(target.id, allowsMissionControl: false) == nil
            }
            return app.activate()
        }

        if let target, !target.current {
            if focusedDisplay(in: live) != target.displayID,
               raise(window, in: app), await waitUntilVisible(target.id, attempts: 5) {
                return await focusWindow(window, in: app)
            }
            if await activate(target.id, allowsMissionControl: false) != nil {
                // Raising an exact window can succeed even when a native Space shortcut cannot.
                guard raise(window, in: app), await waitUntilVisible(target.id, attempts: 8) else { return false }
            }
        }
        return await focusWindow(window, in: app)
    }

    func activate(_ id: String, allowsMissionControl: Bool) async -> String? {
        guard hasAccess else { return localized("Allow Spaceboard to control your Mac in Privacy & Security.") }
        let initial = snapshot()
        guard let target = initial.first(where: { $0.id == id })
        else { return localized("This Space is currently unavailable.") }

        let targetWindow = target.app.flatMap { window(for: target, in: $0) }
        if target.current {
            if let app = target.app {
                if let targetWindow {
                    if await focusWindow(targetWindow, in: app) { return nil }
                    return localized("macOS did not confirm the switch to “%@”. Try again.", target.name)
                }
                app.activate()
            }
            return nil
        }

        let exactID = target.windowID ?? targetWindow.flatMap { self.id(of: $0) }
        var requestedExact = false
        if let app = target.app, let exactID, exactID != 0 {
            requestedExact = activateExactWindow(exactID, in: app)
            if requestedExact, await waitUntilVisible(target.id, attempts: 8) {
                if let exact = window(for: target, in: app) { _ = await focusWindow(exact, in: app) }
                return nil
            }
        }

        // App-wide activation is useful when there is no window-specific support.
        if !requestedExact, let app = target.app,
           initial.filter({ $0.app?.processIdentifier == app.processIdentifier }).count == 1,
           app.activate(), await waitUntilVisible(id, attempts: 13) {
            return nil
        }

        if await moveWithKeyboard(to: target) {
            if let app = target.app, let targetWindow { _ = await focusWindow(targetWindow, in: app) }
            return nil
        }
        if let app = target.app, let targetWindow, raise(targetWindow, in: app),
           await waitUntilVisible(id, attempts: 8) { return nil }
        if !allowsMissionControl {
            return localized("Could not switch directly. Click the card to try with Mission Control.")
        }
        if await selectInMissionControl(id) { return nil }
        return localized("macOS did not confirm the switch to “%@”. Try again.", target.name)
    }

    private func moveWithKeyboard(to target: Space) async -> Bool {
        // Wait for the shortcut's modifiers before sending a different native shortcut.
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        for _ in 0..<24 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty else { return false }
        var live = snapshot()
        guard let start = live.first(where: { $0.displayID == target.displayID && $0.current }),
              let destination = live.first(where: { $0.id == target.id && $0.displayID == target.displayID })
        else { return false }
        if start.id == target.id { return true }

        if focusedDisplay(in: live) != target.displayID {
            // Focusing the full-screen app already visible on that display leaves its Space in place.
            guard let app = start.app, app.activate() else { return false }
            for _ in 0..<8 {
                if focusedDisplay(in: live) == target.displayID { break }
                try? await Task.sleep(for: .milliseconds(65))
                live = snapshot()
            }
        }

        for _ in 0..<abs(start.ordinal - destination.ordinal) {
            guard focusedDisplay(in: live) == target.displayID,
                  let current = live.first(where: { $0.displayID == target.displayID && $0.current }),
                  let destination = live.first(where: { $0.id == target.id && $0.displayID == target.displayID })
            else { return false }
            if current.id == destination.id { return true }

            let step = destination.ordinal > current.ordinal ? 1 : -1
            guard let next = live.first(where: {
                $0.displayID == target.displayID && $0.ordinal == current.ordinal + step
            }) else { return false }

            guard await postSpaceShortcut(right: step > 0) else { return false }
            guard await waitUntilVisible(next.id, attempts: 13) else { return false }
            if next.id == target.id { return true }

            // Let the transition settle before posting the next native shortcut.
            try? await Task.sleep(for: .milliseconds(160))
            live = snapshot()
        }
        return false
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

    private func waitUntilVisible(_ id: String, attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            if snapshot().contains(where: { $0.id == id && $0.current }) { return true }
            try? await Task.sleep(for: .milliseconds(65))
        }
        return snapshot().contains { $0.id == id && $0.current }
    }

    private func selectInMissionControl(_ id: String) async -> Bool {
        let live = snapshot()
        guard let space = live.first(where: { $0.id == id }),
              let screen = screen(for: space.displayID),
              let display = Self.screenID(screen),
              let launcher = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher")
        else { return false }
        let expected = live.filter { $0.displayID == space.displayID }.count
        let frame = CGDisplayBounds(display)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        if missionControlDisplays().isEmpty {
            _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: configuration)
        }

        for _ in 0..<15 {
            let displays = missionControlDisplays()
            let match = displays.first { element in
                guard let position: CGPoint = axPoint(element),
                      let size: CGSize = axSize(element) else { return false }
                let bounds = CGRect(origin: position, size: size)
                return bounds.intersection(frame).width > frame.width * 0.8
                    && bounds.intersection(frame).height > frame.height * 0.8
            } ?? (displays.count == 1 && NSScreen.screens.count == 1 ? displays.first : nil)

            if let match, let spacesGroup = children(match).first(where: { identifier($0) == "mc.spaces" }),
               let list = children(spacesGroup).first(where: { identifier($0) == "mc.spaces.list" }) {
                let buttons = children(list).filter { (attribute($0, kAXRoleAttribute) as? String) == kAXButtonRole }
                if buttons.count == expected && buttons.indices.contains(space.ordinal),
                   AXUIElementPerformAction(buttons[space.ordinal], kAXPressAction as CFString) == .success {
                    return await waitUntilVisible(id, attempts: 27)
                }
            }
            try? await Task.sleep(for: .milliseconds(65))
        }

        if !missionControlDisplays().isEmpty {
            _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: configuration)
        }
        return false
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
