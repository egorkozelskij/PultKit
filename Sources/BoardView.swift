import AppKit
import SwiftUI

struct BoardView: View {
    @ObservedObject var board: Board
    let choose: (String) -> Void
    let close: () -> Void
    let enableKeyboard: () -> Void
    var openSettings: () -> Void = {}
    var renderingPreview = false
    @FocusState private var searchFocused: Bool
    @State private var moving: String?

    private let accent = Color.white.opacity(0.91)
    private let tile = Color.white.opacity(0.068)
    private let edge = Color.white.opacity(0.13)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(edge)
            if board.spaces.isEmpty {
                ContentUnavailableView("Spaces are unavailable", systemImage: "rectangle.on.rectangle.slash",
                                       description: Text("Reopen the board after connecting a display."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid
            }
            Divider().overlay(edge)
            footer
        }
        .background {
            Color.black.opacity(0.21)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.055), .clear],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { searchFocused = !board.editing }
        .onChange(of: board.editing) { _, editing in searchFocused = !editing }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if !board.editing {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    if renderingPreview {
                        Text("Search Spaces")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("Search Spaces", text: $board.query)
                            .textFieldStyle(.plain)
                            .focused($searchFocused)
                            .accessibilityLabel("Search Spaces")
                    }
                    if !board.query.isEmpty {
                        Button { board.query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: 345)
                .background(tile, in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer(minLength: 10)
            Button {
                board.recording = nil
                moving = nil
                board.query = ""
                board.status = nil
                board.editing.toggle()
            } label: {
                if board.editing {
                    Label("Done", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(tile, in: RoundedRectangle(cornerRadius: 7))
                } else {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 32, height: 30)
                        .background(tile, in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .accessibilityLabel(Text(board.editing ? localized("Done") : localized("Edit layout")))
            .help(Text(board.editing ? localized("Finish editing") : localized("Arrange Spaces and assign shortcuts")))
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 32, height: 30)
                    .background(tile, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .accessibilityLabel("Settings…")
            .help("Settings…")
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 30)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 21).frame(height: 55)
    }

    private var grid: some View {
        let visible = Dictionary(uniqueKeysWithValues: board.spaces.map { ($0.id, $0) })
        let placements = Dictionary(uniqueKeysWithValues: board.placements.map { ($0.cell, $0) })
        let matches = Set(board.matches.map(\.id))
        let columns = board.columns
        let content = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns),
                                alignment: .leading, spacing: 10) {
            ForEach(0..<(board.rows * columns), id: \.self) { position in
                let cell = Cell(row: position / columns, column: position % columns)
                let location = placements[cell]
                cellView(cell, location, location.flatMap { visible[$0.spaceID] }, matches)
            }
        }
        .padding(.horizontal, 21).padding(.vertical, 17)
        return Group {
            if renderingPreview {
                content.frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { reader in
                    ScrollView { content }
                    .onChange(of: board.selected) { _, selected in
                        guard let selected else { return }
                        reader.scrollTo(selected)
                    }
                }
                .defaultScrollAnchor(.top)
                .frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func cellView(_ cell: Cell, _ placement: Placement?, _ space: Space?,
                          _ matches: Set<String>) -> some View {
        let content = Group {
            if let space, matches.contains(space.id) {
                if board.editing {
                    card(space, shortcut: placement?.shortcut)
                        .draggable(space.id)
                } else {
                    card(space, shortcut: placement?.shortcut)
                }
            } else if board.editing, let placement {
                VStack(alignment: .leading, spacing: 5) {
                    Text(placement.name).lineLimit(1)
                    Text("Currently unavailable").font(.caption2)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                .padding(.horizontal, 9)
                .background(tile.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            } else if let moving {
                Button {
                    board.move(moving, to: cell)
                    self.moving = nil
                } label: {
                    emptyCell.overlay(Image(systemName: "plus").foregroundStyle(accent))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(localized("Row %d, column %d", cell.row + 1, cell.column + 1)))
            } else {
                emptyCell.accessibilityHidden(true)
            }
        }
        .id(space?.id ?? "cell:\(cell.row):\(cell.column)")
        if renderingPreview {
            content
        } else {
            content.dropDestination(for: String.self) { ids, _ in
                guard board.editing, let id = ids.first else { return false }
                board.move(id, to: cell)
                return true
            }
        }
    }

    private var emptyCell: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(edge.opacity(board.editing ? 1 : 0.27),
                          style: StrokeStyle(lineWidth: 1, dash: board.editing ? [4, 4] : []))
            .frame(height: 82)
            .contentShape(Rectangle())
    }

    private func card(_ space: Space, shortcut: Shortcut?) -> some View {
        let highlighted = board.selected == space.id || board.recording == space.id
        return Button {
            if let moving, let cell = board.placements.first(where: { $0.spaceID == space.id })?.cell {
                board.move(moving, to: cell)
                self.moving = nil
            } else if board.editing {
                board.recording = space.id
                board.selected = space.id
                board.status = nil
            } else {
                choose(space.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    if let image = space.app?.icon ?? space.previewIcon {
                        Image(nsImage: image).resizable().frame(width: 21, height: 21)
                    } else {
                        Image(systemName: space.previewSymbol ?? "macwindow").font(.system(size: 15))
                            .frame(width: 21, height: 21).foregroundStyle(accent)
                    }
                    Spacer(minLength: 0)
                    if let shortcut {
                        Text(shortcut.label)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .foregroundStyle(accent)
                    }
                    if space.current {
                        Circle().fill(accent).frame(width: 6, height: 6)
                            .accessibilityLabel("Current Space")
                    }
                }
                Spacer(minLength: 0)
                Text(space.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if board.showsDisplayNames {
                    Text(space.displayName.localizedCaseInsensitiveContains("Retina") ? "Retina" : space.displayName)
                        .font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity)
            .frame(height: 82)
            .background(highlighted ? accent.opacity(0.12) : tile, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(highlighted ? accent : edge, lineWidth: highlighted ? 1.4 : 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("\(space.name) · \(space.displayName)")
        .accessibilityLabel(space.name)
        .accessibilityHint(space.displayName)
        .accessibilityAddTraits(highlighted ? [.isSelected] : [])
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let status = board.status {
                Text(status).foregroundStyle(accent)
            } else if moving != nil {
                Text("Choose a destination cell.").foregroundStyle(accent)
                Button("Cancel") { moving = nil }.buttonStyle(.borderless)
            } else if let id = board.recording, let space = board.spaces.first(where: { $0.id == id }) {
                Text(localized("Press a shortcut for “%@”", space.name)).foregroundStyle(accent)
                Button("Move") {
                    moving = id
                    board.recording = nil
                }
                .buttonStyle(.borderless)
                Button("Remove shortcut") { board.clearShortcut() }
                    .buttonStyle(.borderless)
            } else if board.editing {
                Text("Drag a card to move it, or click it to assign a shortcut.")
            } else if !board.query.isEmpty && board.matches.isEmpty {
                Text("No matching Spaces.")
            } else {
                Text("← ↑ ↓ →  Select    ⇥  Next    ↵  Open")
                    .fontDesign(.monospaced)
            }
            Spacer()
            if !board.authorized {
                Button("Allow Space switching") { board.system.requestAccess() }
            } else if !board.keyboardEnabled {
                Button("Enable ⌘Tab") { enableKeyboard() }
            } else if !board.keyboardAvailable {
                Button("Allow keyboard shortcuts") { enableKeyboard() }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 21).frame(height: 37)
    }
}
