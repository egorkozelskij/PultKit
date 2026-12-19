import CoreFoundation
import Darwin
import Foundation
import IOKit
import Synchronization

enum SwipeDirection: Sendable, Equatable {
    case up, down
}

struct SwipeContact: Sendable {
    let id: Int32
    let x: Float
    let y: Float
}

enum SwipeEvent: Sendable, Equatable {
    case progress(SwipeDirection, Float)
    case ended(SwipeDirection, completed: Bool)
}

struct FourFingerSwipe {
    private var start: [Int32: SwipeContact] = [:]
    private var finished = false
    private var verticalTravel: Float = 0
    private var lastProgress: Float?
    private var lastUpdate: Double = 0
    private(set) var verticalDirection: SwipeDirection?

    mutating func end(cancelled: Bool = false) -> SwipeEvent? {
        guard let direction = verticalDirection else { return nil }
        verticalDirection = nil
        finished = true
        // The release threshold preserves quick swipes even when they lift before full opacity.
        return .ended(direction, completed: !cancelled && verticalTravel >= 0.075)
    }

    mutating func update(_ contacts: [SwipeContact], at time: Double) -> SwipeEvent? {
        guard contacts.count == 4 else { return end(cancelled: contacts.count > 4) }
        guard !finished else { return nil }
        if start.isEmpty || !contacts.allSatisfy({ start[$0.id] != nil }) {
            if let event = end(cancelled: true) { return event }
            start = Dictionary(contacts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return nil
        }

        var x: Float = 0
        var y: Float = 0
        var smallestY = Float.infinity
        var largestY = -Float.infinity
        for contact in contacts {
            guard let origin = start[contact.id] else { return nil }
            let dy = contact.y - origin.y
            x += abs(contact.x - origin.x)
            y += dy
            smallestY = min(smallestY, dy)
            largestY = max(largestY, dy)
        }
        x /= 4
        y /= 4
        if x > 0.14 && x > abs(y) {
            finished = true
            return end(cancelled: true)
        }
        if verticalDirection == nil {
            let alignedTravel = y > 0 ? smallestY : -largestY
            guard abs(y) >= 0.025, abs(y) > x * 1.6, alignedTravel >= 0.012 else { return nil }
            verticalDirection = y > 0 ? .up : .down
        }
        guard let direction = verticalDirection else { return nil }
        verticalTravel = direction == .up ? y : -y
        let progress = min(1, max(0, (verticalTravel - 0.02) / 0.16))
        if let lastProgress {
            guard abs(progress - lastProgress) >= 0.01 || ((progress == 1 || progress == 0) && progress != lastProgress),
                  time - lastUpdate >= 1.0 / 90 else { return nil }
        }
        lastUpdate = time
        lastProgress = progress
        return .progress(direction, progress)
    }
}

private typealias FrameCallback = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32

private struct TrackpadFrames: Sendable {
    var onSwipe: (@Sendable (UInt, SwipeEvent) -> Void)?
    var devices: [UInt: FourFingerSwipe] = [:]
    var verticalGestures: [UInt: (SwipeDirection, ContinuousClock.Instant)] = [:]
}

private let trackpadFrames = Mutex(TrackpadFrames())

private let receiveTrackpadFrame: FrameCallback = { device, data, count, time, _ in
    guard let device, (0...16).contains(count) else { return 0 }
    let deviceID = UInt(bitPattern: device)
    let event = trackpadFrames.withLock { state -> (SwipeEvent, @Sendable (UInt, SwipeEvent) -> Void)? in
        guard let onSwipe = state.onSwipe else { return nil }
        if count < 3 {
            var recognizer = state.devices.removeValue(forKey: deviceID)
            state.verticalGestures.removeValue(forKey: deviceID)
            return recognizer?.end().map { ($0, onSwipe) }
        }
        var contacts: [SwipeContact] = []
        if let data {
            // MultitouchSupport returns 96-byte contact records on both supported Mac architectures.
            for index in 0..<Int(count) {
                let contact = data.advanced(by: index * 96)
                let phase = contact.load(fromByteOffset: 20, as: Int32.self)
                guard phase == 3 || phase == 4 else { continue }
                let x = contact.load(fromByteOffset: 32, as: Float.self)
                let y = contact.load(fromByteOffset: 36, as: Float.self)
                guard (0...1).contains(x), (0...1).contains(y) else { continue }
                contacts.append(SwipeContact(id: contact.load(fromByteOffset: 16, as: Int32.self), x: x, y: y))
            }
        }
        let swipe: SwipeEvent?
        if contacts.count < 3 {
            var recognizer = state.devices.removeValue(forKey: deviceID)
            swipe = recognizer?.end()
        } else {
            swipe = state.devices[deviceID, default: FourFingerSwipe()].update(contacts, at: time)
        }
        state.verticalGestures[deviceID] = state.devices[deviceID]?.verticalDirection.map { ($0, .now) }
        return swipe.map { ($0, onSwipe) }
    }
    if let (swipe, onSwipe) = event { onSwipe(deviceID, swipe) }
    return 0
}

@MainActor
final class TrackpadSwipe {
    private typealias ListDevices = @convention(c) () -> Unmanaged<CFArray>?
    private typealias DeviceService = @convention(c) (UnsafeRawPointer) -> io_service_t
    private typealias Register = @convention(c) (UnsafeRawPointer, FrameCallback) -> Void
    private typealias ChangeDeviceState = @convention(c) (UnsafeRawPointer, Int32) -> Void

    private struct Device {
        let pointer: UnsafeRawPointer
        // The array owns the device reference returned by CFArrayGetValueAtIndex.
        let list: CFArray
    }

    private let listDevices: ListDevices
    private let service: DeviceService
    private let register: Register
    private let unregister: Register
    private let startDevice: ChangeDeviceState
    private let stopDevice: ChangeDeviceState
    private var registered: [UInt64: Device] = [:]
    private var onAvailability: ((Bool) -> Void)?
    private var notificationPort: IONotificationPortRef?
    private var notifications: [io_iterator_t] = []
    private var pendingRefresh: Task<Void, Never>?

    init?() {
        let framework = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let library = dlopen(framework, RTLD_LAZY | RTLD_LOCAL),
              let list = dlsym(library, "MTDeviceCreateList"),
              let service = dlsym(library, "MTDeviceGetService"),
              let callback = dlsym(library, "MTRegisterContactFrameCallback"),
              let remove = dlsym(library, "MTUnregisterContactFrameCallback"),
              let begin = dlsym(library, "MTDeviceStart"),
              let end = dlsym(library, "MTDeviceStop") else { return nil }
        listDevices = unsafeBitCast(list, to: ListDevices.self)
        self.service = unsafeBitCast(service, to: DeviceService.self)
        register = unsafeBitCast(callback, to: Register.self)
        unregister = unsafeBitCast(remove, to: Register.self)
        startDevice = unsafeBitCast(begin, to: ChangeDeviceState.self)
        stopDevice = unsafeBitCast(end, to: ChangeDeviceState.self)
    }

    func start(onSwipe: @escaping @Sendable (UInt, SwipeEvent) -> Void, onAvailability: @escaping (Bool) -> Void) {
        if self.onAvailability == nil {
            self.onAvailability = onAvailability
            trackpadFrames.withLock { $0.onSwipe = onSwipe }
            observeConnections()
        }
        refreshDevices()
    }

    func stop() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        notifications.forEach { IOObjectRelease($0) }
        notifications.removeAll()
        if let notificationPort {
            if let source = IONotificationPortGetRunLoopSource(notificationPort)?.takeUnretainedValue() {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            IONotificationPortDestroy(notificationPort)
        }
        notificationPort = nil
        let callback = onAvailability
        onAvailability = nil
        trackpadFrames.withLock { state in
            state.onSwipe = nil
            state.devices.removeAll()
            state.verticalGestures.removeAll()
        }
        for device in registered.values { disconnect(device) }
        registered.removeAll()
        callback?(false)
    }

    func isScrollingWithFourFingers(allowDown: Bool, at now: ContinuousClock.Instant) -> Bool {
        trackpadFrames.withLock { state in
            state.verticalGestures.values.contains { direction, time in
                (direction == .up || allowDown) && time.duration(to: now) < .milliseconds(100)
            }
        }
    }

    func refreshDevices() {
        guard let onAvailability, let devices = listDevices()?.takeRetainedValue() else { return }
        var available: Set<UInt64> = []
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index) else { continue }
            var id: UInt64 = 0
            // Enumeration can return a new wrapper for the same physical device.
            guard IORegistryEntryGetRegistryEntryID(service(device), &id) == KERN_SUCCESS else { continue }
            available.insert(id)
            guard registered[id] == nil else { continue }
            registered[id] = Device(pointer: device, list: devices)
            register(device, receiveTrackpadFrame)
            startDevice(device, 0)
        }
        for id in Set(registered.keys).subtracting(available) {
            if let device = registered.removeValue(forKey: id) { disconnect(device) }
        }
        onAvailability(!registered.isEmpty)
    }

    private func disconnect(_ device: Device) {
        unregister(device.pointer, receiveTrackpadFrame)
        stopDevice(device.pointer, 0)
        let deviceID = UInt(bitPattern: device.pointer)
        let cancelled = trackpadFrames.withLock { state -> (SwipeEvent, @Sendable (UInt, SwipeEvent) -> Void)? in
            var recognizer = state.devices.removeValue(forKey: deviceID)
            state.verticalGestures[deviceID] = nil
            guard let event = recognizer?.end(cancelled: true), let onSwipe = state.onSwipe else { return nil }
            return (event, onSwipe)
        }
        if let (event, onSwipe) = cancelled { onSwipe(deviceID, event) }
    }

    private func observeConnections() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        guard let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else {
            IONotificationPortDestroy(port)
            return
        }
        notificationPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, notification, IOServiceMatching("AppleMultitouchDevice"),
                                                          { context, iterator in
                TrackpadSwipe.drain(iterator)
                guard let context else { return }
                let trackpad = Unmanaged<TrackpadSwipe>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { trackpad.connectionChanged() }
            }, context, &iterator)
            if result == KERN_SUCCESS {
                notifications.append(iterator)
                Self.drain(iterator)
            }
        }
    }

    nonisolated private static func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
    }

    private func connectionChanged() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor [weak self] in
            // Let MultitouchSupport update its device list after the IOKit notification.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.refreshDevices()
        }
    }
}
