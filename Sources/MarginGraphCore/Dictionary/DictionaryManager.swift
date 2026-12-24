import Foundation
import SwiftUI

@MainActor
public final class DictionaryManager: ObservableObject {
    public static let shared = DictionaryManager()
    public static let useAppleDictionaryKey = "MarginGraph.Dictionary.UseAppleSystem"

    @Published public var useAppleDictionary: Bool {
        didSet {
            defaults.set(useAppleDictionary, forKey: Self.useAppleDictionaryKey)
        }
    }

    @Published public private(set) var installedPacks: [DictionaryPackInfo] = []
    @Published public private(set) var downloadProgress: [String: Double] = [:]
    @Published public private(set) var activeStatus: [String: String] = [:]
    @Published public var isImporting: Bool = false
    @Published public var lastError: String?

    public let directoryURL: URL
    private let manifestURL: URL
    private let defaults: UserDefaults
    private var openStores: [String: SQLiteDictionaryStore] = [:]
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private let systemProvider = SystemDictionaryProvider()

    public init(directoryURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.useAppleDictionaryKey) == nil {
            self.useAppleDictionary = true
        } else {
            self.useAppleDictionary = defaults.bool(forKey: Self.useAppleDictionaryKey)
        }

        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.directoryURL = appSupport
                .appendingPathComponent("MarginGraph", isDirectory: true)
                .appendingPathComponent("Dictionaries", isDirectory: true)
        }
        self.manifestURL = self.directoryURL.appendingPathComponent("manifest.json")
        loadManifest()
    }

    // MARK: - Lookup

    public func lookup(_ rawText: String) -> DictionaryLookupResult {
        let normalized = DictionaryTextNormalizer.normalize(rawText)
        guard !normalized.isEmpty else {
            return DictionaryLookupResult(query: rawText, normalizedQuery: "", entries: [])
        }

        let exact = queryAllSources(for: normalized)
        if !exact.entries.isEmpty || exact.hasAppleDefinition {
            return DictionaryLookupResult(
                query: rawText,
                normalizedQuery: normalized,
                matchedQuery: normalized,
                usedLemmaFallback: false,
                entries: exact.entries,
                hasAppleDefinition: exact.hasAppleDefinition
            )
        }

        // Fall back to base lemma for inflected English words (e.g. "studies" -> "study").
        if let lemma = DictionaryTextNormalizer.lemmatize(normalized) {
            let lemmatized = queryAllSources(for: lemma)
            if !lemmatized.entries.isEmpty || lemmatized.hasAppleDefinition {
                return DictionaryLookupResult(
                    query: rawText,
                    normalizedQuery: normalized,
                    matchedQuery: lemma,
                    usedLemmaFallback: true,
                    entries: lemmatized.entries,
                    hasAppleDefinition: lemmatized.hasAppleDefinition
                )
            }
        }

        return DictionaryLookupResult(
            query: rawText,
            normalizedQuery: normalized,
            matchedQuery: nil,
            usedLemmaFallback: false,
            entries: [],
            hasAppleDefinition: false
        )
    }

    private func queryAllSources(for term: String) -> (entries: [DictionaryEntry], hasAppleDefinition: Bool) {
        var entries: [DictionaryEntry] = []
        var hasApple = false

        let isChinese = DictionaryTextNormalizer.containsChinese(term)
        let orderedPacks = installedPacks
            .filter(\.isEnabled)
            .sorted { lhs, rhs in
                packPriority(lhs.direction, isChinese: isChinese) < packPriority(rhs.direction, isChinese: isChinese)
            }

        for pack in orderedPacks {
            if let store = store(for: pack) {
                entries.append(contentsOf: store.lookup(term))
            }
        }

        if useAppleDictionary {
            #if os(macOS)
            let appleEntries = systemProvider.lookup(term)
            if !appleEntries.isEmpty {
                hasApple = true
                entries.append(contentsOf: appleEntries)
            }
            #else
            hasApple = SystemDictionaryProvider.hasDefinition(for: term)
            #endif
        }

        return (entries, hasApple)
    }

    private func packPriority(_ direction: DictionaryDirection, isChinese: Bool) -> Int {
        switch (isChinese, direction) {
        case (true, .chineseToEnglish), (false, .englishToChinese): return 0
        case (_, .general): return 1
        default: return 2
        }
    }

    private func store(for pack: DictionaryPackInfo) -> SQLiteDictionaryStore? {
        if let cached = openStores[pack.id] {
            return cached
        }
        let url = directoryURL.appendingPathComponent(pack.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let opened = try? SQLiteDictionaryStore(
            fileURL: url,
            sourceName: pack.name,
            sourceKind: pack.kind,
            direction: pack.direction
        ) else {
            return nil
        }
        openStores[pack.id] = opened
        return opened
    }

    // MARK: - Pack Management

    public func isInstalled(catalogID: String) -> Bool {
        installedPacks.contains { $0.catalogID == catalogID }
    }

    public func togglePack(id: String) {
        guard let index = installedPacks.firstIndex(where: { $0.id == id }) else { return }
        installedPacks[index].isEnabled.toggle()
        saveManifest()
    }

    public func removePack(id: String) {
        guard let index = installedPacks.firstIndex(where: { $0.id == id }) else { return }
        let pack = installedPacks.remove(at: index)
        openStores.removeValue(forKey: pack.id)
        let url = directoryURL.appendingPathComponent(pack.fileName)
        try? FileManager.default.removeItem(at: url)
        saveManifest()
    }

    public func cancelDownload(itemID: String) {
        downloadTasks[itemID]?.cancel()
        downloadTasks.removeValue(forKey: itemID)
        downloadProgress.removeValue(forKey: itemID)
        activeStatus.removeValue(forKey: itemID)
    }

    public func downloadCatalogItem(_ item: DictionaryCatalogItem) {
        guard downloadTasks[item.id] == nil else { return }
        lastError = nil
        downloadProgress[item.id] = 0.0
        activeStatus[item.id] = "Downloading…"

        let dir = directoryURL
        let reportProgress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                self?.downloadProgress[item.id] = value
            }
        }
        let task = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.downloadTasks.removeValue(forKey: item.id)
                    self?.downloadProgress.removeValue(forKey: item.id)
                    self?.activeStatus.removeValue(forKey: item.id)
                }
            }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let tempDownloadURL = try await Self.downloadFile(from: item.downloadURL) { fraction in
                    reportProgress(fraction * 0.7)
                }
                defer { try? FileManager.default.removeItem(at: tempDownloadURL) }

                try Task.checkCancellation()
                await MainActor.run {
                    self?.activeStatus[item.id] = "Indexing…"
                    self?.downloadProgress[item.id] = 0.72
                }

                let tempSQLiteURL = dir.appendingPathComponent("\(item.fileName).tmp")
                let finalSQLiteURL = dir.appendingPathComponent(item.fileName)
                defer { try? FileManager.default.removeItem(at: tempSQLiteURL) }

                let entryCount: Int = try await Task.detached(priority: .userInitiated) {
                    let onProgress: @Sendable (Double) -> Void = { p in
                        reportProgress(0.72 + p * 0.28)
                    }
                    switch item.kind {
                    case .cedict:
                        return try SQLiteDictionaryStore.importCEDICT(
                            from: tempDownloadURL,
                            to: tempSQLiteURL,
                            sourceName: item.name,
                            progress: onProgress
                        )
                    case .ecdict:
                        return try SQLiteDictionaryStore.importECDICTCSV(
                            from: tempDownloadURL,
                            to: tempSQLiteURL,
                            sourceName: item.name,
                            progress: onProgress
                        )
                    default:
                        let validated = try SQLiteDictionaryStore.validateAndCopySQLitePack(
                            from: tempDownloadURL,
                            to: tempSQLiteURL
                        )
                        return validated.entryCount
                    }
                }.value

                try Task.checkCancellation()
                let fm = FileManager.default
                if fm.fileExists(atPath: finalSQLiteURL.path) {
                    try fm.removeItem(at: finalSQLiteURL)
                }
                try fm.moveItem(at: tempSQLiteURL, to: finalSQLiteURL)
                let size = ((try? fm.attributesOfItem(atPath: finalSQLiteURL.path))?[.size] as? Int64) ?? 0

                let pack = DictionaryPackInfo(
                    id: item.id,
                    name: item.name,
                    direction: item.direction,
                    kind: item.kind,
                    license: item.license,
                    attribution: item.attribution,
                    entryCount: entryCount,
                    fileName: item.fileName,
                    fileSizeBytes: size,
                    installedAt: Date(),
                    isEnabled: true,
                    catalogID: item.id
                )

                await MainActor.run { [weak self] in
                    self?.registerInstalledPack(pack)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    self?.lastError = "Failed to install \(item.name): \(error.localizedDescription)"
                }
            }
        }
        downloadTasks[item.id] = task
    }

    public func importLocalFile(from sourceURL: URL) async {
        lastError = nil
        isImporting = true
        defer { isImporting = false }

        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let dir = directoryURL
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ext = sourceURL.pathExtension.lowercased()
            let baseName = sourceURL.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: ".txt", with: "")
            let safeID = "local-\(UUID().uuidString.prefix(8))"
            let fileName = "\(safeID).sqlite"
            let destinationURL = dir.appendingPathComponent(fileName)

            let info: DictionaryPackInfo = try await Task.detached(priority: .userInitiated) {
                let entryCount: Int
                let kind: DictionarySourceKind
                let direction: DictionaryDirection
                let name: String
                let license: String
                let attribution: String

                if ext == "sqlite" || ext == "db" {
                    let result = try SQLiteDictionaryStore.validateAndCopySQLitePack(
                        from: sourceURL,
                        to: destinationURL
                    )
                    entryCount = result.entryCount
                    kind = result.kind
                    direction = result.direction
                    name = result.title ?? baseName
                    license = kind == .ecdict ? "MIT" : "Custom"
                    attribution = sourceURL.lastPathComponent
                } else if ext == "csv" {
                    entryCount = try SQLiteDictionaryStore.importECDICTCSV(
                        from: sourceURL,
                        to: destinationURL,
                        sourceName: baseName.isEmpty ? "ECDICT" : baseName
                    )
                    kind = .ecdict
                    direction = .englishToChinese
                    name = baseName.isEmpty ? "ECDICT" : baseName
                    license = "MIT"
                    attribution = sourceURL.lastPathComponent
                } else if ext == "gz" || ext == "txt" || ext == "u8" {
                    entryCount = try SQLiteDictionaryStore.importCEDICT(
                        from: sourceURL,
                        to: destinationURL,
                        sourceName: baseName.isEmpty ? "CC-CEDICT" : baseName
                    )
                    kind = .cedict
                    direction = .chineseToEnglish
                    name = baseName.isEmpty ? "CC-CEDICT" : baseName
                    license = "CC BY-SA 4.0"
                    attribution = sourceURL.lastPathComponent
                } else {
                    throw DictionaryStoreError.invalidFormat("Supported formats: .sqlite, .db, .csv (ECDICT), .txt / .txt.gz / .u8 (CC-CEDICT).")
                }

                let size = ((try? FileManager.default.attributesOfItem(atPath: destinationURL.path))?[.size] as? Int64) ?? 0
                return DictionaryPackInfo(
                    id: safeID,
                    name: name,
                    direction: direction,
                    kind: kind,
                    license: license,
                    attribution: attribution,
                    entryCount: entryCount,
                    fileName: fileName,
                    fileSizeBytes: size,
                    installedAt: Date(),
                    isEnabled: true,
                    catalogID: nil
                )
            }.value

            registerInstalledPack(info)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func registerInstalledPack(_ pack: DictionaryPackInfo) {
        openStores.removeValue(forKey: pack.id)
        if let idx = installedPacks.firstIndex(where: { $0.id == pack.id }) {
            installedPacks[idx] = pack
        } else {
            installedPacks.append(pack)
        }
        saveManifest()
    }

    // MARK: - Persistence

    private func loadManifest() {
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let packs = try? JSONDecoder().decode([DictionaryPackInfo].self, from: data) else {
            installedPacks = []
            return
        }
        installedPacks = packs.filter { pack in
            FileManager.default.fileExists(atPath: directoryURL.appendingPathComponent(pack.fileName).path)
        }
    }

    private func saveManifest() {
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(installedPacks)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            lastError = "Could not save dictionary list: \(error.localizedDescription)"
        }
    }

    private static func downloadFile(
        from url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let delegate = DownloadProgressDelegate(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (tempURL, response) = try await session.download(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw DictionaryStoreError.openFailed("Server returned HTTP \(http.statusCode).")
        }
        let stableTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mg-dict-\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: stableTemp)
        try FileManager.default.moveItem(at: tempURL, to: stableTemp)
        return stableTemp
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        progress(fraction)
    }
}
