import Foundation

struct DisplayLayout: Codable, Equatable {
    var placements: [Placement] = []
    var zoom: Int = GridZoom.standard.rawValue
    var openCardsCollapsed = false
}

struct DisplayReturn: Codable, Equatable {
    let key: String
    let spaceID: String
    let window: WindowIdentity?

    init?(space: Space) {
        if space.bundleID != nil {
            guard let identity = space.windowIdentity else { return nil }
            window = identity
        } else {
            guard UUID(uuidString: space.id) != nil else { return nil }
            window = nil
        }
        key = Self.key(for: space)
        spaceID = space.id
    }

    static func key(for space: Space) -> String {
        space.bundleID.map { "app:" + $0 } ?? "space:" + space.id
    }

    static func key(for placement: Placement) -> String {
        placement.bundleID.map { "app:" + $0 } ?? "space:" + placement.spaceID
    }

    func matches(_ space: Space) -> Bool {
        if let window { return space.windowIdentity == window && Self.key(for: space) == key }
        return space.id == spaceID && space.bundleID == nil
    }

    func refersToSameSpace(as other: DisplayReturn) -> Bool {
        guard key == other.key else { return false }
        if let window { return window == other.window }
        return spaceID == other.spaceID
    }
}

@MainActor
final class DisplayLayouts {
    private struct Saved: Codable, Equatable {
        var grids: [String: DisplayLayout] = [:]
        var preferredDisplay: [String: String] = [:]
        var displaced: [String: [DisplayReturn]] = [:]
    }

    private let file: URL
    private var saved = Saved()
    private(set) var canWrite = true

    init(file: URL) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let stored = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            guard stored.grids.values.allSatisfy({ Board.validPlacements($0.placements) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            saved = stored
        } catch {
            canWrite = false
        }
    }

    var hasGrids: Bool { !saved.grids.isEmpty }
    var allShortcuts: [Shortcut] { saved.grids.values.flatMap { $0.placements.compactMap(\.shortcut) } }

    func layout(for display: String) -> DisplayLayout { saved.grids[display] ?? DisplayLayout() }

    @discardableResult
    func seed(_ layouts: [String: DisplayLayout]) -> Bool {
        guard !hasGrids else { return true }
        return update { $0.grids = layouts }
    }

    @discardableResult
    func save(_ layout: DisplayLayout, for display: String) -> Bool {
        update { $0.grids[display] = layout }
    }

    func recordManualMove(from source: Space, of moved: Space, to display: String, drop: BoardDropTarget?,
                          connected: Set<String>, replacingHiddenPin: String?) -> Bool {
        let sourceKey = DisplayReturn.key(for: source)
        let key = DisplayReturn.key(for: moved)
        let keys = Set([sourceKey, key])
        return update {
            let sourcePin = $0.grids[source.displayID]?.placements.first { DisplayReturn.key(for: $0) == sourceKey }
            var destination = $0.grids[display] ?? DisplayLayout()
            let existing = destination.placements.first { keys.contains(DisplayReturn.key(for: $0)) }
            if case .cell(let cell) = drop {
                destination.placements.removeAll { keys.contains(DisplayReturn.key(for: $0)) }
                if let occupant = destination.placements.firstIndex(where: { $0.cell == cell }) {
                    if let existing, existing.cell != cell {
                        destination.placements[occupant].cell = existing.cell
                    } else if destination.placements[occupant].spaceID == replacingHiddenPin {
                        destination.placements.remove(at: occupant)
                    }
                }
                // The window can finish moving after the user edits the destination cell.
                if !destination.placements.contains(where: { $0.cell == cell }) {
                    let shortcut = sourcePin?.shortcut ?? existing?.shortcut
                    let available = shortcut.flatMap { binding in
                        destination.placements.contains { $0.shortcut?.matches(binding) == true } ? nil : binding
                    }
                    destination.placements.append(Placement(spaceID: moved.id, bundleID: moved.bundleID, name: moved.name,
                        cell: cell, shortcut: available, windowIdentity: moved.windowIdentity,
                        kind: moved.bundleID == nil ? .desktop : .application))
                } else if let existing {
                    destination.placements.append(existing)
                }
            } else if drop == .openCards {
                destination.placements.removeAll { keys.contains(DisplayReturn.key(for: $0)) }
            } else if let existing, let index = destination.placements.firstIndex(of: existing) {
                destination.placements[index].windowIdentity = moved.windowIdentity
            }
            destination.placements.sort { $0.cell < $1.cell }
            $0.grids[display] = destination
            for other in connected where other != display {
                $0.grids[other]?.placements.removeAll { keys.contains(DisplayReturn.key(for: $0)) }
            }
            $0.preferredDisplay[key] = display
            if sourceKey != key { $0.preferredDisplay[sourceKey] = nil }
            for origin in Array($0.displaced.keys) {
                $0.displaced[origin]?.removeAll { keys.contains($0.key) }
            }
        }
    }

    func reconcileConnectedGrids(on displays: [String], for spaces: [Space]) -> [String: String] {
        let connected = Set(displays)
        var liveDisplays: [String: Set<String>] = [:]
        var focused: [String: String] = [:]
        for space in spaces where connected.contains(space.displayID) {
            let key = DisplayReturn.key(for: space)
            liveDisplays[key, default: []].insert(space.displayID)
            if space.current { focused[key] = space.displayID }
        }
        var pinnedDisplays: [String: [String]] = [:]
        for display in displays {
            for pin in layout(for: display).placements {
                let key = DisplayReturn.key(for: pin)
                if pinnedDisplays[key]?.last != display { pinnedDisplays[key, default: []].append(display) }
            }
        }
        var savedOwners: [String: String] = [:]
        for (key, pins) in pinnedDisplays {
            if let preferred = saved.preferredDisplay[key], connected.contains(preferred),
               pins.contains(preferred) || liveDisplays[key]?.contains(preferred) == true {
                savedOwners[key] = preferred
            } else if let returning = pins.first(where: { display in
                saved.displaced[display]?.contains { $0.key == key } == true &&
                    saved.preferredDisplay[key].map { !connected.contains($0) || $0 == display } != false
            }) {
                savedOwners[key] = returning
            } else {
                savedOwners[key] = pins.first { liveDisplays[key]?.contains($0) == true } ?? pins.first
            }
        }
        removeDuplicatePins(on: displays, keeping: savedOwners)

        // A connected grid can keep a pin while its window temporarily lives on a different display.
        // Render the live card there and suppress the unavailable copy until it returns.
        var owners = savedOwners
        for (key, live) in liveDisplays {
            let preferred = savedOwners[key] ?? saved.preferredDisplay[key]
            owners[key] = preferred.flatMap { live.contains($0) ? $0 : nil } ?? focused[key] ?? displays.first(where: live.contains)
        }
        return owners
    }

    private func removeDuplicatePins(on displays: [String], keeping owners: [String: String]) {
        let redundant = displays.flatMap { display in
            layout(for: display).placements.filter {
                owners[DisplayReturn.key(for: $0)].map { $0 != display } == true
            }.map { (display, $0) }
        }
        guard !redundant.isEmpty else { return }
        update { next in
            for (display, pin) in redundant {
                let key = DisplayReturn.key(for: pin)
                next.grids[display]?.placements.removeAll { $0.spaceID == pin.spaceID }
                guard let owner = owners[key], var layout = next.grids[owner], let binding = pin.shortcut,
                      let index = layout.placements.firstIndex(where: { DisplayReturn.key(for: $0) == key }),
                      layout.placements[index].shortcut == nil,
                      !layout.placements.contains(where: { $0.shortcut?.matches(binding) == true }) else { continue }
                layout.placements[index].shortcut = binding
                next.grids[owner] = layout
            }
        }
    }

    func rememberDisconnected(_ display: String, targets: [Space]) {
        let returns = targets.compactMap(DisplayReturn.init(space:))
        guard !returns.isEmpty else { return }
        update {
            var pending = $0.displaced[display] ?? []
            for target in returns {
                guard !$0.displaced.contains(where: { origin, others in
                    origin != display && others.contains(where: target.refersToSameSpace(as:))
                }) else { continue }
                pending.removeAll { $0.key == target.key }
                pending.append(target)
            }
            $0.displaced[display] = pending
        }
    }

    func pendingReturns(to display: String, connected: Set<String>) -> [DisplayReturn] {
        (saved.displaced[display] ?? []).filter { target in
            guard let preferred = saved.preferredDisplay[target.key] else { return true }
            return preferred == display || !connected.contains(preferred)
        }
    }

    func finishReturn(_ target: DisplayReturn, to display: String) {
        update { $0.displaced[display]?.removeAll { $0 == target } }
    }

    func replaceDesktop(_ oldID: String, with moved: Space) {
        update {
            let oldKey = "space:" + oldID
            if let preferred = $0.preferredDisplay.removeValue(forKey: oldKey) {
                $0.preferredDisplay[DisplayReturn.key(for: moved)] = preferred
            }
            for id in Array($0.grids.keys) {
                $0.displaced[id]?.removeAll { $0.key == oldKey }
                guard var layout = $0.grids[id],
                      let index = layout.placements.firstIndex(where: { $0.spaceID == oldID && $0.bundleID == nil }),
                      !layout.placements.contains(where: { $0.spaceID == moved.id }) else { continue }
                let old = layout.placements[index]
                layout.placements[index] = Placement(spaceID: moved.id, bundleID: nil, name: moved.name,
                                                     cell: old.cell, shortcut: old.shortcut, kind: .desktop)
                $0.grids[id] = layout
            }
        }
    }

    @discardableResult
    private func update(_ change: (inout Saved) -> Void) -> Bool {
        guard canWrite else { return false }
        var next = saved
        change(&next)
        guard next != saved else { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(next).write(to: file, options: .atomic)
            saved = next
            return true
        } catch {
            return false
        }
    }
}
