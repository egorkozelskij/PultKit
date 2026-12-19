import AppKit
import ServiceManagement
import SwiftUI

struct Cell: Codable, Hashable, Comparable {
    let row: Int
    let column: Int

    static func < (lhs: Cell, rhs: Cell) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }
}

struct Shortcut: Codable, Equatable {
    let code: UInt16
    let flags: UInt64
    let label: String

    static let mask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    static let defaultBoard = Shortcut(code: 46, flags: [.maskAlternate, .maskShift, .maskCommand],
                                       label: "⌥⇧⌘M")

    private init(code: UInt16, flags: CGEventFlags, label: String) {
        self.init(code: code, flags: flags.rawValue, label: label)
    }

    init(code: UInt16, flags: UInt64, label: String) {
        self.code = code
        self.flags = flags
        self.label = label
    }

    func matches(code: UInt16, flags: CGEventFlags) -> Bool {
        self.code == code && self.flags == flags.rawValue
    }

    var isCommandTab: Bool { code == 48 && CGEventFlags(rawValue: flags).contains(.maskCommand) }

    static func recorded(code: UInt16, flags: CGEventFlags, characters: String) -> Shortcut? {
        let modifiers = flags.intersection(mask)
        guard !modifiers.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty else { return nil }
        let symbols: [(CGEventFlags, String)] = [
            (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")
        ]
        let special: [UInt16: String] = [36: "↩", 48: "⇥", 49: "␣", 51: "⌫",
                                       123: "←", 124: "→", 125: "↓", 126: "↑"]
        let fallback = code == 50 ? "`" : localized("Key %d", Int(code))
        let visible = special[code] ?? (characters.isEmpty ? fallback : characters.uppercased())
        let prefix = symbols.filter { modifiers.contains($0.0) }.map { $0.1 }.joined()
        return Shortcut(code: code, flags: modifiers, label: prefix + visible)
    }
}

struct Placement: Codable, Equatable {
    enum Kind: String, Codable { case application, desktop }

    let spaceID: String
    let bundleID: String?
    var name: String
    var cell: Cell
    var shortcut: Shortcut? = nil
    var windowIdentity: WindowIdentity? = nil
    var kind: Kind? = nil

    var selectionID: String { "pin:" + spaceID }
}

struct BoardCard: Identifiable {
    let space: Space
    var placement: Placement? = nil

    var id: String { placement?.selectionID ?? space.bundleID.map { "app:" + $0 } ?? space.id }
}

enum GridZoom: Int, CaseIterable {
    case smallest = 35, small = 50, compact = 70, standard = 100, large = 125, largest = 150

    var scale: CGFloat { CGFloat(rawValue) / 100 }

    func stepped(by offset: Int) -> GridZoom {
        guard let index = Self.allCases.firstIndex(of: self), Self.allCases.indices.contains(index + offset) else { return self }
        return Self.allCases[index + offset]
    }
}

@MainActor
final class Board: ObservableObject {
    static let maximumColumns = 20
    private static let maximumRows = 1000
    @Published private(set) var spaces: [Space] = []
    @Published private(set) var placements: [Placement] = []
    @Published private(set) var pinnedTargets: [String: Space] = [:]
    @Published var query = "" { didSet { if query != oldValue { selectSearchResult() } } }
    @Published var selected: String?
    @Published var editing = false
    @Published var gridZoom = GridZoom(rawValue: UserDefaults.standard.integer(forKey: "gridZoom")) ?? .standard {
        didSet { if canWrite { UserDefaults.standard.set(gridZoom.rawValue, forKey: "gridZoom") } }
    }
    @Published private(set) var openCardsCollapsed = UserDefaults.standard.bool(forKey: "openCardsCollapsed") {
        didSet { if canWrite { UserDefaults.standard.set(openCardsCollapsed, forKey: "openCardsCollapsed") } }
    }
    @Published var status: String?
    @Published var authorized = false
    @Published var recording: String?
    @Published var keyboardEnabled = UserDefaults.standard.bool(forKey: "keyboardEnabled") {
        didSet { if canWrite { UserDefaults.standard.set(keyboardEnabled, forKey: "keyboardEnabled") } }
    }
    @Published var controlTabEnabled = UserDefaults.standard.bool(forKey: "controlTabEnabled") {
        didSet { if canWrite { UserDefaults.standard.set(controlTabEnabled, forKey: "controlTabEnabled") } }
    }
    @Published var spaceShortcutsEnabled = UserDefaults.standard.object(forKey: "spaceShortcutsEnabled") as? Bool
        ?? UserDefaults.standard.bool(forKey: "keyboardEnabled") {
        didSet { if canWrite { UserDefaults.standard.set(spaceShortcutsEnabled, forKey: "spaceShortcutsEnabled") } }
    }
    @Published var keyboardAvailable = false
    @Published var showsDisplayNames = UserDefaults.standard.bool(forKey: "showsDisplayNames") {
        didSet { if canWrite { UserDefaults.standard.set(showsDisplayNames, forKey: "showsDisplayNames") } }
    }
    @Published var gestureEnabled = UserDefaults.standard.object(forKey: "gestureEnabled") as? Bool ?? true {
        didSet { if canWrite { UserDefaults.standard.set(gestureEnabled, forKey: "gestureEnabled") } }
    }
    @Published var thumbnailsEnabled = UserDefaults.standard.bool(forKey: "thumbnailsEnabled") {
        didSet { if canWrite { UserDefaults.standard.set(thumbnailsEnabled, forKey: "thumbnailsEnabled") } }
    }
    @Published var trackpadAvailable = false
    @Published var boardShortcutEnabled = UserDefaults.standard.object(forKey: "boardShortcutEnabled") as? Bool ?? true {
        didSet { if canWrite { UserDefaults.standard.set(boardShortcutEnabled, forKey: "boardShortcutEnabled") } }
    }
    @Published var boardShortcut = UserDefaults.standard.data(forKey: "boardShortcut")
        .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .defaultBoard {
        didSet {
            if canWrite { UserDefaults.standard.set(try? JSONEncoder().encode(boardShortcut), forKey: "boardShortcut") }
        }
    }
    @Published var recordingBoardShortcut = false
    @Published var shortcutError: String?
    @Published var loginStatus = SMAppService.Status.notRegistered
    @Published var loginError: String?

    let system = Spaces()
    let previews = SpacePreviews()
    private let file: URL
    private let appIcons = NSCache<NSString, NSImage>()
    private var canWrite = true
    private var recentWindows: [CGWindowID] = []
    private var focusedDisplay: String?
    private var visibleSpaceIDs: Set<Int> = []

    init(demo: Bool = false) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        file = home.appendingPathComponent("Library/Application Support/Spaceboard/board.json")
        if demo {
            canWrite = false
            gridZoom = .standard
            openCardsCollapsed = false
            authorized = true
            keyboardAvailable = true
            keyboardEnabled = true
            controlTabEnabled = true
            spaceShortcutsEnabled = true
            showsDisplayNames = false
            thumbnailsEnabled = true
            trackpadAvailable = true
            boardShortcutEnabled = true
            boardShortcut = .defaultBoard
            gestureEnabled = true
            loginStatus = .enabled
            addDemoSpaces()
            return
        }
        do {
            try load()
        } catch {
            status = localized("The saved layout could not be read. The original file was kept.")
            canWrite = false
        }
    }

    private func addDemoSpaces() {
        // Resolve icons for a fixed demo catalog without reading the user's open Spaces.
        let items: [(name: String, bundle: String?, symbol: String, cell: Cell?, external: Bool, open: Bool)] = [
            ("Desktop 1", nil, "macwindow", Cell(row: 0, column: 0), false, true),
            ("Safari", "com.apple.Safari", "safari", Cell(row: 0, column: 1), false, true),
            ("Notes", "com.apple.Notes", "note.text", Cell(row: 0, column: 2), false, true),
            ("Mail", "com.apple.mail", "envelope", Cell(row: 0, column: 3), true, true),
            ("Desktop 2", nil, "macwindow", Cell(row: 1, column: 0), true, true),
            ("Terminal", "com.apple.Terminal", "terminal", Cell(row: 1, column: 1), false, true),
            ("Calendar", "com.apple.iCal", "calendar", Cell(row: 1, column: 3), true, false),
            ("Maps", "com.apple.Maps", "map", nil, true, true),
            ("Photos", "com.apple.Photos", "photo.on.rectangle", nil, true, true),
            ("Safari", "com.apple.Safari", "safari", nil, true, true)
        ]
        for (index, item) in items.enumerated() {
            let id = "demo-\(index)"
            let display = item.external ? "External display" : "Built-in display"
            let icon = item.bundle
                .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            let space = Space(id: id, nativeID: index, displayID: display,
                              displayName: display, ordinal: index, name: item.name, app: nil,
                              bundleID: item.bundle, current: index == 1 || index == 3,
                              previewSymbol: item.symbol, previewIcon: icon)
            if item.open { spaces.append(space) }
            guard let cell = item.cell else { continue }
            var tile = placement(for: space, at: cell)
            if index == 1 || index == 3 {
                tile.shortcut = Shortcut(code: 0, flags: 0, label: index == 1 ? "⌘1" : "⌘2")
            }
            placements.append(tile)
            if item.open { pinnedTargets[tile.spaceID] = space }
        }
        selected = placements[1].selectionID
    }

    private func load() throws {
        if FileManager.default.fileExists(atPath: file.path) {
            let saved = try JSONDecoder().decode([Placement].self, from: Data(contentsOf: file))
            let ids = Set(saved.map(\.spaceID))
            let cells = Set(saved.map(\.cell))
            guard ids.count == saved.count && cells.count == saved.count &&
                    saved.allSatisfy({ (0..<Self.maximumColumns).contains($0.cell.column) &&
                        (0..<Self.maximumRows).contains($0.cell.row) })
            else { throw CocoaError(.fileReadCorruptFile) }
            if saved.contains(where: { $0.kind == nil }) {
                let backup = file.deletingLastPathComponent().appendingPathComponent("board.before-pins.json")
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try FileManager.default.copyItem(at: file, to: backup)
                }
                placements = migrate(saved)
                save()
            } else {
                placements = saved
            }
        }
    }

    private func migrate(_ saved: [Placement]) -> [Placement] {
        // The old layout automatically added cards. Keep each assigned shortcut and one
        // existing position per other app. Additional windows belong to the live list.
        var knownApps = Set(saved.compactMap { $0.shortcut == nil ? nil : $0.bundleID })
        return saved.sorted { $0.cell < $1.cell }.compactMap { old in
            var placement = old
            if let bundle = old.bundleID {
                if old.shortcut == nil, !knownApps.insert(bundle).inserted { return nil }
                placement.kind = .application
            } else {
                placement.kind = .desktop
            }
            return placement
        }
    }

    func refresh(recentWindows: [CGWindowID] = [], onlyWindowFor shortcut: Shortcut? = nil) {
        let hasAccess = system.hasAccess
        if authorized != hasAccess { authorized = hasAccess }
        let live = system.snapshot()
        self.recentWindows = recentWindows
        let active = system.activeID(in: live)
        focusedDisplay = live.first { $0.id == active }?.displayID
        visibleSpaceIDs = Set(live.filter(\.current).map(\.nativeID))
        if let shortcut {
            guard let pin = placements.first(where: { $0.shortcut == shortcut }) else { return }
            let candidates = pin.bundleID == nil ? live : system.openWindows(in: live, matching: pin.bundleID)
            pinnedTargets[pin.spaceID] = resolve(pin, from: candidates)
            return
        }
        spaces = live.isEmpty ? [] : system.openWindows(in: live)
        updateTargets()
        if let selected, matches.contains(where: { $0.id == selected }) { return }
        selectSearchResult()
    }

    private func updateTargets() {
        var targets: [String: Space] = [:]
        var used = Set<String>()
        for pin in placements.sorted(by: { $0.cell < $1.cell }) {
            if let target = resolve(pin, from: spaces.filter { !used.contains($0.id) }) {
                targets[pin.spaceID] = target
                used.insert(target.id)
            }
        }
        pinnedTargets = targets
    }

    private func resolve(_ pin: Placement, from live: [Space]) -> Space? {
        guard let bundle = pin.bundleID else { return live.first { $0.id == pin.spaceID } }
        let candidates = live.filter { $0.bundleID == bundle }
        let remembered = candidates.first { $0.windowIdentity != nil && $0.windowIdentity == pin.windowIdentity }
            ?? candidates.first { $0.windowTarget == nil && $0.id == pin.spaceID }
        return preferredWindow(in: candidates, remembered: remembered)
    }

    private func preferredWindow(in candidates: [Space], remembered: Space? = nil) -> Space? {
        let focused = candidates.first(where: \.current)
        let recent = recentWindows.lazy.compactMap { id in candidates.first { $0.windowID == id } }.first
        let last = remembered ?? recent ?? focused
        let local = candidates.filter { $0.displayID == focusedDisplay }
        if let last, last.displayID != focusedDisplay, visibleSpaceIDs.contains(last.nativeID), !local.isEmpty {
            return recentWindows.lazy.compactMap { id in local.first { $0.windowID == id } }.first ?? local.first
        }
        return last ?? local.first ?? candidates.first
    }

    private func placement(for space: Space, at cell: Cell) -> Placement {
        Placement(spaceID: space.id, bundleID: space.bundleID, name: space.name, cell: cell,
                  windowIdentity: space.windowIdentity, kind: space.bundleID != nil ? .application : .desktop)
    }

    func keepPlacement(of id: String, afterMoving space: Space) {
        guard canWrite, space.id != id, !placements.contains(where: { $0.spaceID == space.id }),
              let index = placements.firstIndex(where: { $0.spaceID == id && $0.kind == .desktop }) else { return }
        let previous = placements[index]
        placements[index] = placement(for: space, at: previous.cell)
        placements[index].shortcut = previous.shortcut
        save()
    }

    var columns: Int {
        let lastOccupied = placements.map(\.cell.column).max() ?? -1
        return min(Self.maximumColumns, max(preferredColumns, lastOccupied + 1 + (editing ? 1 : 0)))
    }

    var preferredColumns: Int {
        Int((CGFloat(editing ? 7 : 6) / gridZoom.scale).rounded())
    }

    var cardHeight: CGFloat { max(showsDisplayNames ? 47 : 40, CGFloat(thumbnailsEnabled ? 112 : 103) * gridZoom.scale) }
    var gridSpacing: CGFloat { max(4, 10 * gridZoom.scale) }
    var stripCardWidth: CGFloat { max(65, 156 * gridZoom.scale) }

    var rows: Int {
        let occupied = placements.map(\.cell.row).max() ?? -1
        return min(Self.maximumRows, max(editing ? 3 : 1, occupied + 2))
    }

    func stepZoom(by offset: Int) {
        let next = gridZoom.stepped(by: offset)
        if next != gridZoom { gridZoom = next }
    }

    func toggleOpenCards() {
        openCardsCollapsed.toggle()
        if let selected, !matches.contains(where: { $0.id == selected }) { selectSearchResult() }
    }

    var matches: [BoardCard] {
        let pins = placements.sorted { $0.cell < $1.cell }.compactMap { entry -> BoardCard? in
            pinnedTargets[entry.spaceID].map { BoardCard(space: $0, placement: entry) }
        }
        return pins.filter { matchesSearch($0.space) } + (openCardsCollapsed ? [] : openCards)
    }

    var openCards: [BoardCard] {
        let pinned = pinnedTargets.values.filter(matchesSearch).map { BoardCard(space: $0).id }
        let represented = editing ? [] : Set(pinned)
        var matches: [String: [Space]] = [:]
        var order: [String] = []
        for space in spaces where matchesSearch(space) {
            let id = BoardCard(space: space).id
            guard !represented.contains(id) else { continue }
            if matches[id] == nil { order.append(id) }
            matches[id, default: []].append(space)
        }
        return order.compactMap { id in
            matches[id].flatMap { preferredWindow(in: $0) }.map { BoardCard(space: $0) }
        }
    }

    func windows(for card: BoardCard) -> [Space] {
        guard let bundle = card.space.bundleID else { return [] }
        return spaces.filter { $0.bundleID == bundle }
    }

    private func matchesSearch(_ space: Space) -> Bool {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty || space.name.localizedCaseInsensitiveContains(search) ||
            space.displayName.localizedCaseInsensitiveContains(search) ||
            space.windowTitle?.localizedCaseInsensitiveContains(search) == true
    }

    func target(for id: String) -> Space? {
        if id.hasPrefix("pin:") { return pinnedTargets[String(id.dropFirst(4))] }
        if id.hasPrefix("app:") { return openCards.first { $0.id == id }?.space }
        return spaces.first { $0.id == id }
    }

    @discardableResult
    func selectSpace(_ id: String) -> Bool {
        let options = matches
        let exact = options.first { $0.id == id || $0.space.id == id }
        let byApp = spaces.first { $0.id == id }?.bundleID.flatMap { bundle in
            options.first { $0.space.bundleID == bundle }
        }
        guard let match = exact ?? byApp else { return false }
        selected = match.id
        return true
    }

    private func selectSearchResult() {
        let options = matches
        if query.isEmpty {
            let main = NSScreen.main?.localizedName
            selected = options.first { $0.space.current && $0.space.displayName == main }?.id
                ?? options.first { $0.space.current }?.id ?? options.first?.id
        } else {
            selected = options.first?.id
        }
    }

    func stepTab(backward: Bool) {
        let ids = matches.map(\.id)
        guard !ids.isEmpty else { return }
        guard let selected, let index = ids.firstIndex(of: selected)
        else { self.selected = backward ? ids.last : ids.first; return }
        self.selected = ids[(index + (backward ? -1 : 1) + ids.count) % ids.count]
    }

    func step(row deltaRow: Int, column deltaColumn: Int) {
        let pins = matches.compactMap { card in card.placement.map { (id: card.id, cell: $0.cell) } }
        let list = (openCardsCollapsed ? [] : openCards).enumerated().map { index, card in
            (id: card.id, cell: Cell(row: rows, column: index))
        }
        let cells = pins + list
        guard let selected, let start = cells.first(where: { $0.id == selected })?.cell
        else { selectSearchResult(); return }

        let next = cells.filter { item in
            let cell = item.cell
            if deltaRow == 0 {
                return cell.row == start.row && (cell.column - start.column) * deltaColumn > 0
            }
            return (cell.row - start.row) * deltaRow > 0
        }.min { first, second in
            let a = first.cell
            let b = second.cell
            return (abs(a.row - start.row), abs(a.column - start.column), a.column)
                < (abs(b.row - start.row), abs(b.column - start.column), b.column)
        }
        if let next { self.selected = next.id }
    }

    func move(_ id: String, to cell: Cell) {
        guard canWrite,
              (0..<columns).contains(cell.column), (0..<rows).contains(cell.row),
              let index = placements.firstIndex(where: { $0.spaceID == id }),
              placements[index].cell != cell else { return }
        let original = placements[index].cell
        var reordered = placements
        if let other = reordered.firstIndex(where: { $0.cell == cell }) {
            reordered[other].cell = original
        }
        reordered[index].cell = cell
        placements = reordered
        save()
    }

    @discardableResult
    func assign(_ space: Space, to cell: Cell) -> Bool {
        guard canWrite,
              (0..<columns).contains(cell.column), (0..<rows).contains(cell.row) else { return false }
        let sameTarget: (Placement) -> Bool = {
            $0.spaceID == space.id || (space.bundleID != nil && $0.bundleID == space.bundleID)
        }
        if let occupant = placements.first(where: { $0.cell == cell }), !sameTarget(occupant) { return false }
        if let index = placements.firstIndex(where: { $0.cell == cell && sameTarget($0) })
            ?? placements.firstIndex(where: sameTarget) {
            placements[index].cell = cell
            placements[index].windowIdentity = space.windowIdentity
        } else {
            placements.append(placement(for: space, at: cell))
        }
        updateTargets()
        save()
        return true
    }

    func removePin(_ placement: Placement) {
        guard editing, canWrite else { return }
        if recording == placement.spaceID { recording = nil }
        placements.removeAll { $0.spaceID == placement.spaceID }
        updateTargets()
        save()
    }

    func icon(for placement: Placement) -> NSImage? {
        guard let bundle = placement.bundleID else { return nil }
        let key = bundle as NSString
        if let icon = appIcons.object(forKey: key) { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        appIcons.setObject(icon, forKey: key)
        return icon
    }

    func setShortcut(code: UInt16, flags: CGEventFlags, characters: String) {
        guard canWrite, let recording, let index = placements.firstIndex(where: { $0.spaceID == recording })
        else { return }
        guard let shortcut = Shortcut.recorded(code: code, flags: flags, characters: characters) else {
            status = localized("Include ⌘, ⌥ or ⌃ in the shortcut.")
            return
        }
        guard !shortcut.isCommandTab,
              !shortcut.matches(code: boardShortcut.code, flags: CGEventFlags(rawValue: boardShortcut.flags)),
              !shortcut.matches(code: Shortcut.defaultBoard.code, flags: CGEventFlags(rawValue: Shortcut.defaultBoard.flags)) else {
            status = localized("This shortcut is reserved for opening the board.")
            return
        }
        for other in placements.indices where other != index
            && placements[other].shortcut?.code == code
            && placements[other].shortcut?.flags == shortcut.flags {
            placements[other].shortcut = nil
        }
        placements[index].shortcut = shortcut
        self.recording = nil
        status = nil
        save()
    }

    func setBoardShortcut(code: UInt16, flags: CGEventFlags, characters: String) {
        guard let shortcut = Shortcut.recorded(code: code, flags: flags, characters: characters) else {
            shortcutError = localized("Include ⌘, ⌥ or ⌃ in the shortcut.")
            return
        }
        guard !shortcut.isCommandTab, !placements.contains(where: {
            $0.shortcut?.matches(code: code, flags: CGEventFlags(rawValue: shortcut.flags)) == true
        }) else {
            shortcutError = localized("This shortcut is already in use in Spaceboard.")
            return
        }
        boardShortcut = shortcut
        cancelBoardShortcutRecording()
    }

    func cancelBoardShortcutRecording() {
        recordingBoardShortcut = false
        shortcutError = nil
    }

    func clearShortcut() {
        guard let recording, let index = placements.firstIndex(where: { $0.spaceID == recording }) else { return }
        placements[index].shortcut = nil
        self.recording = nil
        status = nil
        save()
    }

    private func save() {
        guard canWrite else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(placements.sorted { $0.cell < $1.cell })
            try data.write(to: file, options: .atomic)
        } catch {
            status = localized("Spaceboard could not save the layout.")
        }
    }

}
