import CoreAudio
import SwiftUI
import Synchronization

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func address(_ key: UInt32, _ scope: UInt32) -> AudioObjectPropertyAddress {
        .init(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func read<T: BitwiseCopyable>(
        _ id: UInt32, _ key: UInt32, _ zero: T, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal
    ) -> T? {
        var p = address(key, scope)
        var value = zero
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(id, &p, 0, nil, &size, &value) == 0 else { return nil }
        return value
    }
    static func name(_ id: UInt32, _ key: UInt32) -> String? {
        var p = address(key, kAudioObjectPropertyScopeGlobal)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &p, 0, nil, &size, &value) == 0 else { return nil }
        return value?.takeRetainedValue() as String?
    }
    static func list(_ id: UInt32, _ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal)
        -> [UInt32]
    {
        var p = address(key, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &p, 0, nil, &size) == 0, size > 0, size % 4 == 0
        else {
            return []
        }
        var items = [UInt32](repeating: 0, count: Int(size / 4))
        guard AudioObjectGetPropertyData(id, &p, 0, nil, &size, &items) == 0 else { return [] }
        return Array(items.prefix(Int(size / 4)))
    }
    static func write<T: BitwiseCopyable>(
        _ id: UInt32, _ key: UInt32, _ value: T, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal
    ) -> Bool {
        var p = address(key, scope)
        var val = value
        var can: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &p, &can) == 0 && can.boolValue
            && AudioObjectSetPropertyData(id, &p, 0, nil, UInt32(MemoryLayout<T>.size), &val) == 0
    }
}
final class Gain: Sendable {
    let bits = Atomic<UInt32>(Float(1).bitPattern)
    #if MIXER_PROBE
        let input = Atomic<UInt32>(0), output = Atomic<UInt32>(0)
        func clear() {
            input.store(0, ordering: .relaxed)
            output.store(0, ordering: .relaxed)
        }
        func measure() -> (Float, Float) {
            (
                Float(bitPattern: input.load(ordering: .relaxed)),
                Float(bitPattern: output.load(ordering: .relaxed))
            )
        }
    #endif
}

// HAL uses Float32 PCM. The stereo tap follows any physical input channels.
// No heap allocation, locks, UI calls or I/O on the real-time thread.
func routeAudio(
    _ device: AudioDeviceID, _ now: UnsafePointer<AudioTimeStamp>,
    _ input: UnsafePointer<AudioBufferList>, _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ output: UnsafeMutablePointer<AudioBufferList>, _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ data: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let data else { return noErr }
    let scale = Float(
        bitPattern: Unmanaged<Gain>.fromOpaque(data).takeUnretainedValue().bits.load(
            ordering: .relaxed)
    )
    let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    let sink = UnsafeMutableAudioBufferListPointer(output)
    for buf in sink {
        if let dst = buf.mData { memset(dst, 0, Int(buf.mDataByteSize)) }
    }
    guard source.count > 0 else { return noErr }
    let planar = source[source.count - 1].mNumberChannels == 1
    if planar && source.count < 2 { return noErr }
    var channel = 0
    for buf in sink {
        let n = Int(buf.mNumberChannels)
        guard n > 0, let dst = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
        for c in 0..<n where channel < 2 {
            let from = source[source.count - (planar ? 2 - channel : 1)]
            let stride = Int(from.mNumberChannels)
            guard stride > 0, let src = from.mData?.assumingMemoryBound(to: Float.self) else {
                continue
            }
            let count = min(Int(from.mDataByteSize) / 4 / stride, Int(buf.mDataByteSize) / 4 / n)
            let offset = planar ? 0 : channel
            for i in 0..<count { dst[i * n + c] = src[i * stride + offset] * scale }
            #if MIXER_PROBE
                let meter = Unmanaged<Gain>.fromOpaque(data).takeUnretainedValue()
                var peak: Float = 0
                var measured: Float = 0
                for i in 0..<count {
                    peak = max(peak, abs(src[i * stride + offset]))
                    measured = max(measured, abs(dst[i * n + c]))
                }
                meter.input.store(
                    max(peak.bitPattern, meter.input.load(ordering: .relaxed)), ordering: .relaxed)
                meter.output.store(
                    max(measured.bitPattern, meter.output.load(ordering: .relaxed)),
                    ordering: .relaxed)
            #endif
            channel += 1
        }
    }
    return noErr
}

final class AudioRoute {
    let ids: [UInt32]
    let output: UInt32
    let gain = Gain()
    private var tap: UInt32 = 0
    private var aggregate: UInt32 = 0
    private var proc: AudioDeviceIOProcID?
    func volume(_ value: Float) {
        gain.bits.store(min(1, max(0, value)).bitPattern, ordering: .relaxed)
    }
    init(ids: [UInt32], output: UInt32, level: Float) throws {
        self.ids = ids
        self.output = output
        volume(level)
        let desc = CATapDescription(stereoMixdownOfProcesses: ids)
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        desc.name = "PultKit Mix"
        guard let uid = HAL.name(output, kAudioDevicePropertyDeviceUID), !ids.isEmpty,
            AudioHardwareCreateProcessTap(desc, &tap) == noErr
        else { throw CocoaError(.fileReadNoPermission) }
        let props: [String: Any] = [
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceNameKey: "PultKit Mix",
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
        ]
        guard AudioHardwareCreateAggregateDevice(props as CFDictionary, &aggregate) == noErr,
            AudioDeviceCreateIOProcID(
                aggregate, routeAudio, Unmanaged.passUnretained(gain).toOpaque(), &proc) == noErr,
            AudioDeviceStart(aggregate, proc) == noErr
        else { throw CocoaError(.executableLoad) }
    }
    deinit {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    }
}

struct SoundDevice: Identifiable, Equatable {
    let id: UInt32
    let name: String
    let uid: String
    let input: Bool
    var scope: UInt32 { input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput }
    var volume: Float? { HAL.read(id, kAudioDevicePropertyVolumeScalar, Float(0), scope) }
    var mute: UInt32? { HAL.read(id, kAudioDevicePropertyMute, UInt32(0), scope) }
}

@MainActor
final class SoundControl: ObservableObject {
    @Published var devices: [SoundDevice] = []
    @Published var programs: [String: [UInt32]] = [:]
    @Published var levels: [String: Float] = [:]
    @Published var message = ""
    var beforeMute: [String: Float] = [:]
    var routes: [String: AudioRoute] = [:]
    var timer: Timer?
    var visible = false
    var revision = 0
    @Published var preferred = ""
    private var loaded = false
    func persistLevels() {
        UserDefaults.standard.set(levels, forKey: "mixerLevels")
        UserDefaults.standard.set(beforeMute, forKey: "mixerBeforeMute")
    }
    func current(_ input: Bool) -> SoundDevice? {
        let id = HAL.read(
            HAL.system,
            input
                ? kAudioHardwarePropertyDefaultInputDevice
                : kAudioHardwarePropertyDefaultOutputDevice,
            UInt32(0))
        return devices.first { $0.id == id && $0.input == input }
    }
    func reset() {
        timer?.invalidate()
        timer = nil
        routes.removeAll()
        beforeMute.removeAll()
        loaded = false
        levels.removeAll()
        visible = false
    }
    func watch(_ show: Bool) {
        if !loaded {
            loaded = true
            let previous =
                UserDefaults.standard.dictionary(forKey: "mixerLevels") as? [String: NSNumber]
                ?? [:]
            let muted =
                UserDefaults.standard.dictionary(forKey: "mixerBeforeMute") as? [String: NSNumber]
                ?? [:]
            levels = previous.mapValues { $0.floatValue }.filter { (0..<1).contains($0.value) }
            beforeMute = muted.mapValues { $0.floatValue }.filter {
                levels[$0.key] == 0 && $0.value > 0 && $0.value <= 1
            }
        }
        if show == visible && timer != nil && (show || !levels.isEmpty || !preferred.isEmpty) {
            return
        }
        visible = show
        timer?.invalidate()
        guard visible || !levels.isEmpty || !preferred.isEmpty else {
            timer = nil
            return
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: visible ? 1 : 3, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = 0.25
    }
    func refresh() {
        var fresh: [SoundDevice] = []
        for id in HAL.list(HAL.system, kAudioHardwarePropertyDevices) {
            guard let name = HAL.name(id, kAudioObjectPropertyName), name != "PultKit Mix",
                let uid = HAL.name(id, kAudioDevicePropertyDeviceUID)
            else { continue }
            for input in [true, false] {
                let dev = SoundDevice(id: id, name: name, uid: uid, input: input)
                if !HAL.list(id, kAudioDevicePropertyStreams, dev.scope).isEmpty {
                    fresh.append(dev)
                }
            }
        }
        let appeared = fresh.first { $0.uid == preferred && !$0.input && !devices.contains($0) }
        if fresh != devices { devices = fresh } else if visible { objectWillChange.send() }
        if let appeared, current(false)?.id != appeared.id { select(appeared) }
        guard visible || !levels.isEmpty else { return }
        var apps: [String: [UInt32]] = [:]
        for id in HAL.list(HAL.system, kAudioHardwarePropertyProcessObjectList) {
            guard let pid = HAL.read(id, kAudioProcessPropertyPID, Int32(0)), pid != getpid(),
                pid > 0,
                HAL.read(id, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1,
                let bundle = HAL.name(id, kAudioProcessPropertyBundleID), !bundle.isEmpty
            else { continue }
            let key = bundle.components(separatedBy: ".helper").first ?? bundle
            apps[key, default: []].append(id)
        }
        for key in Array(apps.keys) { apps[key]?.sort() }
        if programs != apps { programs = apps }
        for key in Array(levels.keys) { sync(key) }
    }
    func sync(_ key: String) {
        guard let level = levels[key], let ids = programs[key], let output = current(false)?.id
        else {
            routes[key] = nil
            return
        }
        if routes[key]?.ids == ids && routes[key]?.output == output {
            routes[key]?.volume(level)
            return
        }
        routes[key] = nil
        do { routes[key] = try AudioRoute(ids: ids, output: output, level: level) } catch {
            message = localized("Audio capture unavailable")
            levels[key] = nil
            beforeMute[key] = nil
            persistLevels()
        }
    }
    func select(_ dev: SoundDevice) {
        guard
            HAL.write(
                HAL.system,
                dev.input
                    ? kAudioHardwarePropertyDefaultInputDevice
                    : kAudioHardwarePropertyDefaultOutputDevice,
                dev.id)
        else {
            message = localized("Unavailable")
            return
        }
        revision += 1
        let expected = revision
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, expected == self.revision else { return }
            if self.current(dev.input)?.id != dev.id {
                self.message = localized("Device change was not confirmed")
            }
        }
        if let level = UserDefaults.standard.object(forKey: "sound." + dev.uid + String(dev.input))
            as? Float
        {
            setVolume(dev, level)
        }
        objectWillChange.send()
    }
    func setVolume(_ dev: SoundDevice, _ level: Float) {
        if HAL.write(dev.id, kAudioDevicePropertyVolumeScalar, level, dev.scope) {
            UserDefaults.standard.set(level, forKey: "sound." + dev.uid + String(dev.input))
            objectWillChange.send()
        } else {
            message = localized("Unavailable")
        }
    }
    func toggleMute(input: Bool) {
        refresh()
        guard let dev = current(input), let mute = dev.mute,
            HAL.write(dev.id, kAudioDevicePropertyMute, UInt32(mute == 0 ? 1 : 0), dev.scope)
        else {
            message = localized("Unavailable")
            return
        }
        objectWillChange.send()
    }
    func nextOutput() {
        refresh()
        let outputs = devices.filter { !$0.input }
        guard let index = outputs.firstIndex(where: { $0.id == current(false)?.id }) else { return }
        select(outputs[(index + 1) % outputs.count])
    }
    func snapshot() -> [String] { [current(false)?.uid ?? "", current(true)?.uid ?? ""] }
    func applyProfile(_ pair: [String]? = nil) {
        refresh()
        let values = pair ?? UserDefaults.standard.stringArray(forKey: "audioProfile") ?? []
        for (i, key) in values.prefix(2).enumerated() {
            if let d = devices.first(where: { $0.uid == key && $0.input == (i == 1) }) { select(d) }
        }
    }
}

#if !MIXER_PROBE
    struct AudioOptions: View {
        @ObservedObject var model: SoundControl
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let dev = model.current(false) {
                    Text(dev.name).fontWeight(.medium)
                    Toggle(
                        "Prefer when connected",
                        isOn: Binding(
                            get: { model.preferred == dev.uid },
                            set: { on in
                                model.preferred = on ? dev.uid : ""
                                UserDefaults.standard.set(model.preferred, forKey: "preferredAudio")
                                model.watch(model.visible)
                            }))
                }
                HStack {
                    Button("Save profile") {
                        UserDefaults.standard.set(model.snapshot(), forKey: "audioProfile")
                    }
                    Button("Apply") { model.applyProfile() }
                }
                if !model.levels.isEmpty {
                    Button("Reset mixer") {
                        model.routes.removeAll()
                        model.beforeMute.removeAll()
                        model.levels.removeAll()
                        model.persistLevels()
                    }
                }
            }.toolGroup("Output").onAppear { model.refresh() }
        }
    }

    struct AudioView: View {
        @ObservedObject var model: SoundControl
        var demo = false
        var body: some View {
            VStack(spacing: 12) {
                device(false)
                Divider()
                device(true)
            }.toolGroup("")
            let keys =
                demo
                ? ["com.apple.Safari", "com.apple.Music", "com.apple.QuickTimePlayerX"]
                : model.programs.keys.sorted()
            VStack(spacing: 9) {
                if keys.isEmpty {
                    Label("No audio playing", systemImage: "waveform").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                }
                ForEach(keys, id: \.self) { key in
                    if key != keys.first { Divider() }
                    MixerRow(model: model, key: key, demo: demo)
                }
            }.toolGroup("App mixer")
            if !model.message.isEmpty { Text(model.message).font(.caption) }
        }

        private func device(_ input: Bool) -> some View {
            let dev = demo ? nil : model.current(input)
            let name =
                demo
                ? localized(input ? "MacBook Pro Microphone" : "MacBook Pro Speakers")
                : dev?.name ?? localized("Unavailable")
            let muted = demo ? false : dev?.mute.map { $0 != 0 }
            let level: Float? = demo ? (input ? 0.48 : 0.72) : dev?.volume
            let title = localized(input ? "Microphone" : "Output")
            return VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Menu {
                        ForEach(model.devices.filter { $0.input == input }) { item in
                            Button {
                                model.select(item)
                            } label: {
                                if item.id == dev?.id {
                                    Label(item.name, systemImage: "checkmark")
                                } else {
                                    Text(item.name)
                                }
                            }
                        }
                    } label: {
                        Text(name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                        .help(name).accessibilityLabel(title + " · " + name)
                }
                if muted != nil || level != nil {
                    HStack(spacing: 9) {
                        Button {
                            if !demo { model.toggleMute(input: input) }
                        } label: {
                            Image(
                                systemName: input
                                    ? (muted == true ? "mic.slash.fill" : "mic.fill")
                                    : (muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            )
                            .foregroundStyle(muted == true ? Color.orange : Color.secondary)
                            .frame(width: 26, height: 24).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(muted == nil)
                            .help(input ? "Toggle microphone" : "Toggle sound")
                            .accessibilityLabel(input ? "Toggle microphone" : "Toggle sound")
                            .accessibilityValue(muted == true ? localized("Off") : localized("On"))
                        if let level, level.isFinite {
                            Slider(
                                value: Binding(
                                    get: { level },
                                    set: { value in
                                        if let dev { model.setVolume(dev, value) }
                                    }), in: 0...1
                            ).accessibilityLabel(title)
                            VolumeLabel(level: level)
                        }
                    }
                }
            }
        }
    }

    private struct VolumeLabel: View {
        let level: Float
        var body: some View {
            Text(percent(Double(level))).font(.callout.weight(.medium)).monospacedDigit()
                .frame(width: 40, alignment: .trailing)
        }
    }

    private struct MixerRow: View {
        @ObservedObject var model: SoundControl
        let key: String
        let demo: Bool
        @State private var icon: NSImage?
        @State private var title = ""

        private var level: Float {
            if demo {
                return key == "com.apple.Safari" ? 0.65 : key == "com.apple.Music" ? 0.30 : 0
            }
            return model.levels[key] ?? 1
        }
        private var name: String { title.isEmpty ? key : title }

        var body: some View {
            HStack(spacing: 10) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 32, height: 32)
                } else {
                    Image(systemName: "app").frame(width: 32, height: 32)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(name).lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(
                            name)
                        Spacer()
                        if level != 1 {
                            Button {
                                set(1, persist: true)
                            } label: {
                                Image(systemName: "arrow.counterclockwise").frame(
                                    width: 23, height: 20
                                )
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                                .help("Reset").accessibilityLabel(localized("Reset") + " · " + name)
                        }
                        VolumeLabel(level: level)
                    }
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(get: { level }, set: { set($0) }), in: 0...1,
                            onEditingChanged: { editing in
                                if !editing && !demo { model.persistLevels() }
                            }
                        ).accessibilityLabel(name)
                        Button {
                            set(level == 0 ? model.beforeMute[key] ?? 1 : 0, persist: true)
                        } label: {
                            Image(
                                systemName: level == 0
                                    ? "speaker.slash.fill" : "speaker.wave.2.fill"
                            )
                            .foregroundStyle(level == 0 ? Color.orange : Color.secondary)
                            .frame(width: 24, height: 22).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .help(level == 0 ? "Unmute" : "Mute")
                            .accessibilityLabel(
                                localized(level == 0 ? "Unmute" : "Mute") + " · " + name)
                    }
                }
            }.onAppear {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
                    title = url.deletingPathExtension().lastPathComponent
                    icon = NSWorkspace.shared.icon(forFile: url.path)
                }
            }
        }

        private func set(_ value: Float, persist: Bool = false) {
            guard !demo else { return }
            if value == 0, level > 0 { model.beforeMute[key] = level }
            if value > 0 { model.beforeMute[key] = nil }
            model.message = ""
            model.levels[key] = value >= 1 ? nil : value
            model.sync(key)
            if persist { model.persistLevels() }
        }
    }
#endif
