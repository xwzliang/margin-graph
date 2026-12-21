import Foundation
import CoreGraphics
import SQLite3
import PDFKit
import zlib
import AVFoundation


public struct MarginNoteImportResult: Sendable {
    public var topics: [Topic]
    public var documents: [Document]
    public var cards: [NoteCard]
    public var links: [CardLink]
    public var reviewItems: [ReviewItem]
    public var folders: [DocumentFolder]
    var mergedNoteOwners: [UUID: UUID] = [:]

    public init(
        topics: [Topic],
        documents: [Document],
        cards: [NoteCard],
        links: [CardLink] = [],
        reviewItems: [ReviewItem] = [],
        folders: [DocumentFolder] = []
    ) {
        self.topics = topics
        self.documents = documents
        self.cards = cards
        self.links = links
        self.reviewItems = reviewItems
        self.folders = folders
    }
}

public enum NotebookConflictResolution: Sendable {
    case merge
    case replace
    case cancel
}

public final class MarginNoteImporter {
    private let url: URL
    public let documentsDestinationDirectory: URL
    public let mediaStorage: MediaStorage?
    public let copyDocuments: Bool
    public let copyMedia: Bool

    public static var defaultDocumentsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MarginGraph/Documents", isDirectory: true)
    }

    public init(
        url: URL,
        documentsDestinationDirectory: URL? = nil,
        mediaStorage: MediaStorage? = nil,
        copyDocuments: Bool = true,
        copyMedia: Bool = true
    ) {
        self.url = url
        self.mediaStorage = mediaStorage
        self.copyDocuments = copyDocuments
        self.copyMedia = copyMedia
        self.documentsDestinationDirectory = documentsDestinationDirectory ?? Self.defaultDocumentsDirectory
    }

    #if os(macOS)
    public func read() throws -> MarginNoteImportResult {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            // It's a directory (such as a .marginbackupall folder)
            let sqliteCandidate = url.appendingPathComponent("MarginNotes.sqlite")
            if FileManager.default.fileExists(atPath: sqliteCandidate.path) {
                return try readDatabase(from: sqliteCandidate, extractedDocuments: [])
            }
            if let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                if let db = items.first(where: { ["sqlite", "marginnotes"].contains($0.pathExtension.lowercased()) }) {
                    return try readDatabase(from: db, extractedDocuments: [])
                }
            }
            throw DatabaseError.open("No MarginNotes.sqlite database found inside folder \(url.path)")
        } else if isPackage(url) {
            return try readPackage()
        } else {
            return try readDatabase(from: url, extractedDocuments: [])
        }
    }

    private func isPackage(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return false
        }
        let ext = url.pathExtension.lowercased()
        if ext == "marginpkg" || ext == "marginbackup" || ext == "marginbackupall" { return true }
        if ext == "sqlite" || ext == "marginnotes" { return false }
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 4), data.count >= 4 {
                return data[0] == 0x50 && data[1] == 0x4b && data[2] == 0x03 && data[3] == 0x04
            }
        }
        return false
    }

    private func readPackage() throws -> MarginNoteImportResult {
        let fileManager = FileManager.default
        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("marginpkg_unpack_\(UUID().uuidString)")
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: tempDir)
        }

        try extractArchive(from: url, to: tempDir)

        guard let enumerator = fileManager.enumerator(at: tempDir, includingPropertiesForKeys: nil) else {
            throw DatabaseError.open("Failed to inspect unpacked package at \(tempDir.path)")
        }

        var noteURL: URL?
        var extractedDocuments: [URL] = []

        try fileManager.createDirectory(at: documentsDestinationDirectory, withIntermediateDirectories: true)

        for case let itemURL as URL in enumerator {
            let ext = itemURL.pathExtension.lowercased()
            if ext == "marginnotes" || ext == "sqlite" {
                if noteURL == nil {
                    noteURL = itemURL
                }
            } else if ext == "pdf" || ext == "epub" || ext == "mp4" || ext == "mov" || ext == "m4v" {
                let fileName = itemURL.lastPathComponent
                var destinationURL = documentsDestinationDirectory.appendingPathComponent(fileName)
                if fileManager.fileExists(atPath: destinationURL.path) {
                    if !fileManager.contentsEqual(atPath: itemURL.path, andPath: destinationURL.path) {
                        destinationURL = try ManagedDocumentImport.copySource(itemURL, into: documentsDestinationDirectory)
                    }
                } else {
                    try fileManager.copyItem(at: itemURL, to: destinationURL)
                }
                extractedDocuments.append(destinationURL)
            }
        }

        guard let noteURL else {
            throw DatabaseError.open("No .marginnotes database found inside .marginpkg archive")
        }

        return try readDatabase(from: noteURL, extractedDocuments: extractedDocuments)
    }

    private func extractArchive(from sourceURL: URL, to destURL: URL) throws {
        let dittoProcess = Process()
        dittoProcess.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        dittoProcess.arguments = ["-x", "-k", sourceURL.path, destURL.path]
        try dittoProcess.run()
        dittoProcess.waitUntilExit()

        if dittoProcess.terminationStatus == 0 {
            return
        }

        let unzipProcess = Process()
        unzipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzipProcess.arguments = ["-q", "-o", sourceURL.path, "-d", destURL.path]
        try unzipProcess.run()
        unzipProcess.waitUntilExit()

        if unzipProcess.terminationStatus != 0 {
            throw DatabaseError.open("Failed to extract .marginpkg archive (exit code \(unzipProcess.terminationStatus))")
        }
    }
    #endif

    func readDatabase(from dbURL: URL, extractedDocuments: [URL]) throws -> MarginNoteImportResult {
        var source: OpaquePointer?
        let uriPath = dbURL.absoluteString + "?immutable=1"
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        if sqlite3_open_v2(uriPath, &source, openFlags, nil) != SQLITE_OK {
            sqlite3_close(source)
            if sqlite3_open_v2(dbURL.path, &source, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
                let message = source.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
                sqlite3_close(source)
                throw DatabaseError.open(message)
            }
        }
        guard let source else {
            throw DatabaseError.open("Failed to open SQLite source database at \(dbURL.path)")
        }
        defer { sqlite3_close(source) }

        #if os(iOS)
        sqlite3_exec(source, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        let noteRows = try rows(in: source, table: "ZBOOKNOTE")
        #else
        let noteRows = (try? rows(in: source, table: "ZBOOKNOTE")) ?? []
        #endif
        var noteKeyMap: [String: UUID] = [:]
        var topicToBookMD5s: [String: Set<String>] = [:]
        var noteMaxPages: [String: Int] = [:]
        for row in noteRows {
            let key = first(row, Self.noteIDColumns) ?? UUID().uuidString
            noteKeyMap[key] = stableUUID(key)
            if let topicKey = first(row, ["ZTOPICID", "ZTOPIC", "ZTOPIC_PK"]),
               let bookMD5 = first(row, ["ZBOOKMD5", "ZMD5"]) {
                topicToBookMD5s[topicKey, default: []].insert(bookMD5)
            }
            if let bookMD5 = first(row, ["ZBOOKMD5", "ZMD5"]) {
                let endPage = zeroBasedPage(first(row, ["ZENDPAGE"])) ?? 0
                if endPage > (noteMaxPages[bookMD5] ?? 0) {
                    noteMaxPages[bookMD5] = endPage
                }
            }
        }

        #if os(macOS)
        let dbDir = dbURL.deletingLastPathComponent()
        let documentSearchPaths: [URL] = [
            dbDir,
            documentsDestinationDirectory,
            dbDir.deletingLastPathComponent().appendingPathComponent("Documents"),
            dbDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Documents"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers/QReader.MarginStudyMac/Data/Documents"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/QReader.MarginStudyMac/Documents")
        ]

        #endif
        var rawBookRows = (try? rows(in: source, table: "ZBOOK")) ?? []
        if rawBookRows.isEmpty {
            rawBookRows = (try? rows(in: source, table: "ZBOOKCONFIG")) ?? []
        }

        var documents: [Document] = []
        var folders: [DocumentFolder] = []
        var folderMap: [String: DocumentFolder] = [:]
        for row in rawBookRows {
            let rawKey = first(row, ["ZBOOKID", "ZUUID", "ZIDENTIFIER", "Z_PK"]) ?? UUID().uuidString
            let rawTitle = first(row, ["ZTITLE", "ZNAME", "ZFILE"]) ?? "Untitled Document"
            let cleanTitle = ["pdf", "epub"].contains((rawTitle as NSString).pathExtension.lowercased())
                ? (rawTitle as NSString).deletingPathExtension : rawTitle
            var filePath = first(row, ["ZFILEPATH", "ZPATH", "ZLOCALPATH"]) ?? ""
            let rawOriginalPath = filePath
            let fileName = first(row, ["ZFILE", "ZPATH"]) ?? ""
            let originalFilename = (rawOriginalPath as NSString).lastPathComponent
            let matches = extractedDocuments.filter { document in
                let name = document.lastPathComponent
                return name == fileName || name == originalFilename || name == rawTitle || name == (cleanTitle + ".pdf")
                    || document.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveCompare(cleanTitle) == .orderedSame
            }
            #if os(iOS)
            guard matches.count <= 1 else {
                throw DatabaseError.open("Several packaged files match " + cleanTitle + ".")
            }
            #endif
            let packagedDocument = matches.first ?? (extractedDocuments.count == 1 && rawBookRows.count == 1 ? extractedDocuments[0] : nil)

            #if os(macOS)
            let subPath = first(row, ["ZPATH", "ZLOCALPATH"]) ?? ""
            if let packagedDocument {
                filePath = packagedDocument.path
            } else if filePath.isEmpty || !FileManager.default.fileExists(atPath: filePath) {
                var resolvedPath = ""
                if !fileName.isEmpty {
                    for dir in documentSearchPaths {
                        let candidate1 = dir.appendingPathComponent(fileName).path
                        if FileManager.default.fileExists(atPath: candidate1) {
                            resolvedPath = candidate1
                            break
                        }
                        if !subPath.isEmpty {
                            let candidate2 = dir.appendingPathComponent(subPath).appendingPathComponent(fileName).path
                            if FileManager.default.fileExists(atPath: candidate2) {
                                resolvedPath = candidate2
                                break
                            }
                        }
                    }
                }

                if resolvedPath.isEmpty {
                    for candidateName in [rawTitle, cleanTitle + ".pdf", cleanTitle + ".epub"] {
                        for dir in documentSearchPaths {
                            let candidate1 = dir.appendingPathComponent(candidateName).path
                            if FileManager.default.fileExists(atPath: candidate1) {
                                resolvedPath = candidate1
                                break
                            }
                            if !subPath.isEmpty {
                                let candidate2 = dir.appendingPathComponent(subPath).appendingPathComponent(candidateName).path
                                if FileManager.default.fileExists(atPath: candidate2) {
                                resolvedPath = candidate2
                                break
                            }
                        }
                    }
                    if !resolvedPath.isEmpty { break }
                }
            }

                if !resolvedPath.isEmpty {
                    filePath = resolvedPath
                } else if rawOriginalPath.hasPrefix("/") {
                    filePath = rawOriginalPath
                } else {
                    filePath = ""
                }
            }

            #else
            // An archive must never direct the mobile importer to sandbox files.
            // Keep missing books available for Locate without trusting their paths.
            let ext = (fileName as NSString).pathExtension.lowercased()
            let suffix = ["mp4", "mov", "m4v"].contains(ext) ? ext : "pdf"
            filePath = (packagedDocument ?? documentsDestinationDirectory
                .appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)).path
            #endif
            // Only add documents that have a file path
            guard !filePath.isEmpty else {
                continue
            }

            let md5 = first(row, ["ZMD5LONG", "ZMD5", "ZBOOKMD5", "ZMD5STRING"]) ?? rawKey
            // The last annotation is only a lower bound. Inspect imported PDFs
            // without opening every file in an in-place network backup.
            let lowerExt = (filePath as NSString).pathExtension.lowercased()
            let totalPages: Int
            if lowerExt == "pdf", copyDocuments || packagedDocument != nil,
               FileManager.default.fileExists(atPath: filePath),
               let pdf = PDFKit.PDFDocument(url: URL(fileURLWithPath: filePath)), pdf.pageCount > 0 {
                totalPages = pdf.pageCount
            } else if let count = first(row, ["ZTOTALPAGES", "ZPAGECOUNT"]).flatMap(Int.init), count > 0 {
                totalPages = count
            } else {
                totalPages = (noteMaxPages[md5] ?? 0) + 1
            }

            #if os(macOS)
            if copyDocuments && FileManager.default.fileExists(atPath: filePath) {
                let sidecar = URL(fileURLWithPath: filePath).appendingPathExtension("md5")
                try? md5.write(to: sidecar, atomically: true, encoding: .utf8)
            }
            #endif

            let docType: String
            if ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(lowerExt) {
                docType = "video"
            } else if lowerExt == "epub" {
                docType = "epub"
            } else {
                docType = "pdf"
            }

            var folderName = first(row, ["ZPATH"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            if folderName == nil || folderName?.isEmpty == true {
                let docParent = URL(fileURLWithPath: filePath).deletingLastPathComponent().path
                let destPath = documentsDestinationDirectory.path
                if docParent.hasPrefix(destPath) && docParent != destPath {
                    let relative = String(docParent.dropFirst(destPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if !relative.isEmpty && relative != "MarginNotes.sqlite.files" && relative != "files" && relative != "Documents" {
                        folderName = relative
                    }
                }
            }

            var assignedFolderId: UUID? = nil
            if let folderName, !folderName.isEmpty {
                let segments = folderName.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                var currentParentID: UUID? = nil
                for segment in segments {
                    let key = "\(currentParentID?.uuidString ?? "root"):\(segment.lowercased())"
                    let folder: DocumentFolder
                    if let existing = folderMap[key] {
                        folder = existing
                    } else {
                        let folderID = Document.stableUUID("folder_\(currentParentID?.uuidString ?? "")_\(segment)")
                        let newFolder = DocumentFolder(id: folderID, parentId: currentParentID, name: segment)
                        folderMap[key] = newFolder
                        folders.append(newFolder)
                        folder = newFolder
                    }
                    currentParentID = folder.id
                }
                assignedFolderId = currentParentID
            }

            documents.append(Document(
                id: Document.stableUUID(md5),
                title: cleanTitle,
                filePath: filePath,
                md5: md5,
                totalPages: totalPages,
                lastVisited: parseDate(first(row, ["ZLASTVISITED", "ZLASTOPENDATE"])),
                documentType: docType,
                folderId: assignedFolderId
            ))
        }

        if documents.isEmpty && !extractedDocuments.isEmpty {
            for docURL in extractedDocuments {
                let cleanTitle = docURL.deletingPathExtension().lastPathComponent
                let totalPages = PDFKit.PDFDocument(url: docURL)?.pageCount ?? 0
                let md5 = topicToBookMD5s.values.first?.first ?? UUID().uuidString
                #if os(macOS)
                let sidecar = docURL.appendingPathExtension("md5")
                if !FileManager.default.fileExists(atPath: sidecar.path) {
                    try? md5.write(to: sidecar, atomically: true, encoding: .utf8)
                }
                #endif
                let lowerExt = docURL.pathExtension.lowercased()
                let docType: String
                if ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(lowerExt) {
                    docType = "video"
                } else if lowerExt == "epub" {
                    docType = "epub"
                } else {
                    docType = "pdf"
                }
                documents.append(Document(
                    id: Document.stableUUID(md5),
                    title: cleanTitle,
                    filePath: docURL.path,
                    md5: md5,
                    totalPages: totalPages,
                    lastVisited: Date(),
                    documentType: docType
                ))
            }
        }

        let topicRows = (try? rows(in: source, table: "ZTOPIC")) ?? []
        var topicKeyMap: [String: UUID] = [:]
        var topicTagCatalogs: [UUID: [String: String]] = [:]
        var topics: [Topic] = topicRows.map { row in
            let rawKey = first(row, ["ZTOPICID", "ZUUID", "ZIDENTIFIER", "Z_PK"]) ?? UUID().uuidString
            let id = stableUUID(rawKey)
            topicKeyMap[rawKey] = id
            topicTagCatalogs[id] = MarginNoteTags.catalog(first(row, ["ZHASHTAGS"]))
            var books = parseStringList(first(row, ["ZBOOKMD5LIST", "ZBOOKLIST", "ZBOOKMD5S"]))
                .map { $0.replacingOccurrences(of: "BREAK_", with: "") }
            if let localMD5 = first(row, ["ZLOCALBOOKMD5"]), !localMD5.isEmpty {
                let parts = localMD5.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                for p in parts where !p.isEmpty && !books.contains(p) {
                    books.append(p)
                }
            }
            if let noteBooks = topicToBookMD5s[rawKey] {
                for nb in noteBooks where !books.contains(nb) {
                    books.append(nb)
                }
            }
            if books.isEmpty && documents.count == 1 {
                books.append(documents[0].md5)
            }
            let created = parseDate(first(row, ["ZDATE", "ZCREATEDAT", "ZCREATEDATE", "ZCREATED"])) ?? Date()
            let updated = parseDate(first(row, ["ZLASTVISIT", "ZHISTORYDATE", "ZUPDATEDAT", "ZMODIFIEDDATE", "ZUPDATED"])) ?? created
            return Topic(
                id: id,
                title: first(row, ["ZTITLE", "ZNAME"]) ?? "Untitled Notebook",
                bookMD5List: books,
                createdAt: created,
                updatedAt: updated,
                marginNoteBackupID: rawKey
            )
        }

        if topics.isEmpty {
            topics = [Topic(title: "Imported Notes")]
        }
        let fallbackTopic = topics.first { !$0.isBackup }?.id ?? topics[0].id

        let mediaSearchDirs: [URL] = [
            dbURL.deletingPathExtension().appendingPathExtension("sqlite.files"),
            dbURL.deletingPathExtension().appendingPathExtension("files"),
            dbURL.deletingLastPathComponent().appendingPathComponent("files"),
            documentsDestinationDirectory
        ]

        var mediaHashCache: [String: String] = [:]
        func importImage(_ md5: String) -> String? {
            guard copyMedia else { return md5 }
            if let cached = mediaHashCache[md5] {
                return cached
            }
            if let storage = self.mediaStorage {
                if let data = self.fetchMediaBlob(from: source, md5: md5) ?? self.findMediaInFiles(md5: md5, candidateDirs: mediaSearchDirs) {
                    if let newHash = try? storage.saveImportedImage(data) {
                        mediaHashCache[md5] = newHash
                        return newHash
                    }
                }
            }
            return md5
        }

        var cards: [NoteCard] = []
        var links: [CardLink] = []
        var mergeGroups: [UUID: [UUID]] = [:]
        let groupIDs = Set(noteRows.compactMap { row in
            first(row, ["ZGROUPNOTEID"]).flatMap { noteKeyMap[$0] ?? UUID(uuidString: $0) }
        })

        for row in noteRows {
            let key = first(row, Self.noteIDColumns) ?? UUID().uuidString
            let cardId = noteKeyMap[key] ?? stableUUID(key)
            let entries = Self.noteEntries(first(row, ["ZNOTES"]))
            if groupIDs.contains(cardId) {
                let fragments = entries.compactMap { entry in
                    entry["type"] as? String == "LinkNote" ? entry["noteid"] as? String : nil
                }
                    .compactMap { noteKeyMap[$0] ?? UUID(uuidString: $0) }
                if !fragments.isEmpty { mergeGroups[cardId] = fragments }
            }
            let topicKey = first(row, ["ZTOPICID", "ZTOPIC", "ZTOPIC_PK"])
            let topicId = topicKey.flatMap { topicKeyMap[$0] } ?? fallbackTopic
            let parentKey = first(row, ["ZGROUPNOTEID", "ZGROUPNOTE", "ZPARENTNOTEID"])
            let parentId = parentKey.flatMap { noteKeyMap[$0] ?? UUID(uuidString: $0) }
            let mindLinks = parseStringList(first(row, ["ZMINDLINKS"])).map { noteKeyMap[$0] ?? stableUUID($0) }
            let created = parseDate(first(row, ["ZCREATEDAT", "ZCREATEDATE", "ZCREATED"])) ?? Date()
            let updated = parseDate(first(row, ["ZUPDATEDAT", "ZMODIFIEDDATE", "ZUPDATED"])) ?? created

            for target in mindLinks {
                links.append(CardLink(
                    id: UUID(),
                    topicId: topicId,
                    sourceCardId: cardId,
                    targetCardId: target,
                    label: nil,
                    isBidirectional: false
                ))
            }

            var colorIndex = Int(first(row, ["ZCOLORINDEX", "ZCOLOR"]) ?? "") ?? -1
            if colorIndex < 0 || colorIndex == 0 {
                if let style = first(row, ["ZHIGHLIGHT_STYLE", "ZHIGHLIGHTSTYLE", "ZSTYLE"]),
                   let last = style.last,
                   let hex = Int(String(last), radix: 16) {
                    colorIndex = hex
                }
            }
            if colorIndex < 0 { colorIndex = 0 }

            let highlightPicRaw = first(row, Self.pictureColumns)
            let picInfo = parseHighlightPic(highlightPicRaw)

            var picHash = (first(row, ["ZHIGHLIGHTPICHASH"]) ?? picInfo.paintMD5).flatMap(importImage)

            var highlightRects = parseHighlightRects(first(row, ["ZHIGHLIGHTS"]))
            if highlightRects.isEmpty && !picInfo.rects.isEmpty {
                highlightRects = picInfo.rects
            } else if !picInfo.rects.isEmpty {
                for r in picInfo.rects {
                    if !highlightRects.contains(r) {
                        highlightRects.append(r)
                    }
                }
            }

            var mediaType = "pdf"
            var videoStartTime: Double?
            var videoEndTime: Double?

            let startPosRaw = first(row, ["ZSTARTPOS"])
            let endPosRaw = first(row, ["ZENDPOS"])

            if let startTime = parseVideoTimestamp(startPosRaw) {
                mediaType = "video"
                videoStartTime = startTime
                if let endTime = parseVideoTimestamp(endPosRaw) {
                    videoEndTime = endTime
                }
            } else if let bookMD5 = first(row, ["ZBOOKMD5", "ZMD5"]),
                      let doc = documents.first(where: { $0.md5 == bookMD5 }),
                      doc.documentType == "video" {
                mediaType = "video"
            }

            if copyMedia, (mediaType == "video" || videoStartTime != nil),
               picHash == nil,
               let startTime = videoStartTime,
               let bookMD5 = first(row, ["ZBOOKMD5", "ZMD5"]),
               let doc = documents.first(where: { $0.md5 == bookMD5 }),
               FileManager.default.fileExists(atPath: doc.filePath),
               let storage = self.mediaStorage {
                let videoURL = URL(fileURLWithPath: doc.filePath)
                if let posterHash = try? storage.generateVideoPosterFrame(url: videoURL, timestampSeconds: startTime) {
                    picHash = posterHash
                }
            }

            let assignment = MarginNoteTags.assigned(in: entries, catalog: topicTagCatalogs[topicId] ?? [:])
            let notesText = assignment.appendingComments(
                to: first(row, ["ZNOTES_TEXT", "ZNOTESTEXT", "ZCOMMENTS"]) ?? "",
                activeTags: assignment.tags, moveArchivedEntries: true
            )
            cards.append(NoteCard(
                id: cardId,
                topicId: topicId,
                bookMD5: first(row, ["ZBOOKMD5", "ZMD5"]),
                title: first(row, ["ZNOTETITLE", "ZTITLE"]) ?? "",
                highlightText: first(row, ["ZHIGHLIGHT_TEXT", "ZHIGHLIGHTTEXT"]) ?? "",
                notesText: notesText,
                groupNoteId: parentId,
                mindPos: parsePoint(first(row, ["ZMINDPOS"])),
                mindLinks: mindLinks,
                isFolded: (Int(first(row, ["ZMINDCLOSE", "ZISFOLDED", "ZFOLDED"]) ?? "0") ?? 0) != 0,
                startPage: zeroBasedPage(first(row, ["ZSTARTPAGE"])),
                endPage: zeroBasedPage(first(row, ["ZENDPAGE"])),
                startPos: parsePoint(startPosRaw),
                endPos: parsePoint(endPosRaw),
                colorIndex: colorIndex,
                tags: MarginNoteTags.adding(
                    assignment.tags,
                    to: parseStringList(first(row, ["ZTAGS"]))
                ),
                highlightPicHash: picHash,
                highlightRects: highlightRects,
                mediaType: mediaType,
                videoStartTime: videoStartTime,
                videoEndTime: videoEndTime,
                createdAt: created,
                updatedAt: updated,
                richComments: RichNoteComment.matching(Self.richComments(in: entries), in: notesText)
            ))
        }

        var reviewItems: [ReviewItem] = []
        if let activityRows = try? rows(in: source, table: "ZACTIVITY") {
            for row in activityRows {
                let action = first(row, ["ZACTION", "ZTYPE", "ZNAME"])
                guard action == "SpacedRepetition" || action == "Review",
                      let rawNoteId = first(row, ["ZNOTEID", "ZBOOKNOTEID", "ZIDENTIFIER"]),
                      let cardId = noteKeyMap[rawNoteId] ?? UUID(uuidString: rawNoteId) else {
                    continue
                }
                let infoStr = first(row, ["ZINFO", "ZDATA", "ZEXTRA"]) ?? ""
                var easeFactor: Double = 2.5
                var intervalDays: Int = 0
                var reps: Int = 0
                if let data = infoStr.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let factor = (json["factor"] as? NSNumber)?.doubleValue ?? json["factor"] as? Double {
                        easeFactor = factor
                    }
                    if let ivl = (json["ivl"] as? NSNumber)?.intValue ?? json["ivl"] as? Int {
                        intervalDays = ivl
                    }
                    if let r = (json["reps"] as? NSNumber)?.intValue ?? json["reps"] as? Int {
                        reps = r
                    }
                }
                let lastReviewed = parseDate(first(row, ["ZTIME", "ZDATE", "ZTIMESTAMP"]))
                let dueDate = (lastReviewed ?? Date()).addingTimeInterval(Double(max(1, intervalDays)) * 86400)
                reviewItems.append(ReviewItem(
                    cardId: cardId,
                    easeFactor: easeFactor,
                    intervalDays: intervalDays,
                    repetitions: reps,
                    dueDate: dueDate,
                    lastReviewed: lastReviewed
                ))
            }
        }

        guard Set(cards.map(\.id)).count == cards.count, Set(topics.map(\.id)).count == topics.count else {
            throw DatabaseError.open("Duplicate notebook or card identifiers in MarginNote data.")
        }

        // For MarginNote libraries, backups, or exports, filter out the top-level document root note
        // that is the father of all other cards in each topic, promoting its direct children to roots.
        let cardsByTopic = Dictionary(grouping: cards, by: \.topicId)
        var filteredCards: [NoteCard] = []
        var ignoredCardIDs = Set<UUID>()

        for (topic, topicCards) in cardsByTopic {
            // Generated packages have an explicit navigation root even for empty
            // books. Keep the per-book branches and real title-only headings.
            let root = Document.stableUUID("marginpkg-root-" + topic.uuidString)
            let processed: [NoteCard]
            if let card = topicCards.first(where: { $0.id == root }),
               card.notesText.isEmpty, card.highlightText.isEmpty, card.highlightPicHash == nil,
               card.highlightRects.isEmpty, card.tags.isEmpty, card.startPage == nil {
                processed = topicCards.filter { $0.id != root }.map { original in
                    var card = original
                    if card.groupNoteId == root { card.groupNoteId = nil }
                    card.mindLinks.removeAll { $0 == root }
                    return card
                }
            } else {
                processed = NoteCard.filterMarginNoteDocumentRootCard(from: topicCards)
            }
            if processed.count < topicCards.count {
                let processedIDs = Set(processed.map(\.id))
                for original in topicCards where !processedIDs.contains(original.id) {
                    ignoredCardIDs.insert(original.id)
                }
            }
            filteredCards.append(contentsOf: processed)
        }
        cards = filteredCards
        if !ignoredCardIDs.isEmpty {
            links.removeAll { ignoredCardIDs.contains($0.sourceCardId) || ignoredCardIDs.contains($0.targetCardId) }
            reviewItems.removeAll { ignoredCardIDs.contains($0.cardId) }
        }
        // Backfill empty highlight texts from available documents
        if !documents.isEmpty {
            var docCache: [String: PDFDocument] = [:]
            for i in 0..<cards.count {
                guard cards[i].highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !cards[i].highlightRects.isEmpty else { continue }
                let cardMD5 = cards[i].bookMD5
                let matchingDoc = documents.first(where: {
                    if let cardMD5 {
                        return $0.md5 == cardMD5 || cardMD5.hasPrefix($0.md5) || $0.md5.hasPrefix(cardMD5)
                    }
                    return true
                })
                guard let matchingDoc, FileManager.default.fileExists(atPath: matchingDoc.filePath) else { continue }

                let pdfDoc: PDFDocument
                if let cached = docCache[matchingDoc.md5] {
                    pdfDoc = cached
                } else if let loaded = PDFDocument(url: URL(fileURLWithPath: matchingDoc.filePath)) {
                    docCache[matchingDoc.md5] = loaded
                    pdfDoc = loaded
                } else {
                    continue
                }

                var pieces: [String] = []
                for r in cards[i].highlightRects {
                    guard let page = pdfDoc.page(at: r.page) else { continue }
                    let rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                    if let sel = page.selection(for: rect),
                       let str = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !str.isEmpty {
                        pieces.append(str)
                    }
                }
                let extracted = pieces.joined(separator: "\n")
                if !extracted.isEmpty {
                    cards[i].highlightText = extracted
                }
            }
        }

        let mergedNoteOwners = MarginNoteMergedNotes.combine(cards: &cards, links: &links, groups: mergeGroups)
        MarginNoteHierarchy.restore(cards: &cards, links: &links)
        let primaryReviews = Set(reviewItems.map(\.cardId)).subtracting(mergedNoteOwners.keys)
        reviewItems = reviewItems.compactMap { item in
            guard let owner = mergedNoteOwners[item.cardId] else { return item }
            guard !primaryReviews.contains(owner) else { return nil }
            var transferred = item
            transferred.cardId = owner
            return transferred
        }
        var result = MarginNoteImportResult(
            topics: topics,
            documents: documents,
            cards: cards,
            links: links,
            reviewItems: reviewItems,
            folders: folders
        )
        result.mergedNoteOwners = mergedNoteOwners
        return result
    }

    #if os(macOS)
    @discardableResult
    public func importInto(
        _ database: Database,
        beforeCommit: ((MarginNoteImportResult) throws -> Void)? = nil,
        conflictResolver: ((_ existingTopic: Topic, _ importedTopic: Topic) -> NotebookConflictResolution)?
    ) throws -> MarginNoteImportResult? {
        try Self.apply(try read(), to: database, retainingPackageAt: url,
                       beforeCommit: beforeCommit, conflictResolver: conflictResolver)
    }

    /// Resolve every prompt before changing the catalog, then replace notes and their unused
    /// predecessor documents together. A different imported hash is still the replacement PDF.
    static func apply(_ result: MarginNoteImportResult, to database: Database,
                      retainingPackageAt packageURL: URL? = nil,
                      beforeCommit: ((MarginNoteImportResult) throws -> Void)? = nil,
                      conflictResolver: ((_ existingTopic: Topic, _ importedTopic: Topic) -> NotebookConflictResolution)?) throws -> MarginNoteImportResult? {
        let matches = try notebookMatches(result.topics, against: database.allTopics())
        var decisions: [(Topic, Topic?, NotebookConflictResolution)] = []
        for imported in result.topics {
            let existing = matches[imported.id]
            let resolution = existing.map {
                conflictResolver?($0, imported) ?? (imported.isBackup ? .merge : .replace)
            } ?? .replace
            if case .cancel = resolution { return nil }
            decisions.append((imported, existing, resolution))
        }
        return try database.transaction {
            let applied = try applyDecisions(decisions, result: result, database: database)
            if let packageURL {
                try ImportedPackageStore.retain(url: packageURL, result: applied, database: database)
            }
            try beforeCommit?(applied)
            return applied
        }
    }

    @discardableResult
    public func importInto(_ database: Database) throws -> MarginNoteImportResult {
        guard let result = try importInto(database, conflictResolver: nil) else {
            throw DatabaseError.sqlite("Import cancelled")
        }
        return result
    }

    #endif

    // A renamed notebook still owns its ID. A title match must never shadow
    // that identity or cause two replacement decisions to delete one notebook.
    static func notebookMatches(_ incoming: [Topic], against current: [Topic]) throws -> [UUID: Topic] {
        var matches = [UUID: Topic]()
        var used = Set<UUID>()
        for topic in incoming {
            let title = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let exact = current.filter { $0.id == topic.id }
            let candidates = exact.isEmpty ? current.filter {
                !topic.isBackup && !$0.isBackup && !title.isEmpty && $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .localizedCaseInsensitiveCompare(title) == .orderedSame
            } : exact
            guard let existing = candidates.first else { continue }
            guard candidates.count == 1, used.insert(existing.id).inserted else {
                throw DatabaseError.open("Ambiguous notebook match for “" + title + "”. Rename the notebook or use a separate library.")
            }
            matches[topic.id] = existing
        }
        return matches
    }

    // The caller owns the transaction so platform-specific file installation
    // and catalog changes can succeed or roll back together.
    static func applyDecisions(
        _ decisions: [(Topic, Topic?, NotebookConflictResolution)],
        result: MarginNoteImportResult, database: Database, distinctBooks: Set<String> = [],
        bundledBooks: Set<String>? = nil
    ) throws -> MarginNoteImportResult {
        var mapping: [UUID: UUID] = [:]
        var replacementHashes = Set<String>()
        var retiredCandidates = Set<UUID>()
        var preservedCards = Set<UUID>()
        var preservedLinks = Set<UUID>()
        let existingDocuments = try database.allDocuments()
        let available = bundledBooks ?? Set(result.documents.map(\.md5))
        for (imported, existing, resolution) in decisions {
            guard resolution != .cancel else { throw CancellationError() }
            if let existing, case .merge = resolution {
                if imported.isBackup, let key = imported.marginNoteBackupID {
                    // Reimport can fill gaps without reverting edits or schedules.
                    try database.recoverMarginNoteBackups([existing.id: key])
                    preservedCards.formUnion(try database.cardsForTopic(id: existing.id).map(\.id))
                    preservedLinks.formUnion(try database.linksForTopic(id: existing.id).map(\.id))
                }
                _ = try database.restoreMarginNoteHierarchy(in: existing.id)
                var merged = existing
                for hash in imported.bookMD5List where !merged.bookMD5List.contains(hash) { merged.bookMD5List.append(hash) }
                merged.updatedAt = Date()
                try database.updateTopic(merged)
                mapping[imported.id] = existing.id
            } else {
                if let existing {
                    let oldHashes = Set(existing.bookMD5List + (try database.cardsForTopic(id: existing.id)).compactMap(\.bookMD5))
                    let newHashes = Set(imported.bookMD5List + result.cards.filter { $0.topicId == imported.id }.compactMap(\.bookMD5))
                    replacementHashes.formUnion(newHashes)
                    // A notes-only import has no replacement PDF to retire a document for.
                    if !available.isDisjoint(with: newHashes) {
                        retiredCandidates.formUnion(existingDocuments.filter { oldHashes.contains($0.md5) && !newHashes.contains($0.md5) }.map(\.id))
                    }
                    try database.deleteTopic(id: existing.id)
                }
                try database.insertTopic(imported)
                mapping[imported.id] = imported.id
            }
        }
        // Remove only unused catalog entries, never shared documents or physical source files.
        // Do this before insertDocument's legacy same-title deduplication can adopt the old hash.
        for id in retiredCandidates { _ = try database.retireUnreferencedImportDocument(id: id) }
        var incoming = result
        if !preservedCards.isEmpty || !preservedLinks.isEmpty {
            incoming.cards.removeAll { preservedCards.contains($0.id) }
            incoming.links.removeAll { preservedLinks.contains($0.id) }
            incoming.reviewItems.removeAll { preservedCards.contains($0.cardId) }
            incoming.mergedNoteOwners = incoming.mergedNoteOwners.filter { !preservedCards.contains($0.value) }
        }
        return try insertContents(incoming, into: database, mapping: mapping, replacementHashes: replacementHashes.union(distinctBooks))
    }

    static func insertIntoNewLibrary(_ result: MarginNoteImportResult, database: Database) throws {
        try database.transaction {
            guard try database.allTopics().isEmpty, try database.allDocuments().isEmpty else {
                throw DatabaseError.open("Import requires an empty library.")
            }
            for topic in result.topics { try database.insertTopic(topic) }
            _ = try insertContents(result, into: database, mapping: [:], replacementHashes: Set(result.documents.map(\.md5)))
        }
    }

    private static func insertContents(_ result: MarginNoteImportResult, into database: Database,
                                       mapping: [UUID: UUID], replacementHashes: Set<String>) throws -> MarginNoteImportResult {
        for folder in result.folders { try database.insertFolder(folder) }
        for document in result.documents {
            try database.insertDocument(document, deduplicateByTitle: !replacementHashes.contains(document.md5))
        }
        var applied = result
        applied.documents = try result.documents.map { try database.getDocumentByPath(filePath: $0.filePath) ?? $0 }
        let remappedHashes = Dictionary(zip(result.documents.map(\.md5), applied.documents.map(\.md5)),
                                        uniquingKeysWith: { _, latest in latest })
        applied.cards = try result.cards.map { card in
            var card = card
            card.topicId = mapping[card.topicId] ?? card.topicId
            if let hash = card.bookMD5, let canonical = remappedHashes[hash] {
                card.bookMD5 = canonical
            }
            try database.insertCard(card)
            return card
        }
        applied.links = try result.links.map { link in
            var link = link
            link.topicId = mapping[link.topicId] ?? link.topicId
            try database.insertLink(link)
            return link
        }
        for item in result.reviewItems { try database.upsertReviewItem(item) }
        for (fragment, owner) in result.mergedNoteOwners {
            try database.recordImportedNoteAlias(fragment: fragment, owner: owner)
        }
        applied.topics = try result.topics.map { try database.getTopic(id: mapping[$0.id] ?? $0.id) ?? $0 }
        for topic in applied.topics {
            try database.markImportedNoteMergesResolved(in: topic.id)
        }
        return applied
    }

    private static let noteIDColumns = ["ZNOTEID", "ZUUID", "ZIDENTIFIER", "Z_PK"]
    private static let pictureColumns = ["ZHIGHLIGHT_PIC", "ZHIGHLIGHTPIC", "ZHIGHLIGHT_PHOTO", "ZPIC"]

    // Imported media can have a different name on disk. Use the same note
    // identity and paint metadata as import, without loading books or comments.
    func originalImageKeys(in db: OpaquePointer, for cards: [UUID: String]) throws -> [String: Set<String>] {
        let schema = try Self.rows(in: db, table: "pragma_table_info('ZBOOKNOTE')", columns: "name")
        let names = Set(schema.compactMap { first($0, ["NAME"])?.uppercased() })
        let columns = (Self.noteIDColumns + ["ZHIGHLIGHTPICHASH"] + Self.pictureColumns).filter(names.contains)
        guard !columns.isEmpty else { return [:] }
        var images = [String: Set<String>]()
        try Self.forEachRow(in: db, table: "ZBOOKNOTE", columns: columns.joined(separator: ",")) { row in
            try Task.checkCancellation()
            guard let id = first(row, Self.noteIDColumns), let expected = cards[stableUUID(id)],
                  let key = first(row, ["ZHIGHLIGHTPICHASH"]) ?? parseHighlightPic(first(row, Self.pictureColumns)).paintMD5
            else { return }
            images[key, default: []].insert(expected)
        }
        return images
    }

    private static func rows(in db: OpaquePointer, table: String, columns: String = "*") throws -> [[String: String?]] {
        var result: [[String: String?]] = []
        try forEachRow(in: db, table: table, columns: columns) { result.append($0) }
        return result
    }

    private static func forEachRow(in db: OpaquePointer, table: String, columns: String,
                                   _ visit: ([String: String?]) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT \(columns) FROM \(table)", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            var row: [String: String?] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index)).uppercased()
                let type = sqlite3_column_type(statement, index)
                if type == SQLITE_NULL {
                    row[name] = nil
                } else if type == SQLITE_BLOB,
                          let bytes = sqlite3_column_blob(statement, index) {
                    let count = Int(sqlite3_column_bytes(statement, index))
                    let data = Data(bytes: bytes, count: count)
                    row[name] = "base64:" + data.base64EncodedString()
                } else if let text = sqlite3_column_text(statement, index) {
                    row[name] = String(cString: text)
                } else {
                    row[name] = String(sqlite3_column_double(statement, index))
                }
            }
            try visit(row)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    private func rows(in db: OpaquePointer, table: String) throws -> [[String: String?]] {
        try Self.rows(in: db, table: table)
    }

    private func first(_ row: [String: String?], _ keys: [String]) -> String? {
        for key in keys {
            if let wrapped = row[key.uppercased()],
               let value = wrapped,
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func parseStringList(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        if let data = raw.data(using: .utf8),
           let value = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return value
        }
        return raw
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func noteEntries(_ raw: String?) -> [[String: Any]] {
        guard let raw, raw.hasPrefix("base64:"),
              let data = Data(base64Encoded: String(raw.dropFirst("base64:".count))) else { return [] }
        let classes: [AnyClass] = [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self, NSData.self, NSValue.self]
        return (try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data)) as? [[String: Any]] ?? []
    }

    private static func richComments(in entries: [[String: Any]]) -> [RichNoteComment] {
        entries.compactMap { entry in
            guard entry["type"] as? String == "HtmlNote", let text = entry["text"] as? String,
                  let rtf = entry["rtf"] as? Data, rtf.starts(with: Data("{\\rtf".utf8)) else { return nil }
            return RichNoteComment(text: text, rtf: rtf)
        }
    }

    struct ArchivedNoteMetadata {
        var richComments: [UUID: [RichNoteComment]] = [:]
        var tags: [UUID: MarginNoteTags.Assignment] = [:]
    }

    static func archivedNoteMetadata(in archive: Data) throws -> ArchivedNoteMetadata {
        try archivedNoteMetadata { try archive.write(to: $0) }
    }

    static func archivedNoteMetadata(writePackage: (URL) throws -> Void) throws -> ArchivedNoteMetadata {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let package = directory.appendingPathComponent("source.marginpkg")
        try writePackage(package)

        // The PDF and media in a retained package are unnecessary for comment recovery.
        #if os(iOS)
        guard let notes = try Library.unpack(package, into: directory, singleFileExtensions: ["sqlite", "marginnotes"]).first else {
            throw DatabaseError.open("No notes database in retained MarginNote archive")
        }
        #else
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-qq", "-o", package.path, "*.marginnotes", "*.sqlite", "-d", directory.path]
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        let files = fm.enumerator(at: directory, includingPropertiesForKeys: nil)
        guard let notes = files?.first(where: { item in
            guard let url = item as? URL else { return false }
            return ["marginnotes", "sqlite"].contains(url.pathExtension.lowercased())
        }) as? URL else { throw DatabaseError.open("No notes database in retained MarginNote archive") }
        #endif

        var source: OpaquePointer?
        let status = sqlite3_open_v2(notes.path, &source, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(source) }
        guard status == SQLITE_OK, let source else { throw DatabaseError.open("Unable to read retained MarginNote notes") }
        sqlite3_exec(source, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        let topics = (try? rows(in: source, table: "ZTOPIC", columns: "ZTOPICID, ZHASHTAGS")) ?? []
        var catalogs = [String: [String: String]]()
        for topic in topics {
            if let id = topic["ZTOPICID"] ?? nil {
                catalogs[id] = MarginNoteTags.catalog(topic["ZHASHTAGS"] ?? nil)
            }
        }
        let records = try (try? rows(in: source, table: "ZBOOKNOTE", columns: "ZNOTEID, ZTOPICID, ZNOTES"))
            ?? rows(in: source, table: "ZBOOKNOTE", columns: "ZNOTEID, ZNOTES")
        var metadata = ArchivedNoteMetadata()
        for record in records {
            guard let id = (record["ZNOTEID"] ?? nil).flatMap(UUID.init(uuidString:)) else { continue }
            let entries = noteEntries(record["ZNOTES"] ?? nil)
            let rich = richComments(in: entries)
            if !rich.isEmpty { metadata.richComments[id] = rich }
            if let topicID = record["ZTOPICID"] ?? nil, let catalog = catalogs[topicID] {
                let assignment = MarginNoteTags.assigned(in: entries, catalog: catalog)
                if !assignment.tags.isEmpty { metadata.tags[id] = assignment }
            }
        }
        return metadata
    }

    private static func decodeSelection(_ data: Data) -> Any? {
        let classes: [AnyClass] = [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self, NSData.self, NSValue.self, NSNull.self, NSDate.self]
        return try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data)
    }

    private func parsePoint(_ raw: String?) -> CGPoint? {
        guard let raw else { return nil }
        let values = raw
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " })
            .compactMap { Double($0) }
        guard values.count >= 2 else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }

    private func zeroBasedPage(_ raw: String?) -> Int? {
        guard let raw, let page = Int(raw) else { return nil }
        return page > 0 ? page - 1 : 0
    }

    private func parseHighlightRects(_ raw: String?) -> [HighlightRect] {
        guard let raw, raw.hasPrefix("base64:"),
              let data = Data(base64Encoded: String(raw.dropFirst("base64:".count)))
        else { return [] }

        var result: [HighlightRect] = []

        func addRect(page: Int, rect: CGRect) {
            guard rect.width > 0, rect.height > 0 else { return }
            result.append(HighlightRect(
                page: page > 0 ? page - 1 : 0,
                x: rect.origin.x,
                y: rect.origin.y,
                width: rect.size.width,
                height: rect.size.height
            ))
        }

        func walk(_ value: Any, depth: Int = 0) {
            guard depth < 64 else { return }
            if let dict = value as? [String: Any] {
                if let gzData = dict["textSelData"] as? Data,
                   let decompressed = decompressGzip(gzData),
                   let jsonArr = try? JSONSerialization.jsonObject(with: decompressed) as? [[String: Any]] {
                    for item in jsonArr {
                        let page = (item["pageNo"] as? NSNumber)?.intValue ?? Int(item["pageNo"] as? String ?? "")
                        if let page, let rObj = item["rect"], let r = parseRect(rObj) {
                            addRect(page: page, rect: r)
                        }
                    }
                }
                if let list = dict["textSelLst"] as? [Any] {
                    for item in list {
                        if let d = item as? [String: Any] {
                            let page = (d["pageNo"] as? NSNumber)?.intValue ?? Int(d["pageNo"] as? String ?? "")
                            if let page, let rObj = d["rect"], let r = parseRect(rObj) {
                                addRect(page: page, rect: r)
                            }
                        }
                    }
                }
                if let pageValue = dict["pageNo"],
                   let rectObj = dict["rect"],
                   let rect = parseRect(rectObj) {
                    let page: Int?
                    if let number = pageValue as? NSNumber {
                        page = number.intValue
                    } else if let string = pageValue as? String {
                        page = Int(string)
                    } else {
                        page = nil
                    }
                    if let page {
                        addRect(page: page, rect: rect)
                    }
                }
                for child in dict.values {
                    walk(child, depth: depth + 1)
                }
            } else if let array = value as? [Any] {
                for child in array { walk(child, depth: depth + 1) }
            }
        }

        if let root = Self.decodeSelection(data) {
            walk(root)
        } else if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            walk(plist)
        }

        var seen = Set<String>()
        var unique: [HighlightRect] = []
        for r in result {
            guard [r.x, r.y, r.width, r.height].allSatisfy({ abs($0) < 1e12 }) else { continue }
            let key = "\(r.page)_\(Int((r.y / 2).rounded()))_\(Int((r.x / 4).rounded()))_\(Int((r.width / 4).rounded()))"
            if seen.insert(key).inserted {
                unique.append(r)
            }
        }
        return unique
    }

    private func decompressGzip(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var decompressed = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        data.withUnsafeBytes { rawBufferPointer in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawBufferPointer.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)

            while true {
                stream.next_out = buffer
                stream.avail_out = uInt(bufferSize)
                let status = inflate(&stream, Z_NO_FLUSH)
                if status != Z_OK && status != Z_STREAM_END {
                    break
                }
                let count = bufferSize - Int(stream.avail_out)
                guard decompressed.count + count <= 32 * 1024 * 1024 else { decompressed.removeAll(); break }
                decompressed.append(buffer, count: count)
                if status == Z_STREAM_END { break }
                if stream.avail_out > 0 { break }
            }
        }

        return decompressed.isEmpty ? nil : decompressed
    }

    private func parseRect(_ raw: Any) -> CGRect? {
        if let val = raw as? NSValue {
            guard String(cString: val.objCType).hasPrefix("{CGRect=") else { return nil }
            #if os(iOS)
            return val.cgRectValue
            #else
            return val.rectValue
            #endif
        }
        if let dict = raw as? [String: Any] {
            if let x = (dict["x"] as? NSNumber)?.doubleValue,
               let y = (dict["y"] as? NSNumber)?.doubleValue,
               let w = (dict["w"] as? NSNumber)?.doubleValue,
               let h = (dict["h"] as? NSNumber)?.doubleValue {
                return CGRect(x: x, y: y, width: w, height: h)
            }
        }
        if let str = raw as? String {
            let regex = try? NSRegularExpression(pattern: #"-?\d+(?:\.\d+)?"#)
            let nsRange = NSRange(str.startIndex..<str.endIndex, in: str)
            let values = regex?.matches(in: str, range: nsRange).compactMap { match -> Double? in
                guard let range = Range(match.range, in: str) else { return nil }
                return Double(str[range])
            } ?? []
            guard values.count >= 4 else { return nil }
            return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        return nil
    }

    private func parseDate(_ raw: String?) -> Date? {
        guard let raw, let value = Double(raw) else { return nil }
        if value > 1_200_000_000 {
            return Date(timeIntervalSince1970: value)
        }
        return Date(timeIntervalSinceReferenceDate: value)
    }

    private func stableUUID(_ raw: String) -> UUID {
        if let uuid = UUID(uuidString: raw) { return uuid }

        var a: UInt64 = 0xcbf29ce484222325
        var b: UInt64 = 0x84222325cbf29ce4
        for byte in raw.utf8 {
            a = (a ^ UInt64(byte)) &* 0x100000001b3
            b = (b ^ UInt64(byte)) &* 0x100000001b3
        }

        var bytes = withUnsafeBytes(of: a.bigEndian, Array.init)
            + withUnsafeBytes(of: b.bigEndian, Array.init)
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80

        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func fetchMediaBlob(from db: OpaquePointer, md5: String) -> Data? {
        var stmt: OpaquePointer?
        let query = "SELECT ZDATA FROM ZMEDIA WHERE ZMD5=? LIMIT 1"
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, md5, -1, transient)
        if sqlite3_step(stmt) == SQLITE_ROW {
            if let bytes = sqlite3_column_blob(stmt, 0) {
                let count = Int(sqlite3_column_bytes(stmt, 0))
                if count > 0 {
                    let rawData = Data(bytes: bytes, count: count)
                    return MediaStorage.extractImageData(from: rawData) ?? rawData
                }
            }
        }
        return nil
    }

    private func findMediaInFiles(md5: String, candidateDirs: [URL]) -> Data? {
        guard !md5.contains("/"), !md5.contains("\0"), md5 != ".", md5 != ".." else { return nil }
        let fileManager = FileManager.default
        for dir in candidateDirs {
            let direct = dir.appendingPathComponent(md5)
            if fileManager.fileExists(atPath: direct.path), let data = try? Data(contentsOf: direct), !data.isEmpty {
                return data
            }
            for ext in ["png", "jpg", "jpeg", "heic"] {
                let withExt = dir.appendingPathComponent("\(md5).\(ext)")
                if fileManager.fileExists(atPath: withExt.path), let data = try? Data(contentsOf: withExt), !data.isEmpty {
                    return data
                }
            }
        }
        return nil
    }

    private func parseVideoTimestamp(_ raw: String?) -> Double? {
        guard let raw, raw.contains("MN3VIDEO") else { return nil }
        let parts = raw.components(separatedBy: "|")
        if parts.count >= 3 {
            if let duration = Double(parts[1]), let fraction = Double(parts[2]) {
                return duration * fraction
            }
        } else if parts.count == 2 {
            if let sec = Double(parts[1]) {
                return sec
            }
        }
        return nil
    }

    private struct HighlightPicInfo {
        var paintMD5: String?
        var rects: [HighlightRect]
    }

    private func parseHighlightPic(_ raw: String?) -> HighlightPicInfo {
        guard let raw else { return HighlightPicInfo(paintMD5: nil, rects: []) }
        if raw.hasPrefix("paint:") {
            let hash = String(raw.dropFirst("paint:".count))
            return HighlightPicInfo(paintMD5: hash, rects: [])
        }
        if !raw.hasPrefix("base64:") && !raw.contains(" ") && !raw.contains("\n") && raw.count >= 8 && raw.count <= 64 {
            return HighlightPicInfo(paintMD5: raw, rects: [])
        }
        guard raw.hasPrefix("base64:"),
              let data = Data(base64Encoded: String(raw.dropFirst("base64:".count)))
        else { return HighlightPicInfo(paintMD5: nil, rects: []) }

        var paintMD5: String?
        var rects: [HighlightRect] = []

        func inspect(_ root: Any, depth: Int = 0) {
            guard depth < 64 else { return }
            if let dict = root as? [String: Any] {
                if let paint = dict["paint"] as? String, !paint.isEmpty {
                    paintMD5 = paint
                }
                if let selLst = dict["selLst"] as? [Any] {
                    for item in selLst {
                        if let selDict = item as? [String: Any] {
                            let pageVal = selDict["pageNo"]
                            let page: Int?
                            if let num = pageVal as? NSNumber {
                                page = num.intValue
                            } else if let str = pageVal as? String {
                                page = Int(str)
                            } else {
                                page = nil
                            }
                            if let page, let rObj = selDict["rect"], let r = parseRect(rObj) {
                                rects.append(HighlightRect(
                                    page: page > 0 ? page - 1 : 0,
                                    x: r.origin.x,
                                    y: r.origin.y,
                                    width: r.size.width,
                                    height: r.size.height
                                ))
                            }
                        }
                    }
                }
                for v in dict.values {
                    if !(v is String) && !(v is NSNumber) {
                        inspect(v, depth: depth + 1)
                    }
                }
            } else if let arr = root as? [Any] {
                for v in arr {
                    inspect(v, depth: depth + 1)
                }
            }
        }

        if let root = Self.decodeSelection(data) {
            inspect(root)
        } else if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            inspect(plist)
        }

        return HighlightPicInfo(paintMD5: paintMD5, rects: rects)
    }
}

extension MediaStorage {
    public static func extractImageData(from rawData: Data) -> Data? {
        if isImageBytes(rawData) {
            return rawData
        }
        if rawData.starts(with: [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74]) {
            if let plist = try? PropertyListSerialization.propertyList(from: rawData, options: [], format: nil) as? [String: Any],
               let objects = plist["$objects"] as? [Any] {
                for obj in objects {
                    if let d = obj as? Data, isImageBytes(d) {
                        return d
                    }
                    if let dict = obj as? [String: Any] {
                        if let d = dict["NS.data"] as? Data, isImageBytes(d) {
                            return d
                        }
                        for value in dict.values {
                            if let d = value as? Data, isImageBytes(d) {
                                return d
                            }
                        }
                    }
                }
            }
        }
        return nil
    }

    private static func isImageBytes(_ data: Data) -> Bool {
        if data.count < 8 { return false }
        // PNG
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        // JPEG
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        // GIF
        if data.starts(with: [0x47, 0x49, 0x46]) { return true }
        // TIFF (Intel / Motorola)
        if data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return true }
        // HEIC / AVIF
        if data.count >= 12 && data[4...7] == Data([0x66, 0x74, 0x79, 0x70]) { return true }
        return false
    }
}
