import AppKit
import SwiftUI

@MainActor
enum DemoArtwork {
    static func render(to file: URL, support: Bool) throws {
        let renderer = ImageRenderer(content: support ? AnyView(supportArtwork) : AnyView(boardArtwork))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: file, options: .atomic)
    }

    private static var supportArtwork: some View {
        SupportView(renderingPreview: true)
            .frame(width: 535, height: 282)
            .background(.black.opacity(0.65))
            .clipShape(RoundedRectangle(cornerRadius: 19))
            .overlay {
                RoundedRectangle(cornerRadius: 19)
                    .strokeBorder(.white.opacity(0.20))
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 30)
            .environment(\.colorScheme, .dark)
            .background { backdrop }
    }

    private static var boardArtwork: some View {
        BoardView(board: Board(demo: true), choose: { _ in },
                  close: {}, enableKeyboard: {}, renderingPreview: true)
            .frame(width: 960, height: 402)
            .background {
                LinearGradient(colors: [
                    Color(red: 0.19, green: 0.22, blue: 0.26),
                    Color(red: 0.10, green: 0.12, blue: 0.15)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .clipShape(RoundedRectangle(cornerRadius: 19))
            .overlay {
                RoundedRectangle(cornerRadius: 19)
                    .strokeBorder(.white.opacity(0.20))
            }
            .shadow(color: .black.opacity(0.52), radius: 25, y: 10)
            .padding(.horizontal, 46)
            .padding(.vertical, 42)
            .background { backdrop }
            .environment(\.locale, Locale(identifier: "en"))
    }

    private static var backdrop: some View {
        ZStack {
            Color(red: 0.075, green: 0.095, blue: 0.17)
            RadialGradient(colors: [Color(red: 0.10, green: 0.46, blue: 0.65), .clear],
                           center: .topLeading, startRadius: 22, endRadius: 720)
            RadialGradient(colors: [Color(red: 0.47, green: 0.24, blue: 0.64), .clear],
                           center: .bottomTrailing, startRadius: 20, endRadius: 630)
        }
    }
}
