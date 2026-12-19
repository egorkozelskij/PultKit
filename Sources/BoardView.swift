import AppKit
import SwiftUI

struct BoardView: View {
    @ObservedObject var board: Board
    @ObservedObject var previews = SpacePreviews()
    let choose: (String) -> Void
    let close: () -> Void
    let enableKeyboard: () -> Void
    var openSettings: () -> Void = {}
    var updatePanelLayout: (Bool) -> Void = { _ in }
    var moveToDisplay: (String, String) -> Void = { _, _ in }
    var droppedOutsideBoard: (String) -> Void = { _ in }
    var renderingPreview = false
    @FocusState private var searchFocused: Bool
    @State private var moving: String?
    @State private var assigning: String?
    @GestureState private var dragging: String?
    @GestureState private var dropCell: Cell?
    @State private var gridGeometry = GridGeometry(frame: .zero, visible: .zero)

    private struct GridGeometry: Equatable {
        let frame: CGRect
        let visible: CGRect
    }

    private let boardSpace = "spaceboard-panel"
    private let gridHorizontalPadding: CGFloat = 21
    private let gridVerticalPadding: CGFloat = 17

    private let accent = Color.white.opacity(0.91)
    private let selectionColor = Color(nsColor: .systemBlue)
    private let selectionBorderWidth: CGFloat = 2.25
    private let tile = Color.white.opacity(0.068)
    private let edge = Color.white.opacity(0.13)
    private var gridSpacing: CGFloat { board.gridSpacing }
    private var cardPadding: CGFloat { max(4, 9 * board.gridZoom.scale) }
    private var iconSize: CGFloat { max(12, 21 * board.gridZoom.scale) }
    private var titleSize: CGFloat { max(8, 12 * board.gridZoom.scale) }
    private var detailSize: CGFloat { max(7, 10 * board.gridZoom.scale) }
    private var indicatorSize: CGFloat { max(4, 6 * board.gridZoom.scale) }

    var body: some View {
        VStack(spacing: 0) {
            header.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider().overlay(edge)
            if board.spaces.isEmpty, board.placements.isEmpty, !board.editing {
                ContentUnavailableView("Spaces are unavailable", systemImage: "rectangle.on.rectangle.slash",
                                       description: Text("Reopen the board after connecting a display."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid
            }
            Divider().overlay(edge)
            footer.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .coordinateSpace(name: boardSpace)
        .background {
            Color.black.opacity(0.21)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.055), .clear],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { searchFocused = !board.editing }
        .onChange(of: board.editing) { _, editing in
            searchFocused = !editing
            assigning = nil
            moving = nil
            updatePanelLayout(editing)
        }
        .onChange(of: board.gridZoom) { _, _ in updatePanelLayout(false) }
        .onChange(of: board.openCardsCollapsed) { _, collapsed in
            if collapsed { assigning = nil }
            updatePanelLayout(!collapsed)
        }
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
        let placements = Dictionary(uniqueKeysWithValues: board.placements.map { ($0.cell, $0) })
        let matches = Set(board.matches.map(\.id))
        let openCards = board.openCards
        let columns = board.columns
        let tracks = Array(repeating: GridItem(.flexible(minimum: 0), spacing: gridSpacing), count: columns)
        let content = LazyVGrid(columns: tracks, alignment: .leading, spacing: gridSpacing) {
            ForEach(0..<(board.rows * columns), id: \.self) { position in
                let cell = Cell(row: position / columns, column: position % columns)
                let location = placements[cell]
                cellView(cell, location, location.flatMap { board.pinnedTargets[$0.spaceID] }, matches)
            }
        }
        .id(board.gridZoom)
        .padding(.horizontal, gridHorizontalPadding).padding(.vertical, gridVerticalPadding)
        .onGeometryChange(for: GridGeometry.self) { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let visible = geometry.bounds(of: .scrollView).map { bounds.intersection($0) } ?? bounds
            return GridGeometry(frame: geometry.frame(in: .named(boardSpace)), visible: visible)
        } action: { gridGeometry = $0 }
        return Group {
            if renderingPreview {
                content.frame(maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 0) {
                    GeometryReader { viewport in
                        let width = viewport.size.width
                        let usable = max(0, width - 2 * gridHorizontalPadding + gridSpacing)
                        let extra = max(0, columns - board.preferredColumns)
                        let gridWidth = width + usable * CGFloat(extra) / CGFloat(board.preferredColumns)
                        ScrollViewReader { reader in
                            ScrollView([.vertical, .horizontal]) {
                                content.frame(width: gridWidth)
                            }
                            .defaultScrollAnchor(.topLeading)
                            .onChange(of: board.selected) { _, selected in
                                if let selected, selected.hasPrefix("pin:") { reader.scrollTo(selected) }
                            }
                        }
                    }
                    .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.12).onEnded {
                        board.magnifyGrid(by: $0.magnification)
                    })
                    if board.editing || !openCards.isEmpty {
                        Divider().overlay(edge)
                        openCardStrip(openCards).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func openCardStrip(_ cards: [BoardCard]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { board.toggleOpenCards() } label: {
                HStack {
                    Text("Open apps and desktops")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 8)
                    Image(systemName: board.openCardsCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, gridHorizontalPadding)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(localized(board.openCardsCollapsed ? "Collapsed" : "Expanded")))
            if !board.openCardsCollapsed { openCardStripContents(cards) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func openCardStripContents(_ cards: [BoardCard]) -> some View {
        if cards.isEmpty {
            Text("No open apps or desktops")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, gridHorizontalPadding)
                .padding(.bottom, 10)
        } else {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: gridSpacing) {
                        ForEach(cards) { item in
                            openCard(item).frame(width: board.stripCardWidth)
                        }
                    }
                    .padding(.horizontal, gridHorizontalPadding)
                    .padding(.bottom, 8)
                }
                .onChange(of: board.selected) { _, selected in
                    if let selected, !selected.hasPrefix("pin:") { reader.scrollTo(selected) }
                }
            }
            .frame(height: board.cardHeight + 8)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private func cellView(_ cell: Cell, _ placement: Placement?, _ space: Space?,
                          _ matches: Set<String>) -> some View {
        Group {
            if let placement, let space, matches.contains(placement.selectionID) {
                let item = BoardCard(space: space, placement: placement)
                if !renderingPreview {
                    card(item)
                        .highPriorityGesture(layoutDrag(id: item.id, placement: placement, space: space))
                        .contextMenu { cardActions(item) }
                } else {
                    card(item)
                        .contextMenu { cardActions(item) }
                }
            } else if let placement, space == nil, board.query.isEmpty {
                if board.editing {
                    Button { edit(placement) } label: { unavailableCard(placement) }
                        .buttonStyle(.plain)
                        .highPriorityGesture(layoutDrag(id: placement.selectionID, placement: placement))
                        .contextMenu {
                            Button("Remove from grid") { board.removePin(placement) }
                        }
                } else {
                    unavailableCard(placement)
                        .highPriorityGesture(layoutDrag(id: placement.selectionID, placement: placement))
                }
            } else if board.editing, moving != nil || assigning != nil {
                Button {
                    if let moving {
                        board.move(moving, to: cell)
                        self.moving = nil
                    } else if let assigning, let target = board.target(for: assigning), board.assign(target, to: cell) {
                        self.assigning = nil
                    }
                } label: {
                    emptyCell.overlay(Image(systemName: "plus").foregroundStyle(accent))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(localized("Row %d, column %d", cell.row + 1, cell.column + 1)))
            } else {
                emptyCell.accessibilityHidden(true)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: board.cardHeight)
        .clipped()
        .id(placement?.selectionID ?? "cell:\(cell.row):\(cell.column)")
        .overlay {
            if dropCell == cell, placement?.selectionID != dragging {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(accent, lineWidth: 1.4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func unavailableCard(_ placement: Placement) -> some View {
        let isSelected = board.recording == placement.spaceID
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let icon = board.icon(for: placement) {
                    Image(nsImage: icon).resizable().frame(width: iconSize, height: iconSize)
                        .saturation(0.5).opacity(0.58)
                } else {
                    Image(systemName: placement.bundleID == nil ? "macwindow" : "app")
                        .font(.system(size: iconSize * 0.76)).frame(width: iconSize, height: iconSize).foregroundStyle(.secondary)
                }
                Spacer()
                if let shortcut = placement.shortcut {
                    Text(shortcut.label).font(.system(size: detailSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Circle()
                    .fill(Color(red: 0.94, green: 0.33, blue: 0.36))
                    .frame(width: indicatorSize, height: indicatorSize)
            }
            Spacer(minLength: 0)
            Text(placement.name).font(.system(size: titleSize, weight: .semibold)).lineLimit(1)
                .foregroundStyle(.secondary)
        }
        .padding(cardPadding)
        .frame(maxWidth: .infinity)
        .frame(height: board.cardHeight)
        .background(tile.opacity(0.64), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? selectionColor : edge.opacity(0.65),
                              lineWidth: isSelected ? selectionBorderWidth : 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(placement.name)
        .accessibilityValue(Text("No open window"))
        .help(localized("No open window"))
    }

    private func edit(_ placement: Placement) {
        if let moving {
            board.move(moving, to: placement.cell)
            self.moving = nil
        } else if let assigning, let target = board.target(for: assigning) {
            if board.assign(target, to: placement.cell) { self.assigning = nil }
        } else {
            board.recording = placement.spaceID
            board.selected = placement.selectionID
            board.status = nil
        }
    }

    private func layoutDrag(id: String, placement: Placement?, space: Space? = nil) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(boardSpace))
            .updating($dragging) { _, state, _ in state = id }
            .updating($dropCell) { value, state, _ in
                state = dropDestination(at: value.location, movingPin: placement != nil)
            }
            .onEnded { value in
                if let destination = dropDestination(at: value.location, movingPin: placement != nil) {
                    if let placement { board.move(placement.spaceID, to: destination) }
                    else if let space, board.assign(space, to: destination) { board.selectSpace(space.id) }
                } else if !board.editing, let space, space.windowTarget == nil, NSScreen.screens.count > 1 {
                    droppedOutsideBoard(space.id)
                }
            }
    }

    private func dropDestination(at location: CGPoint, movingPin: Bool) -> Cell? {
        let point = CGPoint(x: location.x - gridGeometry.frame.minX, y: location.y - gridGeometry.frame.minY)
        let columns = board.columns
        let width = gridGeometry.frame.width - 2 * gridHorizontalPadding
        let x = point.x - gridHorizontalPadding
        let y = point.y - gridVerticalPadding
        guard gridGeometry.visible.contains(point), x >= 0, x < width, y >= 0 else { return nil }
        let step = (width + gridSpacing) / CGFloat(columns)
        let column = Int((x + gridSpacing / 2) / step)
        let row = Int((y + gridSpacing / 2) / (board.cardHeight + gridSpacing))
        guard column < columns, row < board.rows else { return nil }
        let cell = Cell(row: row, column: column)
        return movingPin || !board.placements.contains(where: { $0.cell == cell }) ? cell : nil
    }

    private var emptyCell: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(edge.opacity(board.editing || dragging != nil ? 1 : 0.36),
                          style: StrokeStyle(lineWidth: 1, dash: board.editing || dragging != nil ? [4, 4] : []))
            .frame(height: board.cardHeight)
            .contentShape(Rectangle())
    }

    private func openCard(_ item: BoardCard) -> some View {
        card(item)
            .highPriorityGesture(layoutDrag(id: item.id, placement: nil, space: item.space))
            .contextMenu { cardActions(item) }
    }

    private func card(_ item: BoardCard) -> some View {
        let space = item.space
        let shortcut = item.placement?.shortcut
        let windowCount = board.windows(for: item).count
        let isEditingCard = item.placement.map { board.recording == $0.spaceID } ?? false
        let highlighted = board.selected == item.id || isEditingCard || dragging == item.id || assigning == space.id
        return Button {
            if !board.editing {
                choose(item.id)
            } else if let placement = item.placement {
                edit(placement)
            } else {
                selectForPin(space)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    if let image = space.app?.icon ?? space.previewIcon {
                        Image(nsImage: image).resizable().frame(width: iconSize, height: iconSize)
                    } else {
                        Image(systemName: space.previewSymbol ?? "macwindow").font(.system(size: iconSize * 0.73))
                            .frame(width: iconSize, height: iconSize).foregroundStyle(accent)
                    }
                    Spacer(minLength: 0)
                    if windowCount > 1, board.gridZoom.scale >= 0.7 {
                        Label("\(windowCount)", systemImage: "square.on.square")
                            .font(.system(size: detailSize - 1, weight: .medium))
                            .foregroundStyle(.secondary)
                            .help("Windows")
                    }
                    if let shortcut {
                        Text(shortcut.label)
                            .font(.system(size: detailSize, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .foregroundStyle(accent)
                    }
                    if space.current {
                        Circle().fill(accent).frame(width: indicatorSize, height: indicatorSize)
                            .accessibilityLabel("Current Space")
                    }
                }
                Spacer(minLength: 0)
                Text(space.name).font(.system(size: titleSize, weight: .semibold)).lineLimit(1)
                if board.showsDisplayNames {
                    Text(space.displayName.localizedCaseInsensitiveContains("Retina") ? "Retina" : space.displayName)
                        .font(.system(size: detailSize)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .padding(cardPadding)
            .frame(maxWidth: .infinity)
            .frame(height: board.cardHeight)
            .background(highlighted ? selectionColor.opacity(0.15) : tile, in: RoundedRectangle(cornerRadius: 10))
            .background {
                if board.thumbnailsEnabled, !renderingPreview, let preview = previews.image(for: space.id) {
                    GeometryReader { geometry in
                        Image(nsImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.52), .black.opacity(0.15), .black.opacity(0.88)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(highlighted ? selectionColor : edge,
                                  lineWidth: highlighted ? selectionBorderWidth : 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("\(space.name) · \(space.displayName)")
        .accessibilityLabel(space.name)
        .accessibilityHint(space.displayName)
        .accessibilityAddTraits(highlighted ? [.isSelected] : [])
        .id(item.id)
    }

    private func selectForPin(_ space: Space) {
        board.recording = nil
        board.status = nil
        moving = nil
        assigning = space.id
    }

    @ViewBuilder
    private func cardActions(_ item: BoardCard) -> some View {
        let windows = board.windows(for: item)
        if windows.count > 1 {
            Menu("Windows") {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    let name = window.windowTitle.flatMap { $0.isEmpty ? nil : $0 } ?? localized("Window %d", index + 1)
                    Button {
                        if board.editing { selectForPin(window) }
                        else { choose(window.id) }
                    } label: {
                        Text(verbatim: name)
                    }
                }
            }
        }
        if board.editing, let placement = item.placement {
            Button("Remove from grid") { board.removePin(placement) }
        }
        if !board.editing, item.space.windowTarget == nil, NSScreen.screens.count > 1 {
            displayMenu(for: item.space)
        }
    }

    private func displayMenu(for space: Space) -> some View {
        Menu("Move to display") {
            ForEach(board.system.displays.filter { $0.id != space.displayID }, id: \.id) { display in
                Button {
                    moveToDisplay(space.id, display.id)
                } label: {
                    Text(verbatim: display.name)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if dragging != nil {
                Text("Drop on the grid to pin or move a card.").foregroundStyle(accent)
            } else if let status = board.status {
                Text(status).foregroundStyle(accent)
            } else if let assigning, let candidate = board.target(for: assigning) {
                Text(localized("Choose a cell for “%@”", candidate.name)).foregroundStyle(accent)
                Button("Cancel") { self.assigning = nil }.buttonStyle(.borderless)
            } else if moving != nil {
                Text("Choose a destination cell.").foregroundStyle(accent)
                Button("Cancel") { moving = nil }.buttonStyle(.borderless)
            } else if let id = board.recording, let placement = board.placements.first(where: { $0.spaceID == id }) {
                Text(localized("Press a shortcut for “%@”", placement.name)).foregroundStyle(accent)
                Button("Move") {
                    moving = id
                    board.recording = nil
                }
                .buttonStyle(.borderless)
                Button("Remove shortcut") { board.clearShortcut() }
                    .buttonStyle(.borderless)
            } else if board.editing && !board.openCardsCollapsed {
                Text("Select an app or desktop below, then choose a cell. Drag pinned cards to rearrange them.")
            } else if board.editing {
                Text("Drag pinned cards to rearrange them.")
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
            zoomControls
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 21).frame(height: 37)
    }

    private var zoomControls: some View {
        HStack(spacing: 0) {
            Button { board.stepZoom(by: -1) } label: {
                Image(systemName: "minus").frame(width: 24, height: 24)
            }
            .accessibilityLabel("Zoom out")
            .help("Zoom out")
            .disabled(board.gridZoom == .smallest)
            Button { board.gridZoom = .standard } label: {
                Text("\(board.gridZoom.rawValue)%").monospacedDigit().frame(minWidth: 42, minHeight: 24)
            }
            .accessibilityLabel("Reset grid zoom")
            .accessibilityValue(Text("\(board.gridZoom.rawValue)%"))
            .help("Reset grid zoom")
            Button { board.stepZoom(by: 1) } label: {
                Image(systemName: "plus").frame(width: 24, height: 24)
            }
            .accessibilityLabel("Zoom in")
            .help("Zoom in")
            .disabled(board.gridZoom == .largest)
        }
        .buttonStyle(.plain)
        .foregroundStyle(accent)
        .background(tile, in: RoundedRectangle(cornerRadius: 6))
        .fixedSize()
    }
}
