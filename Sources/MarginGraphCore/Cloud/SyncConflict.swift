import SwiftUI

public struct SyncConflict: Codable, Equatable, Identifiable, Sendable {
    enum Source: Codable, Equatable, Sendable {
        case cloud(CloudID, String)
        case org(UUID, String)
    }
    let source: Source
    let title: String
    let mine: String
    let other: String
    let expected: String
    // Re-read on presentation only. The original alternatives stay intact.
    var newerDraft: String?
    public var id: String {
        switch source {
        case .org(let id, let path): "org-" + id.uuidString + path
        case .cloud(let id, let field): id.id + field
        }
    }

    // Keep the common context and mark each deletion/insertion by its
    // original index. Bound the difference algorithm on very large files.
    struct Line: Equatable, Sendable {
        enum Kind: Sendable { case same, mine, other }
        let kind: Kind
        let text: String
    }

    func lines() -> [Line] {
        let a = mine.components(separatedBy: "\n"), b = other.components(separatedBy: "\n")
        var removed = Set<Int>(), added = Set<Int>()
        if a.count + b.count > 3_000 {
            var from = 0, tail = 0
            let length = min(a.count, b.count)
            while from < length, a[from] == b[from] { from += 1 }
            while tail < length - from, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
            removed = Set(from..<(a.count - tail))
            added = Set(from..<(b.count - tail))
        } else {
            for change in b.difference(from: a) {
                switch change {
                case .remove(let i, _, _): removed.insert(i)
                case .insert(let i, _, _): added.insert(i)
                }
            }
        }
        var lines: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if removed.contains(i) {
                lines.append(.init(kind: .mine, text: a[i]))
                i += 1
            } else if added.contains(j) {
                lines.append(.init(kind: .other, text: b[j]))
                j += 1
            } else {
                lines.append(.init(kind: .same, text: a[i]))
                i += 1
                j += 1
            }
        }
        return lines
    }
}

public struct SyncConflictButton: View {
    let items: [SyncConflict]
    let resolve: (SyncConflict, String) async throws -> Void
    // Hold the comparison still while the user edits a manual resolution.
    // The resolver validates this snapshot against the live versions on save.
    private struct Comparison: Identifiable {
        let id = UUID()
        let items: [SyncConflict]
    }
    @State private var comparison: Comparison?

    public init(items: [SyncConflict], resolve: @escaping (SyncConflict, String) async throws -> Void) {
        self.items = items
        self.resolve = resolve
    }

    public var body: some View {
        Group {
            if !items.isEmpty {
                Button("Conflicts (\(items.count))") { comparison = Comparison(items: items) }
                    .frame(minHeight: 44)
            }
        }
        .sheet(item: $comparison) { snapshot in
            ConflictReview(items: snapshot.items, resolve: resolve)
        }
    }
}

private struct ConflictReview: View {
    let items: [SyncConflict]
    let resolve: (SyncConflict, String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?
    @State private var editing = false
    @State private var draft = ""
    @State private var saving = false
    @State private var failure: String?
    @State private var rows = [SyncConflict.Line]()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Conflicts (\(items.count))").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44).disabled(editing)
            }
            if let item = items.first(where: { $0.id == selected }) ?? items.first {
                let i = items.firstIndex(of: item) ?? 0
                if items.count > 1, !editing {
                    HStack {
                        Button("Previous") { selected = items[i - 1].id }.disabled(i == 0).frame(minHeight: 44)
                        Spacer()
                        Text("\(i + 1) of \(items.count)").monospacedDigit()
                        Spacer()
                        Button("Next") { selected = items[i + 1].id }.disabled(i + 1 >= items.count).frame(minHeight: 44)
                    }
                }
                Text(item.title).font(.headline).lineLimit(2)
                HStack {
                    Text("− Mine").foregroundStyle(.orange)
                    Text("+ Other").foregroundStyle(MarginNoteTheme.Notes.teal)
                }.font(.callout.weight(.medium))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(rows.indices, id: \.self) { i in
                            let line = rows[i]
                            let shade: Color = line.kind == .mine ? .orange : MarginNoteTheme.Notes.teal
                            HStack(alignment: .top) {
                                Text(line.kind == .mine ? "−" : line.kind == .other ? "+" : " ").foregroundStyle(shade)
                                Text(verbatim: line.text).textSelection(.enabled)
                            }.font(.system(.callout, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                                .background(shade.opacity(line.kind == .same ? 0 : 0.12))
                        }
                    }
                }.task(id: item.id) {
                    rows = []
                    let result = await Task.detached(priority: .userInitiated) { item.lines() }.value
                    if !Task.isCancelled { rows = result }
                }
                if item.newerDraft != nil {
                    Text("This field changed again. Merge Manually starts with your latest text.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if editing {
                    TextEditor(text: $draft).accessibilityLabel("Merged text").font(.body)
                        .frame(minHeight: 86).overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary))
                    HStack {
                        Button("Cancel") { editing = false }.frame(minHeight: 44)
                        Spacer()
                        Button("Save Merge") { save(item, draft) }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { choices(item); manual(item) }.fixedSize()
                        VStack(spacing: 8) { HStack(spacing: 12) { choices(item) }; manual(item) }
                    }.buttonStyle(.bordered).frame(maxWidth: .infinity)
                }
            }
        }.padding(16).background(MarginNoteTheme.Notes.paper).tint(MarginNoteTheme.Notes.teal)
        .disabled(saving).interactiveDismissDisabled(editing || saving)
        #if os(macOS)
        .frame(width: 560, height: 580)
        #endif
        .alert("Could not resolve conflict", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder private func choices(_ item: SyncConflict) -> some View {
        Button { save(item, item.mine) } label: { actionTitle("Keep Mine") }
        Button { save(item, item.other) } label: { actionTitle("Keep Other") }
    }

    private func manual(_ item: SyncConflict) -> some View {
        Button { draft = item.newerDraft ?? item.expected; editing = true } label: { actionTitle("Merge Manually") }
    }

    private func actionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).frame(minHeight: 30).contentShape(Rectangle())
    }

    private func save(_ item: SyncConflict, _ text: String) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await resolve(item, text)
                editing = false
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}
