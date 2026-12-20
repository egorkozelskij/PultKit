import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Codable, Identifiable, Sendable {
    case board, awake, audio, system, network, storage, battery, displays, clipboard, files,
        shortcuts, automation
    static let favoriteLimit = 6
    static let menuPages = allCases.filter { $0 != .board }
    var id: String { rawValue }
    var name: String {
        switch self {
        case .board: "Spaceboard"
        case .awake: localized("Awake")
        case .audio: localized("Audio")
        case .system: localized("System")
        case .network: localized("Network")
        case .storage: localized("Storage")
        case .battery: localized("Battery")
        case .displays: localized("Displays")
        case .clipboard: localized("Clipboard")
        case .files: localized("Files")
        case .shortcuts: localized("Shortcuts")
        case .automation: localized("Automation")
        }
    }
    var symbol: String {
        switch self {
        case .board: "square.grid.2x2"
        case .awake: "moon.zzz"
        case .audio: "speaker.wave.2"
        case .system: "cpu"
        case .network: "network"
        case .storage: "externaldrive"
        case .battery: "battery.75percent"
        case .displays: "display.2"
        case .clipboard: "clipboard"
        case .files: "tray"
        case .shortcuts: "keyboard"
        case .automation: "bolt"
        }
    }
}

enum ToolAction: String, CaseIterable, Codable, Identifiable {
    case grid, system, network, storage, battery, pastePrevious, toggleAwake, mute, mic, nextOutput,
        paste, shelf, displayProfile, workspace, audioProfile
    var id: String { rawValue }
    var tool: Tool {
        switch self {
        case .grid, .workspace: .board
        case .system: .system
        case .network: .network
        case .storage: .storage
        case .battery: .battery
        case .pastePrevious: .clipboard
        case .toggleAwake: .awake
        case .mute, .mic, .nextOutput, .audioProfile: .audio
        case .paste: .clipboard
        case .shelf: .files
        case .displayProfile: .displays
        }
    }
    var name: String {
        switch self {
        case .grid: localized("Open grid")
        case .system, .network, .storage, .battery: tool.name
        case .pastePrevious: localized("Paste previous")
        case .toggleAwake: localized("Toggle awake for 1 hour")
        case .mute: localized("Toggle sound")
        case .mic: localized("Toggle microphone")
        case .nextOutput: localized("Next output")
        case .paste: localized("Clipboard history")
        case .shelf: localized("File shelf")
        case .displayProfile: localized("Apply display profile")
        case .workspace: localized("Restore workspace")
        case .audioProfile: localized("Apply sound profile")
        }
    }
}

@MainActor
final class Toolkit: NSObject, ObservableObject, NSPopoverDelegate {
    static let shared = Toolkit()
    let demo: Bool
    let defaults: UserDefaults
    let popover = NSPopover()
    let awake = AwakeSession()
    let audio = SoundControl()
    let displays = DisplayControl()
    let clips = ClipStore()
    let shelf = Shelf()
    let meter = Meter()
    let charge = ChargeControl()
    let actions = Commands()
    let profiles = WorkspaceProfiles()
    var openGrid: () -> Void = {}
    var openSettings: () -> Void = {}
    var changed: () -> Void = {}
    weak var button: NSStatusBarButton?
    weak var pasteTarget: NSRunningApplication?
    private var extras: [Tool: NSStatusItem] = [:]
    private var watching = false
    @Published var settingsTool: Tool?
    var menuSize = ToolPanel.size
    private var availableHeight = ToolPanel.size.height
    func configure(_ tool: Tool?) {
        popover.close()
        settingsTool = tool
        openSettings()
    }

    func fitMenu(to contentHeight: CGFloat) {
        let height = min(availableHeight, ceil(contentHeight) + ToolPanel.chromeHeight)
        guard height != menuSize.height else { return }
        menuSize.height = height
        popover.contentViewController?.preferredContentSize = menuSize
        if popover.isShown { popover.contentSize = menuSize }
    }

    @Published var note = ""
    @Published var page: Tool? = .system
    var menuPages: [Tool] { Tool.menuPages.filter(enabled) }

    func initialPage(_ saved: String?) -> Tool? {
        if let saved, let tool = Tool(rawValue: saved), menuPages.contains(tool) { return tool }
        return pinned.first(where: enabled) ?? menuPages.first
    }
    @Published var disabled: Set<Tool> = [] {
        didSet {
            defaults.set(disabled.map(\.rawValue), forKey: "disabledTools")
            if let page, disabled.contains(page) { self.page = nil }
            if let settingsTool, disabled.contains(settingsTool) { self.settingsTool = nil }
            refresh()
            changed()
        }
    }
    @Published var pinned: [Tool] = [.awake, .audio, .system, .network, .storage, .battery] {
        didSet { defaults.set(pinned.map(\.rawValue), forKey: "pinnedTools") }
    }
    @Published var indicators: Set<Tool> = [] {
        didSet {
            defaults.set(indicators.map(\.rawValue), forKey: "statusTools")
            refresh()
        }
    }
    init(demo: Bool = false) {
        self.demo = demo
        defaults = demo ? UserDefaults(suiteName: "PultKit.demo." + UUID().uuidString)! : .standard
        super.init()
        if demo { return }
        disabled = Set((defaults.stringArray(forKey: "disabledTools") ?? []).compactMap(Tool.init))
        if let list = defaults.stringArray(forKey: "pinnedTools") {
            var unique = Set<Tool>()
            pinned = Array(
                list.compactMap(Tool.init).filter { $0 != .board && unique.insert($0).inserted }
                    .prefix(
                        Tool.favoriteLimit))
        }
        indicators = Set((defaults.stringArray(forKey: "statusTools") ?? []).compactMap(Tool.init))
        actions.kit = self
        meter.update = { [weak self] in self?.updateStatus() }
    }
    func togglePin(_ tool: Tool) {
        guard tool != .board else { return }
        if pinned.contains(tool) {
            pinned.removeAll { $0 == tool }
        } else if pinned.count < Tool.favoriteLimit {
            pinned.append(tool)
        }
    }
    func enabled(_ tool: Tool) -> Bool { !disabled.contains(tool) }
    func start(_ button: NSStatusBarButton) {
        self.button = button
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        button.target = self
        button.action = #selector(toggle(_:))
        defaults.register(defaults: ["rememberTool": true])
        audio.preferred = defaults.string(forKey: "preferredAudio") ?? ""
        watching = true
        refresh()
    }
    func refresh() {
        guard watching else { return }
        if !enabled(.awake), awake.active { awake.stop() }
        if !enabled(.displays) { displays.revert() }
        if !enabled(.audio) {
            audio.reset()
        } else {
            audio.watch(popover.isShown && page == .audio)
        }
        clips.monitor(enabled(.clipboard) && defaults.bool(forKey: "clipEnabled"))
        actions.observe(enabled(.automation))
        let wanted = indicators.subtracting(disabled)
        for key in Set(extras.keys).subtracting(wanted) {
            if let item = extras.removeValue(forKey: key) {
                NSStatusBar.system.removeStatusItem(item)
            }
        }
        for key in wanted where extras[key] == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(
                systemSymbolName: key.symbol, accessibilityDescription: key.name)
            item.button?.imagePosition = .imageLeading
            item.button?.toolTip = key.name
            item.button?.target = self
            item.button?.action = #selector(toggle(_:))
            extras[key] = item
        }
        charge.watch(enabled(.battery))
        meter.observe(
            visible: popover.isShown ? page : nil, extras: wanted,
            enabled: Set(Tool.allCases).subtracting(disabled))
        if !enabled(.shortcuts) { actions.cancel() }
    }
    func stop() {
        watching = false
        popover.close()
        charge.watch(false)
        actions.observe(false)
        meter.stop()
        awake.stop()
        clips.monitor(false)
        audio.reset()
        displays.revert()
        actions.cancel()
        for item in extras.values { NSStatusBar.system.removeStatusItem(item) }
        extras.removeAll()
    }
    func updateStatus() {
        for (key, item) in extras { item.button?.title = meter.shortValue(key) }
    }
    @objc func toggle(_ sender: NSStatusBarButton) {
        let extra = extras.first(where: { $0.value.button === sender })?.key
        if extra == .board {
            run(.grid)
            return
        }
        if popover.isShown {
            popover.close()
            if let extra, extra != page { present(extra, at: sender) }
            return
        }
        let preferred = defaults.bool(forKey: "rememberTool") ? "lastTool" : "firstTool"
        present(extra ?? initialPage(defaults.string(forKey: preferred)), at: sender)
    }
    func present(_ next: Tool?, at anchor: NSStatusBarButton? = nil) {
        guard let anchor = anchor ?? button else { return }
        if next == .board {
            run(.grid)
            return
        }
        if next != .shortcuts { actions.cancel() }
        note = ""
        page = next
        if let next { defaults.set(next.rawValue, forKey: "lastTool") }
        if !popover.isShown {
            pasteTarget = NSWorkspace.shared.frontmostApplication
            let host = NSHostingController(rootView: ToolPanel(kit: self))
            // AppKit places a status popover before SwiftUI's first fitting-size pass.
            host.sizingOptions = []
            availableHeight = min(
                ToolPanel.size.height,
                max(240, (anchor.window?.screen?.visibleFrame.height ?? 700) - 32))
            menuSize = ToolPanel.size
            host.preferredContentSize = menuSize
            host.view.setFrameSize(ToolPanel.size)
            popover.contentViewController = host
            host.view.layoutSubtreeIfNeeded()
            popover.contentSize = menuSize
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
        refresh()
    }
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        actions.cancel()
        refresh()
    }
    func paste(_ entries: [ClipStore.Entry]) {
        guard !entries.isEmpty else { return }
        let target = popover.isShown ? pasteTarget : NSWorkspace.shared.frontmostApplication
        guard let target, !target.isTerminated, target.processIdentifier != getpid(),
            AXIsProcessTrusted()
        else {
            note = localized("Paste requires Accessibility access")
            return
        }
        clips.copy(entries)
        let revision = clips.revision
        popover.close()
        target.activate()
        Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(15))
                guard NSPasteboard.general.changeCount == revision, !target.isTerminated else {
                    return
                }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier
                    == target.processIdentifier
                {
                    for down in [true, false] {
                        let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down)
                        event?.flags = [.maskCommand]
                        event?.postToPid(target.processIdentifier)
                    }
                    return
                }
            }
        }
    }
    func run(_ action: ToolAction) {
        guard enabled(action.tool) else {
            note = localized("Module disabled")
            return
        }
        switch action {
        case .system, .network, .storage, .battery: present(action.tool)
        case .pastePrevious:
            if let entry = clips.entries.sorted(by: { $0.date > $1.date }).dropFirst().first {
                paste([entry])
            }
        case .grid:
            popover.close()
            openGrid()
        case .toggleAwake:
            if awake.active {
                awake.stop()
            } else {
                awake.processID = 0
                awake.start(minutes: 60, screen: false)
            }
        case .mute: audio.toggleMute(input: false)
        case .mic: audio.toggleMute(input: true)
        case .nextOutput: audio.nextOutput()
        case .paste: present(.clipboard)
        case .shelf: present(.files)
        case .displayProfile: displays.applyProfile()
        case .workspace: profiles.apply()
        case .audioProfile: audio.applyProfile()
        }
    }
}

extension View {
    func toolGroup(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if !title.isEmpty {
                Text(localized(title)).font(.subheadline.weight(.semibold)).foregroundStyle(
                    .secondary)
            }
            VStack(alignment: .leading, spacing: 10) { self }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(MenuSurface.card, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct ModulesView: View {
    @ObservedObject var kit = Toolkit.shared
    var body: some View {
        if let tool = kit.settingsTool, kit.enabled(tool) {
            VStack(spacing: 0) {
                HStack {
                    Button {
                        kit.settingsTool = nil
                    } label: {
                        Label("Modules", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Label(tool.name, systemImage: tool.symbol).font(.headline)
                }.padding(16)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ModuleOptions(kit: kit, tool: tool)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }.id(tool)
            }
        } else {
            ModuleList()
        }
    }
}

private struct ModuleList: View {
    @ObservedObject var kit = Toolkit.shared
    @AppStorage("rememberTool") var remember = true
    @AppStorage("swipeAction") var swipeAction = ToolAction.grid.rawValue
    @AppStorage("firstTool") var first = ""
    var body: some View {
        Form {
            Section("Menu bar") {
                Picker("Four-finger swipe up", selection: $swipeAction) {
                    ForEach(ToolAction.allCases) {
                        Text($0.name).tag($0.rawValue).disabled(!kit.enabled($0.tool))
                    }
                }.onChange(of: swipeAction) { kit.changed() }
                Toggle("Remember last module", isOn: $remember)
                if !remember, let initial = kit.initialPage(first) {
                    Picker(
                        "Open first",
                        selection: Binding(
                            get: { initial.rawValue }, set: { first = $0 }
                        )
                    ) {
                        ForEach(kit.menuPages) { Text($0.name).tag($0.rawValue) }
                    }
                }
                Text("Choose up to six favorites. The status icon adds a separate menu bar item.")
                    .font(
                        .caption)
            }
            Section("Modules") {
                ForEach(Tool.allCases) { tool in
                    HStack {
                        Label(tool.name, systemImage: tool.symbol)
                        Spacer()
                        if tool.hasOptions {
                            Button {
                                kit.settingsTool = tool
                            } label: {
                                Image(systemName: "slider.horizontal.3").frame(
                                    width: 24, height: 22)
                            }.help("Module settings").accessibilityLabel(
                                tool.name + " · " + localized("Module settings")
                            )
                            .disabled(!kit.enabled(tool))
                        } else {
                            Color.clear.frame(width: 24, height: 22)
                        }
                        if let i = kit.pinned.firstIndex(of: tool), i > 0 {
                            Button {
                                kit.pinned.swapAt(i, i - 1)
                            } label: {
                                Image(systemName: "arrow.up").frame(width: 18)
                            }.help("Move up").accessibilityLabel("Move up")
                        } else {
                            Color.clear.frame(width: 18, height: 1)
                        }
                        if tool != .board {
                            Button {
                                kit.togglePin(tool)
                            } label: {
                                Image(systemName: kit.pinned.contains(tool) ? "star.fill" : "star")
                                    .frame(width: 18)
                            }
                            .disabled(
                                kit.pinned.count >= Tool.favoriteLimit && !kit.pinned.contains(tool)
                            ).help(
                                "Favorite"
                            )
                            .accessibilityLabel(tool.name + " · " + localized("Favorite"))
                            .accessibilityValue(
                                kit.pinned.contains(tool) ? localized("On") : localized("Off"))
                        } else {
                            Color.clear.frame(width: 18, height: 1)
                        }
                        Button {
                            if kit.indicators.contains(tool) {
                                kit.indicators.remove(tool)
                            } else {
                                kit.indicators.insert(tool)
                            }
                        } label: {
                            Image(systemName: "menubar.rectangle").foregroundStyle(
                                kit.indicators.contains(tool)
                                    ? Color.accentColor : .secondary.opacity(0.65))
                        }
                        .help("Menu bar").accessibilityLabel(
                            tool.name + " · " + localized("Menu bar")
                        )
                        .accessibilityValue(
                            kit.indicators.contains(tool) ? localized("On") : localized("Off"))
                        Toggle(
                            tool.name,
                            isOn: Binding(
                                get: { kit.enabled(tool) },
                                set: {
                                    if $0 {
                                        kit.disabled.remove(tool)
                                    } else {
                                        kit.disabled.insert(tool)
                                    }
                                })
                        ).labelsHidden().toggleStyle(.switch)
                    }.buttonStyle(.borderless)
                }
            }
        }.formStyle(.grouped)
    }
}
