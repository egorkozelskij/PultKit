import AppKit

@main
struct ShortcutSwitching {
    @MainActor static func main() {
        let flags: CGEventFlags = [.maskCommand, .maskShift]
        let one = Shortcut(code: 18, flags: flags.rawValue, label: "⇧⌘1")
        let two = Shortcut(code: 19, flags: flags.rawValue, label: "⇧⌘2")
        let pair = Shortcut(code: one.code, flags: one.flags, label: one.label, second: two.first)
        let bindings = [one, two, pair]
        let start = ContinuousClock.now
        var state = SpaceShortcutSequence()
        func press(_ key: Shortcut, _ ms: Int, hints: Bool = true) -> SpaceShortcutSequence.Action {
            state.receive(code: key.code, flags: flags, at: start.advanced(by: .milliseconds(ms)),
                          bindings: bindings, defersSingle: hints)
        }
        precondition(press(two, 0) == .activate(two))
        precondition(press(one, 10) == .waitForSecond(one.first))
        precondition(state.modifiersChanged(to: .maskCommand, at: start.advanced(by: .milliseconds(50))) == .activate(one))
        precondition(state.takeFallback() == nil)
        precondition(press(one, 100) == .waitForSecond(one.first))
        precondition(press(two, 140) == .activate(pair))
        precondition(press(one, 200) == .waitForSecond(one.first))
        precondition(press(two, 1500) == .activate(pair))
        precondition(press(one, 1600, hints: false) == .activate(one))
        precondition(press(two, 1800, hints: false) == .activate(pair))

        // Resolve a pin whose full-screen Space was recreated, even with another
        // full-screen window belonging to the same application on the other display.
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else {
            fatalError("Run in a Mac login session")
        }
        func tile(_ display: String, _ id: Int) -> Space {
            Space(id: UUID().uuidString, nativeID: id, displayID: display, displayName: display,
                  ordinal: 0, name: "Test", app: app, bundleID: bundle, current: false,
                  windowID: CGWindowID(id), fullscreenTileCount: 1)
        }
        let a = tile("a", 11), b = tile("b", 12)
        let pin = Placement(spaceID: UUID().uuidString, bundleID: bundle, name: "Test",
                            cell: Cell(row: 0, column: 0), shortcut: pair, windowIdentity: b.windowIdentity,
                            kind: .application)
        let board = Board(displayID: "b", layout: DisplayLayout(placements: [pin]),
                          shared: Board(demo: true)) { _ in true }
        let native = [a, b]
        precondition(board.shortcutTarget(for: pin, nativeSpaces: native, recentWindows: [11])?.id == b.id)
        let windowPin = Placement.windowPin(b, at: pin.cell)
        precondition(board.shortcutTarget(for: windowPin, nativeSpaces: native, recentWindows: [11])?.id == b.id)
        print("Shortcut release, fast and held chords, direct mode, and exact window targeting passed.")
    }
}
