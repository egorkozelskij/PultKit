import AppKit

// Build separately from the app entry point. Never write the user's layouts.
@main
struct WindowCards {
    @MainActor static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("layouts.json")
        let store = DisplayLayouts(file: file)
        let shared = Board(demo: true)
        guard let app = NSWorkspace.shared.frontmostApplication else { fatalError("Run in a Mac login session") }
        let bundle = "example.browser"
        let primary = Space(id: UUID().uuidString, nativeID: 9, displayID: "a", displayName: "A", ordinal: 1,
                            name: "Browser", app: app, bundleID: bundle, current: false, windowID: 11,
                            fullscreenTileCount: 1)
        func extra(on display: String) -> Space {
            Space(id: "window:12", nativeID: 1, displayID: display, displayName: display, ordinal: 0,
                  name: "Browser", app: app, bundleID: bundle, current: true, windowID: 12,
                  windowTarget: AppFocus(app: app, window: nil, spaceID: "desktop", windowID: 12))
        }
        let empty = Space(id: UUID().uuidString, nativeID: 10, displayID: "a", displayName: "A", ordinal: 2,
                          name: "Browser", app: app, bundleID: bundle, current: false, fullscreenTileCount: 1)
        let filtered = shared.system.openWindows(in: [primary, empty], matching: bundle)
        precondition(filtered.map(\.id) == [primary.id])
        let second = extra(on: "a")
        let pin = Placement(spaceID: primary.id, bundleID: bundle, name: "Browser", cell: Cell(row: 0, column: 0),
                            shortcut: .defaultBoard, windowIdentity: primary.windowIdentity, kind: .application)
        precondition(store.seed(["a": DisplayLayout(placements: [pin])]))
        let model = Board(displayID: "a", layout: store.layout(for: "a"), shared: shared) {
            store.save($0, for: "a")
        }
        let live = [primary, second]
        model.refresh(nativeSpaces: [primary], openWindows: live)
        precondition(model.automaticCards.map(\.id) == [second.id])
        precondition(model.windows(for: BoardCard(space: primary, placement: pin)).count == 2)
        let pinned = model.target(for: pin.selectionID)?.activationFocus
        let automatic = model.target(for: model.automaticCards[0].id)?.activationFocus
        precondition(pinned?.windowID == 11 && pinned?.spaceID == primary.id)
        precondition(automatic?.windowID == 12 && automatic?.spaceID == "desktop")
        precondition(empty.activationFocus == nil)
        let cell = Cell(row: 0, column: 1)
        let bounds = CGRect(x: 0, y: 0, width: 1040, height: 240)
        let zones = BoardDropZones(grid: .init(frame: bounds, visible: bounds))
        precondition(zones.target(at: CGPoint(x: 252, y: 60), in: model) == cell)
        precondition(!model.assign(second, to: pin.cell))
        precondition(model.assign(second, to: cell))
        precondition(model.automaticCards.isEmpty && model.placements.count == 2 && model.placements.contains(pin))
        let exact = model.placements.first { $0.cell == cell }!
        precondition(exact.kind == .window && model.target(for: exact.selectionID)?.id == second.id)
        model.refresh(nativeSpaces: [primary], openWindows: [primary])
        precondition(model.target(for: exact.selectionID) == nil && model.target(for: pin.selectionID)?.id == primary.id)
        model.refresh(nativeSpaces: [primary], openWindows: live.reversed())
        precondition(model.target(for: exact.selectionID)?.id == second.id)
        let moved = extra(on: "b")
        precondition(store.recordManualMove(from: second, of: moved, to: "b", drop: cell,
                                            connected: ["a", "b"], replacingHiddenPin: nil, asWindow: true))
        let reloaded = DisplayLayouts(file: file)
        _ = reloaded.reconcileConnectedGrids(on: ["a", "b"], for: [primary, moved])
        precondition(reloaded.layout(for: "a").placements == [pin])
        precondition(reloaded.layout(for: "b").placements == [exact])
        let other = Board(displayID: "b", layout: reloaded.layout(for: "b"), shared: shared) {
            reloaded.save($0, for: "b")
        }
        other.useConnectedPinnedApps([bundle])
        other.refresh(nativeSpaces: [primary], openWindows: [primary, moved])
        precondition(other.automaticCards.isEmpty && other.target(for: exact.selectionID)?.id == moved.id)
        precondition(other.target(for: exact.selectionID)?.activationFocus?.windowID == 12)
        other.removePin(exact)
        precondition(other.automaticCards.map(\.id) == [moved.id])
        precondition(reloaded.layout(for: "a").placements == [pin])
        try checkGrid(shared: shared)
        try checkHiddenCards(shared: shared, directory: directory)
        print("Window pin, hit testing, exact targeting, transfer, persistence and unpin passed.")
    }

    @MainActor private static func checkGrid(shared: Board) throws {
        let old = Data(#"{"placements":[],"zoom":100,"openCardsCollapsed":true}"#.utf8)
        let layout = try JSONDecoder().decode(DisplayLayout.self, from: old)
        var saved = layout
        let board = Board(displayID: "a", layout: layout, shared: shared) { saved = $0; return true }
        let desktops = (0..<9).map { i in
            Space(id: "desk-\(i)", nativeID: 100 + i, displayID: i == 8 ? "b" : "a",
                  displayName: "Monitor", ordinal: i, name: "Desktop \(i)", app: nil, bundleID: nil, current: i == 0)
        }
        board.refresh(nativeSpaces: desktops, openWindows: desktops)
        precondition(board.matches.count == 8 && board.placements.isEmpty)
        precondition(board.matches[6].cell == Cell(row: 1, column: 0))
        // Few open windows must not shrink the palette or add a partial empty row.
        for zoom in GridZoom.allCases {
            board.gridZoom = zoom
            let height = board.preferredPanelHeight
            precondition(height >= 780)
            let viewport = height - 128
            board.updateGridViewportHeight(viewport)
            let used = CGFloat(board.rows) * (board.gridCardHeight + board.gridSpacing) - board.gridSpacing
            precondition(used <= viewport && viewport - used < CGFloat(board.rows))
            precondition(board.preferredPanelHeight == height)
        }
        board.gridZoom = .standard
        board.updateGridViewportHeight(2 * board.cardHeight + board.gridSpacing)
        precondition(board.rows == 2)
        board.updateGridViewportHeight(0)
        board.refresh(nativeSpaces: desktops, openWindows: desktops.reversed())
        precondition(board.matches.map(\.id) == desktops.prefix(8).map(\.id))
        board.move("desk-0", to: Cell(row: 2, column: 2))
        board.move("desk-1", to: Cell(row: 0, column: 4))
        let manual = saved.placements
        precondition(manual.count == 2 && board.contentRows == 6)
        precondition(board.automaticCards.first?.cell == Cell(row: 3, column: 2))
        board.query = "Desktop 6"
        precondition(board.matches.count == 1 && board.matches.first?.cell == Cell(row: 4, column: 2))
        board.query = ""
        board.selected = "desk-2"
        board.step(row: 1, column: 0)
        precondition(board.selected == "desk-6")
        board.gridZoom = .small
        precondition(board.automaticCards.last?.cell == Cell(row: 3, column: 7))
        precondition(saved.placements == manual)
        board.gridZoom = .standard
        board.move("desk-2", to: Cell(row: 0, column: 4))
        precondition(saved.placements.first { $0.spaceID == "desk-1" }?.cell == Cell(row: 3, column: 2))
        precondition(saved.placements.first { $0.spaceID == "desk-2" }?.cell == Cell(row: 0, column: 4))
        board.move("pin:desk-1", to: board.automaticCards[0].cell)
        precondition(saved.placements.first { $0.spaceID == "desk-3" }?.cell == Cell(row: 3, column: 2))
        board.move("desk-4", to: board.automaticCards[1].cell)
        precondition(saved.placements.count == 6 && Board.validPlacements(saved.placements))
        let last = board.automaticCards.last!
        board.recording = last.id
        board.setShortcut(code: 18, flags: [.maskCommand, .maskShift], characters: "1")
        board.setShortcut(code: 36, flags: [], characters: "")
        let edited = saved.placements.first { $0.spaceID == last.space.id }!
        precondition(edited.shortcut != nil && edited.cell == last.cell)
        board.removePin(edited)
        precondition(board.automaticCards.last?.id == last.id)
        board.refresh(nativeSpaces: desktops, openWindows: Array(desktops.prefix(6)))
        precondition(board.automaticCards.isEmpty && saved.placements.count == 6)
        board.useSavedPlacements([Placement(spaceID: "desk-0", bundleID: nil, name: "Edge",
                                            cell: Cell(row: 999, column: 5))], owners: [:])
        precondition(board.matches.count == 6 && Set(board.matches.map(\.cell)).count == 6)
    }

    @MainActor private static func checkHiddenCards(shared: Board, directory: URL) throws {
        let home = Cell(row: 0, column: 1)
        let first = Cell(row: 0, column: 0)
        let next = Cell(row: 1, column: 1)
        let app = Space(id: "editor", nativeID: 21, displayID: "a", displayName: "A", ordinal: 1,
                        name: "Editor", app: nil, bundleID: "example.editor", current: false)
        let other = Space(id: "other", nativeID: 22, displayID: "a", displayName: "A", ordinal: 2,
                          name: "Other", app: nil, bundleID: "example.other", current: true)
        let pin = Placement(spaceID: app.id, bundleID: app.bundleID, name: app.name, cell: home,
                            shortcut: .defaultBoard, kind: .application)
        var saved = DisplayLayout(placements: [pin])
        let board = Board(displayID: "a", layout: saved, shared: shared) { saved = $0; return true }
        let peer = Board(displayID: "b", layout: DisplayLayout(), shared: shared)
        func refresh(_ live: [Space]) { board.refresh(nativeSpaces: live, openWindows: live) }
        func cell(_ item: Space) -> Cell? { board.matches.first { $0.space.id == item.id }?.cell }

        refresh([other])
        precondition(!shared.showsInactiveCards && board.visiblePlacements.isEmpty && cell(other) == first)
        peer.toggleInactiveCards()
        precondition(shared.showsInactiveCards && board.visiblePlacements == [pin])
        board.recording = pin.selectionID
        shared.showsInactiveCards = false
        precondition(!peer.showsInactiveCards && board.recording == nil && saved.placements == [pin])
        refresh([other, app])
        precondition(cell(app) == home && cell(other) == next)
        refresh([other])
        board.move("app:example.other", to: home)
        precondition(cell(other) == home && saved.placements.count == 2)
        precondition(Board.validPlacements(saved.placements))
        let remembered = saved.placements.first { $0.spaceID == pin.spaceID }!
        precondition(remembered.cell == home && remembered.shortcut == pin.shortcut)
        board.toggleInactiveCards()
        precondition(board.visiblePlacements.count == 2 && Set(board.visiblePlacements.map(\.cell)).count == 2)
        precondition(cell(other) == home)
        board.toggleInactiveCards()
        refresh([other, app])
        precondition(cell(other) == home && cell(app) == next)
        precondition(board.target(for: pin.selectionID)?.id == app.id && board.matches.count == 2)
        let decoded = try JSONDecoder().decode(DisplayLayout.self, from: JSONEncoder().encode(saved))
        let reopened = Board(displayID: "a", layout: decoded, shared: shared)
        reopened.refresh(nativeSpaces: [app, other], openWindows: [app, other])
        precondition(reopened.matches.map(\.space.id) == [other.id, app.id])
        refresh([app])
        precondition(cell(app) == home)
        refresh([app, other])
        precondition(cell(app) == home && cell(other) == next)
        board.move("pin:other", to: first)
        precondition(cell(other) == first && cell(app) == home)
        precondition(saved.placements.first { $0.spaceID == pin.spaceID }?.shortcut == pin.shortcut)

        var origin = pin
        origin.cell = first
        let auto = Board(displayID: "a", layout: DisplayLayout(placements: [origin]), shared: shared)
        auto.refresh(nativeSpaces: [other], openWindows: [other])
        auto.refresh(nativeSpaces: [app, other], openWindows: [app, other])
        precondition(auto.matches.map(\.space.id) == [other.id, app.id])
        precondition(auto.matches.map(\.cell) == [first, home])
        auto.refresh(nativeSpaces: [app], openWindows: [app])
        precondition(auto.matches.first?.cell == first)

        let file = directory.appendingPathComponent("inactive-transfer.json")
        let store = DisplayLayouts(file: file)
        precondition(store.seed(["a": DisplayLayout(placements: [pin])]))
        let remote = Space(id: other.id, nativeID: 22, displayID: "b", displayName: "B", ordinal: 0,
                           name: other.name, app: nil, bundleID: other.bundleID, current: true)
        precondition(store.recordManualMove(from: remote, of: other, to: "a", drop: home,
                                            connected: ["a", "b"], replacingHiddenPin: pin.spaceID))
        let restored = DisplayLayouts(file: file).layout(for: "a")
        precondition(restored.placements.count == 2 && restored.placements.contains(remembered))
        print("Inactive visibility, shared toggle, conflict, restoration and transfer passed.")
    }
}
