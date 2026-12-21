import AppKit

// Two identical display names and independent navigation histories. No live Spaces are changed.
@main
struct DisplayTransfers {
    @MainActor static func main() {
        func space(_ n: Int, _ display: String, current: Bool) -> Space {
            Space(id: "space-\(n)", nativeID: n, displayID: display, displayName: "Monitor",
                  ordinal: n, name: "Space \(n)", app: nil, bundleID: nil, current: current)
        }
        func snapshot(_ a: Int, _ b: Int) -> [Space] {
            (1...4).map { space($0, "a", current: $0 == a) } +
                (5...7).map { space($0, "b", current: $0 == b) }
        }

        var history = DisplaySpaceHistory()
        history.observe(snapshot(2, 6))
        history.observe(snapshot(4, 6))
        let live = snapshot(4, 5)
        history.observe(live)
        history.observe(live)
        precondition(history.replacement(for: live[3], in: live)?.nativeID == 2)
        precondition(history.replacement(for: live[4], in: live)?.nativeID == 6)
        precondition(history.replacement(for: live[1], in: live) == nil)
        let removed = live.filter { $0.nativeID != 2 }
        precondition(history.replacement(for: live[3], in: removed)?.nativeID == 3)
        precondition(history.replacement(for: live[3], in: [live[3]]) == nil)
        history.observe(live.filter { $0.displayID == "b" })
        history.observe(live)
        precondition(history.replacement(for: live[3], in: live)?.nativeID == 3)

        let board = Board(displayID: "a", layout: DisplayLayout(), shared: Board(demo: true)) { _ in true }
        board.refresh(nativeSpaces: live, openWindows: live)
        board.selectDefaultCard()
        let cards = board.matches
        let current = cards.first { $0.space.nativeID == 4 }!
        precondition(board.selected == current.id)
        precondition(board.currentCards(in: cards).count == 1)
        precondition(board.highlightedCell(in: cards, dragging: nil, assigning: nil) == current.cell)
        board.recording = cards[1].id
        precondition(board.highlightedCell(in: cards, dragging: nil, assigning: nil) == cards[1].cell)
        precondition(board.highlightedCell(in: cards, dragging: cards[2].id, assigning: nil) == cards[2].cell)
        let stale = BoardCard(space: space(1, "a", current: true), cell: Cell(row: 8, column: 1), representsWindow: false)
        precondition(board.currentCards(in: [stale, current])["a"]?.cell == current.cell)
        var window = live[3]
        window.windowTarget = AppFocus(app: .current, window: nil, spaceID: window.id)
        let focused = BoardCard(space: window, cell: Cell(row: 8, column: 2), representsWindow: true)
        precondition(board.currentCards(in: [current, focused])["a"]?.cell == focused.cell)
        precondition(board.currentCards(in: [focused, current])["a"]?.cell == focused.cell)
        precondition(history.replacement(for: window, in: live) == nil)
        print("Per-display Space history and exclusive card selection passed.")
    }
}
