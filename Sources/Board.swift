import AppKit
import Combine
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
    enum Kind: String, Codable { case application, desktop, window }

    let spaceID: String
    let bundleID: String?
    var name: String
    var cell: Cell
    var shortcut: Shortcut? = nil
    var windowIdentity: WindowIdentity? = nil
    var kind: Kind? = nil
    // A user placed another card here while this one was hidden. Keep its preferred
    // cell and shortcut, but let the newer occupant take precedence on a cold start.
    var displaced: Bool? = nil

    var selectionID: String { "pin:" + spaceID }

    static func windowPin(_ space: Space, at cell: Cell) -> Placement {
        Placement(spaceID: "target:" + UUID().uuidString, bundleID: space.bundleID, name: space.name,
                  cell: cell, windowIdentity: space.windowIdentity, kind: .window)
    }

    var pinsFullScreenSpace: Bool {
        bundleID != nil && (UUID(uuidString: spaceID) != nil || spaceID.hasPrefix("session:"))
    }
}

extension Array where Element == Placement {
    mutating func place(_ index: Int, at cell: Cell) {
        for other in indices where other != index && self[other].cell == cell {
            self[other].displaced = true
        }
        self[index].cell = cell
        self[index].displaced = nil
    }
}

struct BoardCard: Identifiable {
    let space: Space
    let cell: Cell
    let placement: Placement?
    let representsWindow: Bool

    init(space: Space, placement: Placement) {
        self.space = space
        self.cell = placement.cell
        self.placement = placement
        self.representsWindow = placement.kind == .window
    }

    init(space: Space, cell: Cell, representsWindow: Bool) {
        self.space = space
        self.cell = cell
        self.placement = nil
        self.representsWindow = representsWindow
    }

    var id: String {
        placement?.selectionID ?? (representsWindow ? space.id : Self.groupID(bundleID: space.bundleID, spaceID: space.id))
    }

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
    @Published private(set) var spaces: [Space] = [] { didSet { gridCache = nil } }
    @Published private(set) var placements: [Placement] = [] { didSet { gridCache = nil } }
    @Published private(set) var pinnedTargets: [String: Space] = [:] { didSet { gridCache = nil } }
    @Published private var displayCardOwners: [String: String] = [:] { didSet { gridCache = nil } }
    @Published private var connectedPinnedApps: Set<String> = [] { didSet { gridCache = nil } }
    @Published var query = "" { didSet { if query != oldValue { selectSearchResult() } } }
    @Published var incomingDrop: Cell?
    @Published var fullDisplayLayout: FullDisplayLayout? { didSet { gridCache = nil } }
    @Published private(set) var gridViewportHeight: CGFloat = 0
    @Published var selected: String?
    @Published var editing = false { didSet { gridCache = nil } }
    @Published var gridZoom = GridZoom(rawValue: UserDefaults.standard.integer(forKey: "gridZoom")) ?? .standard {
        didSet {
            gridCache = nil
            if writesSharedPreferences { UserDefaults.standard.set(gridZoom.rawValue, forKey: "gridZoom") }
            if displayID != nil, oldValue != gridZoom { save() }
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
    private weak var sharedBoard: Board?
    private var visibilitySubscription: AnyCancellable?
    @Published var showsInactiveCards = UserDefaults.standard.bool(forKey: "showsInactiveCards") {
        didSet {
            guard oldValue != showsInactiveCards else { return }
            gridCache = nil
            if writesSharedPreferences { UserDefaults.standard.set(showsInactiveCards, forKey: "showsInactiveCards") }
            if !showsInactiveCards, let recording, recording.hasPrefix("pin:"), target(for: recording) == nil {
                self.recording = nil
                status = nil
                selectSearchResult()
            }
        }
    }

    func toggleInactiveCards() {
        (sharedBoard ?? self).showsInactiveCards.toggle()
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
    @Published var syncMissionControlOrder = UserDefaults.standard.bool(forKey: "syncMissionControlOrder") {
        didSet {
            if writesSharedPreferences {
                UserDefaults.standard.set(syncMissionControlOrder, forKey: "syncMissionControlOrder")
            }
        }
    }
    @Published var missionControlOrderStatus: String?

    let system: Spaces
    let previews: SpacePreviews
    let displayID: String?
    var otherLayoutShortcuts: (() -> [Shortcut])?
    var gridDidChange: (() -> Void)?
    private let saveDisplay: ((DisplayLayout) -> Bool)?
    private var writesSharedPreferences: Bool { canWrite && displayID == nil }
    private let file: URL
    private let appIcons = NSCache<NSString, NSImage>()
    private var canWrite = true
    private var recentWindows: [CGWindowID] = []
    private var allLiveSpaces: [Space] = []
    private var windowsByBundle: [String: [Space]] = [:]
    private var otherWindowPins: Set<WindowIdentity> = []
    private var localWindowPins: Set<WindowIdentity> = []
    private var focusedDisplay: String?
    private var currentSpaceByDisplay: [String: Int] = [:]

    init(demo: Bool = false, displayID: String? = nil, layout: DisplayLayout? = nil,
         shared: Board? = nil, canEdit: Bool = true, saveDisplay: ((DisplayLayout) -> Bool)? = nil) {
        self.displayID = displayID
        self.saveDisplay = saveDisplay
        system = shared?.system ?? Spaces()
        previews = shared?.previews ?? SpacePreviews()
        let home = FileManager.default.homeDirectoryForCurrentUser
        file = home.appendingPathComponent("Library/Application Support/Spaceboard/board.json")
        appIcons.countLimit = 64
        if let layout, let shared {
            canWrite = false
            sharedBoard = shared
            visibilitySubscription = shared.$showsInactiveCards.removeDuplicates().sink { [weak self] value in
                self?.showsInactiveCards = value
            }
            placements = layout.placements
            gridZoom = GridZoom(rawValue: layout.zoom) ?? .standard
            syncSettings(from: shared)
            canWrite = canEdit
            if !canWrite { status = localized("The saved layout could not be read. The original file was kept.") }
            return
        }
        if demo {
            canWrite = false
            gridZoom = .standard
            showsInactiveCards = false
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
        indexWindows(spaces)
        selected = placements[1].selectionID
    }

    func syncSettings(from shared: Board) {
        if authorized != shared.authorized { authorized = shared.authorized }
        if keyboardAvailable != shared.keyboardAvailable { keyboardAvailable = shared.keyboardAvailable }
        if keyboardEnabled != shared.keyboardEnabled { keyboardEnabled = shared.keyboardEnabled }
        if showsDisplayNames != shared.showsDisplayNames { showsDisplayNames = shared.showsDisplayNames }
        if thumbnailsEnabled != shared.thumbnailsEnabled { thumbnailsEnabled = shared.thumbnailsEnabled }
        if boardShortcut != shared.boardShortcut { boardShortcut = shared.boardShortcut }
    }

    static func validPlacements(_ placements: [Placement]) -> Bool {
        let owners = placements.filter { $0.displaced != true }
        return Set(placements.map(\.spaceID)).count == placements.count &&
            Set(owners.map(\.cell)).count == owners.count &&
            placements.allSatisfy { (0..<maximumColumns).contains($0.cell.column) &&
                (0..<maximumRows).contains($0.cell.row) }
    }

    func applyProfile(_ layout: DisplayLayout) -> Bool {
        guard canWrite, displayID == nil, Self.validPlacements(layout.placements),
              let zoom = GridZoom(rawValue: layout.zoom) else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(layout.placements).write(to: file, options: .atomic)
            previousOccupants = [:]
            placements = layout.placements
            gridZoom = zoom
            return true
        } catch { return false }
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

    func refresh(recentWindows: [CGWindowID] = [], nativeSpaces: [Space]? = nil, openWindows: [Space]? = nil,
                 cardOwners: [String: String]? = nil) {
        // Preserve the actual occupant when a hidden app returns to a busy cell.
        previousOccupants = placements.isEmpty ? [:] :
            Dictionary(uniqueKeysWithValues: grid.cards.map { ($0.cell, $0.id) })
        let hasAccess = system.hasAccess
        if authorized != hasAccess { authorized = hasAccess }
        let live = nativeSpaces ?? system.snapshot()
        updateWindowContext(in: live, recentWindows: recentWindows)
        let candidates = (openWindows ?? (live.isEmpty ? [] : system.openWindows(in: live))).filter { space in
            guard let window = space.windowTarget else { return true }
            return window.spaceID != nil || space.current || space.isDetachedWindow
        }
        if let cardOwners, displayCardOwners != cardOwners { displayCardOwners = cardOwners }
        allLiveSpaces = candidates
        indexWindows(candidates)
        // WindowServer returns windows in front-to-back order. A focus change must not
        // shuffle the grid. Keep surviving items in place and append new arrivals.
        let local = localSpaces(candidates)
        var incoming = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let retained = spaces.compactMap { incoming.removeValue(forKey: $0.id) }
        spaces = retained + local.compactMap { incoming.removeValue(forKey: $0.id) }
        updateTargets()
        if let recording, !visiblePlacements.contains(where: { $0.selectionID == recording }),
           !automaticCards.contains(where: { $0.id == recording }) {
            self.recording = nil
            status = nil
        }
        if let selected, matches.contains(where: { $0.id == selected }) { return }
        selectSearchResult()
    }

    private func indexWindows(_ candidates: [Space]) {
        windowsByBundle.removeAll(keepingCapacity: true)
        for space in candidates {
            if let bundle = space.bundleID { windowsByBundle[bundle, default: []].append(space) }
        }
    }

    func shortcutTarget(for pin: Placement, nativeSpaces: [Space], recentWindows: [CGWindowID]) -> Space? {
        updateWindowContext(in: nativeSpaces, recentWindows: recentWindows)
        // A live native Space already identifies the full-screen target. Avoid enumerating
        // every WindowServer surface and querying AX on the common hotkey path.
        if pin.pinsFullScreenSpace, let exact = nativeSpaces.first(where: {
            $0.id == pin.spaceID && $0.bundleID == pin.bundleID && $0.windowID != nil
        }), !reservedForWindowPin(exact) { return exact }
        // A re-created Space may have a new UUID. Match the exact live window
        // before falling back to enumerating the application's desktop windows.
        if let identity = pin.windowIdentity, let bundle = pin.bundleID,
           let exact = nativeSpaces.first(where: {
               $0.windowID == identity.id && $0.bundleID == bundle && $0.windowIdentity == identity
           }), pin.kind == .window ? (displayID == nil || exact.displayID == displayID)
                                  : pin.pinsFullScreenSpace && !reservedForWindowPin(exact) {
            return exact
        }
        let candidates = pin.bundleID.map { system.openWindows(in: nativeSpaces, matching: $0) } ?? nativeSpaces
        return resolveShortcut(pin, from: candidates)
    }

    func shortcutPreview(for pin: Placement) -> Space? {
        pin.pinsFullScreenSpace ? resolveShortcut(pin, from: allLiveSpaces) : pinnedTargets[pin.spaceID]
    }

    private func updateWindowContext(in live: [Space], recentWindows: [CGWindowID]) {
        self.recentWindows = recentWindows
        let active = system.activeID(in: live)
        focusedDisplay = displayID ?? live.first { $0.id == active }?.displayID
        currentSpaceByDisplay = Dictionary(live.filter { $0.current && $0.windowTarget == nil }.map {
            ($0.displayID, $0.nativeID)
        }, uniquingKeysWith: { first, _ in first })
    }

    private func resolveShortcut(_ pin: Placement, from live: [Space]) -> Space? {
        guard pin.pinsFullScreenSpace else { return resolve(pin, from: localSpaces(live)) }
        let windows = live.filter { $0.bundleID == pin.bundleID && !reservedForWindowPin($0) }
        if let exact = windows.first(where: { $0.windowTarget == nil && $0.id == pin.spaceID })
            ?? windows.first(where: { $0.windowIdentity != nil && $0.windowIdentity == pin.windowIdentity }) {
            return exact
        }
        if let local = resolve(pin, from: localSpaces(windows)) { return local }
        // A temporary cross-display target must not change the pin or the display that owns the card.
        return windows.count == 1 ? windows.first : nil
    }

    func useSavedPlacements(_ saved: [Placement], owners: [String: String]? = nil) {
        if let owners, displayCardOwners != owners { displayCardOwners = owners }
        guard placements != saved else { return }
        placements = saved
        if owners != nil { updateTargets() }
        if let recording, recording.hasPrefix("pin:"), !saved.contains(where: { $0.selectionID == recording }) { self.recording = nil }
    }

    func useConnectedPinnedApps(_ bundles: Set<String>, otherWindows: Set<WindowIdentity> = []) {
        guard connectedPinnedApps != bundles || otherWindowPins != otherWindows else { return }
        if otherWindowPins != otherWindows {
            otherWindowPins = otherWindows
            updateTargets()
        }
        connectedPinnedApps = bundles
        if let selected, !matches.contains(where: { $0.id == selected }) { selectSearchResult() }
    }

    func missionControlOrder(from current: [Int], on display: String) -> [Int] {
        let available = Set(current)
        var seen = Set<Int>()
        let pinned = visiblePlacements.sorted { $0.cell < $1.cell }.compactMap { placement -> Int? in
            guard let target = pinnedTargets[placement.spaceID], target.displayID == display,
                  available.contains(target.nativeID), seen.insert(target.nativeID).inserted else { return nil }
            return target.nativeID
        }
        // Grid order is a prefix. Preserve the relative order of every remaining Space.
        return pinned + current.filter { !seen.contains($0) }
    }

    private func localSpaces(_ spaces: [Space]) -> [Space] {
        guard let displayID else { return spaces }
        return spaces.filter { $0.displayID == displayID }
    }

    private func updateTargets() {
        localWindowPins = Set(placements.lazy.filter { $0.kind == .window }.compactMap(\.windowIdentity))
        var targets: [String: Space] = [:]
        var used = Set<String>()
        let byID = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for pin in placements.sorted(by: { $0.cell < $1.cell }) {
            if let bundle = pin.bundleID {
                let candidates = (windowsByBundle[bundle] ?? []).filter {
                    (displayID == nil || $0.displayID == displayID) && !used.contains($0.id)
                }
                if let target = resolve(pin, from: candidates) {
                    targets[pin.spaceID] = target
                    used.insert(target.id)
                }
            } else {
                targets[pin.spaceID] = byID[pin.spaceID]
            }
        }
        pinnedTargets = targets
    }

    private func reservedForWindowPin(_ space: Space) -> Bool {
        guard !otherWindowPins.isEmpty || !localWindowPins.isEmpty, let identity = space.windowIdentity else {
            return false
        }
        return localWindowPins.contains(identity) || otherWindowPins.contains(identity)
    }

    private func resolve(_ pin: Placement, from live: [Space]) -> Space? {
        guard let bundle = pin.bundleID else { return live.first { $0.id == pin.spaceID } }
        if pin.kind == .window {
            guard let identity = pin.windowIdentity else { return nil }
            return live.first { $0.bundleID == bundle && $0.windowIdentity == identity }
        }
        let candidates = live.filter { $0.bundleID == bundle && !reservedForWindowPin($0) }
        let remembered = pin.windowIdentity.flatMap { identity in candidates.first { $0.windowIdentity == identity } }
            ?? candidates.first { $0.windowTarget == nil && $0.id == pin.spaceID }
        return preferredWindow(in: candidates, remembered: remembered)
    }

    private func preferredWindow(in candidates: [Space], remembered: Space? = nil) -> Space? {
        let focused = candidates.first(where: \.current)
        let recent = recentWindows.lazy.compactMap { id in candidates.first { $0.windowID == id } }.first
        let last = remembered ?? recent ?? focused
        let local = candidates.filter { $0.displayID == focusedDisplay }
        if let last, last.displayID != focusedDisplay, currentSpaceByDisplay[last.displayID] == last.nativeID, !local.isEmpty {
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
        placements[index].displaced = previous.displaced
        placements[index].shortcut = previous.shortcut
        save(gridChanged: true)
    }

    var columns: Int {
        grid.columns
    }

    var preferredColumns: Int {
        let widthScale = max(1, (fullDisplayLayout?.contentWidth ?? Self.compactWidth) / Self.compactWidth)
        return min(Self.maximumColumns, Int((CGFloat(editing ? 7 : 6) * widthScale / gridZoom.scale).rounded()))
    }

    var cardHeight: CGFloat { max(showsDisplayNames ? 47 : 40, CGFloat(thumbnailsEnabled ? 112 : 103) * gridZoom.scale) }
    var cardMetrics: BoardCardMetrics { BoardCardMetrics(scale: gridZoom.scale) }
    private var minimumGridCardHeight: CGFloat {
        guard visiblePlacements.contains(where: { $0.shortcut?.second != nil }) else { return cardHeight }
        return max(cardHeight, cardMetrics.minimumSequenceCardHeight(showsDisplayName: showsDisplayNames))
    }
    var gridSpacing: CGFloat { max(4, 10 * gridZoom.scale) }

    private var occupiedRows: Int { grid.occupiedRows }

    var contentRows: Int {
        min(Self.maximumRows, max(editing ? 3 : 1, occupiedRows + 1))
    }

    // Keep a useful canvas even with only one or two active rows. A last
    // empty drop row is optional when it alone would cause scrolling.
    var preferredPanelHeight: CGFloat {
        let chrome: CGFloat = 55 + 37 + 2 + 2 * BoardDropZones.verticalPadding
        let height = CGFloat(contentRows) * (minimumGridCardHeight + gridSpacing) - gridSpacing
        return max(780, ceil(chrome + height))
    }

    private var fittingRows: Int {
        let pitch = minimumGridCardHeight + gridSpacing
        return min(Self.maximumRows, Int((gridViewportHeight + gridSpacing) / pitch))
    }

    var rows: Int {
        guard gridViewportHeight > 0 else { return contentRows }
        let capacity = fittingRows
        return capacity >= max(1, occupiedRows) ? capacity : contentRows
    }

    var gridCardHeight: CGFloat {
        let count = fittingRows
        guard count > 0, count >= occupiedRows else { return minimumGridCardHeight }
        // Share remaining pixels between complete rows. Use the same height
        // for drawing and hit testing, including during pinch zoom.
        return floor((gridViewportHeight + gridSpacing) / CGFloat(count)) - gridSpacing
    }

    func updateGridViewportHeight(_ height: CGFloat) {
        if height != gridViewportHeight { gridViewportHeight = height }
    }

    func stepZoom(by offset: Int) {
        let next = gridZoom.stepped(by: offset)
        if next != gridZoom { gridZoom = next }
    }

    var matches: [BoardCard] {
        let cards = grid.cards
        guard !query.isEmpty else { return cards }
        return cards.filter { matchesSearch($0.space) || windows(for: $0).contains(where: matchesSearch) }
    }

    var visiblePlacements: [Placement] { grid.pins }
    var automaticCards: [BoardCard] { grid.automatic }

    private struct Grid {
        let occupiedRows: Int
        let columns: Int
        let pins: [Placement]
        let automatic: [BoardCard]
        let cards: [BoardCard]
    }

    private var previousOccupants: [Cell: String] = [:]
    private var gridCache: Grid?
    private var grid: Grid {
        if let gridCache { return gridCache }
        let result = makeGrid()
        gridCache = result
        return result
    }

    private func showsCard(_ key: String) -> Bool {
        guard let displayID, let owner = displayCardOwners[key] else { return true }
        return displayID == owner
    }

    func hiddenPin(at cell: Cell) -> Placement? {
        let visible = visiblePlacements.first { $0.cell == cell }
        return placements.first { $0.cell == cell && $0.displaced != true && $0.spaceID != visible?.spaceID }
    }

    private func makeGrid() -> Grid {
        let pins = placements.filter { showsCard(DisplayReturn.key(for: $0)) }
        let represented = Set(pins.compactMap { pinnedTargets[$0.spaceID]?.id })
        let pinnedApps = connectedPinnedApps.union(pins.filter { $0.kind != .window }.compactMap(\.bundleID))
        var matches: [String: [Space]] = [:]
        var order: [(id: String, representsWindow: Bool)] = []
        for space in spaces where !represented.contains(space.id) {
            let representsWindow = space.bundleID.map(pinnedApps.contains) == true
            // A second window of a pinned app belongs on its actual display.
            guard representsWindow || showsCard(DisplayReturn.key(for: space)) else { continue }
            let id = representsWindow ? space.id : BoardCard.groupID(bundleID: space.bundleID, spaceID: space.id)
            if matches[id] == nil { order.append((id, representsWindow)) }
            matches[id, default: []].append(space)
        }

        // Derive positions from the whole display before search. Only user edits go to disk.
        let liveGroups = Set(order.map(\.id))
        var anchors: [Placement] = []
        var overflow: [Placement] = []
        var occupied = Set<Cell>()
        func priority(_ pin: Placement) -> Int {
            if pinnedTargets[pin.spaceID] == nil { return pin.displaced == true ? 4 : 3 }
            if previousOccupants[pin.cell] == pin.selectionID { return 0 }
            return pin.displaced == true ? 2 : 1
        }
        for pin in pins.sorted(by: { priority($0) < priority($1) }) {
            guard pinnedTargets[pin.spaceID] != nil || showsInactiveCards else { continue }
            if previousOccupants[pin.cell].map(liveGroups.contains) == true || !occupied.insert(pin.cell).inserted {
                overflow.append(pin)
            } else {
                anchors.append(pin)
            }
        }
        let lastColumn = anchors.map(\.cell.column).max() ?? -1
        let width = min(Self.maximumColumns, max(preferredColumns, lastColumn + 1 + (editing ? 1 : 0)))
        let left = anchors.map(\.cell.column).min() ?? 0
        let firstRow = (anchors.map(\.cell.row).max() ?? -1) + 1
        var row = firstRow, column = left
        var fallback = 0
        func nextCell() -> Cell? {
            while row < Self.maximumRows {
                let cell = Cell(row: row, column: column)
                column += 1
                if column == width {
                    column = left
                    row += 1
                }
                if occupied.insert(cell).inserted { return cell }
            }
            // A saved layout can already occupy the last supported row.
            while fallback < width * Self.maximumRows {
                let cell = Cell(row: fallback / width, column: fallback % width)
                fallback += 1
                if occupied.insert(cell).inserted { return cell }
            }
            return nil
        }
        let automatic = order.compactMap { group -> BoardCard? in
            guard let candidates = matches[group.id],
                  let space = group.representsWindow ? candidates.first : preferredWindow(in: candidates),
                  let cell = nextCell() else { return nil }
            return BoardCard(space: space, cell: cell, representsWindow: group.representsWindow)
        }
        // Only project a different cell into the view. Never write these temporary
        // coordinates into a display layout, a profile or the shortcut registry.
        for var pin in overflow {
            if pin.cell.column >= width || !occupied.insert(pin.cell).inserted {
                guard let cell = nextCell() else { break }
                pin.cell = cell
            }
            anchors.append(pin)
        }
        let placed = anchors.compactMap { entry in
            pinnedTargets[entry.spaceID].map { BoardCard(space: $0, placement: entry) }
        }
        let lastRow = max(anchors.map(\.cell.row).max() ?? -1, automatic.map(\.cell.row).max() ?? -1)
        return Grid(occupiedRows: lastRow + 1, columns: width, pins: anchors, automatic: automatic,
                    cards: (placed + automatic).sorted { $0.cell < $1.cell })
    }

    func windows(for card: BoardCard) -> [Space] {
        if card.representsWindow { return [card.space] }
        guard let bundle = card.space.bundleID else { return [] }
        let windows = windowsByBundle[bundle] ?? []
        if card.placement == nil { return windows.filter { !reservedForWindowPin($0) } }
        return windows
    }

    private func matchesSearch(_ space: Space) -> Bool {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty || space.name.localizedCaseInsensitiveContains(search) ||
            space.displayName.localizedCaseInsensitiveContains(search) ||
            space.windowTitle?.localizedCaseInsensitiveContains(search) == true
    }

    func target(for id: String) -> Space? {
        if id.hasPrefix("pin:") { return pinnedTargets[String(id.dropFirst(4))] }
        if id.hasPrefix("app:") { return automaticCards.first { $0.id == id }?.space }
        return spaces.first { $0.id == id } ?? allLiveSpaces.first { $0.id == id }
    }

    func canOpenApplication(for target: Space, cardID: String) -> Bool {
        guard cardID.hasPrefix("app:"), let app = target.app else { return false }
        guard let displayID else { return true }
        return !allLiveSpaces.contains {
            $0.app?.processIdentifier == app.processIdentifier && $0.displayID != displayID
        }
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

    // Resolve one marker per display from the same snapshot used to build the grid.
    // The front window and its containing desktop can both report current.
    func currentCards(in cards: [BoardCard]) -> [String: BoardCard] {
        var result: [String: BoardCard] = [:]
        for card in cards where card.space.current {
            let space = card.space
            if let native = currentSpaceByDisplay[space.displayID], native != space.nativeID { continue }
            if let previous = result[space.displayID],
               previous.space.fullscreenTileCount != nil || space.windowTarget == nil { continue }
            result[space.displayID] = card
        }
        return result
    }

    func highlightedCell(in cards: [BoardCard], dragging: String?, assigning: String?) -> Cell? {
        if let dragging { return cards.first { $0.id == dragging }?.cell }
        if let assigning { return cards.first { $0.space.id == assigning }?.cell }
        let id = recording ?? selected
        return cards.first { $0.id == id }?.cell
    }

    func selectDefaultCard() { selectSearchResult() }

    private func selectSearchResult() {
        let options = matches
        if query.isEmpty {
            let current = currentCards(in: options)
            selected = focusedDisplay.flatMap { current[$0]?.id }
                ?? options.first { current[$0.space.displayID]?.cell == $0.cell }?.id ?? options.first?.id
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
        let cells = matches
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

    private func manualPlacement(for card: BoardCard, at cell: Cell) -> Placement {
        needsWindowPin(card.space) ? .windowPin(card.space, at: cell) : placement(for: card.space, at: cell)
    }

    // Commit both sides of a swap together, including a card that was positioned automatically.
    func move(_ id: String, to cell: Cell) {
        guard canWrite, (0..<columns).contains(cell.column), (0..<rows).contains(cell.row) else { return }
        let visible = visiblePlacements
        let automatic = automaticCards
        var layout = placements
        let source: Int
        if let index = layout.firstIndex(where: { $0.selectionID == id }) {
            source = index
        } else if let card = automatic.first(where: { $0.id == id }) {
            if let old = visible.first(where: { $0.cell == cell }), old.kind == .window,
               old.bundleID == card.space.bundleID, pinnedTargets[old.spaceID] == nil,
               needsWindowPin(card.space), assign(card.space, to: cell) {
                recording = nil
                selected = old.selectionID
                return
            }
            source = layout.count
            layout.append(manualPlacement(for: card, at: card.cell))
        } else { return }
        let origin = visible.first { $0.selectionID == id }?.cell ?? layout[source].cell
        guard origin != cell else { return }
        if let target = visible.first(where: { $0.cell == cell }),
           let other = layout.firstIndex(where: { $0.spaceID == target.spaceID }) {
            layout.place(other, at: origin)
        } else if let other = automatic.first(where: { $0.cell == cell }) {
            layout.append(manualPlacement(for: other, at: origin))
            layout.place(layout.count - 1, at: origin)
        }
        layout.place(source, at: cell)
        guard Self.validPlacements(layout) else { return }
        recording = nil
        previousOccupants.removeValue(forKey: origin)
        previousOccupants.removeValue(forKey: cell)
        placements = layout
        updateTargets()
        selected = layout[source].selectionID
        save(gridChanged: true)
    }

    private func pin(for space: Space) -> Placement? {
        placements.first { pinnedTargets[$0.spaceID]?.id == space.id }
    }

    // Only an explicit drop of another live window creates a window-specific pin.
    // The existing application pin keeps its own shortcut and relaunch behaviour.
    func needsWindowPin(_ space: Space) -> Bool {
        guard let bundle = space.bundleID, space.windowIdentity != nil else { return false }
        if let existing = pin(for: space) { return existing.kind == .window }
        return placements.contains { $0.kind != .window && $0.bundleID == bundle } ||
            (connectedPinnedApps.contains(bundle) && (windowsByBundle[bundle]?.count ?? 0) > 1)
    }

    func canPinTransferredSpace(_ space: Space, to cell: Cell, asWindow: Bool = false) -> Bool {
        guard canWrite, (0..<columns).contains(cell.column), (0..<rows).contains(cell.row) else { return false }
        return !visiblePlacements.contains { $0.cell == cell } ||
            (!asWindow && placements.contains { $0.kind != .window && ($0.spaceID == space.id ||
                (space.bundleID != nil && $0.bundleID == space.bundleID)) })
    }

    @discardableResult
    func assign(_ space: Space, to cell: Cell) -> Bool {
        guard canWrite,
              (0..<columns).contains(cell.column), (0..<rows).contains(cell.row) else { return false }
        let windowPin = needsWindowPin(space)
        let visible = visiblePlacements.first { $0.cell == cell }
        if windowPin, let visible, visible.kind == .window, visible.bundleID == space.bundleID,
           pinnedTargets[visible.spaceID] == nil,
           let index = placements.firstIndex(where: { $0.spaceID == visible.spaceID }) {
            placements[index].windowIdentity = space.windowIdentity
            placements[index].name = space.name
            placements.place(index, at: cell)
            previousOccupants.removeValue(forKey: cell)
            updateTargets()
            save(gridChanged: true)
            return true
        }
        let sameTarget: (Placement) -> Bool = { pin in
            if pin.kind == .window { return windowPin && pin.windowIdentity == space.windowIdentity }
            return !windowPin && (pin.spaceID == space.id || (space.bundleID != nil && pin.bundleID == space.bundleID))
        }
        if let visible, !sameTarget(visible) { return false }
        var layout = placements
        if let index = layout.firstIndex(where: sameTarget) {
            layout.place(index, at: cell)
            layout[index].windowIdentity = space.windowIdentity
        } else {
            layout.append(windowPin ? .windowPin(space, at: cell) : placement(for: space, at: cell))
            layout.place(layout.count - 1, at: cell)
        }
        guard Self.validPlacements(layout) else { return false }
        previousOccupants.removeValue(forKey: cell)
        placements = layout
        updateTargets()
        save(gridChanged: true)
        return true
    }

    func removePin(_ placement: Placement) {
        guard canWrite, let index = placements.firstIndex(where: { $0.spaceID == placement.spaceID }) else { return }
        let removedTarget = pinnedTargets[placement.spaceID]
        if recording == placement.selectionID { recording = nil }
        placements.remove(at: index)
        updateTargets()
        if selected == placement.selectionID, removedTarget.map({ selectSpace($0.id) }) != true {
            selectSearchResult()
        }
        save(gridChanged: true)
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

    func displayedShortcut(for placement: Placement) -> Shortcut? {
        if recording == placement.selectionID, let shortcutDraft { return shortcutDraft }
        return placement.shortcut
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
        guard canWrite, let recording else { return }
        guard !Toolkit.shared.actions.bindings.values.contains(where: { $0.matches(shortcut) }) else {
            status = localized("This shortcut is already in use in PultKit.")
            return
        }
        var updated = placements
        let index: Int
        if let existing = updated.firstIndex(where: { $0.selectionID == recording }) {
            index = existing
        } else if let card = automaticCards.first(where: { $0.id == recording }) {
            index = updated.count
            updated.append(manualPlacement(for: card, at: card.cell))
            updated.place(index, at: card.cell)
            guard Self.validPlacements(updated) else { return }
        } else { return }
        for other in updated.indices where other != index && updated[other].shortcut?.matches(shortcut) == true {
            updated[other].shortcut = nil
        }
        updated[index].shortcut = shortcut
        let added = updated.count != placements.count
        if added { previousOccupants.removeValue(forKey: updated[index].cell) }
        placements = updated
        if added { updateTargets() }
        selected = updated[index].selectionID
        self.recording = nil
        status = nil
        save(gridChanged: added)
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
            shortcutError = localized("This shortcut is already in use in PultKit.")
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
        guard let recording, let index = placements.firstIndex(where: { $0.selectionID == recording }) else { return }
        placements[index].shortcut = nil
        self.recording = nil
        status = nil
        save()
    }

    private func save(gridChanged: Bool = false) {
        guard canWrite else { return }
        if let saveDisplay {
            let layout = DisplayLayout(placements: placements.sorted { $0.cell < $1.cell }, zoom: gridZoom.rawValue)
            if saveDisplay(layout) {
                if gridChanged { gridDidChange?() }
            } else {
                status = localized("PultKit could not save the layout.")
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(placements.sorted { $0.cell < $1.cell })
            try data.write(to: file, options: .atomic)
            if gridChanged { gridDidChange?() }
        } catch {
            status = localized("PultKit could not save the layout.")
        }
    }

}
