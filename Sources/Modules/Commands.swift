import SwiftUI

enum Trigger: String, CaseIterable, Codable {
    case display, launch, power, unplug, time
    var name: String {
        switch self {
        case .display: localized("Display connected")
        case .launch: localized("App launched")
        case .power: localized("Power connected")
        case .unplug: localized("On battery")
        case .time: localized("Time")
        }
    }
}
struct Rule: Codable, Identifiable {
    var id = UUID()
    var trigger: Trigger = .display
    var match = ""
    var actions: [ToolAction] = []
    var enabled = true
    var restore = false
    var onlyAC = false
    var valid: Bool {
        if actions.isEmpty || actions.contains(.pastePrevious) { return false }
        switch trigger {
        case .time: return match.wholeMatch(of: /([01]\d|2[0-3]):[0-5]\d/) != nil
        case .launch: return !match.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .unplug: return !onlyAC
        default: return true
        }
    }
    func accepts(_ event: Trigger, _ detail: String, ac: Bool) -> Bool {
        guard enabled, valid, trigger == event, !onlyAC || ac else { return false }
        if trigger == .launch || trigger == .time {
            return !match.isEmpty && detail.caseInsensitiveCompare(match) == .orderedSame
        }
        return match.isEmpty || detail.localizedCaseInsensitiveContains(match)
    }
}
@MainActor
final class Commands: ObservableObject {
    weak var kit: Toolkit?
    var conflicts: ((Shortcut) -> Bool)?
    @Published var bindings: [ToolAction: Shortcut] = [:] {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(bindings), forKey: "toolBindings")
        }
    }
    @Published var rules: [Rule] = [] {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: "toolRules")
            observe(kit?.enabled(.automation) == true)
        }
    }
    @Published var recording: ToolAction?
    @Published var log: [String] = []
    @Published var error = ""
    @Published var draft: Shortcut?
    @Published var excluded = UserDefaults.standard.string(forKey: "keyExclusions") ?? "" {
        didSet { UserDefaults.standard.set(excluded, forKey: "keyExclusions") }
    }
    var timeout: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var observed: Set<Trigger>?
    private var lastTime = ""
    private var lastAC = true
    private var lastFire: [UUID: Date] = [:]
    @Published private var undo: [pid_t: () -> Void] = [:]
    init() {
        let d = UserDefaults.standard
        bindings =
            (try? JSONDecoder().decode(
                [ToolAction: Shortcut].self, from: d.data(forKey: "toolBindings") ?? Data())) ?? [:]
        rules =
            (try? JSONDecoder().decode([Rule].self, from: d.data(forKey: "toolRules") ?? Data())) ?? []
    }
    var gesture: ToolAction {
        guard let value = UserDefaults.standard.string(forKey: "swipeAction"),
            let action = ToolAction(rawValue: value),
            kit?.enabled(action.tool) == true, kit?.enabled(.shortcuts) == true
        else { return .grid }
        return action
    }
    var skips: Bool {
        guard !excluded.isEmpty, let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        else { return false }
        return excluded.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == id }
    }
    var active: [ToolAction: Shortcut] {
        guard !bindings.isEmpty, let kit, kit.enabled(.shortcuts) else { return [:] }
        return bindings.filter { kit.enabled($0.key.tool) }
    }
    func cancel() {
        timeout?.cancel()
        draft = nil
        recording = nil
    }
    func record(_ event: CGEvent, code: UInt16) {
        guard let action = recording else { return }
        if code == 53 {
            cancel()
            return
        }
        let chars = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
        guard let key = Shortcut.recorded(code: code, flags: event.flags, characters: chars),
            !key.isCommandTab
        else {
            error = localized("Include ⌘, ⌥ or ⌃ in the shortcut.")
            return
        }
        if let first = draft {
            finish(
                action,
                Shortcut(code: first.code, flags: first.flags, label: first.label, second: key.first))
        } else {
            draft = key
            timeout = Task { [weak self] in
                try? await Task.sleep(for: Shortcut.sequenceTimeout)
                if !Task.isCancelled { self?.finish(action, key) }
            }
        }
    }
    func finish(_ action: ToolAction, _ key: Shortcut) {
        defer { cancel() }
        guard conflicts?(key) != true,
            !bindings.contains(where: { $0.key != action && $0.value.matches(key) })
        else {
            error = localized("This shortcut is already in use in PultKit.")
            return
        }
        bindings[action] = key
        error = ""
    }
    func exchange(_ importing: Bool) {
        do {
            if importing {
                let p = NSOpenPanel()
                p.allowedContentTypes = [.json]
                guard p.runModal() == .OK, let url = p.url else { return }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count < 64000 else { throw CocoaError(.fileReadTooLarge) }
                let list = try JSONDecoder().decode([ToolAction: Shortcut].self, from: data)
                var known: [Shortcut] = []
                for key in list.values {
                    let strokes = [key.first, key.second].compactMap { $0 }
                    guard !key.isCommandTab, conflicts?(key) != true,
                        !known.contains(where: { $0.matches(key) }),
                        strokes.allSatisfy({
                            Shortcut.recorded(
                                code: $0.code, flags: .init(rawValue: $0.flags), characters: $0.label) != nil
                        })
                    else { throw CocoaError(.fileReadCorruptFile) }
                    known.append(key)
                }
                bindings = list
            } else {
                let p = NSSavePanel()
                p.nameFieldStringValue = "PultKit-shortcuts.json"
                if p.runModal() == .OK, let url = p.url {
                    try JSONEncoder().encode(bindings).write(to: url, options: .atomic)
                }
            }
        } catch { self.error = error.localizedDescription }
    }
    func undoAll() {
        let actions = Array(undo.values)
        undo.removeAll()
        for restore in actions { restore() }
    }
    var canUndo: Bool { !undo.isEmpty }
    func observe(_ on: Bool) {
        lastFire = lastFire.filter { key, _ in rules.contains { $0.id == key } }
        var events = Set(rules.filter(\.enabled).map(\.trigger))
        if !undo.isEmpty { events.insert(.launch) }
        if on && observed == events { return }
        observed = on ? events : nil
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers = []
        timer?.invalidate()
        timer = nil
        if !on {
            undoAll()
            return
        }
        if events.contains(.launch) || !undo.isEmpty {
            for event in [
                NSWorkspace.didLaunchApplicationNotification,
                NSWorkspace.didTerminateApplicationNotification,
            ] {
                observers.append(
                    center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                        guard
                            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                        else { return }
                        let pid = app.processIdentifier
                        MainActor.assumeIsolated {
                            if event == NSWorkspace.didTerminateApplicationNotification {
                                self?.undo.removeValue(forKey: pid)?()
                            } else {
                                self?.fire(.launch, app.bundleIdentifier ?? "", pid: pid)
                            }
                        }
                    })
            }
        }
        if !events.isDisjoint(with: [.time, .power, .unplug]) {
            lastAC = PowerState.read().ac
            timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer?.tolerance = 1
        }
    }
    func tick() {
        let ac = PowerState.read().ac
        if ac != lastAC {
            lastAC = ac
            fire(ac ? .power : .unplug, "")
        }
        let d = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let value = String(format: "%02d:%02d", d.hour ?? 0, d.minute ?? 0)
        if lastTime != value {
            lastTime = value
            fire(.time, value)
        }
    }
    func fire(_ trigger: Trigger, _ value: String, pid: pid_t? = nil) {
        guard let kit, kit.enabled(.automation), !rules.isEmpty else { return }
        guard rules.contains(where: { $0.enabled && $0.trigger == trigger }) else { return }
        let ac = PowerState.read().ac
        var performed = Set<ToolAction>()
        for rule in rules where rule.accepts(trigger, value, ac: ac) {
            guard Date().timeIntervalSince(lastFire[rule.id] ?? .distantPast) > 5 else { continue }
            lastFire[rule.id] = Date()
            let audio = kit.audio
            let awake = kit.awake
            let rollback = rule.restore && pid != nil
            let sound = rollback && kit.enabled(.audio) && rule.actions.contains(.audioProfile)
            if sound { audio.refresh() }
            let before = sound ? audio.snapshot() : []
            let wasAwake = awake.active
            for action in rule.actions where performed.insert(action).inserted {
                if action == .toggleAwake && wasAwake { continue }
                let allowed = kit.enabled(action.tool) && action != .pastePrevious
                if allowed { kit.run(action) }
                log.insert(
                    Date().formatted(date: .omitted, time: .shortened) + " · " + trigger.name + " → "
                        + action.name + (allowed ? "" : " · " + localized("Module disabled")), at: 0)
                log = Array(log.prefix(30))
            }
            if rollback, let pid {
                let revision = audio.revision
                let after = sound ? audio.snapshot() : []
                let session = awake.sessionID
                let prior = undo[pid]
                undo[pid] = { [weak audio, weak awake] in
                    if sound, let audio, revision == audio.revision, after == audio.snapshot() {
                        audio.applyProfile(before)
                    }
                    if !wasAwake, rule.actions.contains(.toggleAwake), awake?.sessionID == session {
                        awake?.stop()
                    }
                    prior?()
                }
            }
        }
    }
}

struct CommandsView: View {
    @ObservedObject var model: Commands
    let automation: Bool
    @State var rule = Rule()
    var body: some View {
        if automation {
            VStack(alignment: .leading) {
                Picker("When", selection: $rule.trigger) {
                    ForEach(Trigger.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .onChange(of: rule.trigger) {
                    rule.match = ""
                    rule.restore = false
                    rule.onlyAC = false
                }
                if [.time, .display, .launch].contains(rule.trigger) {
                    TextField(
                        rule.trigger == .time
                            ? "HH:mm" : rule.trigger == .launch ? "Bundle ID" : "Display name", text: $rule.match
                    ).textFieldStyle(.roundedBorder)
                }
                if rule.trigger != .unplug { Toggle("Only on AC", isOn: $rule.onlyAC) }
                if rule.trigger == .launch {
                    Toggle("Restore sound profile and sleep on quit", isOn: $rule.restore)
                }
                Menu("Add action") {
                    ForEach(ToolAction.allCases.filter { $0 != .pastePrevious && !rule.actions.contains($0) }) {
                        action in Button(action.name) { rule.actions.append(action) }
                    }
                }
                Text(rule.actions.map(\.name).joined(separator: " → ")).font(.caption)
                HStack {
                    Button("Save") {
                        model.rules.append(rule)
                        rule = Rule()
                    }.disabled(
                        !rule.valid)
                    Button("Clear") { rule = Rule() }
                }
            }.toolGroup("New rule")
            ForEach(model.rules) { item in
                HStack {
                    Toggle(
                        item.trigger.name + " " + item.match + " → "
                            + item.actions.map(\.name).joined(separator: ", "),
                        isOn: Binding(
                            get: { item.enabled },
                            set: { v in
                                if let i = model.rules.firstIndex(where: { $0.id == item.id }) {
                                    model.rules[i].enabled = v
                                }
                            }))
                    Spacer()
                    Button {
                        model.rules.removeAll { $0.id == item.id }
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
            if model.canUndo { Button("Restore temporary changes") { model.undoAll() } }
            Text(model.log.prefix(6).joined(separator: "\n")).font(.caption)
        } else {
            ForEach(ToolAction.allCases) { action in
                HStack {
                    Text(action.name)
                    Spacer()
                    Button(
                        model.recording == action
                            ? model.draft?.label ?? "…" : model.bindings[action]?.displayLabel ?? "＋"
                    ) {
                        model.cancel()
                        model.recording = action
                    }
                    if model.bindings[action] != nil {
                        Button {
                            model.bindings[action] = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                    }
                }
            }
            Text(model.error).font(.caption)
            TextField("Excluded bundle IDs", text: $model.excluded).textFieldStyle(.roundedBorder)
            HStack {
                Button("Import…") { model.exchange(true) }
                Button("Export…") { model.exchange(false) }
            }
        }
    }
}
