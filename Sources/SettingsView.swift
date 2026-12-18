import AppKit
import ServiceManagement
import SwiftUI

enum ProjectLinks {
    static let repository = URL(string: "https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard")!

    static var donations: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SpaceboardSupportURL") as? String,
              let url = URL(string: value), url.scheme == "https",
              let host = url.host, ["app.lava.top", "lava.top"].contains(host),
              url.user == nil, url.password == nil, url.port == nil,
              url.path.count > 1 else { return nil }
        return url
    }
}

struct SettingsView: View {
    private enum Page: CaseIterable {
        case general, shortcuts, trackpad, support

        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .shortcuts: "Shortcuts"
            case .trackpad: "Trackpad"
            case .support: "Support"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            case .trackpad: "rectangle.and.hand.point.up.left"
            case .support: "heart"
            }
        }
    }

    @ObservedObject var board: Board
    @State private var selectedPage: Page? = .general
    @State private var copiedGestureURL: String?
    let setKeyboard: (Bool) -> Void
    let setLogin: (Bool) -> Void
    let requestKeyboardAccess: () -> Void

    private let gestureGuide = URL(string: "https://docs.folivora.ai/docs/trackpad-mouse/magic-mouse-trackpad/")!

    var body: some View {
        HStack(spacing: 0) {
            List(Page.allCases, id: \.self, selection: $selectedPage) { page in
                Label(page.title, systemImage: page.symbol)
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Settings…")
            .frame(width: 194)

            Divider()

            Group {
                switch selectedPage ?? .general {
                case .general: general
                case .shortcuts: shortcuts
                case .trackpad: trackpad
                case .support: SupportView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 660, minHeight: 400)
        .onChange(of: selectedPage) {
            board.cancelBoardShortcutRecording()
            copiedGestureURL = nil
        }
    }

    private var general: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { board.loginStatus == .enabled }, set: { enabled in
                    if enabled && board.loginStatus == .requiresApproval {
                        SMAppService.openSystemSettingsLoginItems()
                    } else {
                        setLogin(enabled)
                    }
                }))
                if board.loginStatus == .requiresApproval {
                    Button("Allow Spaceboard in Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = board.loginError {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Show display names on cards", isOn: $board.showsDisplayNames)
            }
            Section("Permissions") {
                LabeledContent("Control your Mac") {
                    Text(board.authorized ? "Allowed" : "Required")
                        .foregroundStyle(.secondary)
                }
                if !board.authorized {
                    Button("Open Privacy & Security") { board.system.requestAccess() }
                } else if !board.keyboardAvailable {
                    Button("Allow keyboard shortcuts", action: requestKeyboardAccess)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var shortcuts: some View {
        Form {
            Section {
                Toggle("Use ⌘Tab for Spaces", isOn: Binding(get: { board.keyboardEnabled }, set: { enabled in
                    setKeyboard(enabled)
                }))
                Toggle("Use ⌃Tab to switch recent apps", isOn: $board.controlTabEnabled)
                Toggle("Enable per-Space shortcuts", isOn: $board.spaceShortcutsEnabled)
            }
            Section {
                Toggle("Enable the board shortcut", isOn: $board.boardShortcutEnabled)
                LabeledContent("Open board") {
                    HStack(spacing: 8) {
                        Button {
                            board.recordingBoardShortcut = true
                            board.shortcutError = nil
                        } label: {
                            if board.recordingBoardShortcut {
                                Text("Press a shortcut…")
                            } else {
                                Text(board.boardShortcut.label).monospaced()
                            }
                        }
                        .accessibilityLabel("Record the board shortcut")
                        if board.recordingBoardShortcut {
                            Button("Cancel") { board.cancelBoardShortcutRecording() }
                        } else if board.boardShortcut != .defaultBoard {
                            Button("Reset") { board.boardShortcut = .defaultBoard }
                        }
                    }
                }
                if let error = board.shortcutError {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                }
            } footer: {
                Text("To assign a shortcut to a Space, open the board, choose Edit Layout and select a card.")
            }
        }
        .formStyle(.grouped)
    }

    private var trackpad: some View {
        Form {
            Section {
                Toggle("Allow gestures from BetterTouchTool", isOn: $board.gestureEnabled)
            } footer: {
                Text("Assign Open URL in BetterTouchTool to each gesture. If a gesture also triggers a macOS action, turn off that gesture in System Settings.")
            }
            Section {
                gestureLink("Four-finger swipe up", url: "spaceboard://show")
                gestureLink("Four-finger swipe down", url: "spaceboard://hide")
                Link("BetterTouchTool gesture setup", destination: gestureGuide)
            }
        }
        .formStyle(.grouped)
    }

    private func gestureLink(_ title: LocalizedStringKey, url: String) -> some View {
        LabeledContent {
            Button {
                NSPasteboard.general.clearContents()
                copiedGestureURL = NSPasteboard.general.setString(url, forType: .string) ? url : nil
            } label: {
                Text(copiedGestureURL == url ? "Copied" : "Copy URL")
            }
        } label: {
            Text(title)
            Text(verbatim: url).monospaced().textSelection(.enabled)
        }
    }
}

struct SupportView: View {
    var renderingPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Support Spaceboard").font(.title2.weight(.semibold))
                Text("Spaceboard is free and open source. Stars and optional donations help support development.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack(alignment: .top, spacing: 13) {
                Image(systemName: "star").font(.title3).frame(width: 23)
                VStack(alignment: .leading, spacing: 5) {
                    action("Star on GitHub", destination: ProjectLinks.repository)
                    Text("Help more people discover the project.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 13) {
                Image(systemName: "heart.circle").font(.title3).frame(width: 23)
                VStack(alignment: .leading, spacing: 5) {
                    if let url = ProjectLinks.donations {
                        action("Donate on Lava.top", destination: url)
                        Text("Make a voluntary contribution to development.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Lava.top")
                        Text("The donation page hasn’t been set up yet.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    // ImageRenderer cannot render AppKit-backed link controls offscreen.
    @ViewBuilder
    private func action(_ title: LocalizedStringKey, destination: URL) -> some View {
        if renderingPreview {
            Text(title).foregroundStyle(Color.accentColor)
        } else {
            Link(destination: destination) { Text(title) }
        }
    }
}
