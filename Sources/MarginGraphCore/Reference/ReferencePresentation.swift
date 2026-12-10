import SwiftUI

public enum ReferenceLayout {
    public static let listFraction: CGFloat = 0.48
}

extension BibTeXEntry {
    public func matchesReferenceSearch(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [title, author, year, type, key, fields["isbn"] ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

public struct ReferenceTabLabel: View {
    let name: String
    let selected: Bool

    public init(name: String, selected: Bool) {
        self.name = name
        self.selected = selected
    }

    public var body: some View {
        Text(name)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(selected ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

public struct ReferenceRow: View {
    let entry: BibTeXEntry

    public init(entry: BibTeXEntry) { self.entry = entry }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title.isEmpty ? entry.key : entry.title)
                .font(.body.weight(.medium)).lineLimit(2)
            Text([entry.author, entry.year, entry.key].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}
