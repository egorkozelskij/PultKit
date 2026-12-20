import AppKit
@preconcurrency import ScreenCaptureKit

@MainActor
final class SpacePreviews: ObservableObject {
    private typealias WindowCapture = @convention(c) (
        UInt32, UnsafeMutablePointer<CGWindowID>, UInt32, UInt32
    ) -> Unmanaged<CFArray>?

    private struct Frame {
        let image: NSImage
        let windowID: CGWindowID?
        let capturedAt: TimeInterval
    }

    private struct CaptureRequest {
        let system: Spaces
        let cards: [Space]
        let includesHiddenWindows: Bool
    }

    @Published private var frames: [String: Frame] = [:]
    @Published private(set) var authorized = false
    private var capture: Task<Void, Never>?
    private var pendingCapture: CaptureRequest?
    private var visibleDesktops: Set<String> = []
    private var cacheRevision = 0

    init(demoImages: [String: NSImage] = [:]) {
        frames = demoImages.mapValues { Frame(image: $0, windowID: nil, capturedAt: 0) }
        authorized = !demoImages.isEmpty
    }

    func image(for id: String) -> NSImage? { frames[id]?.image }

    func updatePermission() {
        let allowed = CGPreflightScreenCaptureAccess()
        if allowed != authorized { authorized = allowed }
        if !allowed, capture != nil || !frames.isEmpty { clear() }
    }

    func requestPermission() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        updatePermission()
        if !authorized, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func clear() {
        cancelCapture()
        cacheRevision &+= 1
        visibleDesktops.removeAll()
        if !frames.isEmpty { frames = [:] }
    }

    func cancelCapture() {
        pendingCapture = nil
        capture?.cancel()
    }

    func refresh(using system: Spaces, cards: [Space], includesHiddenWindows: Bool) {
        updatePermission()
        guard authorized else { return }
        pendingCapture = CaptureRequest(system: system, cards: cards, includesHiddenWindows: includesHiddenWindows)
        capture?.cancel()
        startPendingCapture()
    }

    private func startPendingCapture() {
        guard capture == nil, let pendingCapture else { return }
        self.pendingCapture = nil
        // Cancelling a task does not stop a capture already running in WindowServer.
        capture = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.captureFrames(pendingCapture)
            self.capture = nil
            self.startPendingCapture()
        }
    }

    private func captureFrames(_ request: CaptureRequest) async {
        let (system, cards, includesHiddenWindows) = (request.system, request.cards, request.includesHiddenWindows)
        // A quick dismissal needs no captures. A desktop transition needs time to settle.
        try? await Task.sleep(for: .milliseconds(includesHiddenWindows ? 100 : 350))
        guard !Task.isCancelled else { return }

        let revision = cacheRevision
        let available = system.snapshot()
        let visible = Set(available.filter(\.current).map(\.id))
        let desktops = Set(available.filter { $0.current && $0.fullscreenTileCount == nil }.map(\.id))
        let enteredDesktops = desktops.subtracting(visibleDesktops)
        var knownIDs = Set(available.map(\.id))
        let spaces = available + cards.filter { knownIDs.insert($0.id).inserted }
        let presented = Set(cards.map(\.id))
        let now = ProcessInfo.processInfo.systemUptime
        let selected = spaces.filter { space in
            if space.fullscreenTileCount != nil && space.windowID == nil { return false }
            if includesHiddenWindows, !presented.contains(space.id) { return false }
            let cached = frames[space.id]
            if visible.contains(space.id) {
                if includesHiddenWindows {
                    return cached?.windowID != space.windowID || now - (cached?.capturedAt ?? -.infinity) >= 2
                }
                return desktops.contains(space.id) && (enteredDesktops.contains(space.id) || cached == nil)
            }
            guard includesHiddenWindows, let window = space.windowID else { return false }
            // macOS's fallback for hidden Spaces retains an allocation per capture.
            // Reuse the snapshot until the window changes or becomes visible.
            return cached?.windowID != window
        }
        // Never show a previous window's thumbnail after macOS reuses its Space.
        var updated: [String: Frame] = [:]
        for space in spaces {
            if let cached = frames[space.id], cached.windowID == space.windowID { updated[space.id] = cached }
        }
        var changed = updated.count != frames.count
        let content = selected.contains(where: { visible.contains($0.id) })
            ? try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            : nil
        guard !Task.isCancelled else { return }
        let privateApps = content?.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier
        } ?? []
        for space in selected {
            guard !Task.isCancelled else { break }
            let image: CGImage?
            if visible.contains(space.id), let screen = system.screen(for: space.displayID),
               let id = Spaces.screenID(screen),
               let display = content?.displays.first(where: { $0.displayID == id }) {
                let filter = SCContentFilter(display: display, excludingApplications: privateApps, exceptingWindows: [])
                guard let size = Self.thumbnailSize(for: filter.contentRect.size) else { continue }
                let config = SCStreamConfiguration()
                config.width = Int(size.width)
                config.height = Int(size.height)
                config.showsCursor = false
                let captured = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard !Task.isCancelled else { break }
                guard system.snapshot().contains(where: {
                    $0.id == space.id && $0.current && $0.displayID == space.displayID
                }) else { continue }
                image = captured.flatMap(Self.makeThumbnail)
            } else if let windowID = space.windowID {
                image = await Task.detached(priority: .utility) {
                    autoreleasepool { Self.captureHiddenWindow(windowID) }
                }.value
            } else { continue }
            guard revision == cacheRevision else { return }
            guard let image else { continue }
            let thumbnail = NSSize(width: image.width, height: image.height)
            updated[space.id] = Frame(image: NSImage(cgImage: image, size: thumbnail),
                                      windowID: space.windowID, capturedAt: now)
            changed = true
        }
        // A dismissal can keep completed thumbnails. Disabling capture invalidates them.
        guard revision == cacheRevision else { return }
        if !Task.isCancelled { visibleDesktops = desktops }
        if changed { frames = updated }
    }

    nonisolated private static func thumbnailSize(for size: CGSize) -> CGSize? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 320 / size.width, 200 / size.height)
        return CGSize(width: max(1, (size.width * scale).rounded()),
                      height: max(1, (size.height * scale).rounded()))
    }

    // ScreenCaptureKit may refuse to render an inactive full-screen Space.
    // Ask WindowServer for that exact window, with the same screen recording permission.
    nonisolated private static func captureHiddenWindow(_ id: CGWindowID) -> CGImage? {
        guard CGPreflightScreenCaptureAccess(),
              let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY)
        else { return nil }
        defer { dlclose(library) }
        guard let connection = dlsym(library, "SLSMainConnectionID"),
              let symbol = dlsym(library, "CGSHWCaptureWindowList") else { return nil }
        let connectionID = unsafeBitCast(connection, to: (@convention(c) () -> UInt32).self)()
        let capture = unsafeBitCast(symbol, to: WindowCapture.self)
        let ignoreDisplayClipping: UInt32 = 1 << 11
        let fullWindow: UInt32 = 1 << 19
        var window = id
        guard let images = capture(connectionID, &window, 1, ignoreDisplayClipping | fullWindow)?
                .takeRetainedValue() as? [CGImage], let image = images.first else { return nil }
        return makeThumbnail(image)
    }

    // Cache a small bitmap owned by PultKit instead of the capture's backing surface.
    nonisolated private static func makeThumbnail(_ image: CGImage) -> CGImage? {
        guard let size = thumbnailSize(for: CGSize(width: image.width, height: image.height)),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}
