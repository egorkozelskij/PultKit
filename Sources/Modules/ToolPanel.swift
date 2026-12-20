import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum MenuSurface {
    static let base = color(light: 0xF3F4F7, dark: 0x1C1D22)
    static let card = color(light: 0xFFFFFF, dark: 0x2A2B31)

    private static func color(light: Int, dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let hex =
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
            })
    }
}

extension Tool {
    var hasOptions: Bool { self != .system && self != .files }
}

struct ToolPanel: View {
    static let size = CGSize(width: 368, height: 632)
    static let chromeHeight: CGFloat = 52 + 42 + 44
    @ObservedObject var kit: Toolkit
    @State private var hoveredTab: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                    .accessibilityLabel("PultKit")
                Text(kit.page?.name ?? localized("Modules")).font(
                    .system(size: 16, weight: .semibold))
                Spacer()
                MenuIcon(symbol: "gearshape", title: "Settings…") { kit.configure(nil) }
            }.frame(height: 52).padding(.horizontal, 15)
            HStack(spacing: 3) {
                ForEach(kit.pinned.filter(kit.enabled)) { tool in tab(tool) }
                tab(nil)
            }
            .padding(4).frame(height: 42)
            .background(MenuSurface.card, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 15)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let tool = kit.page { content(tool) } else { directory }
                    if !kit.note.isEmpty {
                        Text(kit.note).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.automatic)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    kit.fitMenu(to: $0)
                }
            }.id(kit.page)
            HStack(spacing: 0) {
                if kit.enabled(.board) {
                    MenuIcon(symbol: "square.grid.2x2", title: "Open grid") { kit.run(.grid) }
                }
                Spacer()
                MenuIcon(symbol: "power", title: "Quit PultKit") { NSApp.terminate(nil) }
            }
            .frame(height: 44).padding(.horizontal, 15)
            .overlay(alignment: .top) { Divider() }
        }
        .frame(width: Self.size.width)
        .background(MenuSurface.base.ignoresSafeArea())
        .buttonStyle(.plain)
        .onExitCommand { kit.popover.close() }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard kit.enabled(.files) else { return false }
            kit.present(.files)
            kit.shelf.receive(providers)
            return true
        }
    }

    private var directory: some View {
        let tools = kit.menuPages
        return VStack(spacing: 8) {
            if tools.isEmpty {
                Text("Module disabled").foregroundStyle(.secondary)
            }
            ForEach(0..<((tools.count + 1) / 2), id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(Array(tools.dropFirst(row * 2).prefix(2))) { item in
                        Button {
                            kit.present(item)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.symbol).frame(width: 21).foregroundStyle(
                                    Color.accentColor)
                                Text(item.name).lineLimit(1).minimumScaleFactor(0.85)
                            }.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .padding(.horizontal, 10)
                                .background(
                                    MenuSurface.card, in: RoundedRectangle(cornerRadius: 10)
                                )
                                .contentShape(Rectangle())
                        }.contextMenu { favoriteAction(item) }
                    }
                    if row * 2 + 1 == tools.count {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1).accessibilityHidden(
                            true)
                    }
                }
            }
        }.buttonStyle(.plain)
    }

    private func favoriteAction(_ tool: Tool) -> some View {
        let pinned = kit.pinned.contains(tool)
        return Button {
            kit.togglePin(tool)
        } label: {
            Label(
                pinned ? localized("Remove from favorites") : localized("Add to favorites"),
                systemImage: pinned ? "star.slash" : "star")
        }.disabled(!pinned && kit.pinned.count >= Tool.favoriteLimit)
    }

    private func tab(_ tool: Tool?) -> some View {
        let active =
            kit.page == tool || (tool == nil && !kit.pinned.contains(where: { $0 == kit.page }))
        let title = tool?.name ?? localized("Modules")
        let key = tool?.rawValue ?? "more"
        let hovered = hoveredTab == key
        return Button {
            kit.present(tool)
        } label: {
            Image(systemName: tool?.symbol ?? "ellipsis").font(.system(size: 16, weight: .medium))
                .foregroundStyle(
                    active ? Color.accentColor : hovered ? Color.primary : Color.secondary
                )
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(
                    active
                        ? Color.accentColor.opacity(0.16)
                        : hovered ? Color.primary.opacity(0.06) : .clear,
                    in: RoundedRectangle(cornerRadius: 9)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { inside in
                if inside { hoveredTab = key } else if hoveredTab == key { hoveredTab = nil }
            }
            .contextMenu { if let tool { favoriteAction(tool) } }
            .help(title).accessibilityLabel(title)
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private func content(_ tool: Tool) -> some View {
        switch tool {
        case .board: directory
        case .awake: AwakeView(model: kit.awake)
        case .audio: AudioView(model: kit.audio, demo: kit.demo)
        case .system, .network, .storage, .battery:
            MeterView(meter: kit.meter, charge: kit.charge, tool: tool, demo: kit.demo)
        case .displays: DisplaysView(model: kit.displays)
        case .clipboard: ClipsView(model: kit.clips, kit: kit)
        case .files: ShelfView(model: kit.shelf)
        case .shortcuts, .automation: QuickCommands(model: kit.actions, kit: kit, tool: tool)
        }
    }
}

private struct MenuIcon: View {
    let symbol: String
    let title: LocalizedStringKey
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(hovered ? Color.primary : Color.secondary)
                .frame(width: 32, height: 32)
                .background(
                    hovered ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct QuickCommands: View {
    @ObservedObject var model: Commands
    let kit: Toolkit
    let tool: Tool

    var body: some View {
        if tool == .automation {
            if model.rules.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "bolt.circle").font(.system(size: 30)).foregroundStyle(
                        .secondary)
                    Text("No rules yet").font(.headline)
                    Button("New rule") { kit.configure(.automation) }
                }.frame(maxWidth: .infinity).padding(.vertical, 16).toolGroup("")
            } else {
                ForEach($model.rules) { $rule in
                    Toggle(isOn: $rule.enabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.trigger.name + " " + rule.match).fontWeight(.medium)
                            Text(rule.actions.map(\.name).joined(separator: " → ")).foregroundStyle(
                                .secondary)
                        }
                    }.toggleStyle(.switch).toolGroup("")
                }
            }
            if model.canUndo { Button("Restore temporary changes") { model.undoAll() } }
        } else {
            let assigned = ToolAction.allCases.filter {
                kit.enabled($0.tool) && model.bindings[$0] != nil
            }
            if assigned.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "keyboard").font(.system(size: 28)).foregroundStyle(
                        .secondary)
                    Text("No module shortcuts yet").font(.headline)
                }.frame(maxWidth: .infinity).padding(.vertical, 16).toolGroup("")
            } else {
                VStack(spacing: 0) {
                    ForEach(assigned) { action in
                        HStack(spacing: 10) {
                            Image(systemName: action.tool.symbol).frame(width: 20).foregroundStyle(
                                Color.accentColor)
                            Text(action.name)
                            Spacer()
                            Text(model.bindings[action]?.displayLabel ?? "")
                                .font(.system(.callout, design: .rounded).weight(.medium))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(MenuSurface.base, in: RoundedRectangle(cornerRadius: 6))
                        }.frame(minHeight: 34)
                    }
                }.toolGroup("")
            }
        }
    }
}

struct ModuleOptions: View {
    let kit: Toolkit
    let tool: Tool

    @ViewBuilder var body: some View {
        switch tool {
        case .board: ProfileView(model: kit.profiles)
        case .awake: AwakeView(model: kit.awake, options: true)
        case .audio: AudioOptions(model: kit.audio)
        case .network, .storage, .battery:
            MeterView(
                meter: kit.meter, charge: kit.charge, tool: tool, demo: kit.demo, options: true)
        case .displays: DisplaysView(model: kit.displays, options: true)
        case .clipboard: ClipsView(model: kit.clips, kit: kit, options: true)
        case .shortcuts, .automation:
            CommandsView(model: kit.actions, automation: tool == .automation).onDisappear {
                kit.actions.cancel()
            }
        case .system, .files: EmptyView()
        }
    }
}
