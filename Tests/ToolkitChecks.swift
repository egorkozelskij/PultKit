import AppKit
import CoreAudio
import SwiftUI

@main @MainActor
struct ToolkitChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("layouts.json")
        let bad = Data("{".utf8)
        try bad.write(to: file)
        let damaged = DisplayLayouts(file: file)
        precondition(!damaged.canWrite && !damaged.apply(["display": DisplayLayout()]))
        let result = try Data(contentsOf: file)
        precondition(result == bad)
        let p = Placement(
            spaceID: "pin", bundleID: "sample", name: "Sample", cell: Cell(row: 0, column: 0))
        let workspace = Workspace(layouts: ["shared": DisplayLayout(placements: [p])], separate: false)
        precondition(workspace.valid)
        precondition(
            !Workspace(layouts: ["shared": DisplayLayout(placements: [p, p])], separate: false).valid)
        let roundtrip = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
        precondition(roundtrip.layouts == workspace.layouts)
        let store = DisplayLayouts(file: tmp.appendingPathComponent("good.json"))
        for _ in 0..<100 { precondition(store.apply(workspace.layouts)) }
        precondition(store.profile == workspace.layouts)
        let parent = tmp.appendingPathComponent("blocked")
        try bad.write(to: parent)
        let blocked = DisplayLayouts(file: parent.appendingPathComponent("layout"))
        precondition(!blocked.apply(workspace.layouts) && blocked.profile.isEmpty)
        if let source = ProcessInfo.processInfo.environment["PULTKIT_TEST_BACKUP"] {
            let backup = URL(fileURLWithPath: source)
            let board = try JSONDecoder().decode(
                [Placement].self, from: Data(contentsOf: backup.appendingPathComponent("board.json")))
            precondition(Board.validPlacements(board))
            let layouts = tmp.appendingPathComponent("displays.json")
            try FileManager.default.copyItem(
                at: backup.appendingPathComponent("display-layouts.json"), to: layouts)
            let copy = DisplayLayouts(file: layouts)
            let saved = copy.profile
            let profile = Workspace(layouts: saved, separate: true)
            precondition(copy.canWrite && profile.valid && copy.apply(saved))
            let new = DisplayLayouts(file: layouts)
            precondition(new.profile == saved && new.allShortcuts.count == copy.allShortcuts.count)
            print(
                "PASS isolated 0.1.5 import", board.count, "shared cards", new.profile.count, "screens",
                new.allShortcuts.count, "display shortcuts")
        }
        print("PASS layouts, corruption, repeat migration and profile roundtrip")
        let flags: CGEventFlags = [.maskCommand, .maskShift]
        let one = Shortcut.recorded(code: 18, flags: flags, characters: "!")!
        let two = Shortcut.recorded(code: 19, flags: flags, characters: "@")!
        let combo = Shortcut(code: one.code, flags: one.flags, label: one.label, second: two.first)
        let now = ContinuousClock.now
        var seq = SpaceShortcutSequence()
        var timings = [Double]()
        for _ in 0..<1000 {
            let start = ContinuousClock.now
            precondition(
                seq.receive(code: 18, flags: flags, at: now, bindings: [one, combo], defersSingle: true)
                    == .waitForSecond(one.first))
            precondition(seq.modifiersChanged(to: [], at: now) == .activate(one))
            precondition(
                seq.receive(code: 18, flags: flags, at: now, bindings: [one, combo], defersSingle: true)
                    == .waitForSecond(one.first))
            precondition(
                seq.receive(code: 19, flags: flags, at: now, bindings: [one, combo], defersSingle: true)
                    == .activate(combo))
            timings.append(Double(start.duration(to: .now).components.attoseconds) / 1e12)
        }
        timings.sort()
        let repeatKey = Shortcut(code: one.code, flags: one.flags, label: one.label, second: one.first)
        precondition(
            seq.receive(code: 18, flags: flags, at: now, bindings: [one, repeatKey]) == .activate(one))
        precondition(
            seq.receive(code: 18, flags: flags, at: now, bindings: [one, repeatKey])
                == .activate(repeatKey))
        _ = seq.receive(code: 18, flags: flags, at: now, bindings: [combo])
        seq.cancel()
        precondition(seq.receive(code: 19, flags: flags, at: now, bindings: [combo]) == .unhandled)
        _ = seq.receive(code: 18, flags: flags, at: now, bindings: [combo])
        precondition(
            seq.receive(code: 19, flags: flags, at: now.advanced(by: .seconds(1)), bindings: [combo])
                == .unhandled)
        let alt = Shortcut.recorded(code: 19, flags: .maskAlternate, characters: "2")!
        let different = Shortcut(code: one.code, flags: one.flags, label: one.label, second: alt.first)
        _ = seq.receive(code: 18, flags: flags, at: now, bindings: [different], defersSingle: true)
        precondition(seq.modifiersChanged(to: [], at: now) == .startTimeout)
        precondition(
            seq.receive(code: 19, flags: .maskAlternate, at: now, bindings: [different])
                == .activate(different))
        print("PASS shortcut logic only, µs median", timings[500], "p95", timings[950])
        var swipe = FourFingerSwipe()
        let fingers = (0..<4).map { SwipeContact(id: Int32($0), x: Float($0) * 0.1, y: 0.1) }
        precondition(swipe.update(fingers, at: 1) == nil)
        let moved = fingers.map { SwipeContact(id: $0.id, x: $0.x, y: 0.44) }
        _ = swipe.update(moved, at: 1.04)
        precondition(swipe.end(cancelled: false) == .ended(.up, completed: true))
        precondition(Rule(trigger: .time, match: "18:00", actions: [.workspace]).valid)
        precondition(!Rule(trigger: .time, match: "24:69", actions: [.workspace]).valid)
        precondition(!Rule(trigger: .launch, match: "app", actions: [.pastePrevious]).valid)
        let launch = Rule(trigger: .launch, match: "org.example", actions: [.toggleAwake], onlyAC: true)
        precondition(!launch.accepts(.launch, "org.example", ac: false))
        precondition(launch.accepts(.launch, "org.example", ac: true))
        precondition(!launch.accepts(.display, "org.example", ac: true))
        precondition(ChargeLimit.parse("chargeSocLimitSoc = 85;") == 85)
        precondition(ChargeLimit.parse("unknown") == nil)
        precondition(AwakeSession.shouldStop(.init(ac: false, percent: 10), unplug: false, limit: 20))
        precondition(AwakeSession.shouldStop(.init(ac: false, percent: 90), unplug: true, limit: 20))
        precondition(!AwakeSession.shouldStop(.init(ac: true, percent: 10), unplug: true, limit: 20))
        precondition(Traffic.delta(100, 300) == 0 && Traffic.delta(1, UInt32.max) == 2)
        precondition(ClipStore.denied.contains("org.nspasteboard.ConcealedType"))
        precondition(!launch.accepts(.launch, "org.example.helper", ac: true))
        precondition(ChargeLimit.parse("chargeSocLimitSoc = 999") == nil)
        precondition(ChargeLimit.shortcutURL(70) == nil)
        precondition(ChargeLimit.shortcutURL(85)?.absoluteString.hasSuffix("text=85") == true)
        precondition(AwakeSession.sleepDisabled("  SleepDisabled 0\n") == false)
        precondition(AwakeSession.sleepDisabled("SleepDisabled 1") == true)
        precondition(AwakeSession.sleepDisabled("invalid") == nil)
        let clips = ClipStore()
        clips.entries = (1...100).map { ClipStore.Entry(kind: .string, data: Data("\($0)".utf8)) }
        clips.trim()
        precondition(clips.entries.count == 50)
        clips.monitor(false)
        precondition(clips.poll == nil && clips.entries.isEmpty)
        let folder = tmp.appendingPathComponent("node_modules")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 16384).write(to: folder.appendingPathComponent("demo"))
        try FileManager.default.createSymbolicLink(
            at: tmp.appendingPathComponent("cycle"), withDestinationURL: tmp)
        precondition(ScanResult.scan(tmp).count == 1)
        let shelf = Shelf()
        shelf.add(file)
        shelf.add(file)
        precondition(shelf.urls.count == 1)
        shelf.urls = []
        precondition(FileManager.default.fileExists(atPath: file.path))
        print("PASS gestures, rules, power, traffic, clipboard limits, shelf and symlinks")
        gainChecks()
        let audio = SoundControl()
        audio.refresh()
        print("Audio devices", audio.devices.count)
        audio.reset()
        precondition(audio.timer == nil && audio.routes.isEmpty)
        let meter = Meter()
        meter.observe(visible: .system, extras: [], enabled: [.system])
        precondition(meter.task != nil)
        meter.observe(visible: nil, extras: [], enabled: [])
        precondition(meter.task == nil && meter.tools.isEmpty)
        meter.tools = [.network]
        var traffic = Sampling()
        traffic.lastTime = 1
        traffic.lastTraffic = ["en0": Traffic(name: "en0", down: 0, up: 0, addresses: [])]
        for i in 0..<120 {
            traffic.download = Double(i)
            traffic.upload = Double(2 * i)
            meter.publish(traffic)
        }
        precondition(meter.history[.network]?.count == 60 && meter.history[.network]?.first?.value == 60 && meter.history[.network]?.last?.secondary == 238)
        meter.stop()
        var s = Sampling()
        s.sample([.battery, .storage, .network, .system])
        s.sample([.system])
        precondition(s.results[.system]?.contains(where: { $0.title == "CPU" }) == true)
        precondition(s.results.count == 4)
        print("PASS read-only sampling, measured fields", s.results.mapValues { $0.count })
        let kit = Toolkit(demo: true)
        let before = NSApp.windows.count
        for i in 0..<100 {
            autoreleasepool {
                kit.page = Tool.menuPages[i % Tool.menuPages.count]
                let view = NSHostingView(rootView: ToolPanel(kit: kit))
                view.frame = NSRect(origin: .zero, size: ToolPanel.size)
                view.layoutSubtreeIfNeeded()
                precondition(view.fittingSize.width <= 370)
            }
        }
        precondition(NSApp.windows.count == before)
        print("PASS 100 isolated SwiftUI layouts, window count", before, NSApp.windows.count)
        if ProcessInfo.processInfo.environment["PULTKIT_RENDER_STRESS"] == "1" {
            for compact in [false, true] {
                var elapsed: [Double] = []
                for _ in 0..<100 {
                    try autoreleasepool {
                        let start = ContinuousClock.now
                        try DemoArtwork.render(
                            to: tmp.appendingPathComponent("board.png"), arguments: compact ? ["--compact"] : [])
                        elapsed.append(Double(start.duration(to: .now).components.attoseconds) / 1e15)
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
                elapsed.sort()
                print(
                    "100 offscreen grid renders + PNG, compact", compact, "ms median", elapsed[50], "p95",
                    elapsed[95], "windows", NSApp.windows.count)
            }
        }
    }
    static func gainChecks() {
        for level: Float in [0, 0.5, 1] {
            var input: [Float] = [1, -1, 0.5, -0.5]
            var output = [Float](repeating: 0, count: 4)
            let gain = Gain()
            gain.bits.store(level.bitPattern, ordering: .relaxed)
            input.withUnsafeMutableBytes { src in
                output.withUnsafeMutableBytes { dst in
                    var i = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: src.baseAddress))
                    var o = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: dst.baseAddress))
                    let t = AudioTimeStamp()
                    withUnsafePointer(to: t) { stamp in
                        _ = routeAudio(
                            0, stamp, &i, stamp, &o, stamp, Unmanaged.passUnretained(gain).toOpaque())
                    }
                }
            }
            precondition(output == input.map { $0 * level })
        }
        print("PASS stereo PCM gain 0%, 50%, 100%")
    }
}
