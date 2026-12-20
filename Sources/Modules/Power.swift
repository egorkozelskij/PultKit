import IOKit.ps
import IOKit.pwr_mgt
import SwiftUI
import UserNotifications

enum LocalCommand {
    // Only use with fixed executable paths and separate arguments. Never interpolate user input in a shell.
    static func run(_ path: String, _ arguments: [String], timeout: Double = 10) async throws
        -> String
    {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let deadline = DispatchWorkItem { [weak process] in
                guard let process, process.isRunning else { return }
                process.terminate()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
            defer { deadline.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}

struct PowerState: Equatable, Sendable {
    var ac = true
    var percent: Int?
    var charging = false
    var minutes: Int?
    static func read() -> Self {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return Self() }
        for item in list {
            guard
                let p = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                p[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let ac = p[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return Self(
                ac: ac, percent: p[kIOPSCurrentCapacityKey] as? Int,
                charging: p[kIOPSIsChargingKey] as? Bool ?? false,
                minutes: p[ac ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int)
        }
        return Self()
    }
}

func notifyUser(_ message: String) {
    guard Bundle.main.bundleIdentifier != nil else { return }
    let content = UNMutableNotificationContent()
    content.title = "PultKit"
    content.body = message
    UNUserNotificationCenter.current().add(
        .init(identifier: UUID().uuidString, content: content, trigger: nil))
}

@MainActor
final class AwakeSession: ObservableObject {
    @Published var active = false
    @Published var end: Date?
    @Published var message = ""
    @Published var closed = false
    @Published var stopAt = UserDefaults.standard.object(forKey: "awakeStopAt") as? Int ?? 20 {
        didSet { UserDefaults.standard.set(stopAt, forKey: "awakeStopAt") }
    }
    @Published var unplug = UserDefaults.standard.bool(forKey: "awakeUnplug") {
        didSet { UserDefaults.standard.set(unplug, forKey: "awakeUnplug") }
    }
    @Published var processID: Int32 = 0
    private var assertion: IOPMAssertionID = 0
    private var monitor: Task<Void, Never>?
    private var sentinel: Process?
    private var token = UUID()
    var sessionID: UUID { token }
    private var deadline: ContinuousClock.Instant?
    static func shouldStop(_ state: PowerState, unplug: Bool, limit: Int) -> Bool {
        !state.ac && (unplug || (state.percent.map { $0 <= limit } ?? false))
    }
    func start(minutes: Int, screen: Bool) {
        guard (0...10080).contains(minutes) else { return }
        stop()
        message = ""
        let kind =
            screen
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        guard
            IOPMAssertionCreateWithName(
                kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "PultKit Awake" as CFString, &assertion) == kIOReturnSuccess
        else {
            message = localized("Unavailable")
            return
        }
        active = true
        if minutes > 0 {
            deadline = .now.advanced(by: .seconds(minutes * 60))
            end = Date().addingTimeInterval(Double(minutes * 60))
        }
        let pid = processID
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if Self.shouldStop(.read(), unplug: self.unplug || self.closed, limit: self.stopAt)
                    || (pid > 0 && kill(pid, 0) != 0 && errno == ESRCH)
                    || (self.deadline.map { $0 <= .now } ?? false)
                    || (self.closed
                        && ProcessInfo.processInfo.thermalState.rawValue
                            >= ProcessInfo.ThermalState.serious.rawValue)
                {
                    self.stop()
                    notifyUser(localized("Awake session ended"))
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // Only a bounded, explicit AC session. The elevated watchdog owns cleanup even if the UI exits.
    static func sleepDisabled(_ report: String) -> Bool? {
        guard let match = report.firstMatch(of: /SleepDisabled\s+([01])/) else { return nil }
        return match.1 == "1"
    }
    func closedSession() async {
        let power = PowerState.read()
        guard power.ac, power.percent != nil, !active,
            ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        else {
            message = localized("Connect power first")
            return
        }
        guard let initial = try? await LocalCommand.run("/usr/bin/pmset", ["-g"]),
            Self.sleepDisabled(initial) == false, !active
        else {
            message = localized("Closed-lid session unavailable")
            return
        }
        processID = 0
        let guardProcess = Process()
        guardProcess.executableURL = URL(fileURLWithPath: "/bin/sleep")
        guardProcess.arguments = ["1800"]
        do { try guardProcess.run() } catch {
            message = error.localizedDescription
            return
        }
        start(minutes: 30, screen: false)
        guard active else {
            guardProcess.terminate()
            return
        }
        sentinel = guardProcess
        let current = token
        closed = true
        message = localized("Waiting for authorization")
        let script = """
            set -eu
            PATH=/usr/bin:/bin:/usr/sbin:/sbin
            export PATH
            alive() {
              kill -0 \(getpid()) && kill -0 \(guardProcess.processIdentifier) && pmset -g batt | head -1 | grep -q 'AC Power'
            }
            alive || exit 1
            pmset -g | grep -Eq '^[[:space:]]*SleepDisabled[[:space:]]+0$' || exit 1
            trap 'pmset -a disablesleep 0 || pmset -a disablesleep 0' EXIT
            trap 'exit 1' HUP TERM INT
            pmset -a disablesleep 1
            pmset -g | grep -Eq '^[[:space:]]*SleepDisabled[[:space:]]+1$' || exit 2
            n=900
            while alive && [ $n -gt 0 ]; do sleep 2; n=$((n-1)); done
            """
        Task { [weak self] in
            for _ in 0..<45 {
                try? await Task.sleep(for: .seconds(1))
                guard self?.token == current else { return }
                if let state = try? await LocalCommand.run("/usr/bin/pmset", ["-g"]),
                    state.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
                {
                    self?.message = localized("Sleep disabled · keep on a ventilated desk")
                    return
                }
            }
        }
        do {
            _ = try await LocalCommand.run(
                "/usr/bin/osascript",
                [
                    "-e",
                    "with timeout of 1900 seconds\ndo shell script \"" + script
                        + "\" with administrator privileges\nend timeout",
                ], timeout: 1900)
        } catch {
            if token == current {
                stop()
                message = localized("Closed-lid session unavailable")
            }
        }
        if token == current { stop() }
        if !closed {
            let state = try? await LocalCommand.run("/usr/bin/pmset", ["-g"])
            if !closed && Self.sleepDisabled(state ?? "") != false {
                message = localized("Check sleep settings. Automatic recovery was not confirmed.")
                notifyUser(message)
            }
        }
    }
    func stop() {
        token = UUID()
        monitor?.cancel()
        monitor = nil
        if sentinel?.isRunning == true { sentinel?.terminate() }
        sentinel = nil
        if active { IOPMAssertionRelease(assertion) }
        active = false
        if closed { message = "" }
        closed = false
        end = nil
        deadline = nil
    }
}

struct AwakeView: View {
    @ObservedObject var model: AwakeSession
    var options = false
    @State private var duration = 60
    @State private var screen = false
    @State private var pid = ""
    @State private var warning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.active {
                if let end = model.end {
                    Text(end, style: .timer).font(.largeTitle.monospacedDigit())
                } else {
                    Text("Until stopped")
                }
                Button("End session") { model.stop() }
            } else {
                LabeledContent("Duration") {
                    Picker("Duration", selection: $duration) {
                        Text("Until stopped").tag(0)
                        ForEach(
                            Array(Set([15, 30, 60, 120, 240, 480, duration])).sorted().filter {
                                $0 > 0
                            }, id: \.self
                        ) {
                            Text("\($0) min").tag($0)
                        }
                    }.labelsHidden().frame(width: 136)
                }
                if options {
                    TextField("Minutes", value: $duration, format: .number).textFieldStyle(
                        .roundedBorder)
                }
                LabeledContent("Keep display on") {
                    Toggle("Keep display on", isOn: $screen).labelsHidden()
                }
                if options {
                    DisclosureGroup("Until app quits") {
                        Menu(pid.isEmpty ? localized("Until app quits") : "PID " + pid) {
                            Button("No application") { pid = "" }
                            ForEach(
                                NSWorkspace.shared.runningApplications.filter {
                                    $0.activationPolicy == .regular
                                },
                                id: \.processIdentifier
                            ) { app in
                                Button(app.localizedName ?? "") {
                                    pid = String(app.processIdentifier)
                                }
                            }
                        }
                        TextField("Process ID", text: $pid).textFieldStyle(.roundedBorder)
                    }
                }
                Button {
                    Task {
                        _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                            options: [
                                .alert, .sound,
                            ])
                    }
                    model.processID = Int32(pid) ?? 0
                    model.start(minutes: duration, screen: screen)
                } label: {
                    Label("Start session", systemImage: "play.fill").frame(
                        maxWidth: .infinity, minHeight: 22)
                }.buttonStyle(.borderedProminent).disabled(
                    !(0...10080).contains(duration) || (!pid.isEmpty && (Int32(pid) ?? 0) <= 0))
            }
        }.toggleStyle(.switch).toolGroup(options ? "Keep awake" : "")
        if options {
            Toggle("Stop when unplugged", isOn: $model.unplug).toggleStyle(.switch)
            Stepper(
                localized("Stop at %d%%", model.stopAt), value: $model.stopAt, in: 5...60, step: 5)
        }
        if options && !model.active {
            Button("Closed lid · 30 min…") { warning = true }
                .confirmationDialog(
                    "Keep the Mac connected to power on a ventilated desk. Temporarily disables system sleep. Never put it in a bag. Administrator approval required.",
                    isPresented: $warning
                ) {
                    Button("Start session") { Task { await model.closedSession() } }
                }
        }
        if !model.message.isEmpty { Text(model.message).font(.caption) }
    }
}

enum ChargeLimit {
    static func parse(_ raw: String) -> Int? {
        if raw.contains("No battery level limits set") { return 100 }
        guard let match = raw.firstMatch(of: /chargeSocLimitSoc\s*=\s*(\d+)/) else { return nil }
        guard let limit = Int(match.1), (80...100).contains(limit) else { return nil }
        return limit
    }
    static func current() async -> Int? {
        guard let state = try? await LocalCommand.run("/usr/bin/pmset", ["-g", "battlimit"]) else {
            return nil
        }
        return parse(state)
    }
    static let bridge = "PultKit Charge Limit"
    static func available() async -> Bool {
        guard let list = try? await LocalCommand.run("/usr/bin/shortcuts", ["list"]) else {
            return false
        }
        return list.split(separator: "\n").contains { String($0) == bridge }
    }
    static func shortcutURL(_ value: Int) -> URL? {
        guard [80, 85, 90, 95, 100].contains(value) else { return nil }
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: bridge), URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: String(value)),
        ]
        return components.url
    }
    @MainActor static func set(_ value: Int) async throws {
        guard let url = shortcutURL(value), await available(), NSWorkspace.shared.open(url) else {
            throw CocoaError(.executableNotLoadable)
        }
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(800))
            if await current() == value { return }
        }
        throw CocoaError(.fileReadUnknown)
    }
}

// One owner outlives the transient popover. Restore only if the user has not changed the limit.
@MainActor final class ChargeControl: ObservableObject {
    @Published var value: Int?
    @Published var ready = false
    @Published var busy = false
    @Published var message = ""
    @Published var saved = UserDefaults.standard.integer(forKey: "savedChargeLimit") {
        didSet { UserDefaults.standard.set(saved, forKey: "savedChargeLimit") }
    }
    @Published var temporary = UserDefaults.standard.integer(forKey: "onceChargeLimit") {
        didSet { UserDefaults.standard.set(temporary, forKey: "onceChargeLimit") }
    }
    private var watcher: Task<Void, Never>?
    private var checked = false
    func inspect() async {
        guard !busy else { return }
        let current = await ChargeLimit.current()
        let found = await ChargeLimit.available()
        guard !busy else { return }
        value = current
        ready = found
    }
    func apply(_ target: Int, once: Bool = false, restoring: Bool = false) {
        guard !busy, let original = value, target != original else { return }
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                guard await ChargeLimit.current() == original else {
                    throw CocoaError(.fileReadUnknown)
                }
                try await ChargeLimit.set(target)
                if once {
                    temporary = original
                } else {
                    if !restoring && saved == 0 { saved = original }
                    if saved == target { saved = 0 }
                    temporary = 0
                }
                value = target
                message = localized("Applied")
                checked = false
                watch(true)
            } catch {
                message = localized("Charge limit not confirmed")
                value = await ChargeLimit.current()
            }
        }
    }
    func watch(_ enabled: Bool) {
        guard enabled, temporary > 0 else {
            watcher?.cancel()
            watcher = nil
            return
        }
        guard watcher == nil, !checked else { return }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let state = PowerState.read()
                if !self.busy && (!state.ac || state.percent == 100) {
                    let actual = await ChargeLimit.current()
                    guard !Task.isCancelled, !self.busy, self.temporary > 0 else { return }
                    if let actual {
                        self.value = actual
                        self.checked = true
                        self.watcher = nil
                        if actual == 100 {
                            self.apply(self.temporary, restoring: true)
                        } else {
                            self.temporary = 0
                        }
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}
