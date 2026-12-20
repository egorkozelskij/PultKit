import IOKit.graphics
import SwiftUI
import UniformTypeIdentifiers

struct MonitorMode: Codable, Equatable, Identifiable {
    var uuid: String
    var number: Int32
    var x: Int32
    var y: Int32
    var id: String { uuid }
    static func uuid(_ id: CGDirectDisplayID) -> String {
        guard let s = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
            return "display-\(id)"
        }
        return CFUUIDCreateString(nil, s) as String
    }
    static func current(_ id: CGDirectDisplayID) -> Self? {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        let origin = CGDisplayBounds(id).origin
        return Self(
            uuid: uuid(id), number: mode.ioDisplayModeID, x: Int32(origin.x), y: Int32(origin.y))
    }
}
@MainActor
final class DisplayControl: ObservableObject {
    @Published var pending: [MonitorMode]?
    @Published var message = ""
    @Published var automatic = UserDefaults.standard.bool(forKey: "automaticDisplays") {
        didSet { UserDefaults.standard.set(automatic, forKey: "automaticDisplays") }
    }
    @Published var selected = UserDefaults.standard.string(forKey: "selectedDisplayProfile") ?? "" {
        didSet { UserDefaults.standard.set(selected, forKey: "selectedDisplayProfile") }
    }
    @Published var profiles =
        (try? JSONDecoder().decode(
            [String: [MonitorMode]].self,
            from: UserDefaults.standard.data(forKey: "displayProfiles") ?? Data())) ?? [:]
    private var timeout: Task<Void, Never>?
    var screens: [CGDirectDisplayID] {
        NSScreen.screens.compactMap { $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 }
    }
    var state: [MonitorMode] { screens.compactMap(MonitorMode.current) }
    func save(_ name: String) {
        guard !name.isEmpty, pending == nil else { return }
        profiles[name] = state
        selected = name
        UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: "displayProfiles")
    }
    func modes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).filter {
            $0.isUsableForDesktopGUI()
        }
    }
    func applyProfile() {
        if let profile = profiles[selected] {
            change(profile)
        } else {
            message = localized("Save a profile first")
        }
    }
    func main(_ id: CGDirectDisplayID) {
        guard let primary = MonitorMode.current(id) else { return }
        var layout = state
        for i in layout.indices {
            layout[i].x -= primary.x
            layout[i].y -= primary.y
        }
        change(layout)
    }
    func set(_ id: CGDirectDisplayID, mode: Int32) {
        var layout = state
        guard let i = layout.firstIndex(where: { $0.uuid == MonitorMode.uuid(id) }) else { return }
        layout[i].number = mode
        change(layout)
    }
    func change(_ layout: [MonitorMode]) {
        let old = state
        guard pending == nil, Set(old.map(\.uuid)) == Set(layout.map(\.uuid)), old.count == layout.count
        else {
            message = localized("Display configuration changed")
            return
        }
        guard !layout.allSatisfy(old.contains) else { return }
        guard configure(layout) else {
            message = localized("Unavailable")
            return
        }
        pending = old
        message = ""
        Toolkit.shared.present(.displays)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.revert() }
        }
    }
    func configure(_ layout: [MonitorMode]) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        let ids = screens
        for m in layout {
            guard let id = ids.first(where: { MonitorMode.uuid($0) == m.uuid }),
                let mode = modes(id).first(where: { $0.ioDisplayModeID == m.number }),
                CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success,
                CGConfigureDisplayOrigin(config, id, m.x, m.y) == .success
            else {
                CGCancelDisplayConfiguration(config)
                return false
            }
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }
    func accept() {
        timeout?.cancel()
        timeout = nil
        pending = nil
    }
    func revert() {
        if let old = pending {
            let ids = Set(state.map(\.uuid))
            if !configure(old.filter { ids.contains($0.uuid) }) {
                message = localized("Display configuration changed")
            }
        }
        accept()
    }
    // These functions are optional and absent on some hardware.
    private static let services = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    func brightness(_ id: UInt32) -> Float? {
        guard let handle = Self.services, let ptr = dlsym(handle, "DisplayServicesGetBrightness") else {
            return nil
        }
        var value: Float = 0
        let get = unsafeBitCast(
            ptr, to: (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
        return get(id, &value) == 0 && value.isFinite && (0...1).contains(value) ? value : nil
    }
    func brightness(_ id: UInt32, _ v: Float) {
        guard let handle = Self.services, let ptr = dlsym(handle, "DisplayServicesSetBrightness") else {
            return
        }
        let set = unsafeBitCast(ptr, to: (@convention(c) (UInt32, Float) -> Int32).self)
        if set(id, v) != 0 { message = localized("Unavailable") }
        objectWillChange.send()
    }
}

struct DisplaysView: View {
    @ObservedObject var model: DisplayControl
    var options = false
    @State var name = ""
    var body: some View {
        if model.pending != nil {
            Text("Reverting in 15 seconds").fontWeight(.medium)
            HStack {
                Button("Keep") { model.accept() }.buttonStyle(.borderedProminent)
                Button("Revert") { model.revert() }
            }
        } else {
            ForEach(model.screens, id: \.self) { id in
                VStack(alignment: .leading) {
                    Picker(
                        "Resolution",
                        selection: Binding(
                            get: { CGDisplayCopyDisplayMode(id)?.ioDisplayModeID ?? 0 },
                            set: { model.set(id, mode: $0) })
                    ) {
                        ForEach(model.modes(id), id: \.ioDisplayModeID) { m in
                            Text(
                                "\(m.width) × \(m.height)" + (m.pixelWidth > m.width ? " HiDPI" : "")
                                    + (m.refreshRate > 0 ? " · \(Int(m.refreshRate.rounded())) Hz" : "")
                            ).tag(m.ioDisplayModeID)
                        }
                    }
                    if let b = model.brightness(id) {
                        Slider(value: Binding(get: { b }, set: { model.brightness(id, $0) }), in: 0...1) {
                            Text("Brightness")
                        }
                    }
                    if CGDisplayIsMain(id) == 0 {
                        Button("Make primary") { model.main(id) }
                    } else {
                        Text("Primary display").foregroundStyle(.secondary)
                    }
                }.toolGroup(
                    NSScreen.screens.first { $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == id }?
                        .localizedName ?? "\(id)")
            }
            if options {
                HStack {
                    TextField("Profile name", text: $name).textFieldStyle(.roundedBorder)
                    Button("Save") {
                        model.save(name)
                        name = ""
                    }.disabled(name.isEmpty)
                }
            }
            if !model.profiles.isEmpty {
                Picker("Profile", selection: $model.selected) {
                    ForEach(model.profiles.keys.sorted(), id: \.self) { Text($0) }
                }
                if options { Toggle("Apply on connection", isOn: $model.automatic) }
                Button("Apply") { model.applyProfile() }
            }
            Link(
                "Display settings",
                destination: URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!
            )
        }
        if !model.message.isEmpty { Text(model.message).font(.callout) }
    }
}

struct Workspace: Codable {
    var layouts: [String: DisplayLayout]
    var separate: Bool
    @MainActor var valid: Bool {
        !layouts.isEmpty && layouts.count <= 64
            && (separate ? layouts["shared"] == nil : layouts.count == 1 && layouts["shared"] != nil)
            && layouts.values.allSatisfy {
                Board.validPlacements($0.placements) && Self.validBindings($0.placements)
                    && GridZoom(rawValue: $0.zoom) != nil
            }
    }
    private static func validBindings(_ placements: [Placement]) -> Bool {
        var seen: [Shortcut] = []
        for key in placements.compactMap(\.shortcut) {
            guard !seen.contains(where: { $0.matches(key) }),
                [key.first, key.second].compactMap({ $0 }).allSatisfy({ stroke in
                    let flags = CGEventFlags(rawValue: stroke.flags)
                    return stroke.code < 128 && stroke.label.count < 48
                        && flags.intersection(Shortcut.mask) == flags
                        && Shortcut.recorded(code: stroke.code, flags: flags, characters: stroke.label)?
                            .isCommandTab == false
                })
            else { return false }
            seen.append(key)
        }
        return true
    }
    var apps: Set<String> { Set(layouts.values.flatMap { $0.placements.compactMap(\.bundleID) }) }
}
@MainActor
final class WorkspaceProfiles: ObservableObject {
    var capture: (() -> Workspace)?
    var restore: ((Workspace) -> Bool)?
    @Published var names =
        (try? JSONDecoder().decode(
            [String: Workspace].self, from: UserDefaults.standard.data(forKey: "workspaces") ?? Data()))
        ?? [:]
    @Published var selected = UserDefaults.standard.string(forKey: "activeProfile") ?? "" {
        didSet { UserDefaults.standard.set(selected, forKey: "activeProfile") }
    }
    @Published var message = ""
    @Published var pending: Workspace?
    @Published var groups =
        UserDefaults.standard.dictionary(forKey: "appGroups") as? [String: [String]] ?? [:]
    {
        didSet { UserDefaults.standard.set(groups, forKey: "appGroups") }
    }
    var apps: [String] { Array(capture?().apps ?? []).sorted() }
    func save(_ name: String, _ imported: Workspace? = nil) {
        guard let value = imported ?? capture?(), value.valid, !name.isEmpty else {
            message = localized("Invalid profile")
            return
        }
        names[name] = value
        selected = name
        UserDefaults.standard.set(try? JSONEncoder().encode(names), forKey: "workspaces")
        pending = nil
        message = localized("Saved")
    }
    func apply(launch: Bool = false) {
        guard let value = names[selected], value.valid, restore?(value) == true else {
            message = localized("Invalid profile")
            return
        }
        message = localized("Applied")
        if launch { for id in value.apps { self.launch(id) } }
    }
    func launch(_ bundle: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            message = localized("Unavailable")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
    }
    func exchange(_ importing: Bool) {
        do {
            if importing {
                let p = NSOpenPanel()
                p.allowedContentTypes = [.json]
                guard p.runModal() == .OK, let url = p.url else { return }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= 4_000_000 else { throw CocoaError(.fileReadTooLarge) }
                let draft = try JSONDecoder().decode(Workspace.self, from: data)
                guard draft.valid else { throw CocoaError(.fileReadCorruptFile) }
                pending = draft
            } else {
                guard let value = names[selected] else { return }
                let p = NSSavePanel()
                p.allowedContentTypes = [.json]
                p.nameFieldStringValue = "PultKit.json"
                if p.runModal() == .OK, let url = p.url {
                    try JSONEncoder().encode(value).write(to: url, options: .atomic)
                }
            }
        } catch { message = error.localizedDescription }
    }
}
struct ProfileView: View {
    @ObservedObject var model: WorkspaceProfiles
    @State var name = ""
    @State var group = ""
    @State var chosen: Set<String> = []
    @AppStorage("launchWorkspaceApps") var launchApps = false
    @AppStorage("restoreWorkspace") var auto = false
    var body: some View {
        VStack(alignment: .leading) {
            if let draft = model.pending {
                Text(draft.apps.sorted().joined(separator: ", ")).font(.caption)
                Button("Cancel") { model.pending = nil }
            }
            HStack {
                TextField("Profile name", text: $name).textFieldStyle(.roundedBorder)
                Button("Save") {
                    model.save(name, model.pending)
                    name = ""
                }.disabled(name.isEmpty || model.names[name] != nil)
            }
            if !model.names.isEmpty {
                Picker("Profile", selection: $model.selected) {
                    ForEach(model.names.keys.sorted(), id: \.self) { Text($0) }
                }
                Toggle("Restore at login", isOn: $auto)
                if auto { Toggle("Launch pinned apps", isOn: $launchApps) }
                HStack {
                    Button("Apply") { model.apply() }
                    Button("Launch apps") {
                        for app in model.names[model.selected]?.apps ?? [] { model.launch(app) }
                    }
                }
            }
            HStack {
                Button("Import…") { model.exchange(true) }
                Button("Export…") { model.exchange(false) }.disabled(model.names[model.selected] == nil)
            }
            if !model.message.isEmpty { Text(model.message).font(.caption) }
        }.toolGroup("Workspaces")
        DisclosureGroup("App groups") {
            ForEach(model.groups.keys.sorted(), id: \.self) { key in
                HStack {
                    Button(key) { for app in model.groups[key] ?? [] { model.launch(app) } }
                    Spacer()
                    Button("Remove") { model.groups[key] = nil }
                }
            }
            TextField("Group name", text: $group)
            ForEach(model.apps, id: \.self) { id in
                Toggle(
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension()
                        .lastPathComponent ?? id,
                    isOn: Binding(
                        get: { chosen.contains(id) },
                        set: { if $0 { chosen.insert(id) } else { chosen.remove(id) } }))
            }
            Button("Save") {
                model.groups[group] = chosen.sorted()
                chosen = []
                group = ""
            }.disabled(group.isEmpty || chosen.isEmpty || model.groups[group] != nil)
        }
    }
}
