import SwiftUI

/// Selection is local to one open layer. The ordinary card selection
/// still belongs to the reader and drives navigation to a PDF passage.
struct MapSelection {
    var ids: Set<UUID> = []

    mutating func toggle(_ id: UUID) {
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    mutating func apply(from start: CGPoint, to end: CGPoint, frames: [UUID: CGRect]) {
        if hypot(end.x - start.x, end.y - start.y) < 5 {
            if let hit = frames.first(where: { $0.value.contains(start) }) {
                toggle(hit.key)
            } else {
                ids.removeAll()
            }
        } else {
            let area = Self.rect(start, end)
            for (id, frame) in frames where area.intersects(frame) { ids.insert(id) }
        }
    }

    static func rect(_ start: CGPoint, _ end: CGPoint) -> CGRect {
        // Include horizontal and vertical sweeps even if one axis never moves.
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: max(1, abs(end.x - start.x)), height: max(1, abs(end.y - start.y)))
    }

    func text(in cards: [NoteCard]) -> String {
        cards.filter { ids.contains($0.id) }.map(\.clipboardContent).joined(separator: "\n\n")
    }
}

struct MapModeButton: View {
    let selecting: Bool
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MapModeLabel(title: selecting ? "Select" : "Drag", selected: active)
                #if os(iOS)
                .frame(width: MapControlMetrics.touchHeight, height: MapControlMetrics.touchHeight)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(selecting ? "map.mode.select" : "map.mode.drag")
        .accessibilityAddTraits(active ? .isSelected : [])
        #if os(macOS)
        .marginNoteTooltip(selecting ? "Multi-Select Cards" : "Pan / Drag Canvas")
        #else
        .accessibilityHint(selecting ? "Tap cards or drag a rectangle to select them." : "Pan the map and open cards.")
        #endif
    }
}

// Tree frames include blank space for connectors. Resolve the painted
// surfaces after scrolling and zooming so input and highlights agree.
struct MapSelectionBounds: PreferenceKey {
    static var defaultValue: [UUID: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Live drag updates stay inside this lightweight surface.
struct MapSelectionOverlay: View {
    let cards: [NoteCard]
    let bounds: [UUID: Anchor<CGRect>]
    var copyText: @MainActor (String) -> Void = MapCardCopyActions.copy
    var batch: MapBatchActions? = nil
    var seed: Set<UUID> = []
    let done: () -> Void
    @State private var selection = MapSelection()
    @State private var showingActions = false
    #if os(iOS)
    @State private var keyboard = MapKeyboardFocus()
    #else
    @FocusState private var focused: Bool
    #endif

    var body: some View {
        GeometryReader { pane in
            let viewport = CGRect(origin: .zero, size: pane.size)
            let visible = cards.compactMap { card -> Target? in
                guard let anchor = bounds[card.id] else { return nil }
                let frame = pane[anchor]
                guard viewport.intersects(frame) else { return nil }
                return Target(id: card.id, label: NoteTextLinks.displayText(card.heading), frame: frame)
            }
            Surface(targets: visible, selection: $selection, focus: focus)
                .frame(width: pane.size.width, height: pane.size.height, alignment: .topLeading)
                .clipped()
                .overlay(alignment: .top) {
                    actions
                        .padding(.top, 8)
                }
        }
        #if os(iOS)
        .background {
            MapKeyRoute(focus: keyboard, enabled: true, keys: MapKey.selectionKeys) { key in
                switch key {
                case .selectAll: selectAll()
                case .copySelection: copySelection()
                case .finishSelection: done()
                default: break
                }
            }
        }
        .onDisappear { keyboard.abandon() }
        #else
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onCommand(#selector(NSResponder.selectAll(_:)), perform: selectAll)
        .onCommand(#selector(NSText.copy(_:)), perform: copySelection)
        .onExitCommand(perform: done)
        .task {
            await Task.yield()
            if !Task.isCancelled { focus() }
        }
        #endif
        .onChange(of: cards.map(\.id)) { _, ids in selection.ids.formIntersection(ids) }
        .onAppear { selection.ids = seed.intersection(cards.map(\.id)) }
        .sheet(isPresented: $showingActions) {
            if let batch {
                MapBatchSheet(ids: cards.filter { selection.ids.contains($0.id) }.map(\.id), actions: batch, finish: done)
            }
        }
        .accessibilityAction(.escape, done)
    }

    private func focus() {
        #if os(iOS)
        keyboard.select()
        #else
        focused = true
        #endif
    }

    private func selectAll() {
        focus()
        selection.ids = Set(cards.map(\.id))
    }

    private func copySelection() {
        guard !selection.ids.isEmpty else { return }
        copyText(selection.text(in: cards))
        done()
    }

    private struct Target: Identifiable {
        let id: UUID
        let label: String
        let frame: CGRect
    }

    private struct Surface: View {
        let targets: [Target]
        @Binding var selection: MapSelection
        let focus: () -> Void
        @GestureState private var box: CGRect?

        var body: some View {
            let tint = MarginNoteTheme.Toolbar.selection
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(targets) { target in
                    let selected = selection.ids.contains(target.id)
                    let marked = selected || box?.intersects(target.frame) == true
                    Color.clear
                        .contentShape(Rectangle())
                        .overlay {
                            if marked {
                                let shape = RoundedRectangle(cornerRadius: 7)
                                shape.fill(tint.opacity(0.15)).overlay(shape.strokeBorder(tint, lineWidth: 2))
                            }
                        }
                        .frame(width: target.frame.width, height: target.frame.height)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(target.label)
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { focus(); selection.toggle(target.id) }
                        .offset(x: target.frame.minX, y: target.frame.minY)
                }
                if let box {
                    Rectangle().fill(tint.opacity(0.1))
                        .overlay(Rectangle().strokeBorder(tint, lineWidth: 1))
                        .frame(width: box.width, height: box.height)
                        .offset(x: box.minX, y: box.minY)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($box) { drag, box, _ in
                    if hypot(drag.translation.width, drag.translation.height) >= 5 {
                        box = MapSelection.rect(drag.startLocation, drag.location)
                    }
                }
                .onEnded { drag in
                    focus()
                    selection.apply(from: drag.startLocation, to: drag.location,
                                    frames: Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.frame) }))
                })
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            Text("\(selection.ids.count) selected")
                .font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1)
                .padding(.horizontal, 10)
                .accessibilityIdentifier("map.selection.count")
            command("Select all cards", "checkmark.circle", action: selectAll)
            command("Clear selection", "circle") { focus(); selection.ids.removeAll() }
                .disabled(selection.ids.isEmpty)
            command("Copy selected cards", "doc.on.doc", action: copySelection)
                .disabled(selection.ids.isEmpty)
            if batch != nil {
                command("Selection actions", "ellipsis.circle") { showingActions = true }
                    .disabled(selection.ids.isEmpty)
            }
            command("Finish selecting", "xmark", action: done)
        }
        .buttonStyle(.plain)
        .foregroundStyle(MarginNoteTheme.Toolbar.selection)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
        .padding(.horizontal, 8)
    }

    private func command(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                #if os(iOS)
                .frame(width: 44, height: 44)
                #else
                .frame(width: 32, height: 32)
                #endif
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .hoverHint(title)
    }
}
