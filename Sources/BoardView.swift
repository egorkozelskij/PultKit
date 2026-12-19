import AppKit
import SwiftUI

enum BoardDropTarget: Equatable {
    case cell(Cell)
    case openCards
}

struct BoardDropZones: Equatable {
    struct Grid: Equatable {
        var frame: CGRect = .zero
        var visible: CGRect = .zero
    }

    var grid = Grid()
    var strip: CGRect = .zero
    static let horizontalPadding: CGFloat = 21
    static let verticalPadding: CGFloat = 17

    @MainActor
    func target(at location: CGPoint, in board: Board) -> BoardDropTarget? {
        if strip.contains(location) { return .openCards }
        let point = CGPoint(x: location.x - grid.frame.minX, y: location.y - grid.frame.minY)
        let width = grid.frame.width - 2 * Self.horizontalPadding
        let x = point.x - Self.horizontalPadding
        let y = point.y - Self.verticalPadding
        guard grid.visible.contains(point), x >= 0, x < width, y >= 0 else { return nil }
        let step = (width + board.gridSpacing) / CGFloat(board.columns)
        let column = Int((x + board.gridSpacing / 2) / step)
        let row = Int(y / (board.gridCardHeight + board.gridSpacing))
        guard column < board.columns, row < board.rows else { return nil }
        return .cell(Cell(row: row, column: column))
    }
}

struct ShortcutHint {
    struct Candidate {
        let placement: Placement
        let shortcut: Shortcut
        let space: Space?
    }

    let filter: ShortcutHintFilter
    let candidates: [Candidate]
    let columns: Int
}

private struct CardContextMenu: ViewModifier {
    let makeMenu: () -> NSMenu

    func body(content: Content) -> some View {
        content
            .overlay(MenuAnchor(makeMenu: makeMenu))
            .accessibilityAction(.showMenu) {
                makeMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
    }

    // Build the native menu on demand to avoid SwiftUI retaining detached card responders.
    private struct MenuAnchor: NSViewRepresentable {
        let makeMenu: () -> NSMenu

        func makeNSView(context: Context) -> Anchor { Anchor() }

        func updateNSView(_ view: Anchor, context: Context) { view.makeMenu = makeMenu }

        static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.makeMenu = nil }

        final class Anchor: NSView {
            var makeMenu: (() -> NSMenu)?

            override func hitTest(_ point: NSPoint) -> NSView? {
                guard let event = NSApp.currentEvent,
                      event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
                else { return nil }
                return super.hitTest(point)
            }

            override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

            override func mouseDown(with event: NSEvent) {
                if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            }
        }
    }
}

struct BoardView: View {
    @ObservedObject var board: Board
    @ObservedObject var previews = SpacePreviews()
    let choose: (String) -> Void
    let close: () -> Void
    let enableKeyboard: () -> Void
    var openSettings: () -> Void = {}
    var focusForShortcutRecording: () -> Void = {}
    var applyMissionControlOrder: () -> Void = {}
    var updatePanelLayout: (Bool) -> Void = { _ in }
    var moveToDisplay: (String, String) -> Void = { _, _ in }
    var droppedOutsideBoard: (String) -> Void = { _ in }
    var trackExternalDrop: (String?) -> Void = { _ in }
    var updateDropZones: (BoardDropZones) -> Void = { _ in }
    var shortcutHint: ShortcutHint?
    var chooseHint: (Shortcut) -> Void = { _ in }
    @FocusState private var searchFocused: Bool
    @State private var moving: String?
    @State private var assigning: String?
    @GestureState private var dragging: String?
    @GestureState private var localDrop: BoardDropTarget?
    @State private var dropZones = BoardDropZones()

    private let boardSpace = "spaceboard-panel"
    private let gridHorizontalPadding = BoardDropZones.horizontalPadding
    private let gridVerticalPadding = BoardDropZones.verticalPadding

    private let accent = Color.white.opacity(0.91)
    private let selectionColor = Color(nsColor: .systemBlue)
    private let selectionBorderWidth: CGFloat = 2.25
    private let tile = Color.white.opacity(0.068)
    private let edge = Color.white.opacity(0.13)
    private var gridSpacing: CGFloat { board.gridSpacing }
    private var cardMetrics: BoardCardMetrics { board.cardMetrics }
    private var indicatorSize: CGFloat { max(4, 6 * board.gridZoom.scale) }

    var body: some View {
        Group {
            if let shortcutHint {
                shortcutHintContent(shortcutHint)
            } else {
                standardBoard
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var standardBoard: some View {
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
            openCardStrip(board.openCards).fixedSize(horizontal: false, vertical: true)
            Divider().overlay(edge)
            footer.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .padding(board.fullDisplayLayout?.insets ?? EdgeInsets())
        .coordinateSpace(name: boardSpace)
        .background {
            Color.black.opacity(0.21)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.055), .clear],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .onAppear { searchFocused = !board.editing }
        .onChange(of: dropZones) { _, zones in updateDropZones(zones) }
        .onChange(of: dragging) { _, id in if id == nil { trackExternalDrop(nil) } }
        .onChange(of: board.editing) { _, editing in
            searchFocused = !editing
            assigning = nil
            moving = nil
            updatePanelLayout(editing)
        }
        .onChange(of: board.openCardsCollapsed) { _, collapsed in
            if collapsed { assigning = nil }
            updatePanelLayout(!collapsed)
        }
    }

    private func shortcutHintContent(_ hint: ShortcutHint) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(hint.filter.label).font(.system(.title3, design: .monospaced).weight(.semibold))
                Text("Space shortcuts").foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider().overlay(edge)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: gridSpacing), count: hint.columns),
                          spacing: gridSpacing) {
                    ForEach(hint.candidates.indices, id: \.self) { index in
                        let candidate = hint.candidates[index]
                        if let space = candidate.space {
                            card(BoardCard(space: space, placement: candidate.placement), height: board.cardHeight) {
                                chooseHint(candidate.shortcut)
                            }
                        } else {
                            unavailableCard(candidate.placement, height: board.cardHeight)
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(.black.opacity(0.21))
    }

    private var header: some View {
        HStack(spacing: 8) {
            if !board.editing {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Spaces", text: $board.query)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityLabel("Search Spaces")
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
            } else {
                Button(action: applyMissionControlOrder) {
                    Label("Apply order in Mission Control", systemImage: "rectangle.3.group")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(tile, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .help("Reorders the Spaces on this display to match the grid.")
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
        let placements = Dictionary(uniqueKeysWithValues: board.visiblePlacements.map { ($0.cell, $0) })
        let matches = Set(board.matches.map(\.id))
        let columns = board.columns
        let rowHeight = board.gridCardHeight
        let tracks = Array(repeating: GridItem(.flexible(minimum: 0), spacing: gridSpacing), count: columns)
        let content = LazyVGrid(columns: tracks, alignment: .leading, spacing: gridSpacing) {
            ForEach(0..<(board.rows * columns), id: \.self) { position in
                let cell = Cell(row: position / columns, column: position % columns)
                let location = placements[cell]
                cellView(cell, location, location.flatMap { board.pinnedTargets[$0.spaceID] }, matches, height: rowHeight)
            }
        }
        .id(board.gridZoom)
        .padding(.horizontal, gridHorizontalPadding).padding(.vertical, gridVerticalPadding)
        .onGeometryChange(for: BoardDropZones.Grid.self) { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let visible = geometry.bounds(of: .scrollView).map { bounds.intersection($0) } ?? bounds
            return BoardDropZones.Grid(frame: geometry.frame(in: .named(boardSpace)), visible: visible)
        } action: { dropZones.grid = $0 }
        return GeometryReader { viewport in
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
        .onGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.size.height - 2 * gridVerticalPadding)
        } action: { board.updateGridViewportHeight($0) }
        .onDisappear {
            dropZones.grid = BoardDropZones.Grid()
            board.updateGridViewportHeight(0)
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
        .background(localDrop == .openCards || board.incomingDrop == .openCards ? selectionColor.opacity(0.18) : .clear)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(boardSpace)) } action: { dropZones.strip = $0 }
    }

    @ViewBuilder
    private func openCardStripContents(_ cards: [BoardCard]) -> some View {
        if cards.isEmpty {
            Text("No unpinned apps or desktops")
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
                          _ matches: Set<String>, height: CGFloat) -> some View {
        Group {
            if let placement, let space, matches.contains(placement.selectionID) {
                let item = BoardCard(space: space, placement: placement)
                card(item, height: height)
                    .highPriorityGesture(layoutDrag(id: item.id, placement: placement, space: space))
                    .modifier(CardContextMenu { NSHostingMenu(rootView: cardActions(item)) })
            } else if let placement, space == nil, board.query.isEmpty {
                if board.editing {
                    Button { edit(placement) } label: { unavailableCard(placement, height: height) }
                        .buttonStyle(.plain)
                        .highPriorityGesture(layoutDrag(id: placement.selectionID, placement: placement))
                        .modifier(CardContextMenu {
                            NSHostingMenu(rootView: Button(localized("Remove from grid")) { board.removePin(placement) })
                        })
                } else {
                    unavailableCard(placement, height: height)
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
        .frame(height: height)
        .clipped()
        .id(placement?.selectionID ?? "cell:\(cell.row):\(cell.column)")
        .overlay {
            if board.incomingDrop == .cell(cell) || (localDrop == .cell(cell) && placement?.selectionID != dragging) {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(board.incomingDrop == .cell(cell) ? selectionColor : accent, lineWidth: 1.6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func unavailableCard(_ placement: Placement, height: CGFloat) -> some View {
        let isSelected = board.recording == placement.spaceID
        return VStack(alignment: .leading, spacing: cardMetrics.spacing) {
            HStack(alignment: .top, spacing: cardMetrics.spacing) {
                if let icon = board.icon(for: placement) {
                    Image(nsImage: icon).resizable().frame(width: cardMetrics.iconSize, height: cardMetrics.iconSize)
                        .saturation(0.5).opacity(0.58)
                } else {
                    Image(systemName: placement.bundleID == nil ? "macwindow" : "app")
                        .font(.system(size: cardMetrics.iconSize * 0.76))
                        .frame(width: cardMetrics.iconSize, height: cardMetrics.iconSize).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                cardMarkers(placement.shortcut, indicator: Color(red: 0.94, green: 0.33, blue: 0.36), dimmed: true)
            }
            Spacer(minLength: 0)
            Text(placement.name).font(.system(size: cardMetrics.titleSize, weight: .semibold)).lineLimit(1)
                .foregroundStyle(.secondary)
        }
        .padding(cardMetrics.padding)
        .frame(maxWidth: .infinity)
        .frame(height: height)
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
            focusForShortcutRecording()
            board.recording = placement.spaceID
            board.selected = placement.selectionID
            board.status = nil
        }
    }

    private func layoutDrag(id: String, placement: Placement?, space: Space? = nil) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(boardSpace))
            .updating($dragging) { _, state, _ in state = id }
            .updating($localDrop) { value, state, _ in
                state = dropDestination(at: value.location, movingPin: placement != nil)
            }
            .onChanged { _ in
                if let space { trackExternalDrop(space.id) }
            }
            .onEnded { value in
                defer { trackExternalDrop(nil) }
                switch dropDestination(at: value.location, movingPin: placement != nil) {
                case .cell(let destination):
                    if let placement { board.move(placement.spaceID, to: destination) }
                    else if let space, board.assign(space, to: destination) {
                        assigning = nil
                        board.selectSpace(space.id)
                    }
                case .openCards:
                    if let placement {
                        if moving == placement.spaceID { moving = nil }
                        board.removePin(placement)
                    }
                case nil:
                    if let space, NSScreen.screens.count > 1,
                       board.displayID != nil || (!board.editing && space.windowTarget == nil) {
                        droppedOutsideBoard(space.id)
                    }
                }
            }
    }

    private func dropDestination(at location: CGPoint, movingPin: Bool) -> BoardDropTarget? {
        switch dropZones.target(at: location, in: board) {
        case .cell(let cell) where movingPin || !board.visiblePlacements.contains(where: { $0.cell == cell }):
            return .cell(cell)
        case .openCards where movingPin:
            return .openCards
        default:
            return nil
        }
    }

    private var emptyCell: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(edge.opacity(board.editing || dragging != nil ? 1 : 0.36),
                          style: StrokeStyle(lineWidth: 1, dash: board.editing || dragging != nil ? [4, 4] : []))
            .contentShape(Rectangle())
    }

    private func openCard(_ item: BoardCard) -> some View {
        card(item, height: board.cardHeight)
            .highPriorityGesture(layoutDrag(id: item.id, placement: nil, space: item.space))
            .modifier(CardContextMenu { NSHostingMenu(rootView: cardActions(item)) })
    }

    private func shortcutBadge(_ shortcut: Shortcut, dimmed: Bool = false) -> some View {
        VStack(spacing: 0) {
            if let second = shortcut.second {
                shortcutLine(shortcut.label, size: cardMetrics.sequenceSize)
                shortcutLine("+", size: cardMetrics.separatorSize)
                shortcutLine(second.label, size: cardMetrics.sequenceSize)
            } else {
                shortcutLine(shortcut.label, size: cardMetrics.shortcutSize)
            }
        }
        .foregroundStyle(dimmed ? .white.opacity(0.62) : .white)
        .padding(.horizontal, max(3, 6 * board.gridZoom.scale))
        .padding(.vertical, cardMetrics.badgeVerticalPadding)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut.displayLabel)
    }

    private func shortcutLine(_ label: String, size: CGFloat) -> some View {
        Text(label)
            .font(.system(size: size, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: cardMetrics.lineHeight(size))
    }

    @ViewBuilder
    private func cardMarkers(_ shortcut: Shortcut?, indicator: Color?, dimmed: Bool = false) -> some View {
        if let shortcut {
            shortcutBadge(shortcut, dimmed: dimmed)
                .overlay(alignment: .bottomTrailing) {
                    if let indicator {
                        statusDot(indicator, dimmed: dimmed)
                            .offset(x: shortcut.second == nil ? 0 : indicatorSize / 2,
                                    y: shortcut.second == nil ? indicatorSize + cardMetrics.spacing : indicatorSize / 2)
                    }
                }
        } else if let indicator {
            statusDot(indicator, dimmed: dimmed)
        }
    }

    private func statusDot(_ color: Color, dimmed: Bool) -> some View {
        Circle().fill(color).frame(width: indicatorSize, height: indicatorSize)
            .accessibilityLabel("Current Space")
            .accessibilityHidden(dimmed)
    }

    private func card(_ item: BoardCard, height: CGFloat, activate: (() -> Void)? = nil) -> some View {
        let space = item.space
        let shortcut = item.placement?.shortcut
        let windowCount = activate == nil ? board.windows(for: item).count : 0
        let isEditingCard = item.placement.map { board.recording == $0.spaceID } ?? false
        let highlighted = activate == nil && (board.selected == item.id || isEditingCard || dragging == item.id || assigning == space.id)
        return Button {
            if let activate {
                activate()
            } else if !board.editing {
                choose(item.id)
            } else if let placement = item.placement {
                edit(placement)
            } else {
                selectForPin(space)
            }
        } label: {
            VStack(alignment: .leading, spacing: cardMetrics.spacing) {
                HStack(alignment: .top, spacing: cardMetrics.spacing) {
                    VStack(spacing: 1) {
                        if let image = space.app?.icon ?? space.previewIcon {
                            Image(nsImage: image).resizable().frame(width: cardMetrics.iconSize, height: cardMetrics.iconSize)
                        } else {
                            Image(systemName: space.previewSymbol ?? "macwindow").font(.system(size: cardMetrics.iconSize * 0.73))
                                .frame(width: cardMetrics.iconSize, height: cardMetrics.iconSize).foregroundStyle(accent)
                        }
                        if windowCount > 1, board.gridZoom.scale >= 0.7 {
                            HStack(spacing: 2) {
                                Image(systemName: "square.on.square")
                                Text("\(windowCount)").monospacedDigit()
                            }
                            .font(.system(size: cardMetrics.detailSize, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.black.opacity(0.46), in: Capsule())
                            .help("Windows")
                        }
                    }
                    Spacer(minLength: 0)
                    cardMarkers(shortcut, indicator: space.current ? accent : nil)
                }
                Spacer(minLength: 0)
                Text(space.name).font(.system(size: cardMetrics.titleSize, weight: .semibold)).lineLimit(1)
                if board.showsDisplayNames {
                    Text(space.displayName.localizedCaseInsensitiveContains("Retina") ? "Retina" : space.displayName)
                        .font(.system(size: cardMetrics.detailSize)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .padding(cardMetrics.padding)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(highlighted ? selectionColor.opacity(0.15) : tile, in: RoundedRectangle(cornerRadius: 10))
            .background {
                if board.thumbnailsEnabled, let preview = previews.image(for: space.id) {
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
            Menu(localized("Windows")) {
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
            Button(localized("Remove from grid")) { board.removePin(placement) }
        }
        if NSScreen.screens.count > 1,
           board.displayID != nil || (!board.editing && item.space.windowTarget == nil) {
            displayMenu(for: item.space)
        }
    }

    private func displayMenu(for space: Space) -> some View {
        Menu(localized("Move to display")) {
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
            if dragging?.hasPrefix("pin:") == true {
                Text("Drop on the open apps strip to unpin.").foregroundStyle(accent)
            } else if dragging != nil {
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
                if let draft = board.shortcutDraft {
                    Text(localized("%@ → Press the second shortcut, or wait to save.", draft.label))
                        .foregroundStyle(accent)
                } else {
                    Text(localized("Press a shortcut for “%@” or Esc to unpin.", placement.name)).foregroundStyle(accent)
                }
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
                Image(systemName: "minus").frame(width: 28, height: 26).contentShape(Rectangle())
            }
            .accessibilityLabel("Zoom out")
            .help("Zoom out")
            .disabled(board.gridZoom == .smallest)
            Button { board.gridZoom = .standard } label: {
                Text("\(board.gridZoom.rawValue)%").monospacedDigit()
                    .frame(minWidth: 42, minHeight: 26).contentShape(Rectangle())
            }
            .accessibilityLabel("Reset grid zoom")
            .accessibilityValue(Text("\(board.gridZoom.rawValue)%"))
            .help("Reset grid zoom")
            Button { board.stepZoom(by: 1) } label: {
                Image(systemName: "plus").frame(width: 28, height: 26).contentShape(Rectangle())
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
