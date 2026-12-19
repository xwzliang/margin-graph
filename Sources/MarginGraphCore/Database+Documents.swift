import Foundation
import CryptoKit
import PDFKit
#if canImport(SQLite3)
import SQLite3
#endif

public extension Database {
    /// Older package imports in external libraries used the built-in Documents folder.
    func relocateLegacyPackageDocument(
        _ document: Document, from legacyDirectory: URL, into managedDirectory: URL
    ) throws -> Document {
        let legacyPath = legacyDirectory.standardizedFileURL.path + "/"
        guard !document.filePath.isEmpty, URL(fileURLWithPath: document.filePath).standardizedFileURL.path.hasPrefix(legacyPath)
        else { return document }
        guard let current = try getDocument(id: document.id) else {
            throw DatabaseError.open("The imported document was removed during export.")
        }
        guard URL(fileURLWithPath: current.filePath).standardizedFileURL.path.hasPrefix(legacyPath),
              try hasRetainedPackage(for: current.md5) else { return current }

        let source = URL(fileURLWithPath: current.filePath).resolvingSymlinksInPath().standardizedFileURL
        let copy = try ManagedDocumentImport.copySource(source, into: managedDirectory)
        guard source != copy else { return current }
        var linked = false
        defer {
            if !linked { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        }
        // Copy outside the SQLite write transaction. A competing export may
        // have already recorded a copy or changed the source in the meantime.
        let result = try transaction {
            guard var latest = try getDocument(id: current.id) else {
                throw DatabaseError.open("The imported document was removed during export.")
            }
            guard latest.filePath == current.filePath else { return latest }
            try withStatement("UPDATE documents SET file_path = ? WHERE id = ?") { statement in
                bind(copy.path, to: 1, in: statement)
                bind(latest.id.uuidString, to: 2, in: statement)
                try requireDone(statement)
            }
            latest.filePath = copy.path
            return latest
        }
        linked = result.filePath == copy.path
        return result
    }

    private func hasRetainedPackage(for hash: String) throws -> Bool {
        try withStatement("SELECT 1 FROM imported_packages WHERE document_md5 = ?") { statement in
            bind(hash, to: 1, in: statement)
            return sqlite3_step(statement) == SQLITE_ROW
        }
    }

    func deleteDocument(id: UUID) throws {
        // First find the document's md5 to clean up associated cards
        if let doc = try getDocument(id: id) {
            try deleteCardsForDocument(md5: doc.md5)
            let topics = try allTopics()
            for var topic in topics where topic.bookMD5List.contains(doc.md5) {
                topic.bookMD5List.removeAll { $0 == doc.md5 }
                if topic.bookMD5List.isEmpty {
                    let remaining = (try? cardsForTopic(id: topic.id))?.count ?? 0
                    if remaining == 0 {
                        try? deleteTopic(id: topic.id)
                        continue
                    }
                }
                try? updateTopic(topic)
            }
        }
        try execute("DELETE FROM documents WHERE id = '\(id.uuidString)';")
    }

    func deleteDocument(md5: String) throws {
        try deleteCardsForDocument(md5: md5)
        let topics = try allTopics()
        for var topic in topics where topic.bookMD5List.contains(md5) {
            topic.bookMD5List.removeAll { $0 == md5 }
            if topic.bookMD5List.isEmpty {
                let remaining = (try? cardsForTopic(id: topic.id))?.count ?? 0
                if remaining == 0 {
                    try? deleteTopic(id: topic.id)
                    continue
                }
            }
            try? updateTopic(topic)
        }
        try execute("DELETE FROM documents WHERE md5 = '\(md5)';")
    }

    func syncAvailableDocuments(additionalSearchPaths: [URL] = [], libraryRoot: URL? = nil) throws {
        try repairDocumentIDs()

        // 1. Remove phantom documents with empty or non-existent file paths
        // Don't request a write lock on a clean rollback-journal library.
        let hasPhantoms = try withStatement("SELECT 1 FROM documents WHERE file_path = '' OR file_path IS NULL LIMIT 1") { row in
            switch sqlite3_step(row) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw DatabaseError.sqlite("Unable to check for empty document paths.")
            }
        }
        if hasPhantoms { try execute("DELETE FROM documents WHERE file_path = '' OR file_path IS NULL;") }
        if !isInMemory {
            let isNetwork = (libraryRoot != nil && Database.isNetworkVolume(url: libraryRoot!))
            if !isNetwork {
                let currentDocs = try allDocuments()
                for doc in currentDocs {
                    if !FileManager.default.fileExists(atPath: doc.filePath) {
                        try deleteDocument(id: doc.id)
                    }
                }
            }
        }

        // Remove built-in catalog discoveries, but keep owned packages that older
        // versions extracted into that directory so export can relocate them.
        if libraryRoot != nil {
            let defaultDocsDir = MarginNoteImporter.defaultDocumentsDirectory.standardizedFileURL.path + "/"
            for doc in try allDocuments() {
                let standardPath = URL(fileURLWithPath: doc.filePath).standardizedFileURL.path
                if standardPath.hasPrefix(defaultDocsDir), try !hasRetainedPackage(for: doc.md5) {
                    try deleteDocument(id: doc.id)
                }
            }
        }

        // Deduplicate any documents sharing the same file_path
        let currentDocs = try allDocuments()
        let allTopicsCached = try allTopics()
        var topicCountByBookMD5: [String: Int] = [:]
        for t in allTopicsCached {
            for b in t.bookMD5List {
                topicCountByBookMD5[b, default: 0] += 1
            }
        }

        let groupedByPath = Dictionary(grouping: currentDocs, by: { $0.filePath })
        for (path, docs) in groupedByPath where docs.count > 1 && !path.isEmpty {
            let bestDoc = docs.max { a, b in
                let aCards = (try? cardCountForDocument(md5: a.md5)) ?? 0
                let bCards = (try? cardCountForDocument(md5: b.md5)) ?? 0
                if aCards != bCards { return aCards < bCards }
                let aTopics = topicCountByBookMD5[a.md5] ?? 0
                let bTopics = topicCountByBookMD5[b.md5] ?? 0
                if aTopics != bTopics { return aTopics < bTopics }
                return a.md5.count < b.md5.count
            } ?? docs[0]

            for doc in docs where doc.id != bestDoc.id {
                try migrateDocumentMD5(from: doc.md5, to: bestDoc.md5)
                try deleteDocument(id: doc.id)
            }

            let sidecar = URL(fileURLWithPath: path).appendingPathExtension("md5")
            try? bestDoc.md5.write(to: sidecar, atomically: true, encoding: .utf8)
        }

        // Deduplicate documents sharing the same title in the same folder
        let docsAfterFilePath = try allDocuments()
        struct FolderTitleKey: Hashable {
            let folderId: UUID?
            let title: String
        }
        let groupedByFolderTitle = Dictionary(
            grouping: docsAfterFilePath.filter { !DocumentLibraryMove.isManagedPath($0.filePath) }
        ) { doc in
            FolderTitleKey(
                folderId: doc.folderId,
                title: doc.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            )
        }

        for (key, docs) in groupedByFolderTitle where docs.count > 1 && !key.title.isEmpty {
            let bestDoc = docs.max { a, b in
                let aCards = (try? cardCountForDocument(md5: a.md5)) ?? 0
                let bCards = (try? cardCountForDocument(md5: b.md5)) ?? 0
                if aCards != bCards { return aCards < bCards }
                let aTopics = topicCountByBookMD5[a.md5] ?? 0
                let bTopics = topicCountByBookMD5[b.md5] ?? 0
                if aTopics != bTopics { return aTopics < bTopics }
                let aExists = FileManager.default.fileExists(atPath: a.filePath)
                let bExists = FileManager.default.fileExists(atPath: b.filePath)
                if aExists != bExists { return !aExists && bExists }
                if a.totalPages != b.totalPages { return a.totalPages < b.totalPages }
                return a.id.uuidString < b.id.uuidString
            } ?? docs[0]

            for doc in docs where doc.id != bestDoc.id {
                // Distinct revisions can legitimately remain in different notebooks after Replace.
                // Title equality alone must not move their notes onto another PDF.
                guard (topicCountByBookMD5[doc.md5] ?? 0) == 0,
                      try cardsForDocument(md5: doc.md5).isEmpty else { continue }

                try migrateDocumentMD5(from: doc.md5, to: bestDoc.md5)
                try deleteDocument(id: doc.id)

                // If the redundant file is an auto-converted file inside MarginGraph/Documents, clean it from disk
                if !doc.filePath.isEmpty && doc.filePath != bestDoc.filePath {
                    let docURL = URL(fileURLWithPath: doc.filePath)
                    if docURL.path.contains("/MarginGraph/Documents/") {
                        try? FileManager.default.removeItem(at: docURL)
                        let sidecar1 = docURL.appendingPathExtension("md5")
                        try? FileManager.default.removeItem(at: sidecar1)
                        let sidecar2 = docURL.deletingPathExtension().appendingPathExtension("format")
                        try? FileManager.default.removeItem(at: sidecar2)
                        let sidecar3 = docURL.deletingPathExtension().appendingPathExtension("md5")
                        try? FileManager.default.removeItem(at: sidecar3)
                    }
                }
            }
        }

        // A repaired notebook can share a PDF with a populated notebook.
        // Only collapse an empty import stub when the same sibling matches
        // both its name and its sole book. Matching either alone loses data.
        let cardCounts = try cardCountsByTopic()
        func titleKey(_ topic: Topic) -> String {
            topic.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let populated = Dictionary(grouping: allTopicsCached.filter { cardCounts[$0.id, default: 0] > 0 },
                                   by: titleKey)
        for topic in allTopicsCached where cardCounts[topic.id, default: 0] == 0 {
            let title = titleKey(topic)
            guard !title.isEmpty, topic.bookMD5List.count == 1, let hash = topic.bookMD5List.first, !hash.isEmpty,
                  let siblings = populated[title],
                  siblings.contains(where: { $0.bookMD5List.contains(hash) }),
                  try excludedDocumentHashes(topicID: topic.id).isEmpty else { continue }
            // Recheck the snapshot and zero-card count under the write lock.
            do { try NotebookRemoval(topics: [topic], counts: [:]).apply(to: self) }
            catch NotebookShelfError.changed { continue }
        }

        // 2. Discover physical PDF files in search directories
        var searchDirectories: [URL] = []
        if let libraryRoot {
            let ext = libraryRoot.pathExtension.lowercased()
            let isPackage = ext == "marginbackupall" || ext == "marginpkg" || ext == "marginnotes"
            let isNetwork = Database.isNetworkVolume(url: libraryRoot)
            if !isPackage && !isNetwork {
                searchDirectories = [libraryRoot]
            }
        } else if !isInMemory {
            if let defaultDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("MarginGraph/Documents", isDirectory: true) {
                searchDirectories.append(defaultDir)
            }
        }

        searchDirectories.append(contentsOf: additionalSearchPaths)
        var seenDirs = Set<String>()
        searchDirectories = searchDirectories.filter { seenDirs.insert($0.standardizedFileURL.path).inserted }

        if !searchDirectories.isEmpty { try discoverDocuments(in: searchDirectories) }

        // 3. Repair topic bookMD5List to remove bloated 500+ phantom MD5s
        try repairTopicBookMD5Lists()
        try repairDocumentFolders(libraryRoot: libraryRoot)
    }

    private func discoverDocuments(in searchDirectories: [URL]) throws {
        let retiredPaths: Set<String> = try withStatement("SELECT file_path FROM retired_import_documents") { statement in
            var paths = Set<String>()
            while sqlite3_step(statement) == SQLITE_ROW { if let path = text(statement, 0) { paths.insert(path) } }
            return paths
        }
        let existingDocsForScan = try allDocuments()
        var existingPaths = Set(existingDocsForScan.map { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path })
        var existingMD5s = Set(existingDocsForScan.map(\.md5))
        // Match the root shelf using the same locale-aware comparison, and
        // include books discovered earlier in this pass without rereading it.
        var rootBooks = existingDocsForScan.filter { $0.folderId == nil && !DocumentLibraryMove.isManagedPath($0.filePath) }
        func titleInUse(_ title: String) throws -> Bool {
            guard !title.isEmpty, let book = rootBooks.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(title) == .orderedSame
            }) else { return false }
            guard !FileManager.default.fileExists(atPath: book.filePath) else { return true }
            // A move or replacement since the scan must win over discovery.
            guard try transaction(immediate: true, {
                guard let current = try getDocument(id: book.id), current.filePath == book.filePath,
                      current.folderId == nil, current.md5 == book.md5 else { return false }
                try deleteDocument(id: book.id)
                return true
            }) else { return true }
            rootBooks.removeAll { $0.id == book.id }
            existingMD5s.remove(book.md5)
            return false
        }

        func register(_ book: Document) -> Bool {
            guard (try? registerDiscoveredDocument(book)) == true else { return false }
            existingMD5s.insert(book.md5)
            if !DocumentLibraryMove.isManagedPath(book.filePath) { rootBooks.append(book) }
            return true
        }

        for dir in searchDirectories where FileManager.default.fileExists(atPath: dir.path) {
            guard let enumerator = FileManager.default.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                if let res = try? fileURL.resourceValues(forKeys: [.isDirectoryKey]), res.isDirectory == true {
                    let dirName = fileURL.lastPathComponent
                    if dirName == "MarginNotes.sqlite.files" || dirName == "files" || dirName.hasPrefix(".") || dirName.hasSuffix(".marginnotes") || dirName.hasSuffix(".marginpkg") {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                // If document is already registered for this physical file path, skip all heavy checks immediately!
                let path = fileURL.standardizedFileURL.path
                if existingPaths.contains(path) || retiredPaths.contains(path) {
                    continue
                }

                let ext = fileURL.pathExtension.lowercased()
                guard MediaDocumentHelper.isSupportedFile(url: fileURL) && ext != "marginpkg" && ext != "marginnotes" && ext != "sqlite" else { continue }

                // Check sidecar .md5 first
                var md5: String? = nil
                let sidecar1 = fileURL.appendingPathExtension("md5")
                let sidecar2 = fileURL.deletingPathExtension().appendingPathExtension("md5")
                if FileManager.default.fileExists(atPath: sidecar1.path),
                   let content = try? String(contentsOf: sidecar1, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                   !content.isEmpty {
                    md5 = content
                } else if FileManager.default.fileExists(atPath: sidecar2.path),
                          let content = try? String(contentsOf: sidecar2, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                          !content.isEmpty {
                    md5 = content
                }

                // If already registered by MD5, update our cached set and skip
                if let md5, existingMD5s.contains(md5) {
                    existingPaths.insert(path)
                    continue
                }

                var docType = MediaDocumentHelper.documentType(for: fileURL)
                let sidecarFormat = fileURL.deletingPathExtension().appendingPathExtension("format")
                if docType == "pdf", FileManager.default.fileExists(atPath: sidecarFormat.path),
                   let fmt = try? String(contentsOf: sidecarFormat, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !fmt.isEmpty {
                    docType = MediaDocumentHelper.documentType(for: URL(fileURLWithPath: "doc." + fmt))
                }

                if docType == "video" || docType == "audio" {
                    let title = fileURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
                    if try titleInUse(title) { continue }
                    let docMD5 = md5 ?? MediaDocumentHelper.computeFileMD5(url: fileURL)
                    let duration = MediaDocumentHelper.mediaDuration(url: fileURL)
                    let newDoc = Document(
                        id: Document.stableUUID(docMD5),
                        title: title,
                        filePath: fileURL.path,
                        md5: docMD5,
                        totalPages: Int(duration.rounded()),
                        lastVisited: nil,
                        documentType: docType
                    )
                    guard register(newDoc) else { continue }
                } else if let mgr = try? PDFDocumentManager(url: fileURL, md5: md5) {
                    let title = mgr.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if try titleInUse(title) { continue }
                    let docMD5 = mgr.md5
                    let newDoc = Document(
                        id: Document.stableUUID(docMD5),
                        title: mgr.title,
                        filePath: fileURL.path,
                        md5: docMD5,
                        totalPages: mgr.pageCount,
                        lastVisited: nil,
                        documentType: docType
                    )
                    guard register(newDoc) else { continue }

                    // Write sidecar .md5 if missing
                    let sidecar = fileURL.appendingPathExtension("md5")
                    if !FileManager.default.fileExists(atPath: sidecar.path) {
                        try? docMD5.write(to: sidecar, atomically: true, encoding: .utf8)
                    }
                }
            }
        }
    }

    private func registerDiscoveredDocument(_ document: Document) throws -> Bool {
        // A move may retire the file after discovery took its initial path snapshot.
        try transaction(immediate: true) {
            let paths = URL(fileURLWithPath: document.filePath)
            let retired = try withStatement("SELECT 1 FROM retired_import_documents WHERE file_path IN (?, ?)") { statement in
                bind(paths.standardizedFileURL.path, to: 1, in: statement)
                bind(paths.resolvingSymlinksInPath().standardizedFileURL.path, to: 2, in: statement)
                switch sqlite3_step(statement) {
                case SQLITE_ROW: return true
                case SQLITE_DONE: return false
                default: throw DatabaseError.sqlite("Unable to check whether the document was retired.")
                }
            }
            guard !retired else { return false }
            try insertDocument(document)
            return true
        }
    }

    func topicCardBookMD5s() throws -> [UUID: Set<String>] {
        try orderedTopicCardBookMD5s().mapValues { Set($0) }
    }

    private func orderedTopicCardBookMD5s() throws -> [UUID: [String]] {
        try withStatement("""
            SELECT topic_id, book_md5 FROM cards WHERE book_md5 != ''
            GROUP BY topic_id, book_md5 ORDER BY MIN(created_at), book_md5
            """) { stmt in
            var map: [UUID: [String]] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let tStr = text(stmt, 0), let tid = UUID(uuidString: tStr), let bMD5 = text(stmt, 1), !bMD5.isEmpty {
                    map[tid, default: []].append(bMD5)
                }
            }
            return map
        }
    }

    func repairTopicBookMD5Lists() throws {
        let validDocs: [Document] = try allDocuments().filter { !$0.filePath.isEmpty }
        let movedDocumentHashes = Set(validDocs.filter { DocumentLibraryMove.isManagedPath($0.filePath) }.map(\.md5))
        let topics = try allTopics()
        let topicMD5Map = try orderedTopicCardBookMD5s()
        let exclusions = try withStatement("SELECT topic_id, book_md5 FROM topic_document_exclusions") { stmt in
            var map: [UUID: [String]] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let raw = text(stmt, 0), let id = UUID(uuidString: raw), let hash = text(stmt, 1) {
                    map[id, default: []].append(hash)
                }
            }
            return map
        }
        let index = StudyDocumentIndex(validDocs, prepareNames: true)
        var topicsToUpdate: [(original: Topic, updated: Topic)] = []

        for var topic in topics {
            let excluded = exclusions[topic.id] ?? []
            var newBookList: [String] = []
            func append(_ hash: String, keepMissing: Bool = false) {
                guard !hash.isEmpty, !excluded.contains(where: { Self.bookHashesMatch($0, hash) }) else { return }
                let book = index.book(matching: hash, excluding: excluded)
                guard book != nil || keepMissing else { return }
                let resolved = book?.md5 ?? hash
                if !newBookList.contains(resolved) { newBookList.append(resolved) }
            }

            // Some legacy exports list hundreds of phantom IDs. Keep
            // coherent tab lists in order, even when only one has cards.
            let tabs = topic.bookMD5List
            let coherent = tabs.count <= 2 || (tabs.count <= validDocs.count && tabs.allSatisfy {
                index.book(matching: $0, excluding: []) != nil
            })
            for hash in tabs where coherent || movedDocumentHashes.contains(hash) {
                append(hash)
            }
            for hash in topicMD5Map[topic.id] ?? [] { append(hash, keepMissing: true) }
            if newBookList.isEmpty, let last = topic.lastDocumentMD5 { append(last) }
            if newBookList.isEmpty, let named = index.named(topic.title, excluding: excluded) {
                newBookList.append(named.md5)
            }

            if newBookList != topic.bookMD5List {
                let original = topic
                topic.bookMD5List = newBookList
                topicsToUpdate.append((original, topic))
            }
        }

        if !topicsToUpdate.isEmpty {
            try transaction {
                for snapshot in topicsToUpdate where try getTopic(id: snapshot.original.id) == snapshot.original {
                    try updateTopic(snapshot.updated)
                }
            }
        }
    }

    func repairDocumentFolders(libraryRoot: URL? = nil) throws {
        // 0. Cleanup bogus package folders (e.g. named ".marginbackupall", ending with ".marginbackupall" / ".marginpkg")
        let foldersBefore = try allFolders()
        let bogusFolders = foldersBefore.filter { f in
            let name = f.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return name == ".marginbackupall" || name == ".marginpkg" || name.hasSuffix(".marginbackupall") || name.hasSuffix(".marginpkg")
        }
        for bogus in bogusFolders {
            let children = foldersBefore.filter { $0.parentId == bogus.id }
            for child in children {
                // If a matching root folder already exists, merge documents into it and remove the child
                if let existingRoot = foldersBefore.first(where: {
                    $0.parentId == nil && $0.id != bogus.id && $0.id != child.id &&
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(child.name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                }) {
                    try execute("UPDATE documents SET folder_id = '\(existingRoot.id.uuidString)' WHERE folder_id = '\(child.id.uuidString)';")
                    try execute("DELETE FROM document_folders WHERE id = '\(child.id.uuidString)';")
                } else {
                    // Otherwise promote to root
                    try execute("UPDATE document_folders SET parent_id = NULL WHERE id = '\(child.id.uuidString)';")
                }
            }
            // Move documents directly under the bogus folder back to root
            try execute("UPDATE documents SET folder_id = NULL WHERE folder_id = '\(bogus.id.uuidString)';")
            try execute("DELETE FROM document_folders WHERE id = '\(bogus.id.uuidString)';")
        }

        // Deduplicate any root folders with identical names
        let foldersAfterBogus = try allFolders()
        let groupedRootFolders = Dictionary(grouping: foldersAfterBogus.filter { $0.parentId == nil }) {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let duplicates = groupedRootFolders.values.filter { $0.count > 1 }
        var folderCounts = [UUID: Int]()
        if !duplicates.isEmpty {
            for doc in try allDocuments() {
                if let id = doc.folderId { folderCounts[id, default: 0] += 1 }
            }
        }
        for group in duplicates {
            let keeper = group.max { folderCounts[$0.id, default: 0] < folderCounts[$1.id, default: 0] } ?? group[0]
            for dup in group where dup.id != keeper.id {
                try execute("UPDATE documents SET folder_id = '\(keeper.id.uuidString)' WHERE folder_id = '\(dup.id.uuidString)';")
                try execute("DELETE FROM document_folders WHERE id = '\(dup.id.uuidString)';")
            }
        }

        let currentFolders = try allFolders()
        var folderMap: [String: DocumentFolder] = [:]
        for folder in currentFolders {
            let key = "\(folder.parentId?.uuidString ?? "root"):\(folder.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            folderMap[key] = folder
        }

        let restoredPDFPaths = try withStatement("""
            SELECT redo.previous_path FROM pdf_replacement_redo AS redo
            JOIN documents ON documents.md5 = redo.document_md5 AND documents.file_path = redo.previous_path
            """) { statement in
            var paths = Set<String>()
            while sqlite3_step(statement) == SQLITE_ROW {
                if let path = text(statement, 0) { paths.insert(path) }
            }
            return paths
        }
        let allDocs = try allDocuments()
        for doc in allDocs {
            guard !doc.filePath.isEmpty else { continue }
            let docPath = doc.filePath
            let pathComponents = (docPath as NSString).pathComponents
            // Keep the catalog folder on both sides of a PDF replacement.
            guard !pathComponents.contains(PDFDocumentReplacement.directoryName),
                  !DocumentLibraryMove.isManagedPath(docPath),
                  !restoredPDFPaths.contains(docPath) else { continue }
            var folderPath: String? = nil

            // 1. Check if the document path is within a package bundle (*.marginbackupall or *.marginpkg)
            if let pkgIndex = pathComponents.firstIndex(where: {
                let lower = $0.lowercased()
                return lower.hasSuffix(".marginbackupall") || lower.hasSuffix(".marginpkg")
            }) {
                // Any subdirectories between the package bundle and the filename are user folders
                if pkgIndex + 1 < pathComponents.count - 1 {
                    let folderSegments = pathComponents[(pkgIndex + 1)..<(pathComponents.count - 1)]
                    let valid = folderSegments.filter { seg in
                        let lower = seg.lowercased()
                        return !lower.isEmpty &&
                            lower != "marginnotes.sqlite.files" &&
                            lower != "files" &&
                            lower != "documents" &&
                            !lower.hasPrefix(".") &&
                            !lower.hasSuffix(".marginbackupall") &&
                            !lower.hasSuffix(".marginpkg")
                    }
                    if !valid.isEmpty {
                        folderPath = valid.joined(separator: "/")
                    }
                }
            } else if let libraryRoot {
                let libPath = libraryRoot.standardizedFileURL.path
                let docURL = URL(fileURLWithPath: docPath)
                let parentDirURL = docURL.deletingLastPathComponent()
                let parentDir = parentDirURL.standardizedFileURL.path
                if parentDir == libPath {
                    folderPath = nil
                } else if parentDir.hasPrefix(libPath + "/") {
                    let relative = String(parentDir.dropFirst(libPath.count + 1))
                    let segments = relative.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { seg in
                        let lower = seg.lowercased()
                        return !lower.isEmpty &&
                            lower != "marginnotes.sqlite.files" &&
                            lower != "files" &&
                            lower != "documents" &&
                            !lower.hasPrefix(".") &&
                            !lower.hasSuffix(".marginbackupall") &&
                            !lower.hasSuffix(".marginpkg")
                    }
                    if !segments.isEmpty {
                        folderPath = segments.joined(separator: "/")
                    }
                }
            } else if doc.documentType == "video" || doc.documentType == "audio" {
                let docURL = URL(fileURLWithPath: docPath)
                let parentName = docURL.deletingLastPathComponent().lastPathComponent
                if !parentName.isEmpty && parentName != "Documents" && parentName != "MarginGraph" && !parentName.hasSuffix(".marginbackupall") && !parentName.hasSuffix(".marginpkg") && !parentName.hasPrefix(".") {
                    folderPath = parentName
                }
            }

            guard let folderPath, !folderPath.isEmpty else {
                // Document belongs at root: if it currently has a folderId, clear it!
                if doc.folderId != nil {
                    try updateDocumentFolder(documentID: doc.id, folderID: nil)
                }
                continue
            }

            let segments = folderPath.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            var currentParentID: UUID? = nil

            for segment in segments {
                let key = "\(currentParentID?.uuidString ?? "root"):\(segment.lowercased())"
                let folder: DocumentFolder
                if let existing = folderMap[key] {
                    folder = existing
                } else if let matchInDb = (try allFolders()).first(where: {
                    $0.parentId == currentParentID &&
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(segment) == .orderedSame
                }) {
                    folder = matchInDb
                    folderMap[key] = folder
                } else {
                    let newFolderID = Document.stableUUID("folder_\(currentParentID?.uuidString ?? "")_\(segment)")
                    let newFolder = DocumentFolder(id: newFolderID, parentId: currentParentID, name: segment)
                    try insertFolder(newFolder)
                    folder = newFolder
                    folderMap[key] = folder
                }
                currentParentID = folder.id
            }

            if let targetFolderID = currentParentID, doc.folderId != targetFolderID {
                try updateDocumentFolder(documentID: doc.id, folderID: targetFolderID)
            }
        }
    }

    func updateDocumentLastVisited(md5: String, date: Date = Date()) throws {
        try withStatement("UPDATE documents SET last_visited = ? WHERE md5 = ?") { stmt in
            bind(date.timeIntervalSince1970, to: 1, in: stmt)
            bind(md5, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    func updateDocumentPages(id: UUID, pages: Int) throws {
        try withStatement("UPDATE documents SET total_pages = ? WHERE id = ?") { stmt in
            bind(pages, to: 1, in: stmt)
            bind(id.uuidString, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    func updateDocumentPosition(id: UUID, pageIndex: Int, pageOffsetY: Double) throws {
        try withStatement("UPDATE documents SET last_page_index = ?, last_page_offset_y = ? WHERE id = ?") { stmt in
            bind(pageIndex, to: 1, in: stmt)
            bind(pageOffsetY, to: 2, in: stmt)
            bind(id.uuidString, to: 3, in: stmt)
            try requireDone(stmt)
        }
    }
}
