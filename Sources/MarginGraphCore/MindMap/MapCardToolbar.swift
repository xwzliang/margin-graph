import SwiftUI

struct MapCardContextActions: View {
    let card: NoteCard
    let editable: Bool
    let editTitle: () -> Void
    let perform: (MapCardAction) -> Void
    var showColors: (() -> Void)?
    var copied: () -> Void = {}

    var body: some View {
        if editable {
            Button("Edit Title", action: editTitle)
            Button("Edit Details…") { perform(.edit) }
            Button("Add to Review Deck…") { perform(.deck) }
            Divider()
        }
        MapCardCopyActions(card: card, copied: copied)
        Divider()
        Button("Copy Deep Link") {
            #if os(iOS)
            UIPasteboard.general.items = [["public.url": card.deepLinkURL,
                                          "public.utf8-plain-text": card.deepLinkURL.absoluteString]]
            UIAccessibility.post(notification: .announcement, argument: "Link copied")
            #else
            MapCardCopyActions.copy(card.deepLinkURL.absoluteString)
            #endif
            copied()
        }
        if editable {
            Divider()
            if let showColors { Button("Card Color", action: showColors) }
            else { Menu("Card Color") { MapCardContextColors(card: card, perform: perform) } }
            Divider()
            Button(role: .destructive) { perform(.delete) } label: {
                Label("Delete Note", systemImage: "trash")
            }
        }
    }
}

struct MapCardContextColors: View {
    let card: NoteCard
    let perform: (MapCardAction) -> Void
    var body: some View {
        let names = ["Yellow", "Green", "Blue", "Red", "Purple", "Orange"]
        ForEach(names.indices, id: \.self) { index in
            Button(card.colorIndex == index ? "✓ " + names[index] : names[index]) {
                perform(.color(index))
            }
        }
    }
}

struct MapCardCopyActions: View {
    let card: NoteCard
    var copied: () -> Void = {}

    var body: some View {
        Button("Copy Title") { copyText(card.title) }
        Button("Copy Note Content") { copyText(card.clipboardContent) }
        if let start = card.videoStartTime {
            Button("Copy Video Timestamp") { copyText(card.formatVideoTimestamp(start)) }
        }
    }

    private func copyText(_ text: String) {
        Self.copy(text)
        copied()
    }

    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

enum MapCardAction {
    case sibling, child, color(Int), edit, link, deck, delete
}

/// Both canvases pass the visible card rectangle in pane points, after zoom.
struct MapCardToolbar: View {
    let color: Int
    let availableWidth: CGFloat
    let perform: (MapCardAction) -> Void
    @State private var choosingColor = false
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let colorNames = [
        "Yellow", "Green", "Blue", "Coral", "Purple", "Orange", "Slate", "Teal",
        "Pink", "Lime", "Aqua", "Indigo", "Peach", "Mint", "Periwinkle", "Ochre",
    ]

    #if os(iOS)
    private static let fullWidth: CGFloat = 534
    private static let swatchWidth: CGFloat = 44
    private static let hit: CGFloat = 44
    static let height: CGFloat = 44
    private let spacing: CGFloat = 0
    #else
    private static let fullWidth: CGFloat = 410
    private static let swatchWidth: CGFloat = 20
    private static let hit: CGFloat = 26
    static let height: CGFloat = 34
    private let spacing: CGFloat = 4
    #endif

    static func size(in pane: CGSize) -> CGSize {
        let available = max(0, pane.width - 24)
        return CGSize(width: available >= fullWidth ? fullWidth : min(available, 320), height: height)
    }

    static func origin(card: CGRect, pane: CGSize, top: CGFloat) -> CGPoint {
        let bar = size(in: pane)
        let above = card.minY - bar.height - 8
        let below = card.maxY + 8
        let bottom = max(0, pane.height - bar.height - 12)
        let safeTop = min(top, bottom)
        let preferred = above >= top || below > bottom && card.minY - top > pane.height - card.maxY
            ? above : below
        return CGPoint(x: max(12, min(card.midX - bar.width / 2, pane.width - bar.width - 12)),
                       y: max(safeTop, min(preferred, bottom)))
    }

    private var compact: Bool { availableWidth < Self.fullWidth }
    private var showTitles: Bool { !compact || availableWidth >= 126 + 4 * Self.hit + 5 * spacing + 8 }
    private var compactWidth: CGFloat {
        if choosingColor { return 7 * Self.hit + 5 * spacing }
        return (showTitles ? 126 : 2 * Self.hit) + 4 * Self.hit + 5 * spacing
    }

    @ViewBuilder private var compactActions: some View {
        if choosingColor {
            HStack(spacing: 0) {
                icon("Back to card actions", "chevron.left", "Back") { choosingColor = false }
                palette
            }
        } else { actions }
    }

    var body: some View {
        Group {
            if !compact { actions }
            else if compactWidth <= availableWidth { compactActions }
            else {
                ScrollView(.horizontal, showsIndicators: false) { compactActions }
                    .contentShape(Rectangle())
            }
        }
        .frame(width: availableWidth, height: Self.height)
        .foregroundStyle(.white)
        .background(Color(white: 0.17).opacity(0.96), in: RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
        .scaleEffect(appeared || reduceMotion ? 1.0 : 0.96)
        .opacity(appeared ? 1.0 : 0.0)
        .animation(
            MotionTokens.animation(
                MotionTokens.popover,
                reduceMotion: reduceMotion,
                fallback: MotionTokens.reduceMotionCrossfade
            ),
            value: appeared
        )
        .onAppear { appeared = true }
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .onChange(of: compact) { _, _ in choosingColor = false }
        #if os(macOS)
        .onHover { if $0 { NSCursor.arrow.set() } }
        #endif
    }

    private var actions: some View {
        HStack(spacing: spacing) {
            icon("Edit selected card", "pencil", "Edit Note") { perform(.edit) }
            branch("Sibling", "rectangle.stack.badge.plus", "Add Sibling Note (Return)", 68, .sibling)
            branch("Child", "arrow.turn.down.right", "Add Child Note (Tab)", 58, .child)
            if compact {
                Button { choosingColor = true } label: {
                    Circle().fill(MarginNoteTheme.cardColors(for: color).accent)
                        .frame(width: 16, height: 16).overlay(Circle().stroke(.white, lineWidth: 1))
                        .frame(width: Self.hit, height: Self.height).contentShape(Rectangle())
                }
                .mapHint("Change Color")
                .accessibilityLabel("Change color")
                .accessibilityValue(Self.colorNames.indices.contains(color) ? Self.colorNames[color] : "")
            } else {
                separator
                palette
                separator
            }
            icon("Add to Review Deck", "rectangle.stack.badge.play", "Add to Review Deck") { perform(.deck) }
            icon("Delete note", "trash", "Delete Note (Delete)", destructive: true) { perform(.delete) }
        }
    }

    private var separator: some View {
        Color.white.opacity(0.25).frame(width: 1, height: 14).padding(.horizontal, 2)
    }

    private func branch(_ title: String, _ symbol: String, _ hint: String, _ width: CGFloat,
                        _ action: MapCardAction) -> some View {
        Button { perform(action) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                if showTitles { Text(title).font(.system(size: 11.5, weight: .medium)).fixedSize() }
            }
            .padding(.horizontal, 6).padding(.vertical, 3.5)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .frame(width: showTitles ? width : Self.hit, height: Self.height)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("New " + title.lowercased())
        .mapHint(hint)
    }

    private var palette: some View {
        HStack(spacing: spacing) {
            ForEach(0..<6, id: \.self) { index in
                Button {
                    choosingColor = false
                    perform(.color(index))
                } label: {
                    Circle().fill(MarginNoteTheme.cardColors(for: index).accent)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(.white, lineWidth: color == index ? 2.2 : 0))
                        .frame(width: compact ? Self.hit : Self.swatchWidth, height: Self.height)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Color " + Self.colorNames[index])
                .accessibilityAddTraits(color == index ? .isSelected : [])
                .mapHint("Change Color")
            }
        }
    }

    private func icon(_ name: String, _ symbol: String, _ hint: String, destructive: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5))
                .foregroundStyle(destructive ? Color(red: 0.95, green: 0.4, blue: 0.4) : .white.opacity(0.9))
                .frame(width: Self.hit, height: Self.height).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .mapHint(hint)
    }
}

private extension View {
    func mapHint(_ hint: String) -> some View {
        #if os(macOS)
        self.onHover { if $0 { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
            .marginNoteTooltip(hint)
        #else
        self
        #endif
    }
}


/// The same actions stay available when the floating toolbar is closed.
struct MapCardDock: View {
    let color: Int
    var merge: (() -> Void)? = nil
    let perform: (MapCardAction) -> Void

    // Canvas points on both platforms. Scale the entire row with the card,
    // including the symbols, inter-button gaps and corner mark.
    static let width = TreeLayoutConfiguration().nodeSize.width
    static let height: CGFloat = 27
    private static let icon: CGFloat = 19
    private static let gap: CGFloat = 7
    private static let inset: CGFloat = 8
    private static let corner: CGFloat = 12

    private var blue: Color { Color(red: 0.15, green: 0.45, blue: 0.85) }

    var body: some View {
        HStack(spacing: Self.gap) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                button(item)
            }
            Spacer(minLength: 0)
            Path { path in
                path.move(to: CGPoint(x: Self.corner, y: 0))
                path.addLine(to: CGPoint(x: Self.corner, y: Self.corner))
                path.addLine(to: CGPoint(x: 0, y: Self.corner))
                path.closeSubpath()
            }.fill(blue).frame(width: Self.corner, height: Self.corner).accessibilityHidden(true)
        }
        .padding(.horizontal, Self.inset)
        .frame(width: Self.width, height: Self.height)
        #if os(iOS)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Selected card actions")
        .contentShape(Rectangle())
        .overlay {
            DockTapSurface { point in
                let x = point.x - Self.inset + Self.gap / 2
                let slot = Int(floor(x / (Self.icon + Self.gap)))
                let actions = items
                guard actions.indices.contains(slot) else { return }
                actions[slot].action?()
            }
            .accessibilityHidden(true)
        }
        #endif
        .background(MarginNoteTheme.control)
    }

    private struct Item {
        let name: String
        let symbol: String
        let size: CGFloat
        let action: (() -> Void)?

        init(_ name: String, _ symbol: String, size: CGFloat = 10, action: (() -> Void)?) {
            self.name = name
            self.symbol = symbol
            self.size = size
            self.action = action
        }
    }

    private var items: [Item] {
        var result = [
            Item("Add Sibling Note (Return)", "rectangle.stack.badge.plus", size: 9.5) { perform(.sibling) },
            Item("Add Child Note (Tab)", "arrow.turn.down.right", size: 9.5) { perform(.child) },
            Item("Add to Review Deck", "rectangle.stack.badge.play", size: 9.5) { perform(.deck) },
            Item("Add Comment", "text.bubble") { perform(.edit) },
            Item("Link", "link") { perform(.link) }
        ]
        #if os(iOS)
        result.append(Item("Merge", "arrow.triangle.merge", action: merge))
        #else
        if let merge { result.append(Item("Merge", "arrow.triangle.merge", action: merge)) }
        #endif
        result.append(Item("Branch Style", "network") { perform(.color((color + 1) % 6)) })
        return result
    }

    @ViewBuilder private func button(_ item: Item) -> some View {
        let icon = Image(systemName: item.symbol).font(.system(size: item.size)).foregroundStyle(.white)
            .frame(width: Self.icon, height: Self.icon).background(blue, in: Circle())
        #if os(iOS)
        icon.frame(width: Self.icon + Self.gap, height: Self.height)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(item.name)
            .accessibilityIdentifier("Card row " + item.name)
            .accessibilityAction { item.action?() }
            .disabled(item.action == nil)
            .padding(.horizontal, -Self.gap / 2)
        #else
        Button { item.action?() } label: { icon.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(item.name)
            .accessibilityIdentifier("Card row " + item.name)
            .hoverHint(item.name)
        #endif
    }
}

#if os(iOS)
// A scaled row can be shorter than the hit-test margin of its neighboring
// views. Check the touch in the row's own coordinates before the scroll
// view routes it to a card. Panning still belongs to the scroll view.
private struct DockTapSurface: UIViewRepresentable {
    let activate: (CGPoint) -> Void

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var activate: ((CGPoint) -> Void)?
        private lazy var tap: UITapGestureRecognizer = {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(tapped))
            gesture.delegate = self
            return gesture
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap.view?.removeGestureRecognizer(tap)
            guard window != nil else { return }
            // PDF jumps use an overlay outside the scroll view.
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            (parent ?? self).addGestureRecognizer(tap)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            bounds.contains(touch.location(in: self))
        }

        @objc private func tapped() {
            let point = tap.location(in: self)
            if bounds.contains(point) { activate?(point) }
        }
    }

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.activate = activate }
}
#endif
