import SwiftUI

struct NoteSplitLayout {
    static let minimum: CGFloat = 660
    static let divider: CGFloat = 12
    let width: CGFloat
    let fraction: CGFloat

    func clamped(_ x: CGFloat) -> CGFloat {
        min(max(x, 272), max(0, width - 364 - Self.divider))
    }

    var left: CGFloat { clamped(width * fraction) }

    @MainActor static var optionClick: Bool {
        #if os(macOS)
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
        #else
        false
        #endif
    }
}

struct ZettelSplit<Editor: View>: View {
    let store: ZettelWorkspaceStore
    @ViewBuilder let editor: () -> Editor
    @State private var reading = false

    var body: some View {
        GeometryReader { bounds in
            if let item = store.reference, store.draft != nil {
                let width = bounds.size.width
                if width >= NoteSplitLayout.minimum {
                    let split = NoteSplitLayout(width: width, fraction: store.referenceFraction)
                    ZStack(alignment: .topLeading) {
                        HStack(spacing: 0) {
                            ReferencePane(store: store, item: item)
                                .frame(width: split.left).clipped()
                            Color.clear.frame(width: NoteSplitLayout.divider)
                            editor().frame(maxWidth: .infinity)
                        }
                        NoteDivider(layout: split) { store.referenceFraction = $0 }
                    }
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Button { reading = true } label: {
                                Label(ZettelRowPreview(item).title, systemImage: "book")
                                    .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Read reference")
                            if store.draft?.id != item.note.id {
                                ZettelTool("Insert Reference Link", "link") { store.insertReference() }
                            }
                            ZettelTool("Close Reference", "xmark") { store.closeReference() }
                        }.padding(.horizontal, 10).font(.callout).foregroundStyle(MarginNoteTheme.Notes.teal)
                        Divider()
                        editor()
                    }
                    .sheet(isPresented: $reading) {
                        ReferencePane(store: store, item: item, dismiss: { reading = false })
                            .zettelSheet(height: 380)
                    }
                    .onDisappear { reading = false }
                }
            } else {
                editor()
            }
        }
    }
}

private struct ReferencePane: View {
    let store: ZettelWorkspaceStore
    let item: ZettelListItem
    var dismiss: (() -> Void)?
    var body: some View {
        let note = item.note
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Reference").font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if store.draft?.id != note.id {
                    Button {
                        store.insertReference()
                        dismiss?()
                    } label: {
                        Label("Insert Link", systemImage: "link")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .font(.callout.weight(.medium)).buttonStyle(.plain)
                    .foregroundStyle(MarginNoteTheme.Notes.teal)
                    .accessibilityLabel("Insert Reference Link")
                    .draggable(item.referenceLink)
                }
                if let dismiss {
                    Button(action: dismiss) {
                        Text("Done").frame(minWidth: 54, minHeight: 44).contentShape(Rectangle())
                    }.padding(.leading, 6)
                }
                else { ZettelTool("Close Reference", "xmark") { store.closeReference() } }
            }.padding(.horizontal, 10).frame(minHeight: MarginNoteTheme.topToolbarHeight)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.study?.topicTitle ?? note.kind.rawValue.capitalized).notesEyebrow()
                    if !note.title.isEmpty {
                        Text(verbatim: note.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    }
                    if let citation = note.citationKey {
                        Text(verbatim: citation).font(.caption).foregroundStyle(MarginNoteTheme.Notes.teal)
                    }
                    let excerpt = note.excerpt.isEmpty
                        ? item.study?.card.excerptSegments.map(\.text).joined(separator: "\n") ?? ""
                        : note.excerpt
                    if !excerpt.isEmpty {
                        Text(verbatim: excerpt).font(.system(.body, design: .serif)).lineSpacing(5)
                            .padding(.leading, 12).overlay(alignment: .leading) {
                                Capsule().fill(MarginNoteTheme.Notes.teal.opacity(0.45)).frame(width: 3)
                            }
                    }
                    if let hash = item.study?.card.highlightPicHash, !hash.isEmpty {
                        ZettelThumbnail(media: store.media, name: hash, pixels: 1200)
                            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 320)
                    }
                    if !note.body.isEmpty {
                        ZettelPreview(store: store, text: note.body) { id in store.pinLink(id) }
                    }
                }.textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.id(item.id)
        }.background(MarginNoteTheme.Notes.paper)
    }
}

// Limit drag-time invalidation to the indicator. Neither text view is resized until release.
private struct NoteDivider: View {
    let layout: NoteSplitLayout
    let commit: (CGFloat) -> Void
    @State private var liveDividerX: CGFloat?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(MarginNoteTheme.separatorColor)
                .frame(width: 1).offset(x: layout.left + 5.5)
            Capsule().fill(MarginNoteTheme.Notes.muted.opacity(0.65))
                .frame(width: 4, height: 34)
                .offset(x: layout.left + 4)
                .allowsHitTesting(false)
                .frame(maxHeight: .infinity)
            if let liveDividerX {
                Rectangle().fill(MarginNoteTheme.Notes.teal)
                    .frame(width: 2).offset(x: liveDividerX + 5).allowsHitTesting(false)
            }
            Color.clear.frame(width: 44)
                .contentShape(Handle())
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        liveDividerX = layout.clamped(layout.left + value.translation.width)
                    }
                    .onEnded { value in
                        let x = layout.clamped(layout.left + value.translation.width)
                        liveDividerX = nil
                        commit(x / layout.width)
                        resetCursor()
                    })
                .accessibilityElement()
                .accessibilityLabel("Resize reference")
                .accessibilityAdjustableAction { direction in
                    commit(layout.clamped(layout.left + (direction == .increment ? 30 : -30)) / layout.width)
                }
                #if os(macOS)
                .onHover { over in
                    if over { NSCursor.resizeLeftRight.set() }
                    else if liveDividerX == nil { resetCursor() }
                }
                #endif
                .offset(x: layout.left - 16)
        }.onDisappear { liveDividerX = nil; resetCursor() }
    }

    private struct Handle: Shape {
        func path(in rect: CGRect) -> Path {
            let inset = (rect.width - NoteSplitLayout.divider) / 2
            var path = Path(rect.insetBy(dx: inset, dy: 0))
            path.addRect(CGRect(x: 0, y: rect.midY - 22, width: rect.width, height: 44))
            return path
        }
    }

    private func resetCursor() {
        #if os(macOS)
        NSCursor.arrow.set()
        NSApp.keyWindow?.resetCursorRects()
        #endif
    }
}
