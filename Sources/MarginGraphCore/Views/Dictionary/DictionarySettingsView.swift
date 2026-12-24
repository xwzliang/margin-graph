import SwiftUI
import UniformTypeIdentifiers

/// Cross-platform settings panel for Apple Dictionary default and downloadable/importable EN ↔ ZH packs.
public struct DictionarySettingsView: View {
    @ObservedObject private var manager: DictionaryManager
    @State private var showingImporter = false
    @Environment(\.dismiss) private var dismiss
    public var onDismiss: (() -> Void)?

    public init(manager: DictionaryManager = .shared, onDismiss: (() -> Void)? = nil) {
        self._manager = ObservedObject(wrappedValue: manager)
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Dictionaries")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") {
                    if let onDismiss { onDismiss() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    if let error = manager.lastError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button {
                                manager.lastError = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    defaultSourceSection
                    downloadablePacksSection
                    importSection
                    installedSection
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 540)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: Self.importContentTypes,
            allowsMultipleSelection: false
        ) { outcome in
            switch outcome {
            case .success(let urls):
                guard let first = urls.first else { return }
                Task { await manager.importLocalFile(from: first) }
            case .failure(let error):
                manager.lastError = error.localizedDescription
            }
        }
    }

    private var defaultSourceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Default Source")
                .font(.headline)

            Toggle(isOn: $manager.useAppleDictionary) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Built-in Dictionary")
                        .font(.body)
                    #if os(macOS)
                    Text("Queries Dictionary.app inline (enable Oxford English–Chinese and Chinese–English in Dictionary.app for bilingual results).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    #else
                    Text("Checks iOS system dictionaries and provides one-tap access to Apple's native lookup sheet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    #endif
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var downloadablePacksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Open-Source Offline Packs (English ↔ Chinese)")
                .font(.headline)

            ForEach(DictionaryCatalog.availablePacks) { item in
                catalogRow(item)
            }
        }
    }

    private func catalogRow(_ item: DictionaryCatalogItem) -> some View {
        let installed = manager.isInstalled(catalogID: item.id)
        let progress = manager.downloadProgress[item.id]
        let status = manager.activeStatus[item.id]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                        Text(item.direction.badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                        Text(item.license)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(item.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Download size: ~\(DictionaryTextNormalizer.formatByteCount(item.approximateBytes))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 8)

                if let progress {
                    VStack(alignment: .trailing, spacing: 4) {
                        Button("Cancel") {
                            manager.cancelDownload(itemID: item.id)
                        }
                        .controlSize(.small)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else if installed {
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Button("Download") {
                        manager.downloadCatalogItem(item)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }

            if let progress {
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: progress, total: 1.0)
                    if let status {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Import Local Dictionary")
                .font(.headline)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import a dictionary pack from disk")
                        .font(.subheadline.weight(.medium))
                    Text("Supports SQLite packs (.sqlite, .db), ECDICT CSV (.csv), and CC-CEDICT (.txt, .txt.gz, .u8).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if manager.isImporting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Import File…") {
                        showingImporter = true
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Installed Offline Packs")
                .font(.headline)

            if manager.installedPacks.isEmpty {
                Text("No offline packs installed yet. Apple Built-in Dictionary will be used for lookups.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ForEach(manager.installedPacks) { pack in
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { pack.isEnabled },
                            set: { _ in manager.togglePack(id: pack.id) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(pack.name)
                                        .font(.subheadline.weight(.medium))
                                    Text(pack.direction.badge)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                Text("\(pack.entryCount.formatted()) entries • \(DictionaryTextNormalizer.formatByteCount(pack.fileSizeBytes)) • \(pack.license)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button(role: .destructive) {
                            manager.removePack(id: pack.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(pack.name)")
                        .accessibilityLabel("Remove \(pack.name)")
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private static var importContentTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .plainText, .gzip, .database]
        for ext in ["sqlite", "db", "u8", "csv", "txt", "gz"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        return types
    }
}
