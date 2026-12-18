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
    let spaceID: String
    let bundleID: String?
    var name: String
    var cell: Cell
    var shortcut: Shortcut? = nil
}

@MainActor
final class Board: ObservableObject {
    static let minimumColumns = 6
    @Published private(set) var spaces: [Space] = []
    @Published private(set) var placements: [Placement] = []
    @Published var query = "" { didSet { if query != oldValue { selectSearchResult() } } }
    @Published var selected: String?
    @Published var editing = false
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
    private let file: URL
    private var canWrite = true
    private var needsImport = false

    init(demo: Bool = false) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        file = home.appendingPathComponent("Library/Application Support/Spaceboard/board.json")
        if demo {
            canWrite = false
            authorized = true
            keyboardAvailable = true
            keyboardEnabled = true
            showsDisplayNames = false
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
        let items: [(name: String, bundle: String?, fallback: String, row: Int, column: Int, external: Bool)] = [
            ("Desktop 1", nil, "macwindow", 0, 0, false),
            ("Safari", "com.apple.Safari", "safari", 0, 1, false),
            ("Notes", "com.apple.Notes", "note.text", 0, 2, false),
            ("Mail", "com.apple.mail", "envelope", 0, 3, true),
            ("Photos", "com.apple.Photos", "photo.on.rectangle", 0, 4, true),
            ("Maps", "com.apple.Maps", "map", 0, 5, true),
            ("Terminal", "com.apple.Terminal", "terminal", 1, 0, false),
            ("TextEdit", "com.apple.TextEdit", "doc.text", 1, 1, false),
            ("Preview", "com.apple.Preview", "photo", 1, 3, true),
            ("Calendar", "com.apple.iCal", "calendar", 1, 4, true),
            ("Desktop 2", nil, "macwindow", 2, 0, true)
        ]
        for (index, item) in items.enumerated() {
            let id = "demo-\(index)"
            let display = item.external ? "External display" : "Built-in display"
            let icon = item.bundle
                .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            let space = Space(id: id, nativeID: index, displayID: display,
                              displayName: display, ordinal: index, name: item.name, app: nil,
                              bundleID: nil, importKey: nil, current: index == 1 || index == 3,
                              previewSymbol: item.fallback, previewIcon: icon)
            spaces.append(space)
            var tile = placement(for: space, at: Cell(row: item.row, column: item.column))
            if index == 1 || index == 3 {
                tile.shortcut = Shortcut(code: 0, flags: 0, label: index == 1 ? "⌘1" : "⌘2")
            }
            placements.append(tile)
        }
        selected = "demo-1"
    }

    private func load() throws {
        if FileManager.default.fileExists(atPath: file.path) {
            let saved = try JSONDecoder().decode([Placement].self, from: Data(contentsOf: file))
            let ids = Set(saved.map(\.spaceID))
            let cells = Set(saved.map(\.cell))
            guard ids.count == saved.count && cells.count == saved.count &&
                    saved.allSatisfy({ (0..<10).contains($0.cell.column) && (0..<1000).contains($0.cell.row) })
            else { throw CocoaError(.fileReadCorruptFile) }
            placements = saved
        } else {
            needsImport = true
        }
    }

    func refresh() {
        authorized = system.hasAccess
        let live = system.snapshot()
        spaces = live
        guard !live.isEmpty else { return }
        let previous = placements
        if needsImport {
            placements = importedLayout(from: live)
            needsImport = false
        }

        let liveIDs = Set(live.map(\.id))
        let openApps = Dictionary(grouping: live.compactMap(\.bundleID), by: { $0 })
        for space in live {
            if let index = placements.firstIndex(where: { $0.spaceID == space.id }) {
                placements[index].name = space.name
                continue
            }
            if let bundle = space.bundleID, openApps[bundle]?.count == 1 {
                let inactive = placements.indices.filter {
                    placements[$0].bundleID == bundle && !liveIDs.contains(placements[$0].spaceID)
                }
                if inactive.count == 1, let index = inactive.first {
                    let previous = placements[index]
                    placements[index] = placement(for: space, at: previous.cell)
                    placements[index].shortcut = previous.shortcut
                    continue
                }
            }

            // New cards fill the last row first. Existing coordinates never shift.
            let occupied = Set(placements.map(\.cell))
            let last = occupied.map(\.row).max() ?? 0
            let cell = (0..<columns).map { Cell(row: last, column: $0) }
                .first { !occupied.contains($0) } ?? Cell(row: last + 1, column: 0)
            placements.append(placement(for: space, at: cell))
        }
        if placements != previous { save() }
        if let selected, matches.contains(where: { $0.id == selected }) { return }
        selectSearchResult()
    }

    private func placement(for space: Space, at cell: Cell) -> Placement {
        Placement(spaceID: space.id, bundleID: space.bundleID, name: space.name, cell: cell)
    }

    var columns: Int {
        let occupied = placements.map(\.cell.column).max() ?? 0
        return min(10, max(Self.minimumColumns, occupied + 1 + (editing ? 1 : 0)))
    }

    var rows: Int {
        let present = Set(spaces.map(\.id))
        let occupied = placements.filter { editing || present.contains($0.spaceID) }.map(\.cell.row).max() ?? 0
        return max(3, occupied + 1 + (editing ? 1 : 0))
    }

    var matches: [Space] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        return placements.sorted { $0.cell < $1.cell }.compactMap { item in
            guard let space = byID[item.spaceID],
                  search.isEmpty || space.name.localizedCaseInsensitiveContains(search)
                    || space.displayName.localizedCaseInsensitiveContains(search) else { return nil }
            return space
        }
    }

    private func selectSearchResult() {
        let options = matches
        if query.isEmpty {
            let main = NSScreen.main?.localizedName
            selected = options.first { $0.current && $0.displayName == main }?.id
                ?? options.first { $0.current }?.id ?? options.first?.id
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
        let liveIDs = Set(matches.map(\.id))
        let cells = placements.filter { liveIDs.contains($0.spaceID) }
        guard let selected, let start = cells.first(where: { $0.spaceID == selected })?.cell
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
        if let next { self.selected = next.spaceID }
    }

    func move(_ id: String, to cell: Cell) {
        guard editing, canWrite,
              (0..<columns).contains(cell.column), (0..<rows).contains(cell.row),
              let index = placements.firstIndex(where: { $0.spaceID == id }),
              placements[index].cell != cell else { return }
        let original = placements[index].cell
        if let other = placements.firstIndex(where: { $0.cell == cell }) {
            placements[other].cell = original
        }
        placements[index].cell = cell
        save()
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

    private func importedLayout(from live: [Space]) -> [Placement] {
        struct LegacyDocument: Decodable { let displays: [LegacyDisplay] }
        struct LegacyDisplay: Decodable {
            struct DisplayKey: Decodable { let key: String }
            struct Grid: Decodable { let cells: [[LegacyCell]] }
            let displayKey: DisplayKey?
            let grid: Grid?
        }
        struct LegacyCell: Decodable {
            struct Content: Decodable {
                struct Value: Decodable { let raw: String }
                let _0: Value
            }
            let space: Content?
        }

        let input = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacGrid/layout.json")
        guard let data = try? Data(contentsOf: input),
              let document = try? JSONDecoder().decode(LegacyDocument.self, from: data)
        else { return [] }
        let byKey = Dictionary(live.compactMap { space in space.importKey.map { ($0, space) } },
                               uniquingKeysWith: { first, _ in first })
        let displayOrder = live.map(\.displayID).reduce(into: [String]()) { result, id in
            if !result.contains(id) { result.append(id) }
        }
        var result: [Placement] = []
        var cursor = 0
        for display in displayOrder {
            guard let grid = document.displays.first(where: { $0.displayKey?.key == display })?.grid
            else { continue }
            let located = grid.cells.enumerated().flatMap { row, cells in
                cells.enumerated().compactMap { column, cell -> (Space, Cell)? in
                    guard let key = cell.space?._0.raw, let space = byKey[key], space.displayID == display
                    else { return nil }
                    return (space, Cell(row: row, column: column))
                }
            }
            guard let firstRow = located.map({ $0.1.row }).min(),
                  let firstColumn = located.map({ $0.1.column }).min(),
                  let lastRow = located.map({ $0.1.row }).max() else { continue }
            for (space, cell) in located where cell.column - firstColumn < 10 {
                if !result.contains(where: { $0.spaceID == space.id }) {
                    result.append(placement(for: space,
                        at: Cell(row: cursor + cell.row - firstRow, column: cell.column - firstColumn)))
                }
            }
            cursor += lastRow - firstRow + 1
        }
        return result
    }
}
