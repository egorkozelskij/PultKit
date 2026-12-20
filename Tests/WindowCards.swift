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
        precondition(model.openCards.map(\.id) == [second.id])
        precondition(model.windows(for: BoardCard(space: primary, placement: pin)).count == 2)
        let pinned = model.target(for: pin.selectionID)?.activationFocus
        let strip = model.target(for: model.openCards[0].id)?.activationFocus
        precondition(pinned?.windowID == 11 && pinned?.spaceID == primary.id)
        precondition(strip?.windowID == 12 && strip?.spaceID == "desktop")
        precondition(empty.activationFocus == nil)
        let cell = Cell(row: 0, column: 1)
        let bounds = CGRect(x: 0, y: 0, width: 1040, height: 240)
        let zones = BoardDropZones(grid: .init(frame: bounds, visible: bounds))
        precondition(zones.target(at: CGPoint(x: 252, y: 60), in: model) == .cell(cell))
        precondition(!model.assign(second, to: pin.cell))
        precondition(model.assign(second, to: cell))
        precondition(model.openCards.isEmpty && model.placements.count == 2 && model.placements.contains(pin))
        let exact = model.placements.first { $0.cell == cell }!
        precondition(exact.kind == .window && model.target(for: exact.selectionID)?.id == second.id)
        model.refresh(nativeSpaces: [primary], openWindows: [primary])
        precondition(model.target(for: exact.selectionID) == nil && model.target(for: pin.selectionID)?.id == primary.id)
        model.refresh(nativeSpaces: [primary], openWindows: live.reversed())
        precondition(model.target(for: exact.selectionID)?.id == second.id)
        let moved = extra(on: "b")
        precondition(store.recordManualMove(from: second, of: moved, to: "b", drop: .cell(cell),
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
        precondition(other.openCards.isEmpty && other.target(for: exact.selectionID)?.id == moved.id)
        precondition(other.target(for: exact.selectionID)?.activationFocus?.windowID == 12)
        other.removePin(exact)
        precondition(other.openCards.map(\.id) == [moved.id])
        precondition(reloaded.layout(for: "a").placements == [pin])
        print("Window pin, hit testing, exact targeting, transfer, persistence and unpin passed.")
    }
}
