import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Instant offline/system dictionary lookup card designed to live inside `InWindowPopoverContainer`.
public struct DictionaryLookupPopoverView: View {
    @ObservedObject private var manager: DictionaryManager
    @ObservedObject private var speaker: DictionarySpeaker
    @State private var queryText: String
    @State private var result: DictionaryLookupResult?
    @State private var copiedEntryID: String?
    @FocusState private var isSearchFocused: Bool

    public let maxBodyHeight: CGFloat
    public let expanded: Bool
    public let onOpenSettings: () -> Void
    public let onClose: () -> Void
    public var onOpenAppleDictionary: ((String) -> Void)?
    public var onSearchWeb: ((String) -> Void)?

    public init(
        term: String,
        initialResult: DictionaryLookupResult? = nil,
        manager: DictionaryManager = .shared,
        speaker: DictionarySpeaker = .shared,
        maxBodyHeight: CGFloat = 320,
        expanded: Bool = false,
        onOpenSettings: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onOpenAppleDictionary: ((String) -> Void)? = nil,
        onSearchWeb: ((String) -> Void)? = nil
    ) {
        self._manager = ObservedObject(wrappedValue: manager)
        self._speaker = ObservedObject(wrappedValue: speaker)
        self._queryText = State(initialValue: DictionaryTextNormalizer.normalize(term))
        self._result = State(initialValue: initialResult)
        self.maxBodyHeight = max(120, maxBodyHeight)
        self.expanded = expanded
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose
        self.onOpenAppleDictionary = onOpenAppleDictionary
        self.onSearchWeb = onSearchWeb
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            contentBody
            Divider()
            footer
        }
        .task(id: queryText) {
            let normalized = DictionaryTextNormalizer.normalize(queryText)
            if result?.normalizedQuery != normalized {
                runLookup(queryText)
            }
        }
        .onChange(of: manager.installedPacks) {
            runLookup(queryText)
        }
        .onChange(of: manager.useAppleDictionary) {
            runLookup(queryText)
        }
        .onDisappear {
            speaker.stopIfPrefix("dict-popover:")
        }
    }

    private var header: some View {
        let iconSize: CGFloat = expanded ? 14 : 12
        let buttonSize: CGFloat = expanded ? 28 : 24
        return HStack(spacing: expanded ? 8 : 6) {
            Image(systemName: "book.closed")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Look up word…", text: $queryText)
                .textFieldStyle(.plain)
                .font(.system(size: expanded ? 15 : 13, weight: .medium))
                .focused($isSearchFocused)
                .onSubmit {
                    runLookup(queryText)
                }

            if !queryText.isEmpty {
                Button {
                    queryText = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: expanded ? 14 : 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear lookup query")
            }

            Button(action: onOpenSettings) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: iconSize))
                    .foregroundStyle(.secondary)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Manage Dictionaries")
            .accessibilityLabel("Manage Dictionaries")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: expanded ? 13 : 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close lookup popover")
        }
        .padding(.horizontal, expanded ? 12 : 10)
        .padding(.vertical, expanded ? 10 : 8)
    }

    @ViewBuilder
    private var contentBody: some View {
        if let result {
            if result.normalizedQuery.isEmpty {
                emptyPrompt(message: "Enter an English or Chinese word to look up.")
            } else if result.entries.isEmpty && !result.hasAppleDefinition {
                noResultsView(for: result.normalizedQuery)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: expanded ? 12 : 10) {
                        if result.usedLemmaFallback, let matched = result.matchedQuery {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: expanded ? 11.5 : 10))
                                Text("Showing base form “\(matched)”")
                                    .font(.system(size: expanded ? 12.5 : 11))
                            }
                            .foregroundStyle(.secondary)
                        }

                        ForEach(result.entries) { entry in
                            entryCard(entry)
                        }

                        #if os(iOS)
                        if result.hasAppleDefinition, let onOpenAppleDictionary {
                            Button {
                                onOpenAppleDictionary(result.matchedQuery ?? result.normalizedQuery)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "character.book.closed.fill")
                                        .font(.system(size: expanded ? 16 : 14))
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Apple Dictionary")
                                            .font(.system(size: expanded ? 14 : 12.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text("Tap to view definition for “\(result.matchedQuery ?? result.normalizedQuery)”")
                                            .font(.system(size: expanded ? 12.5 : 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: expanded ? 12.5 : 11, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, expanded ? 12 : 10)
                                .padding(.vertical, expanded ? 10 : 8)
                                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        #endif
                    }
                    .padding(expanded ? 12 : 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: maxBodyHeight)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
        }
    }

    private func entryCard(_ entry: DictionaryEntry) -> some View {
        let headwordSize: CGFloat = expanded ? 17.5 : 15
        let traditionalSize: CGFloat = expanded ? 15 : 13
        let badgeSize: CGFloat = expanded ? 11 : 10
        let phoneticSize: CGFloat = expanded ? 14 : 12
        let tagSize: CGFloat = expanded ? 10.5 : 9.5
        let defSize: CGFloat = expanded ? 14.5 : 12.5
        let englishDefSize: CGFloat = expanded ? 12.5 : 11

        return VStack(alignment: .leading, spacing: expanded ? 7 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.headword)
                    .font(.system(size: headwordSize, weight: .bold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)

                if let traditional = entry.traditional, !traditional.isEmpty, traditional != entry.headword {
                    Text("(\(traditional))")
                        .font(.system(size: traditionalSize))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Spacer(minLength: 4)

                Text(entry.sourceName)
                    .font(.system(size: badgeSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, expanded ? 7 : 6)
                    .padding(.vertical, expanded ? 2.5 : 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)

                let entrySpeakID = "dict-popover:\(entry.id)"
                let isSpeaking = speaker.speakingID == entrySpeakID
                Button {
                    speaker.speak(entry.headword, id: entrySpeakID)
                } label: {
                    Image(systemName: isSpeaking ? "stop.circle.fill" : "speaker.wave.2")
                        .font(.system(size: expanded ? 12.5 : 11))
                        .foregroundStyle(isSpeaking ? Color.accentColor : Color.secondary)
                        .frame(width: expanded ? 24 : 20, height: expanded ? 24 : 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isSpeaking ? "Stop pronunciation" : "Pronounce word")
                .accessibilityLabel(isSpeaking ? "Stop pronouncing \(entry.headword)" : "Pronounce \(entry.headword)")
                .accessibilityIdentifier("dictionary-speak-\(entry.headword)")

                Button {
                    copyToClipboard(entry.copyText)
                    copiedEntryID = entry.id
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        if copiedEntryID == entry.id { copiedEntryID = nil }
                    }
                } label: {
                    Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: expanded ? 12 : 10.5))
                        .foregroundStyle(copiedEntryID == entry.id ? Color.accentColor : Color.secondary)
                        .frame(width: expanded ? 24 : 20, height: expanded ? 24 : 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copy entry")
                .accessibilityLabel("Copy \(entry.headword)")
            }

            if let phonetic = entry.phonetic, !phonetic.isEmpty {
                Text(entry.sourceKind == .cedict ? phonetic : "/\(phonetic)/")
                    .font(.system(size: phoneticSize))
                    .foregroundStyle(Color.accentColor)
                    .textSelection(.enabled)
            }

            if !entry.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(entry.tags.prefix(5), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: tagSize, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, expanded ? 6 : 5)
                            .padding(.vertical, expanded ? 2 : 1.5)
                            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            VStack(alignment: .leading, spacing: expanded ? 4 : 3) {
                ForEach(Array(entry.definitions.enumerated()), id: \.offset) { idx, line in
                    if entry.definitions.count > 1 && entry.sourceKind == .cedict {
                        HStack(alignment: .top, spacing: 5) {
                            Text("\(idx + 1).")
                                .font(.system(size: expanded ? 13 : 11.5))
                                .foregroundStyle(.tertiary)
                                .frame(minWidth: expanded ? 16 : 14, alignment: .trailing)
                            Text(line)
                                .font(.system(size: defSize))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(line)
                            .font(.system(size: defSize))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !entry.englishDefinitions.isEmpty {
                VStack(alignment: .leading, spacing: expanded ? 3 : 2) {
                    ForEach(Array(entry.englishDefinitions.prefix(3).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: englishDefSize))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(expanded ? 12 : 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func emptyPrompt(message: String) -> some View {
        Text(message)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
    }

    private func noResultsView(for term: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No definition found for “\(term)”.")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if manager.installedPacks.isEmpty {
                Text("Download offline English ↔ Chinese packs (ECDICT / CC-CEDICT) or enable bilingual dictionaries in system settings.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Manage Dictionaries…", action: onOpenSettings)
                    .controlSize(.small)
                if let onSearchWeb {
                    Button("Search Web") { onSearchWeb(term) }
                        .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                #if os(macOS)
                Button {
                    openInMacDictionaryApp(queryText)
                } label: {
                    Label("Open in Dictionary", systemImage: "arrow.up.right.square")
                        .font(.system(size: expanded ? 12.5 : 11))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                #else
                if let onOpenAppleDictionary {
                    Button {
                        onOpenAppleDictionary(DictionaryTextNormalizer.normalize(queryText))
                    } label: {
                        Label("Apple Dictionary", systemImage: "character.book.closed")
                            .font(.system(size: expanded ? 13 : 11.5))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
                #endif
            }

            Spacer()

            let enabledCount = manager.installedPacks.filter(\.isEnabled).count
            if enabledCount > 0 {
                Text("\(enabledCount) offline pack\(enabledCount == 1 ? "" : "s")")
                    .font(.system(size: expanded ? 11.5 : 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: true, vertical: false)
            } else if let onSearchWeb, !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Search Web") { onSearchWeb(DictionaryTextNormalizer.normalize(queryText)) }
                    .font(.system(size: expanded ? 12.5 : 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, expanded ? 12 : 10)
        .padding(.vertical, expanded ? 8 : 6)
    }

    private func runLookup(_ raw: String) {
        result = manager.lookup(raw)
    }

    private func copyToClipboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    #if os(macOS)
    private func openInMacDictionaryApp(_ raw: String) {
        let term = DictionaryTextNormalizer.normalize(raw)
        guard !term.isEmpty,
              let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "dict:///\(encoded)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
    #endif
}
