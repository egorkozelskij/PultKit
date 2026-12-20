import AppKit

// Run from the repository root in a logged-in macOS session:
// xcrun swiftc -swift-version 6 -D PULTKIT_TEST -target "$(uname -m)-apple-macos15.0" \
//   Sources/*.swift Sources/Modules/*.swift Tools/MenuPlacement.swift -o build/MenuPlacement
// build/MenuPlacement
@main @MainActor
struct MenuPlacement {
    static func main() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(status) }
        guard let button = status.button else { fatalError("Missing menu bar button") }
        button.image = NSImage(systemSymbolName: "ruler", accessibilityDescription: "PultKit layout preview")
        let kit = Toolkit(demo: true)
        kit.button = button
        kit.popover.delegate = kit
        kit.popover.animates = false
        kit.popover.behavior = .transient
        precondition(!kit.menuPages.contains(.board) && !kit.pinned.contains(.board))
        precondition(kit.initialPage("board") == .awake && kit.initialPage("network") == .network)
        var gridOpened = false
        kit.openGrid = { gridOpened = true }
        kit.present(.board)
        precondition(gridOpened && !kit.popover.isShown)
        try? await Task.sleep(for: .milliseconds(300))
        guard let anchor = button.window, let screen = anchor.screen else {
            fatalError("Missing menu bar window")
        }

        let pages: [Tool?] = [.network, .awake, .system, .clipboard, nil, .audio, .storage, .battery]
        for page in pages {
            kit.present(page, at: button)
            defer { kit.popover.close() }
            let initial = check(kit, anchor: anchor, screen: screen)
            try? await Task.sleep(for: .milliseconds(150))
            let settled = check(kit, anchor: anchor, screen: screen)
            precondition(abs(initial - settled) <= 1, "Menu shifted after presentation")
            print(page?.rawValue ?? "more", "initial / settled gap in points", initial, settled)
        }
        // Changing tabs in an open popover must preserve its top anchor as well.
        for page in pages {
            kit.present(page, at: button)
            try? await Task.sleep(for: .milliseconds(130))
            _ = check(kit, anchor: anchor, screen: screen)
        }
        kit.popover.close()
    }

    static func check(_ kit: Toolkit, anchor: NSWindow, screen: NSScreen) -> CGFloat {
        guard let view = kit.popover.contentViewController?.view, let window = view.window else {
            fatalError("Missing popover")
        }
        let content = window.convertToScreen(view.convert(view.bounds, to: nil))
        let gap = anchor.frame.minY - content.maxY
        precondition(content.size == kit.menuSize && screen.frame.contains(content))
        precondition((0...24).contains(gap), "Menu must sit directly below the menu bar")
        return gap
    }
}
