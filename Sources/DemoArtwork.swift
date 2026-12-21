import AppKit
import SwiftUI

@MainActor
enum DemoArtwork {
    static func render(to file: URL, arguments: [String]) throws {
        let board = Board(demo: true)
        board.showsInactiveCards = arguments.contains("--show-inactive")
        let previews = SpacePreviews(
            demoImages: arguments.contains("--compact") || arguments.contains(where: { $0.hasPrefix("--module") })
                ? [:] : thumbnailImages(for: board.spaces))
        let window: NSWindow
        if let option = arguments.first(where: { $0.hasPrefix("--module=") }) {
            let kit = Toolkit(demo: true)
            kit.meter.snapshot.volumes = [
                Volume(
                    id: URL(fileURLWithPath: "/"), removable: false, used: 385_000_000_000,
                    size: 1_000_000_000_000, format: "APFS", name: "Macintosh HD")
            ]
            kit.page = Tool.menuPages.first { $0.rawValue == option.dropFirst(9) }
            window = NSWindow(
                contentRect: NSRect(origin: .zero, size: ToolPanel.size), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: arguments.contains("--light") ? .aqua : .darkAqua)
            let host = NSHostingView(rootView: ToolPanel(kit: kit))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.setContentSize(kit.menuSize)
        } else if arguments.contains("--settings") || arguments.contains("--support")
            || arguments.contains("--modules") || arguments.contains("--general")
        {
            let page: SettingsView.Page = arguments.contains("--support") ? .support :
                arguments.contains("--modules") ? .modules : arguments.contains("--general") ? .general : .shortcuts
            window = settingsWindow(board: board, previews: previews, page: page)
            window.appearance = NSAppearance(named: arguments.contains("--light") ? .aqua : .darkAqua)
        } else {
            board.editing = arguments.contains("--editing")
            if arguments.contains("--compact") {
                board.gridZoom = .small
                board.thumbnailsEnabled = false
            } else if arguments.contains("--large") {
                board.gridZoom = .largest
            }
            board.showsDisplayNames = !board.editing && board.gridZoom != .small
            window = boardWindow(board: board, previews: previews)
        }
        guard let view = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: file, options: .atomic)
    }

    private static func settingsWindow(board: Board, previews: SpacePreviews, page: SettingsView.Page) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 430),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = localized("PultKit Settings")
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: SettingsView(
            board: board, previews: previews, selectedPage: page,
            setKeyboard: { _ in }, setLogin: { _ in }, requestControlAccess: {}, requestKeyboardAccess: {},
            updateGestures: {}, updateThumbnails: {}
        ).environment(\.locale, Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")))
        return window
    }

    private static func boardWindow(board: Board, previews: SpacePreviews) -> NSWindow {
        let height: CGFloat = board.gridZoom == .small ? 300 : 660
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1032, height: height + 64),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView:
            BoardView(board: board, previews: previews, choose: { _ in }, close: {}, enableKeyboard: {})
                .frame(width: 960, height: height)
                .background {
                    LinearGradient(colors: [Color(red: 0.19, green: 0.21, blue: 0.25),
                                            Color(red: 0.10, green: 0.11, blue: 0.15)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .clipShape(RoundedRectangle(cornerRadius: 19))
                .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.20)) }
                .shadow(color: .black.opacity(0.52), radius: 25, y: 10)
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .background { backdrop }
                .environment(\.locale, Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en"))
        )
        return window
    }

    private static func thumbnailImages(for spaces: [Space]) -> [String: NSImage] {
        let palette: [Color] = [.blue, .cyan, .yellow, .indigo, .purple, .mint, .green, .pink, .orange]
        return Dictionary(uniqueKeysWithValues: spaces.enumerated().compactMap { index, space in
            let renderer = ImageRenderer(content: thumbnail(index, accent: palette[index % palette.count]))
            guard let image = renderer.cgImage else { return nil }
            return (space.id, NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
        })
    }

    private static func thumbnail(_ index: Int, accent: Color) -> some View {
        // Sample workspaces are drawn from fixed shapes. No windows or desktop pixels are captured.
        Canvas { context, _ in
            func fill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                      _ color: Color, radius: CGFloat = 3) {
                let rect = CGRect(x: x, y: y, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
            }
            fill(0, 0, 256, 160, Color(red: 0.12, green: 0.15, blue: 0.21), radius: 0)
            if index == 0 || index == 4 {
                for band in 0..<6 {
                    let offset = CGFloat(band * 23)
                    fill(-55 + offset, 90 - offset / 3, 206, 116, accent.opacity(0.08 + Double(band) * 0.04), radius: 40)
                }
                for item in 0..<4 {
                    let y = CGFloat(11 + item * 27)
                    fill(224, y, 16, 11, accent.opacity(0.85))
                    fill(220, y + 15, 24, 2, .white.opacity(0.4))
                }
                fill(63, 139, 130, 15, .white.opacity(0.13), radius: 8)
                for item in 0..<10 { fill(CGFloat(70 + item * 12), 142, 8, 8, paletteColor(item, accent)) }
                return
            }
            fill(8, 9, 240, 142, Color(red: 0.19, green: 0.22, blue: 0.28), radius: 6)
            fill(8, 9, 240, 20, .white.opacity(0.08), radius: 6)
            for dot in 0..<3 { fill(CGFloat(15 + dot * 7), 16, 4, 4, [.red, .yellow, .green][dot], radius: 2) }
            fill(75, 15, 112, 6, .white.opacity(0.14))
            switch index {
            case 1, 7, 8:
                for column in 0..<3 {
                    let x = CGFloat(17 + column * 76)
                    fill(x, 41, 69, 51, paletteColor(index + column, accent), radius: 5)
                    fill(x, 98, 54, 4, .white.opacity(0.39))
                    fill(x, 107, 40, 3, .white.opacity(0.18))
                    fill(x, 123, 65, 16, .white.opacity(0.07))
                }
            default:
                fill(14, 34, 58, 110, .black.opacity(0.19), radius: 5)
                for row in 0..<7 {
                    let y = CGFloat(42 + row * 13)
                    fill(21, y, CGFloat(20 + (row * 11) % 25), 3, .white.opacity(0.22))
                    fill(CGFloat(82 + (row % 3) * 9), y,
                         CGFloat(42 + (index * 17 + row * 29) % 83), 4, paletteColor(row, accent))
                }
            }
        }
        .frame(width: 256, height: 160)
    }

    private static func paletteColor(_ index: Int, _ accent: Color) -> Color {
        [accent.opacity(0.73), .white.opacity(0.26), accent.opacity(0.36), .white.opacity(0.16)][index % 4]
    }

    private static var backdrop: some View {
        ZStack {
            Color(red: 0.075, green: 0.095, blue: 0.17)
            RadialGradient(colors: [Color(red: 0.10, green: 0.46, blue: 0.65), .clear],
                           center: .topLeading, startRadius: 22, endRadius: 720)
            RadialGradient(colors: [Color(red: 0.47, green: 0.24, blue: 0.64), .clear],
                           center: .bottomTrailing, startRadius: 20, endRadius: 630)
        }
    }
}

enum DemoTrends {
    static func samples(_ key: Trend) -> [Reading] {
        let now = Date()
        return (0..<40).map { i in
            let t = Double(i)
            let x = sin(t*0.52)*0.12 + cos(t*1.27)*0.10 + sin(t*3.1)*0.06
            let y = cos(t*0.31)*0.09 + sin(t*1.37)*0.07
            var point = Reading(time:now.addingTimeInterval((t-39)*2),value:0)
            switch key {
            case .cpu: point.value = i == 39 ? 0.18 : 0.30+x
            case .gpu: point.value = i == 39 ? 0.36 : 0.44+y*1.6
            case .memory: point.value = i == 39 ? 0.596 : 0.53+t*0.002+x*0.09
            case .battery: point.value = 0.81 + floor((39-t)/15)*0.01
            case .systemPower: point.value = i == 39 ? 14.2 : 15+x*21
            case .network, .storage:
                point.value = (key == .network ? 4.2 : 12.4) * 1e6 * (i == 39 ? 1 : (0.65+x*2.2))
                point.secondary = (key == .network ? 680000 : 860000) * (i == 39 ? 1 : 1.6+y*8)
            }
            return point
        }
    }
}
