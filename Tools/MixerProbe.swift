import AVFoundation
import AppKit
import CoreAudio
import Synchronization

// The probe never taps the global mix. Only the two child processes below are eligible.
@main @MainActor struct MixerProbe {
    static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        do { try await test() } catch {
            print("FAILED", error)
            exit(1)
        }
    }
    static func test() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
        var players: [Process] = []
        var routes: [AudioRoute] = []
        defer {
            for p in players where p.isRunning { p.terminate() }
            routes.removeAll()
            try? FileManager.default.removeItem(at: tmp)
        }
        let output = HAL.read(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, UInt32(0))!
        let devices = Set(HAL.list(HAL.system, kAudioHardwarePropertyDevices))
        for hz in [330, 495] {
            let url = tmp.appendingPathComponent("\(hz).caf")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
            buffer.frameLength = 48000
            for i in 0..<48000 {
                let v = Float(0.008 * sin(2 * Double.pi * Double(hz * i) / 48000))
                for c in 0...1 { buffer.floatChannelData![c][i] = v }
            }
            do {
                let file = try AVAudioFile(forWriting: url, settings: format.settings)
                for _ in 0..<40 { try file.write(from: buffer) }
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            p.arguments = [url.path]
            try p.run()
            players.append(p)
        }
        try await Task.sleep(for: .milliseconds(500))
        for p in players {
            let ids = HAL.list(HAL.system, kAudioHardwarePropertyProcessObjectList).filter {
                HAL.read($0, kAudioProcessPropertyPID, Int32(0)) == p.processIdentifier
            }
            guard !ids.isEmpty && p.isRunning else { throw CocoaError(.fileNoSuchFile) }
            routes.append(try AudioRoute(ids: ids, output: output, level: 1))
        }
        var ok = true
        for level: Float in [1, 0.5, 0, 1] {
            routes[0].volume(level)
            try await Task.sleep(for: .milliseconds(400))
            for route in routes { route.gain.clear() }
            try await Task.sleep(for: .milliseconds(500))
            for (i, route) in routes.enumerated() {
                let magnitude = route.gain.measure()
                print("route", i, "input / output peaks", magnitude)
                if magnitude.0 < 0.00001 || abs(magnitude.1 / magnitude.0 - (i == 0 ? level : 1)) > 0.015 {
                    ok = false
                }
            }
        }
        routes.removeAll()
        try await Task.sleep(for: .milliseconds(500))
        let left = Set(HAL.list(HAL.system, kAudioHardwarePropertyDevices)).subtracting(devices).filter {
            HAL.name($0, kAudioObjectPropertyName) == "PultKit Mix"
        }
        print("Remaining PultKit devices", left.count)
        guard ok, left.isEmpty else { throw CocoaError(.fileReadUnknown) }
        print("PASS two live HAL streams")
    }
}
