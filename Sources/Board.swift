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
    struct Stroke: Codable, Equatable {
        let code: UInt16
        let flags: UInt64
        let label: String

        func matches(code: UInt16, flags: CGEventFlags) -> Bool {
            self.code == code && self.flags == flags.rawValue
        }
    }

    let code: UInt16
    let flags: UInt64
    let label: String
    let second: Stroke?

    static let sequenceTimeout = Duration.milliseconds(800)
    static let mask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    static let defaultBoard = Shortcut(code: 46, flags: [.maskAlternate, .maskShift, .maskCommand],
                                       label: "⌥⇧⌘M")

    private init(code: UInt16, flags: CGEventFlags, label: String) {
        self.init(code: code, flags: flags.rawValue, label: label)
    }

    init(code: UInt16, flags: UInt64, label: String, second: Stroke? = nil) {
        self.code = code
        self.flags = flags
        self.label = label
        self.second = second
    }

    var first: Stroke { Stroke(code: code, flags: flags, label: label) }
    var displayLabel: String { second.map { "\(label) → \($0.label)" } ?? label }

    func matches(code: UInt16, flags: CGEventFlags) -> Bool {
        self.code == code && self.flags == flags.rawValue
    }

    func matches(_ other: Shortcut) -> Bool {
        matches(code: other.code, flags: CGEventFlags(rawValue: other.flags))
            && second?.code == other.second?.code && second?.flags == other.second?.flags
    }

    var isCommandTab: Bool { code == 48 && CGEventFlags(rawValue: flags).contains(.maskCommand) }

    static func modifierLabel(_ modifiers: CGEventFlags) -> String {
        let symbols: [(CGEventFlags, String)] = [
            (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")
        ]
        return symbols.filter { modifiers.contains($0.0) }.map { $0.1 }.joined()
    }

    static func recorded(code: UInt16, flags: CGEventFlags, characters: String) -> Shortcut? {
        let modifiers = flags.intersection(mask)
        guard !modifiers.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty else { return nil }
        let special: [UInt16: String] = [36: "↩", 48: "⇥", 49: "␣", 51: "⌫",
                                       123: "←", 124: "→", 125: "↓", 126: "↑"]
        // AppKit still includes Shift in charactersIgnoringModifiers.
        let numberRow: [UInt16: String] = [18: "1", 19: "2", 20: "3", 21: "4", 23: "5",
                                         22: "6", 26: "7", 28: "8", 25: "9", 29: "0"]
        let fallback = code == 50 ? "`" : localized("Key %d", Int(code))
        let visible = special[code] ?? numberRow[code] ?? (characters.isEmpty ? fallback : characters.uppercased())
        return Shortcut(code: code, flags: modifiers, label: modifierLabel(modifiers) + visible)
    }
}

enum ShortcutHintFilter: Equatable {
    case modifiers(CGEventFlags)
    case firstStroke(Shortcut.Stroke)

    var label: String {
        switch self {
        case .modifiers(let flags): Shortcut.modifierLabel(flags)
        case .firstStroke(let stroke): stroke.label
        }
    }

    func includes(_ shortcut: Shortcut) -> Bool {
        switch self {
        case .modifiers(let flags): shortcut.flags == flags.rawValue
        case .firstStroke(let stroke): shortcut.matches(code: stroke.code, flags: CGEventFlags(rawValue: stroke.flags))
        }
    }
}

struct SpaceShortcutSequence {
    enum Action: Equatable {
        case unhandled
        case waitForSecond(Shortcut.Stroke)
        case activate(Shortcut)
    }

    enum ModifierAction: Equatable {
        case unchanged
        case startTimeout
        case activate(Shortcut)
    }

    private struct Prefix {
        let first: Shortcut.Stroke
        let fallback: Shortcut?
        let hasChangingModifiers: Bool
        var expires: ContinuousClock.Instant?
    }

    private var prefix: Prefix?

    mutating func cancel() { prefix = nil }

    mutating func modifiersChanged(to flags: CGEventFlags, at now: ContinuousClock.Instant) -> ModifierAction {
        guard let pending = prefix, pending.expires == nil else { return .unchanged }
        let required = CGEventFlags(rawValue: pending.first.flags)
        if let fallback = pending.fallback, !pending.hasChangingModifiers, !flags.contains(required) {
            cancel()
            return .activate(fallback)
        }
        guard flags.isEmpty else { return .unchanged }
        prefix?.expires = now.advanced(by: Shortcut.sequenceTimeout)
        return .startTimeout
    }

    mutating func takeFallback() -> Shortcut? {
        defer { cancel() }
        return prefix?.fallback
    }

    mutating func receive(code: UInt16, flags: CGEventFlags, at now: ContinuousClock.Instant,
                          bindings: some Sequence<Shortcut>, defersSingle: Bool = false) -> Action {
        let pending = prefix
        prefix = nil
        guard !flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty else { return .unhandled }
        if let pending, pending.expires.map({ now < $0 }) ?? true, let binding = bindings.first(where: {
            $0.matches(code: pending.first.code, flags: CGEventFlags(rawValue: pending.first.flags))
                && $0.second?.matches(code: code, flags: flags) == true
        }) {
            return .activate(binding)
        }

        var single: Shortcut?
        var first: Shortcut.Stroke?
        var hasChangingModifiers = false
        for binding in bindings where binding.matches(code: code, flags: flags) {
            if let second = binding.second {
                first = binding.first
                hasChangingModifiers = hasChangingModifiers || second.flags != binding.flags
            } else {
                single = binding
            }
            if first != nil, single != nil, !defersSingle || hasChangingModifiers { break }
        }
        if let first {
            prefix = Prefix(first: first, fallback: defersSingle ? single : nil,
                            hasChangingModifiers: hasChangingModifiers,
                            expires: defersSingle ? nil : now.advanced(by: Shortcut.sequenceTimeout))
            if defersSingle || single == nil { return .waitForSecond(first) }
        }
        if let single { return .activate(single) }
        return .unhandled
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

    var id: String { placement?.selectionID ?? Self.groupID(bundleID: space.bundleID, spaceID: space.id) }

    static func groupID(bundleID: String?, spaceID: String) -> String {
        bundleID.map { "app:" + $0 } ?? spaceID
    }
}

enum GridZoom: Int, CaseIterable {
    case smallest = 35, small = 50, compact = 70, standard = 100, large = 125, largest = 150

    var scale: CGFloat { CGFloat(rawValue) / 100 }

    func stepped(by offset: Int) -> GridZoom {
        guard let index = Self.allCases.firstIndex(of: self), Self.allCases.indices.contains(index + offset) else { return self }
        return Self.allCases[index + offset]
    }
}

struct FullDisplayLayout: Equatable {
    let contentWidth: CGFloat
    let insets: EdgeInsets

    init(frame: CGRect, visibleFrame: CGRect, safeArea: NSEdgeInsets) {
        let leading = max(safeArea.left, visibleFrame.minX - frame.minX)
        let trailing = max(safeArea.right, frame.maxX - visibleFrame.maxX)
        contentWidth = frame.width - leading - trailing
        insets = EdgeInsets(top: max(safeArea.top, frame.maxY - visibleFrame.maxY), leading: leading,
                            bottom: max(safeArea.bottom, visibleFrame.minY - frame.minY), trailing: trailing)
    }
}

struct BoardCardMetrics {
    let scale: CGFloat

    var padding: CGFloat { max(4, 9 * scale) }
    var spacing: CGFloat { max(2, 4 * scale) }
    var iconSize: CGFloat { max(12, 42 * scale) }
    var titleSize: CGFloat { max(8, 12 * scale) }
    var detailSize: CGFloat { max(7, 10 * scale) }
    var shortcutSize: CGFloat { max(9, 20 * scale) }
    var sequenceSize: CGFloat { max(8, shortcutSize * 0.82) }
    var separatorSize: CGFloat { max(6, sequenceSize * 0.5) }
    var badgeVerticalPadding: CGFloat { max(1, 2 * scale) }

    func lineHeight(_ size: CGFloat) -> CGFloat { (size * 1.2).rounded(.up) }

    func minimumSequenceCardHeight(showsDisplayName: Bool) -> CGFloat {
        let badgeHeight = 2 * lineHeight(sequenceSize) + lineHeight(separatorSize) + 2 * badgeVerticalPadding
        let nameHeight = showsDisplayName ? lineHeight(detailSize) + spacing : 0
        return 2 * padding + max(iconSize, badgeHeight) + spacing + lineHeight(titleSize) + nameHeight
    }
}

@MainActor
final class Board: ObservableObject {
    static let compactWidth: CGFloat = 1040
    static let maximumColumns = 20
    private static let maximumRows = 1000
    @Published private(set) var spaces: [Space] = []
    @Published private(set) var placements: [Placement] = []
    @Published private(set) var pinnedTargets: [String: Space] = [:]
    @Published private var displayCardOwners: [String: String] = [:]
    @Published var query = "" { didSet { if query != oldValue { selectSearchResult() } } }
    @Published var incomingDrop: BoardDropTarget?
    @Published var fullDisplayLayout: FullDisplayLayout?
    @Published private(set) var gridViewportHeight: CGFloat = 0
    @Published var selected: String?
    @Published var editing = false
    @Published var gridZoom = GridZoom(rawValue: UserDefaults.standard.integer(forKey: "gridZoom")) ?? .standard {
        didSet {
            if writesSharedPreferences { UserDefaults.standard.set(gridZoom.rawValue, forKey: "gridZoom") }
            if displayID != nil, oldValue != gridZoom { save() }
        }
    }
    @Published private(set) var openCardsCollapsed = UserDefaults.standard.bool(forKey: "openCardsCollapsed") {
        didSet {
            if writesSharedPreferences { UserDefaults.standard.set(openCardsCollapsed, forKey: "openCardsCollapsed") }
            if displayID != nil, oldValue != openCardsCollapsed { save() }
        }
    }
    @Published var status: String?
    @Published var authorized = false
    @Published var recording: String? {
        didSet {
            if oldValue != recording {
                shortcutRecordingTask?.cancel()
                shortcutRecordingTask = nil
                shortcutDraft = nil
            }
        }
    }
    @Published private(set) var shortcutDraft: Shortcut?
    private var shortcutRecordingTask: Task<Void, Never>?
    @Published var keyboardEnabled = UserDefaults.standard.bool(forKey: "keyboardEnabled") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(keyboardEnabled, forKey: "keyboardEnabled") } }
    }
    @Published var controlTabEnabled = UserDefaults.standard.bool(forKey: "controlTabEnabled") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(controlTabEnabled, forKey: "controlTabEnabled") } }
    }
    @Published var spaceShortcutsEnabled = UserDefaults.standard.object(forKey: "spaceShortcutsEnabled") as? Bool
        ?? UserDefaults.standard.bool(forKey: "keyboardEnabled") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(spaceShortcutsEnabled, forKey: "spaceShortcutsEnabled") } }
    }
    @Published var shortcutHintsEnabled = UserDefaults.standard.object(forKey: "shortcutHintsEnabled") as? Bool ?? true {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(shortcutHintsEnabled, forKey: "shortcutHintsEnabled") } }
    }
    @Published var keyboardAvailable = false
    @Published var showsDisplayNames = UserDefaults.standard.bool(forKey: "showsDisplayNames") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(showsDisplayNames, forKey: "showsDisplayNames") } }
    }
    @Published var gestureEnabled = UserDefaults.standard.object(forKey: "gestureEnabled") as? Bool ?? true {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(gestureEnabled, forKey: "gestureEnabled") } }
    }
    @Published var thumbnailsEnabled = UserDefaults.standard.bool(forKey: "thumbnailsEnabled") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(thumbnailsEnabled, forKey: "thumbnailsEnabled") } }
    }
    @Published var trackpadAvailable = false
    @Published var boardShortcutEnabled = UserDefaults.standard.object(forKey: "boardShortcutEnabled") as? Bool ?? true {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(boardShortcutEnabled, forKey: "boardShortcutEnabled") } }
    }
    @Published var boardShortcut = UserDefaults.standard.data(forKey: "boardShortcut")
        .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .defaultBoard {
        didSet {
            if writesSharedPreferences { UserDefaults.standard.set(try? JSONEncoder().encode(boardShortcut), forKey: "boardShortcut") }
        }
    }
    @Published var recordingBoardShortcut = false
    @Published var shortcutError: String?
    @Published var loginStatus = SMAppService.Status.notRegistered
    @Published var loginError: String?

    @Published var separateDisplays = UserDefaults.standard.bool(forKey: "separateDisplays") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(separateDisplays, forKey: "separateDisplays") } }
    }
    @Published var blurBackground = UserDefaults.standard.object(forKey: "blurBackground") as? Bool ?? true {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(blurBackground, forKey: "blurBackground") } }
    }
    @Published var fillsDisplay = UserDefaults.standard.bool(forKey: "fillsDisplay") {
        didSet { if writesSharedPreferences { UserDefaults.standard.set(fillsDisplay, forKey: "fillsDisplay") } }
    }

    let system: Spaces
    let previews: SpacePreviews
    let displayID: String?
    var otherLayoutShortcuts: (() -> [Shortcut])?
    private let saveDisplay: ((DisplayLayout) -> Bool)?
    private var writesSharedPreferences: Bool { canWrite && displayID == nil }
    private let file: URL
    private let appIcons = NSCache<NSString, NSImage>()
    private var canWrite = true
    private var recentWindows: [CGWindowID] = []
    private var allLiveSpaces: [Space] = []
    private var focusedDisplay: String?
    private var visibleSpaceIDs: Set<Int> = []

    init(demo: Bool = false, displayID: String? = nil, layout: DisplayLayout? = nil,
         shared: Board? = nil, canEdit: Bool = true, saveDisplay: ((DisplayLayout) -> Bool)? = nil) {
        self.displayID = displayID
        self.saveDisplay = saveDisplay
        system = shared?.system ?? Spaces()
        previews = shared?.previews ?? SpacePreviews()
        let home = FileManager.default.homeDirectoryForCurrentUser
        file = home.appendingPathComponent("Library/Application Support/Spaceboard/board.json")
        if let layout, let shared {
            canWrite = false
            placements = layout.placements
            gridZoom = GridZoom(rawValue: layout.zoom) ?? .standard
            openCardsCollapsed = layout.openCardsCollapsed
            syncSettings(from: shared)
            canWrite = canEdit
            if !canWrite { status = localized("The saved layout could not be read. The original file was kept.") }
            return
        }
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

    func syncSettings(from shared: Board) {
        authorized = shared.authorized
        keyboardAvailable = shared.keyboardAvailable
        keyboardEnabled = shared.keyboardEnabled
        showsDisplayNames = shared.showsDisplayNames
        thumbnailsEnabled = shared.thumbnailsEnabled
        boardShortcut = shared.boardShortcut
    }

    static func validPlacements(_ placements: [Placement]) -> Bool {
        Set(placements.map(\.spaceID)).count == placements.count &&
            Set(placements.map(\.cell)).count == placements.count &&
            placements.allSatisfy { (0..<maximumColumns).contains($0.cell.column) &&
                (0..<maximumRows).contains($0.cell.row) }
    }

    private func load() throws {
        if FileManager.default.fileExists(atPath: file.path) {
            let saved = try JSONDecoder().decode([Placement].self, from: Data(contentsOf: file))
            guard Self.validPlacements(saved) else { throw CocoaError(.fileReadCorruptFile) }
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

    func refresh(recentWindows: [CGWindowID] = [], onlyWindowFor shortcut: Shortcut? = nil,
                 nativeSpaces: [Space]? = nil, openWindows: [Space]? = nil,
                 cardOwners: [String: String]? = nil) {
        let hasAccess = system.hasAccess
        if authorized != hasAccess { authorized = hasAccess }
        let live = nativeSpaces ?? system.snapshot()
        self.recentWindows = recentWindows
        let active = system.activeID(in: live)
        focusedDisplay = displayID ?? live.first { $0.id == active }?.displayID
        visibleSpaceIDs = Set(live.filter(\.current).map(\.nativeID))
        if let shortcut {
            guard let pin = placements.first(where: { $0.shortcut?.matches(shortcut) == true }) else { return }
            let candidates = pin.bundleID == nil ? live : openWindows ?? system.openWindows(in: live, matching: pin.bundleID)
            pinnedTargets[pin.spaceID] = resolve(pin, from: localSpaces(candidates))
            return
        }
        let candidates = openWindows ?? (live.isEmpty ? [] : system.openWindows(in: live))
        if let cardOwners, displayCardOwners != cardOwners { displayCardOwners = cardOwners }
        allLiveSpaces = candidates
        spaces = localSpaces(candidates)
        updateTargets()
        if let selected, matches.contains(where: { $0.id == selected }) { return }
        selectSearchResult()
    }

    func useSavedPlacements(_ saved: [Placement]) {
        guard placements != saved else { return }
        placements = saved
        if let recording, !saved.contains(where: { $0.spaceID == recording }) { self.recording = nil }
    }

    private func localSpaces(_ spaces: [Space]) -> [Space] {
        guard let displayID else { return spaces }
        return spaces.filter { $0.displayID == displayID }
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
        let widthScale = max(1, (fullDisplayLayout?.contentWidth ?? Self.compactWidth) / Self.compactWidth)
        return min(Self.maximumColumns, Int((CGFloat(editing ? 7 : 6) * widthScale / gridZoom.scale).rounded()))
    }

    var cardHeight: CGFloat { max(showsDisplayNames ? 47 : 40, CGFloat(thumbnailsEnabled ? 112 : 103) * gridZoom.scale) }
    var cardMetrics: BoardCardMetrics { BoardCardMetrics(scale: gridZoom.scale) }
    var gridCardHeight: CGFloat {
        guard placements.contains(where: { $0.shortcut?.second != nil }) else { return cardHeight }
        return max(cardHeight, cardMetrics.minimumSequenceCardHeight(showsDisplayName: showsDisplayNames))
    }
    var gridSpacing: CGFloat { max(4, 10 * gridZoom.scale) }
    var stripCardWidth: CGFloat { max(65, 156 * gridZoom.scale) }

    var contentRows: Int {
        let occupied = placements.map(\.cell.row).max() ?? -1
        return min(Self.maximumRows, max(editing ? 3 : 1, occupied + 2))
    }

    var rows: Int {
        let viewportRows = Int(ceil((gridViewportHeight + gridSpacing) / (gridCardHeight + gridSpacing)))
        return min(Self.maximumRows, max(contentRows, viewportRows))
    }

    func updateGridViewportHeight(_ height: CGFloat) {
        if height != gridViewportHeight { gridViewportHeight = height }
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
        let pins = visiblePlacements.sorted { $0.cell < $1.cell }.compactMap { entry -> BoardCard? in
            pinnedTargets[entry.spaceID].map { BoardCard(space: $0, placement: entry) }
        }
        return pins.filter { matchesSearch($0.space) || windows(for: $0).contains(where: matchesSearch) }
            + (openCardsCollapsed ? [] : openCards)
    }

    var visiblePlacements: [Placement] {
        placements.filter { showsCard(DisplayReturn.key(for: $0)) }
    }

    private func showsCard(_ key: String) -> Bool {
        guard let displayID, let owner = displayCardOwners[key] else { return true }
        return displayID == owner
    }

    func hiddenPin(at cell: Cell) -> Placement? {
        placements.first { $0.cell == cell && !showsCard(DisplayReturn.key(for: $0)) }
    }

    var openCards: [BoardCard] {
        let represented = Set(placements.map { BoardCard.groupID(bundleID: $0.bundleID, spaceID: $0.spaceID) })
        var matches: [String: [Space]] = [:]
        var order: [String] = []
        for space in spaces where showsCard(DisplayReturn.key(for: space)) && matchesSearch(space) {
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
        return (displayID == nil ? spaces : allLiveSpaces).filter { $0.bundleID == bundle }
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
        return spaces.first { $0.id == id } ?? allLiveSpaces.first { $0.id == id }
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

    func selectDefaultCard() { selectSearchResult() }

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
        var reordered = placements
        relocate(&reordered, index: index, to: cell)
        placements = reordered
        save()
    }

    private func relocate(_ layout: inout [Placement], index: Int, to cell: Cell) {
        if let other = layout.firstIndex(where: { $0.cell == cell }) {
            layout[other].cell = layout[index].cell
        }
        layout[index].cell = cell
    }

    private func existingPinIndex(for space: Space) -> Int? {
        placements.firstIndex { $0.spaceID == space.id }
            ?? placements.firstIndex { space.bundleID != nil && $0.bundleID == space.bundleID }
    }

    func canPinTransferredSpace(_ space: Space, to cell: Cell) -> Bool {
        guard canWrite, (0..<columns).contains(cell.column), (0..<rows).contains(cell.row) else { return false }
        return existingPinIndex(for: space) != nil || !visiblePlacements.contains { $0.cell == cell }
    }

    @discardableResult
    func assign(_ space: Space, to cell: Cell) -> Bool {
        guard canWrite,
              (0..<columns).contains(cell.column), (0..<rows).contains(cell.row) else { return false }
        let sameTarget: (Placement) -> Bool = {
            $0.spaceID == space.id || (space.bundleID != nil && $0.bundleID == space.bundleID)
        }
        if let occupant = placements.firstIndex(where: { $0.cell == cell }), !sameTarget(placements[occupant]) {
            guard !showsCard(DisplayReturn.key(for: placements[occupant])) else { return false }
            placements.remove(at: occupant)
        }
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
        guard canWrite, let index = placements.firstIndex(where: { $0.spaceID == placement.spaceID }) else { return }
        let removedTarget = pinnedTargets[placement.spaceID]
        if recording == placement.spaceID { recording = nil }
        placements.remove(at: index)
        updateTargets()
        if selected == placement.selectionID, removedTarget.map({ selectSpace($0.id) }) != true {
            selectSearchResult()
        }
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
        guard canWrite, recording != nil else { return }
        if (code == 36 || code == 76), flags.intersection(Shortcut.mask).isEmpty, let shortcutDraft {
            saveShortcut(shortcutDraft)
            return
        }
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
        status = nil
        if let shortcutDraft {
            saveShortcut(Shortcut(code: shortcutDraft.code, flags: shortcutDraft.flags, label: shortcutDraft.label,
                                  second: shortcut.first))
        } else {
            shortcutDraft = shortcut
            shortcutRecordingTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Shortcut.sequenceTimeout)
                guard !Task.isCancelled else { return }
                self?.saveShortcut(shortcut)
            }
        }
    }

    private func saveShortcut(_ shortcut: Shortcut) {
        guard canWrite, let recording, let index = placements.firstIndex(where: { $0.spaceID == recording }) else { return }
        for other in placements.indices where other != index && placements[other].shortcut?.matches(shortcut) == true {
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
        let shortcuts = placements.compactMap(\.shortcut) + (otherLayoutShortcuts?() ?? [])
        guard !shortcut.isCommandTab, !shortcuts.contains(where: {
            $0.matches(code: code, flags: CGEventFlags(rawValue: shortcut.flags))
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
        if let saveDisplay {
            let layout = DisplayLayout(placements: placements.sorted { $0.cell < $1.cell }, zoom: gridZoom.rawValue,
                                       openCardsCollapsed: openCardsCollapsed)
            if !saveDisplay(layout) { status = localized("Spaceboard could not save the layout.") }
            return
        }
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
