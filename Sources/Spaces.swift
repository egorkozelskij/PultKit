import AppKit
import ApplicationServices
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
    var previewSymbol: String? = nil
    var previewIcon: NSImage? = nil
}

@MainActor
final class Spaces {
    static let navigationEventTag: Int64 = 0x5350_4143_4542
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private let connection: MainConnection?
    private let copySpaces: CopySpaces?
    private let activeSpace: (@convention(c) (Int32) -> UInt64)?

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
                                    current: current == native))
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

    func activate(_ id: String, allowsMissionControl: Bool) async -> String? {
        guard hasAccess else { return localized("Allow Spaceboard to control your Mac in Privacy & Security.") }
        let initial = snapshot()
        guard let target = initial.first(where: { $0.id == id })
        else { return localized("This Space is currently unavailable.") }

        if target.current {
            target.app?.activate()
            return nil
        }

        // An app with one full-screen Space can take the user there directly.
        if let app = target.app,
           initial.filter({ $0.app?.processIdentifier == app.processIdentifier }).count == 1,
           app.activate(), await waitUntilVisible(id, attempts: 13) {
            return nil
        }

        if await moveWithKeyboard(to: target) { return nil }
        if !allowsMissionControl {
            return localized("Could not switch directly. Click the card to try with Mission Control.")
        }
        if await selectInMissionControl(id) { return nil }
        return localized("macOS did not confirm the switch to “%@”. Try again.", target.name)
    }

    private func moveWithKeyboard(to target: Space) async -> Bool {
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

            await postArrow(right: step > 0)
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

    private func postArrow(right: Bool) async {
        let source = CGEventSource(stateID: .hidSystemState)
        let arrow: CGKeyCode = right ? 124 : 123
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: arrow, keyDown: down)
            else { return }
            event.flags = [.maskControl, .maskNumericPad]
            event.setIntegerValueField(.eventSourceUserData, value: Self.navigationEventTag)
            event.post(tap: .cghidEventTap)
            if down { try? await Task.sleep(for: .milliseconds(30)) }
        }
    }

    private func waitUntilVisible(_ id: String, attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            if snapshot().contains(where: { $0.id == id && $0.current }) { return true }
            try? await Task.sleep(for: .milliseconds(65))
        }
        return false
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
