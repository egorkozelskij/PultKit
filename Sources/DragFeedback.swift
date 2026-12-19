import AppKit
import SwiftUI

@MainActor
final class DragFeedback {
    private var previewPanel: FeedbackPanel?
    private var outlinePanel: FeedbackPanel?
    private var previewID: String?
    private let previewSize = CGSize(width: 232, height: 148)

    var isDragging: Bool { previewID != nil }

    func update(space: Space, thumbnail: () -> NSImage?, pointer: CGPoint, screen: NSScreen, outlinesScreen: Bool) {
        let preview = previewPanel ?? FeedbackPanel(levelOffset: 2)
        previewPanel = preview
        if previewID != space.id {
            previewID = space.id
            preview.contentView = NSHostingView(rootView: DragThumbnail(
                name: space.name, icon: space.app?.icon ?? space.previewIcon, thumbnail: thumbnail()
            ).frame(width: previewSize.width, height: previewSize.height))
        }
        let visible = screen.visibleFrame
        let bounds = CGRect(
            x: min(max(pointer.x + 16, visible.minX), max(visible.minX, visible.maxX - previewSize.width)),
            y: min(max(pointer.y - previewSize.height - 14, visible.minY), max(visible.minY, visible.maxY - previewSize.height)),
            width: previewSize.width, height: previewSize.height
        )
        if preview.frame.size != bounds.size { preview.setFrame(bounds, display: true) }
        else if preview.frame.origin != bounds.origin { preview.setFrameOrigin(bounds.origin) }
        if !preview.isVisible { preview.orderFrontRegardless() }

        guard outlinesScreen else {
            outlinePanel?.orderOut(nil)
            return
        }
        let outline = outlinePanel ?? FeedbackPanel(levelOffset: 1)
        if outlinePanel == nil {
            outline.contentView = NSHostingView(rootView:
                RoundedRectangle(cornerRadius: 19)
                    .strokeBorder(.blue, lineWidth: 3)
                    .shadow(color: .blue.opacity(0.65), radius: 5)
                    .padding(4)
                    .accessibilityHidden(true)
            )
            outlinePanel = outline
        }
        let frame = screen.frame.insetBy(dx: 5, dy: 5)
        if outline.frame != frame { outline.setFrame(frame, display: true) }
        if !outline.isVisible { outline.orderFrontRegardless() }
    }

    func hide() {
        outlinePanel?.close()
        outlinePanel = nil
        previewPanel?.orderOut(nil)
        previewPanel?.contentView = nil
        previewID = nil
    }
}

@MainActor
private final class FeedbackPanel: NSPanel {
    init(levelOffset: Int) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + levelOffset)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct DragThumbnail: View {
    let name: String
    let icon: NSImage?
    let thumbnail: NSImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomLeading) {
                Color(white: 0.13)
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .center, endPoint: .bottom)
                } else {
                    appIcon(size: 66)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 17)
                }
                HStack(spacing: 7) {
                    if thumbnail != nil { appIcon(size: 21) }
                    Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(11)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.45)) }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func appIcon(size: CGFloat) -> some View {
        if let icon {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "macwindow").font(.system(size: size * 0.8)).foregroundStyle(.white)
                .frame(width: size, height: size)
        }
    }
}
