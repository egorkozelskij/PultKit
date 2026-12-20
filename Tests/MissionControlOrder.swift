import AppKit

// Isolated board. No system Spaces are moved and no user settings are written.
@main
struct MissionControlOrderChecks {
    @MainActor static func main() {
        let local = "display-a"
        func space(_ name: String, _ id: Int, display: String = "display-a") -> Space {
            Space(id: name, nativeID: id, displayID: display, displayName: display,
                  ordinal: 0, name: name, app: nil, bundleID: nil, current: false)
        }
        let live = [space("a", 9), space("b", 3), space("shared", 9), space("c", 2),
                    space("elsewhere", 7, display: "display-b")]
        func pin(_ name: String, _ row: Int, _ column: Int) -> Placement {
            Placement(spaceID: name, bundleID: nil, name: name, cell: Cell(row: row, column: column))
        }
        let pins = [pin("c", 2, 0), pin("shared", 4, 1), pin("b", 0, 7), pin("missing", 1, 0),
                    pin("elsewhere", 0, 0), pin("a", 0, 2)]
        let board = Board(displayID: local, layout: DisplayLayout(placements: pins),
                          shared: Board(demo: true)) { _ in true }
        board.refresh(nativeSpaces: live, openWindows: live)
        let current = [8, 2, 6, 9, 3, 5]
        let sorted = board.missionControlOrder(from: current, on: local)
        precondition(sorted == [9, 3, 2, 8, 6, 5])
        precondition(board.missionControlOrder(from: sorted, on: local) == sorted)
        precondition(board.missionControlOrder(from: [8, 7, 5], on: "display-b") == [8, 7, 5])
        precondition(board.missionControlOrder(from: [], on: local).isEmpty)
        board.useSavedPlacements([pin("b", 0, 7)])
        board.refresh(nativeSpaces: live, openWindows: live)
        precondition(board.missionControlOrder(from: current, on: local) == [3, 8, 2, 6, 9, 5])
        board.useSavedPlacements([])
        board.refresh(nativeSpaces: live, openWindows: live)
        precondition(board.missionControlOrder(from: current, on: local) == current)
        print("Mission Control order checks passed.")
    }
}
