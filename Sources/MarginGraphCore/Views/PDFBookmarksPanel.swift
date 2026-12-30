import PDFKit
import SwiftUI

struct PDFBookmarksPanel: View {
    let pages: Set<Int>
    let current: Int
    let document: PDFDocument
    var listHeight: CGFloat = 220
    let jump: (Int) -> Void
    let toggle: (Int, Bool) -> Void
    let remove: (Int) -> Void
    let removeAll: () -> Void

    @State private var hovered: Int?
    private struct ReadingPage: Equatable {
        let index: Int
        let saved: Bool
    }

    static func nearestBookmark(in pages: Set<Int>, current: Int, pageCount: Int) -> Int? {
        guard current >= 0, current < pageCount else { return nil }
        if pages.contains(current) { return current }
        // Outdated entries remain deletable after a shorter PDF replacement.
        // Never scroll to them or include them in distance calculations.
        return pages.lazy.filter { $0 >= 0 && $0 < pageCount }.min {
            (abs($0 - current), $0) < (abs($1 - current), $1)
        }
    }

    private let blue = MarginNoteTheme.Toolbar.selection
    #if os(iOS)
    private let target: CGFloat = 44
    #else
    private let target: CGFloat = 22
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Bookmarks (\(pages.count))", systemImage: "bookmark")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                let saved = pages.contains(current)
                Button { toggle(current, !saved) } label: {
                    Label(saved ? "Unbookmark" : "Bookmark", systemImage: saved ? "bookmark.slash" : "bookmark.fill")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(saved ? .red : blue)
                        .background((saved ? Color.red : blue).opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        .frame(minHeight: target).contentShape(Rectangle())
                }
                .accessibilityLabel(saved ? "Remove current bookmark" : "Bookmark page \(current + 1)")
                .hoverHint(saved ? "Remove bookmark for Page \(current + 1)" : "Bookmark Page \(current + 1)")
            }
            .padding(.horizontal, 12)
            #if os(macOS)
            .padding(.vertical, 8)
            #endif
            Divider()
            if pages.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bookmark").font(.system(size: 22)).foregroundStyle(.secondary.opacity(0.5))
                    Text("No Bookmarks in this document").font(.system(size: 11)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                ScrollViewReader { proxy in
                    bookmarkList
                        // Keep a manual scroll in place when deleting unrelated rows.
                        .task(id: ReadingPage(index: current, saved: pages.contains(current))) {
                            guard let page = Self.nearestBookmark(in: pages, current: current,
                                                                  pageCount: document.pageCount) else { return }
                            await Task.yield()
                            if !Task.isCancelled { proxy.scrollTo(page, anchor: .center) }
                        }
                }
                #if os(iOS)
                // The popover measures its ideal height. A List with only a
                // maximum height can report zero even when it contains rows.
                .frame(height: min(listHeight, CGFloat(pages.count) * (target + 1)))
                #else
                .frame(maxHeight: listHeight)
                #endif
                if pages.count > 1 {
                    Divider()
                    Button(action: removeAll) {
                        Text("Delete All Bookmarks").font(.system(size: 10)).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, minHeight: target).contentShape(Rectangle())
                    }
                }
            }
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var bookmarkList: some View {
        #if os(iOS)
        List {
            ForEach(pages.sorted(), id: \.self) { page in
                row(page).listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 0, trailing: 6))
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .swipeActions {
                        Button("Delete", role: .destructive) { remove(page) }.buttonStyle(.automatic)
                    }
            }
        }.listStyle(.plain).scrollContentBackground(.hidden)
        #else
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(pages.sorted(), id: \.self) { page in row(page) }
            }.padding(6)
        }
        #endif
    }

    private func row(_ page: Int) -> some View {
        let active = page == current
        let valid = (0..<document.pageCount).contains(page)
        return HStack(spacing: 0) {
            Button { jump(page) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark.fill").font(.system(size: 11)).foregroundStyle(blue)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text("Page \(page + 1)").font(.system(size: 12, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? blue : .primary)
                            if active { Text("(current)").font(.system(size: 9)).foregroundStyle(blue) }
                        }
                        if valid, let snippet = Self.snippet(document.page(at: page)?.string) {
                            Text(snippet).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(minHeight: target).contentShape(Rectangle())
            }.disabled(!valid)
                .accessibilityLabel("Page \(page + 1)")
                .accessibilityAddTraits(active ? .isSelected : [])
            Button { remove(page) } label: {
                Image(systemName: "trash").font(.system(size: 10))
                    .foregroundStyle(hovered == page ? .red : .secondary)
                    .frame(width: target, height: target).contentShape(Rectangle())
            }.accessibilityLabel("Delete bookmark for page \(page + 1)").hoverHint("Delete Bookmark")
        }
        .padding(.leading, 10).padding(.trailing, 4)
        #if os(macOS)
        .padding(.vertical, 6)
        #endif
        .background(active ? blue.opacity(0.08) : (hovered == page ? Color.primary.opacity(0.04) : .clear),
                    in: RoundedRectangle(cornerRadius: 5))
        .onHover { inside in
            if inside { hovered = page } else if hovered == page { hovered = nil }
        }
    }

    static func snippet(_ text: String?) -> String? {
        guard let first = text?.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        return first.count > 45 ? String(first.prefix(42)) + "..." : first
    }
}
