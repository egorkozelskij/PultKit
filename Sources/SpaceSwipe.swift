import CoreGraphics
import Foundation

// The Dock swipe format on macOS 27 is based on InstantSpaceSwitcher by jurplel.
// See https://github.com/jurplel/InstantSpaceSwitcher and the MIT notice in THIRD_PARTY_NOTICES.
enum SpaceSwipe {
    private enum Phase: Int64, CaseIterable {
        case began = 1, changed = 2, ended = 4
    }

    private enum Field {
        static let eventType = CGEventField(rawValue: 55)!
        static let hidType = CGEventField(rawValue: 110)!
        static let motion = CGEventField(rawValue: 123)!
        static let progress = CGEventField(rawValue: 124)!
        static let position = CGEventField(rawValue: 125)!
        static let velocity = CGEventField(rawValue: 129)!
        static let phase = CGEventField(rawValue: 132)!
        static let phaseAlias = CGEventField(rawValue: 134)!
        static let zoomDelta = CGEventField(rawValue: 138)!
        static let timestamp = CGEventField(rawValue: 169)!
    }

    static func post(towardHigherOrdinal: Bool, location: CGPoint) -> Bool {
        guard #available(macOS 27.0, *), let companion = CGEvent(source: nil) else { return false }
        // The Dock flips the payload direction when natural scrolling is reversed.
        let natural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
        let direction: Double = towardHigherOrdinal == natural ? -1 : 1
        let events = Phase.allCases.compactMap { event(for: $0, direction: direction, location: location) }
        guard events.count == Phase.allCases.count else { return false }
        companion.location = location
        companion.setIntegerValueField(Field.eventType, value: 29)
        for event in events {
            event.post(tap: .cgSessionEventTap)
            companion.post(tap: .cgSessionEventTap)
        }
        return true
    }

    private static func event(for phase: Phase, direction: Double, location: CGPoint) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        event.location = location
        let trackpadPosition = 0.1
        let progress = direction / 65_536
        let velocity = phase == .ended ? direction * 9_999 : 0
        event.setIntegerValueField(Field.eventType, value: 30)
        event.setIntegerValueField(Field.hidType, value: 23)
        event.setIntegerValueField(Field.motion, value: 1)
        event.setIntegerValueField(Field.phase, value: phase.rawValue)
        event.setIntegerValueField(Field.phaseAlias, value: phase.rawValue)
        event.setDoubleValueField(Field.progress, value: progress)
        event.setDoubleValueField(Field.position, value: trackpadPosition)
        event.setDoubleValueField(Field.velocity, value: velocity)
        event.setDoubleValueField(Field.zoomDelta, value: 3)
        event.setDoubleValueField(Field.timestamp, value: Double(mach_absolute_time()))

        guard let serialized = event.data else { return nil }
        var data = serialized as Data
        guard data.starts(with: [0, 0, 0, 2]) else { return nil }

        // macOS 27 also requires a serialized IOHID queue element with the gesture payload.
        var payload = Data()
        payload.appendInteger(event.timestamp == 0 ? mach_absolute_time() : event.timestamp)
        payload.appendInteger(UInt64(0)) // sender ID
        payload.appendInteger(UInt32(0)) // options
        payload.appendInteger(UInt32(0)) // attribute length
        payload.appendInteger(UInt32(phase == .ended ? 2 : 1))
        payload.appendInteger(UInt32(40)) // fluid-touch event size
        payload.appendInteger(UInt32(23)) // fluid-touch event type
        payload.appendInteger(UInt32(phase.rawValue) << 24)
        payload.appendInteger(UInt32(0)) // depth and reserved bytes
        payload.appendInteger(Int32(trackpadPosition * 65_536))
        payload.append(Data(count: 12)) // y, z, swipe mask
        payload.appendInteger(UInt16(1)) // horizontal motion
        payload.appendInteger(UInt16(3)) // primary Dock gesture
        payload.appendInteger(Int32(progress * 65_536))
        if phase == .ended {
            payload.appendInteger(UInt32(28)) // velocity event size
            payload.appendInteger(UInt32(9)) // velocity event type
            payload.appendInteger(UInt32(0)) // options
            payload.appendInteger(UInt32(1)) // depth and reserved bytes
            payload.appendInteger(Int32(velocity * 65_536))
            payload.append(Data(count: 8)) // y and z velocity
        }
        data.appendInteger(UInt16(payload.count), bigEndian: true)
        data.appendInteger(UInt16(4205), bigEndian: true)
        data.append(payload)
        return CGEvent(withDataAllocator: nil, data: data as CFData)
    }
}

private extension Data {
    mutating func appendInteger<T: FixedWidthInteger>(_ value: T, bigEndian: Bool = false) {
        var number = bigEndian ? value.bigEndian : value.littleEndian
        Swift.withUnsafeBytes(of: &number) { append(contentsOf: $0) }
    }
}
