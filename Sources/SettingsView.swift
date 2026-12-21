import AppKit
import ServiceManagement
import SwiftUI

enum ProjectLinks {
    static let repository = URL(string: "https://github.com/egorkozelskij/PultKit")!

    static var donations: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "PultKitSupportURL") as? String,
              let url = URL(string: value), url.scheme == "https",
              let host = url.host, ["app.lava.top", "lava.top"].contains(host),
              url.user == nil, url.password == nil, url.port == nil,
              url.path.count > 1 else { return nil }
        return url
    }
}

struct SettingsView: View {
    enum Page: CaseIterable {
        case general, modules, shortcuts, trackpad, support

        var title: LocalizedStringKey {
            switch self {
            case .modules: "Modules"
            case .general: "General"
            case .shortcuts: "Shortcuts"
            case .trackpad: "Trackpad"
            case .support: "Support"
            }
        }

        var symbol: String {
            switch self {
            case .modules: "square.grid.2x2"
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            case .trackpad: "rectangle.and.hand.point.up.left"
            case .support: "heart"
            }
        }
    }

    @ObservedObject var board: Board
    @ObservedObject var previews: SpacePreviews
    @State var selectedPage: Page? = .general
    let setKeyboard: (Bool) -> Void
    let setLogin: (Bool) -> Void
    let requestControlAccess: () -> Void
    let requestKeyboardAccess: () -> Void
    let updateGestures: () -> Void
    let updateThumbnails: () -> Void
    var updateDisplayLayout: () -> Void = {}
    var updateMissionControlSync: () -> Void = {}

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { page in
                    let selected = selectedPage == page
                    Button { Toolkit.shared.settingsTool = nil; selectedPage = page } label: {
                        Label(page.title, systemImage: page.symbol)
                            .foregroundStyle(selected ? Color.accentColor : .primary)
                            .fontWeight(selected ? .semibold : .regular)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .padding(.horizontal, 10)
                            .background(selected ? Color.accentColor.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 194)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings…")

            Divider()

            Group {
                switch selectedPage ?? .general {
                case .modules: ModulesView()
                case .general: general
                case .shortcuts: shortcuts
                case .trackpad: trackpad
                case .support: SupportView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 660, minHeight: 400)
        .onReceive(Toolkit.shared.$settingsTool) { tool in
            if tool != nil { selectedPage = .modules }
        }
        .onChange(of: selectedPage) {
            board.cancelBoardShortcutRecording()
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
                    Button("Allow PultKit in Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = board.loginError {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Show display names on cards", isOn: $board.showsDisplayNames)
                Toggle("Show inactive cards", isOn: $board.showsInactiveCards)
                Toggle("Use a separate grid on each display", isOn: $board.separateDisplays)
                    .onChange(of: board.separateDisplays) { updateDisplayLayout() }
                Toggle("Expand the board to fill the display", isOn: $board.fillsDisplay)
                Toggle("Blur the background behind the board", isOn: $board.blurBackground)
                Toggle("Show Space thumbnails", isOn: $board.thumbnailsEnabled)
                    .onChange(of: board.thumbnailsEnabled) { updateThumbnails() }
                if board.thumbnailsEnabled && !previews.authorized {
                    Button("Allow screen recording for thumbnails") { previews.requestPermission() }
                }
            }
            Section {
                Toggle("Sync grid order with Mission Control", isOn: $board.syncMissionControlOrder)
                    .onChange(of: board.syncMissionControlOrder) { updateMissionControlSync() }
            } footer: {
                if let status = board.missionControlOrderStatus, board.syncMissionControlOrder {
                    Text(status)
                } else {
                    Text("Pinned Spaces come first, left to right and row by row on each display. Other Spaces follow in their existing order.")
                }
            }
            Section("Permissions") {
                LabeledContent("Control your Mac") {
                    Text(board.authorized ? "Allowed" : "Required")
                        .foregroundStyle(.secondary)
                }
                if !board.authorized {
                    Button("Open Privacy & Security", action: requestControlAccess)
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
                Toggle("Show shortcut hints while holding modifiers", isOn: $board.shortcutHintsEnabled)
                    .disabled(!board.spaceShortcutsEnabled)
            } footer: {
                Text("Starting modifiers come from your saved Space shortcuts.")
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
                Toggle("Use four-finger trackpad swipes", isOn: $board.gestureEnabled)
                    .onChange(of: board.gestureEnabled) { updateGestures() }
                if board.gestureEnabled && !board.trackpadAvailable {
                    Text("No supported trackpad was detected.").foregroundStyle(.secondary)
                }
            } footer: {
                Text("Swipe up with four fingers to open the board and down to close it. If macOS also handles a gesture, turn it off in Trackpad settings.")
            }
            Section {
                LabeledContent("Four-finger swipe up", value: String(localized: "Open board"))
                LabeledContent("Four-finger swipe down", value: String(localized: "Close"))
            }
        }
        .formStyle(.grouped)
    }

}

struct SupportView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Support PultKit").font(.title2.weight(.semibold))
                Text("PultKit is free and open source. Stars and optional donations help support development.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack(alignment: .top, spacing: 13) {
                Image(systemName: "star").font(.title3).frame(width: 23)
                VStack(alignment: .leading, spacing: 5) {
                    Link("Star on GitHub", destination: ProjectLinks.repository)
                    Text("Help more people discover the project.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 13) {
                Image(systemName: "heart.circle").font(.title3).frame(width: 23)
                VStack(alignment: .leading, spacing: 5) {
                    if let url = ProjectLinks.donations {
                        Link("Donate on Lava.top", destination: url)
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
}
