import AppKit
import SwiftUI
import UserNotifications

struct ScanResult: Identifiable, Sendable {
    let id: URL
    let size: Int64
    static func scan(_ folder: URL) -> [Self] {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .fileAllocatedSizeKey, .isRegularFileKey,
        ]
        guard
            let e = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: Array(keys),
                options: [.skipsPackageDescendants])
        else { return [] }
        var items: [URL: Int64] = [:]
        let caches: Set<String> = [
            "node_modules", "DerivedData", ".gradle", ".m2", ".pnpm-store", ".npm", "Docker",
            "build",
            ".build", "Yarn",
        ]
        while let url = e.nextObject() as? URL {
            if Task.isCancelled { return [] }
            guard let v = try? url.resourceValues(forKeys: keys), v.isSymbolicLink != true,
                v.isRegularFile == true, let size = v.fileAllocatedSize
            else { continue }
            let rel = url.pathComponents.dropFirst(folder.pathComponents.count)
            if let i = rel.firstIndex(where: { caches.contains($0) }) {
                let group = rel[...i].reduce(folder) { $0.appendingPathComponent($1) }
                items[group, default: 0] += Int64(size)
            } else if size > 100_000_000 {
                items[url] = Int64(size)
            }
        }
        return items.map { Self(id: $0.key, size: $0.value) }.sorted { $0.size > $1.size }
    }
}

struct MeterView: View {
    @ObservedObject var meter: Meter
    @ObservedObject var charge: ChargeControl
    let tool: Tool
    let demo: Bool
    var options = false
    @AppStorage("trackTraffic") var trackTraffic = false
    @State private var address = ""
    @State private var result = ""
    @State private var running = false
    @State private var scan: Task<[ScanResult], Never>?
    @State private var items: [ScanResult] = []
    @State private var trash: URL?
    @AppStorage("chargeAlert") private var battery = 0
    @AppStorage("diskAlert") private var disk = 0
    private var rows: [Metric] {
        if demo && tool == .network {
            var ip = Metric("en0", "192.0.2.16")
            ip.isInterface = true
            return [
                Metric("Wi-Fi", "Studio · −52 dBm"), ip,
                Metric("Download", "↓ 4.2 MB/s"), Metric("Upload", "↑ 680 KB/s"),
                Metric("Session", "1.4 GB"), Metric("Today", "4.7 GB"),
            ]
        }
        if demo && tool == .battery {
            return [
                Metric("Battery", "81%", 0.81), Metric("Power", localized("Adapter")),
                Metric("Cycles", "89"), Metric("Temperature", "31.6 °C"),
                Metric("Estimated capacity", "97%"), Metric("Adapter rating", "96 W"),
            ]
        }
        if demo && tool == .system {
            return [
                Metric("CPU", "18%", 0.18), Metric("GPU", "36%", 0.36),
                Metric("Memory", "28.6 GB / 48 GB", 0.596),
                Metric("Memory pressure", localized("Normal")),
                Metric("Processor", "Apple M4 Pro"), Metric("Compressed", "3.2 GB"),
                Metric("File cache", "6.1 GB"), Metric("Swap", "128 MB"), Metric("Uptime", "2d 4h"),
            ]
        }
        return meter.snapshot.results[tool] ?? []
    }
    var body: some View {
        if options {
            switch tool {
            case .network:
                Toggle("Count traffic while closed", isOn: $trackTraffic).toggleStyle(.switch)
                    .onChange(of: trackTraffic) { Toolkit.shared.refresh() }
            case .storage: alert($disk)
            case .battery: chargeControl
            default: EmptyView()
            }
        } else {
            liveContent
        }
    }
    @State private var showCores = false
    @State private var showMemory = false
    @State private var showInterfaces = false
    @State private var copied = ""
    @State private var processes: [(String, Double)] = []

    private func metric(_ key: String) -> Metric? { rows.first { $0.title == key } }
    private func readings(_ key: Trend) -> [Reading] {
        demo ? DemoTrends.samples(key) : meter.history[key] ?? []
    }

    @ViewBuilder private var liveContent: some View {
        if rows.isEmpty && (tool != .storage || meter.snapshot.volumes.isEmpty) {
            if meter.snapshot.results[tool] == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 72)
            } else {
                Text("Unavailable").foregroundStyle(.secondary).toolGroup("")
            }
        } else {
            switch tool {
            case .system: systemPanel
            case .network: networkPanel
            case .battery: batteryPanel
            case .storage: storage
            default: EmptyView()
            }
        }
        if running { ProgressView().controlSize(.small) }
        if !result.isEmpty { Text(result).font(.caption).textSelection(.enabled) }
    }

    private func detail(
        _ title: String, _ value: String, icon: String? = nil, tint: Color = .secondary
    ) -> some View {
        HStack(spacing: 7) {
            if let icon { Image(systemName: icon).foregroundStyle(tint).frame(width: 17) }
            Text(localized(title)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().fontWeight(.medium).multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func field(
        _ key: String, _ icon: String? = nil, _ tint: Color = .secondary
    )
        -> some View
    {
        if let m = metric(key) { detail(m.title, m.value, icon: icon, tint: tint) }
    }

    private func loadTile(_ key: String, _ icon: String, _ trend: Trend, _ color: Color)
        -> some View
    {
        let reading = metric(key)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(localized(key)).font(.headline)
                Spacer(minLength: 3)
                Text(reading?.value ?? "—").font(
                    .system(size: 20, weight: .semibold, design: .rounded)
                )
                .monospacedDigit()
            }
            TrendLine(samples: readings(trend), color: color)
        }.toolGroup("").accessibilityElement(children: .combine)
    }

    @ViewBuilder private var systemPanel: some View {
        HStack(spacing: 10) {
            loadTile("CPU", "cpu", .cpu, DashboardColor.blue)
            if metric("GPU") != nil {
                loadTile("GPU", "square.3.layers.3d", .gpu, DashboardColor.violet)
            }
        }
        let cores =
            demo
            ? [0.2, 0.42, 0.13, 0.32, 0.61, 0.18, 0.23, 0.06, 0.21, 0.07, 0.16, 0.1]
            : meter.snapshot.coreLoads
        if let chip = metric("Processor") {
            DisclosureGroup(isExpanded: $showCores) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                    ForEach(cores.indices, id: \.self) { i in
                        VStack(spacing: 4) {
                            HStack {
                                Text("\(i+1)").foregroundStyle(.secondary)
                                Spacer()
                                Text(percent(cores[i])).monospacedDigit()
                            }.font(.caption)
                            MeterBar(fraction: cores[i], color: DashboardColor.blue)
                        }
                    }
                }.padding(.top, 8)
            } label: {
                detail("Cores", chip.value)
            }
            .disabled(cores.isEmpty).toolGroup("")
        }
        if let memory = metric("Memory") {
            VStack(spacing: 10) {
                HStack {
                    Text("Memory").font(.headline)
                    Spacer()
                    Text(memory.value).monospacedDigit().fontWeight(.medium)
                }
                MeterBar(fraction: memory.fill ?? 0, color: DashboardColor.teal)
                TrendLine(samples: readings(.memory), color: DashboardColor.teal, height: 32)
                DisclosureGroup(isExpanded: $showMemory) {
                    VStack(spacing: 8) {
                        field("Compressed")
                        field("File cache")
                        field("Swap")
                    }.padding(.top, 9)
                } label: {
                    HStack {
                        Text("Memory pressure").foregroundStyle(.secondary)
                        Spacer()
                        if let state = metric("Memory pressure") {
                            let tint: Color =
                                state.value == localized("Normal")
                                ? .green : state.value == localized("Warning") ? .orange : .red
                            HStack(spacing: 5) {
                                Circle().fill(tint).frame(width: 7, height: 7)
                                Text(state.value).font(.subheadline.weight(.medium))
                            }.padding(.horizontal, 8).padding(.vertical, 3).background(
                                tint.opacity(0.13), in: Capsule())
                        }
                    }
                }
            }.toolGroup("")
        }
        field("Uptime", "clock")
        HStack(spacing: 8) {
            Button {
                if !processes.isEmpty {
                    processes = []
                    return
                }
                perform {
                    let output = try await LocalCommand.run(
                        "/bin/ps", ["-A", "-o", "pcpu=,ucomm="])
                    processes = Array(
                        output.split(separator: "\n").compactMap { line -> (String, Double)? in
                            let fields = line.split(separator: " ", maxSplits: 1)
                            guard fields.count == 2, let value = Double(fields[0]) else {
                                return nil
                            }
                            return (String(fields[1]), value)
                        }.sorted { $0.1 > $1.1 }.prefix(5))
                    return ""
                }
            } label: {
                Label(
                    "Top processes", systemImage: processes.isEmpty ? "list.bullet" : "chevron.up"
                )
                .frame(maxWidth: .infinity)
            }.disabled(running)
            Button {
                NSWorkspace.shared.open(
                    URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            } label: {
                Label("Activity Monitor", systemImage: "waveform.path.ecg").frame(
                    maxWidth: .infinity)
            }
        }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
        if !processes.isEmpty {
            VStack(spacing: 8) {
                ForEach(processes.indices, id: \.self) { i in
                    HStack {
                        Text(processes[i].0).lineLimit(1)
                        Spacer()
                        Text(percent(processes[i].1 / 100)).monospacedDigit()
                    }
                }
            }.toolGroup("")
        }
    }

    @ViewBuilder private var networkPanel: some View {
        let samples = readings(.network)
        let rates =
            demo ? (4_200_000.0, 680_000.0) : (meter.snapshot.download, meter.snapshot.upload)
        RateCard(first: "Download", second: "Upload", samples: samples, rates: rates)
        VStack(spacing: 11) {
            field("Session", "clock")
            field("Today", "calendar")
            let links = rows.filter(\.isInterface).flatMap { item in
                item.value.split(separator: "\n").map { address in
                    Metric(item.title, String(address))
                }
            }
            if !links.isEmpty || metric("Wi-Fi") != nil {
                Divider()
                field("Wi-Fi", "wifi", DashboardColor.blue)
                if let first = links.first {
                    addressRow(first)
                    if links.count > 1 {
                        DisclosureGroup("Other addresses", isExpanded: $showInterfaces) {
                            ForEach(links.indices.dropFirst(), id: \.self) { i in
                                addressRow(links[i]).padding(.top, 8)
                            }
                        }
                    }
                }
            }
        }.toolGroup("")
            .task(id: copied) {
                guard !copied.isEmpty else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copied = "" }
            }
        DisclosureGroup("Diagnostics") {
            TextField("Host", text: $address).textFieldStyle(.roundedBorder).padding(.vertical, 6)
            HStack {
                Button("Ping") {
                    let host = address
                    perform {
                        try await LocalCommand.run("/sbin/ping", ["-c", "2", "-W", "1500", host])
                    }
                }.disabled(address.first == "-" || address.isEmpty || address.contains(" "))
                Button("External IP · ipify") {
                    perform {
                        let (data, _) = try await URLSession.shared.data(
                            from: URL(string: "https://api.ipify.org")!)
                        return String(decoding: data.prefix(64), as: UTF8.self)
                    }
                }
            }.disabled(running)
        }.toolGroup("")
    }

    private func addressRow(_ row: Metric) -> some View {
        let key = row.title + row.value
        return HStack(spacing: 6) {
            Text(row.title).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            Text(row.value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(
                .enabled
            )
            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Button {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(row.value, forType: .string)
                copied = key
            } label: {
                Image(systemName: copied == key ? "checkmark" : "doc.on.doc").frame(
                    width: 22, height: 22)
            }.buttonStyle(.plain).help("Copy").accessibilityLabel(
                localized("Copy") + " " + row.title)
        }
    }

    @ViewBuilder private var batteryPanel: some View {
        if let battery = metric("Battery"), let fill = battery.fill {
            let color: Color = fill <= 0.1 ? .red : fill <= 0.2 ? .orange : DashboardColor.green
            VStack(spacing: 10) {
                HStack {
                    Image(
                        systemName: meter.snapshot.power.charging
                            ? "bolt.fill" : "battery.\(Int((fill*4).rounded())*25)percent"
                    )
                    .foregroundStyle(color).font(.title2)
                    Text(battery.value).font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    Text(metric("Power")?.value ?? "").foregroundStyle(.secondary)
                }
                MeterBar(fraction: fill, color: color)
                TrendLine(samples: readings(.battery), color: color, height: 36)
                field("Until full")
                field("Remaining")
            }.toolGroup("")
            if let watts = demo ? 14.2 : meter.snapshot.systemWatts {
                VStack(spacing: 9) {
                    detail(
                        "System power", Self.watts(watts), icon: "bolt.fill",
                        tint: DashboardColor.orange)
                    TrendLine(
                        samples: readings(.systemPower), color: DashboardColor.orange,
                        percentScale: false,
                        height: 44, format: Self.watts)
                    field("Adapter rating", "powerplug", DashboardColor.blue)
                }.toolGroup("")
            } else if metric("Adapter rating") != nil {
                field("Adapter rating", "powerplug", DashboardColor.blue).toolGroup("")
            }
            if rows.contains(where: {
                ["Estimated capacity", "Cycles", "Temperature", "Condition"].contains($0.title)
            }) {
                VStack(spacing: 11) {
                    field("Estimated capacity", "heart.fill", .pink)
                    field("Cycles", "arrow.triangle.2.circlepath")
                    field("Temperature", "thermometer.medium")
                    field("Condition", "checkmark.shield")
                }.toolGroup("")
            }
        } else {
            field("Battery", "battery.0percent").toolGroup("")
        }
    }

    private static func watts(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " W"
    }

    func perform(_ job: @escaping @MainActor () async throws -> String) {
        running = true
        Task {
            do { result = try await job() } catch { result = error.localizedDescription }
            running = false
        }
    }
    func alert(_ value: Binding<Int>) -> some View {
        Picker("Notify at", selection: value) {
            Text("Off").tag(0)
            ForEach([5, 10, 15, 20, 25, 30, 40, 50, 60, 70, 80, 85, 90, 95, 100], id: \.self) {
                Text("\($0)%").tag($0)
            }
        }.onChange(of: value.wrappedValue) {
            if value.wrappedValue != 0 {
                Task {
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                        options: [
                            .alert, .sound,
                        ])
                }
            }
            Toolkit.shared.refresh()
        }
    }
    @ViewBuilder var chargeControl: some View {
        alert($battery)
        #if arch(arm64)
            if #available(macOS 26.4, *) {
                VStack(alignment: .leading) {
                    if !charge.ready {
                        Text(
                            "Requires a shortcut named PultKit Charge Limit that sets the battery limit from the input number."
                        ).font(.caption)
                        HStack {
                            Link("Apple Shortcuts", destination: URL(string: "shortcuts://")!)
                            Button("Check again") { Task { await charge.inspect() } }
                        }
                    }
                    Picker(
                        "Charge limit",
                        selection: Binding(
                            get: { charge.value ?? 0 },
                            set: { target in
                                if target > 0 { charge.apply(target) }
                            })
                    ) {
                        Text("—").tag(0)
                        ForEach([80, 85, 90, 95, 100], id: \.self) { Text("\($0)%").tag($0) }
                    }.disabled(charge.value == nil || charge.busy || !charge.ready)
                    if charge.ready {
                        if (charge.value ?? 100) < 100, meter.snapshot.power.ac {
                            Button("Charge fully once") { charge.apply(100, once: true) }.disabled(
                                charge.busy)
                        }
                        if charge.saved > 0 || charge.temporary > 0 {
                            Button("Restore previous limit") {
                                charge.apply(
                                    charge.temporary > 0 ? charge.temporary : charge.saved,
                                    restoring: true)
                            }.disabled(charge.busy)
                        }
                    }
                    if charge.temporary > 0 {
                        Text("Keep PultKit running until the previous limit is restored.").font(
                            .caption)
                    }
                    if !charge.message.isEmpty { Text(charge.message).font(.caption) }
                    if let limit = charge.value, let percent = meter.snapshot.power.percent,
                        percent > limit + 3
                    {
                        Text("macOS may occasionally charge fully for calibration.").font(.caption)
                    }
                }.toolGroup("Charge limit").task { if !demo { await charge.inspect() } }
            } else {
                Text("Requires macOS 26.4 and Apple silicon")
            }
        #else
            Text("Requires macOS 26.4 and Apple silicon")
        #endif
    }
    @ViewBuilder var storage: some View {
        ForEach(meter.snapshot.volumes) { v in
            let used = min(1, Double(v.used) / Double(max(1, v.size)))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: v.removable ? "externaldrive" : "internaldrive")
                        .foregroundStyle(
                            DashboardColor.blue)
                    Text(v.name.isEmpty ? v.id.path : v.name).font(.headline).lineLimit(1)
                        .truncationMode(
                            .middle
                        ).help(v.id.path)
                    Spacer(minLength: 0)
                    Text(v.format).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Button {
                        NSWorkspace.shared.open(v.id)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Finder").accessibilityLabel("Finder")
                    if v.removable {
                        Button {
                            eject([v])
                        } label: {
                            Image(systemName: "eject")
                        }.help("Eject").accessibilityLabel("Eject")
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(percent(used)).font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("Used").foregroundStyle(.secondary)
                    Spacer()
                    Text(bytes(v.size - v.used) + " " + localized("free")).fontWeight(.medium)
                }
                MeterBar(
                    fraction: used,
                    color: used >= 0.9 ? .red : used >= 0.75 ? .orange : DashboardColor.blue)
                Text(bytes(v.used) + " / " + bytes(v.size)).font(.subheadline).foregroundStyle(
                    .secondary)
            }.toolGroup("")
        }
        if demo || meter.snapshot.diskSample?.counters.isEmpty == false {
            Text("All disk activity").font(.subheadline.weight(.semibold)).foregroundStyle(
                .secondary)
            RateCard(
                first: "Read", second: "Write", samples: readings(.storage),
                rates: demo ? (12_400_000, 860_000) : meter.snapshot.diskRates)
        }
        HStack {
            if meter.snapshot.volumes.contains(where: \.removable) {
                Button("Eject all") { eject(meter.snapshot.volumes.filter(\.removable)) }
            }
            if let scan {
                Button("Cancel") {
                    scan.cancel()
                    self.scan = nil
                }
            } else {
                Button {
                    analyze()
                } label: {
                    Label("Scan folder…", systemImage: "magnifyingglass").frame(
                        maxWidth: .infinity)
                }
            }
        }.onDisappear {
            scan?.cancel()
            scan = nil
        }
        ForEach(items.prefix(30)) { item in
            HStack {
                Button(item.id.lastPathComponent) {
                    NSWorkspace.shared.activateFileViewerSelecting([item.id])
                }.lineLimit(1)
                Spacer()
                Text(bytes(item.size))
                Button {
                    trash = item.id
                } label: {
                    Image(systemName: "trash")
                }
            }
        }.alert(
            "Move to Trash?",
            isPresented: Binding(get: { trash != nil }, set: { if !$0 { trash = nil } }),
            presenting: trash
        ) { url in
            Button("Move to Trash", role: .destructive) {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    items.removeAll { $0.id == url }
                } catch { result = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text($0.path)
        }
    }
    func eject(_ list: [Volume]) {
        result = ""
        for v in list {
            performEject(v.id)
        }
    }
    func performEject(_ url: URL) {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            result += url.path + " ✓\n"
        } catch { result += url.path + " " + error.localizedDescription + "\n" }
    }
    func analyze() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let work = Task.detached(priority: .utility) { ScanResult.scan(url) }
        scan = work
        Task {
            let files = await work.value
            if !work.isCancelled {
                items = files
                scan = nil
                result = localized("Found %d", files.count)
            }
        }
    }
}
