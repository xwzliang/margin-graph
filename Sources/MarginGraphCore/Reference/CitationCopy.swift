import SwiftUI

enum CitationFormat: String, CaseIterable {
    case bibtex = "BibTeX", org = "Org-cite", pandoc = "Pandoc", apa = "APA", chicago = "Chicago", ieee = "IEEE"

    func text(for entry: BibTeXEntry) -> String {
        switch self {
        case .bibtex: return entry.source
        case .org: return "[cite:@\(entry.key)]"
        case .pandoc: return "[@\(entry.key)]"
        default: break
        }

        func field(_ name: String) -> String { BibTeXEntry.visibleText(entry.fields[name] ?? "") }
        func joined(_ parts: [String], separator: String = ", ") -> String {
            parts.filter { !$0.isEmpty }.joined(separator: separator)
        }
        func sentence(_ value: String) -> String {
            guard let last = value.last, !".!?。".contains(last) else { return value }
            return value + "."
        }
        let raw = entry.fields["author"] ?? entry.fields["editor"] ?? ""
        let people = raw.components(separatedBy: " and ").filter { !$0.isEmpty }
        var names = people.enumerated().map { index, value -> String in
            let text = BibTeXEntry.visibleText(value)
            if value.hasPrefix("{"), value.hasSuffix("}") { return text }
            let parts = text.components(separatedBy: ", ").filter { !$0.isEmpty }
            let tokens = text.split(whereSeparator: \.isWhitespace)
            let family = parts.count > 1 ? parts[0] : tokens.last.map(String.init) ?? text
            let given = parts.count > 1 ? parts.last! : tokens.dropLast().joined(separator: " ")
            let initials = given.split(whereSeparator: \.isWhitespace).map {
                $0.split(separator: "-").map { String($0.prefix(1)).uppercased() + "." }.joined(separator: "-")
            }.joined(separator: " ")
            switch self {
            case .apa: return joined([family, initials])
            case .chicago where index == 0: return joined([family, given])
            case .chicago: return joined([given, family], separator: " ")
            default: return joined([initials, family], separator: " ")
            }
        }
        let author: String
        if names.count > 1 {
            let last = names.removeLast()
            let separator = self == .apa ? ", & " : (names.count == 1 ? " and " : ", and ")
            author = names.joined(separator: ", ") + separator + last
        } else { author = names.first ?? "" }

        let title = joined([entry.title.isEmpty ? entry.key : entry.title, field("subtitle")], separator: ": ")
        let year = entry.year.isEmpty ? "n.d." : entry.year
        let venue = [field("journal"), field("journaltitle"), field("booktitle")].first { !$0.isEmpty } ?? ""
        let publisher = field("publisher")
        let volume = field("volume"), number = field("number")
        let pages = field("pages").replacingOccurrences(of: "--", with: "–")
        let doi = field("doi").replacingOccurrences(of: #"(?i)^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)"#,
                                                   with: "", options: .regularExpression)
        let url = doi.isEmpty ? field("url") : "https://doi.org/" + doi
        let container = venue.isEmpty ? publisher : venue
        let periodical = !venue.isEmpty || entry.type == "article"
        let issue = number.isEmpty ? "" : "no. " + number
        switch self {
        case .apa:
            let vol = volume + (number.isEmpty ? "" : "(\(number))")
            let info = sentence(joined([container, vol, pages]))
            let lead = author.isEmpty ? sentence(title) : sentence(author)
            return joined([lead, "(\(year)).", author.isEmpty ? "" : sentence(title), info, url], separator: " ")
        case .chicago:
            let name = periodical ? "“\(sentence(title))”" : sentence(title)
            let info = joined([joined([venue, volume], separator: " "), issue])
            let publication = periodical
                ? joined([info, "(\(year))" + (pages.isEmpty ? "" : ": " + pages)], separator: " ")
                : joined([publisher, year])
            return joined([sentence(author), name, sentence(publication), url], separator: " ")
        default:
            let details = joined([container, volume.isEmpty ? "" : "vol. " + volume, issue,
                                  pages.isEmpty ? "" : "pp. " + pages, year, doi.isEmpty ? "" : "doi: " + doi])
            let work = periodical ? "“\(title),” " + details : joined([title, details], separator: ". ")
            return joined(["[1]", sentence(joined([author, work])), doi.isEmpty ? url : ""], separator: " ")
        }
    }
}

/// Inline choices stay inside the detail scroll view even in a narrow split.
struct CitationCopy: View {
    let entry: BibTeXEntry
    @State private var expanded = false
    @State private var copied: CitationFormat?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                Label("Copy citation", systemImage: expanded ? "chevron.up" : "chevron.down")
            }
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 6)], spacing: 4) {
                    ForEach(CitationFormat.allCases, id: \.self) { style in
                        Button(style.rawValue) {
                            let text = style.text(for: entry)
                            #if os(macOS)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            #else
                            UIPasteboard.general.string = text
                            #endif
                            copied = style
                        }
                        .accessibilityLabel("Copy " + style.rawValue)
                        .frame(maxWidth: .infinity)
                    }
                }
                if let copied {
                    Text("Copied " + copied.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        #if os(iOS)
        .buttonStyle(ShelfButtonStyle())
        #endif
    }
}
