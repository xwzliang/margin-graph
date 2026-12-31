import Foundation
import SQLite3

extension CloudLibrary {
    private func install(_ asset: CloudAsset, files: [String: CloudAssetSource], to url: URL) throws {
        guard let data = files[asset.digest], try data.digest() == asset.digest else {
            throw CloudError.invalid("Missing or damaged cloud file.")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            guard try CloudAssetSource.file(url).digest() == asset.digest else {
                throw CloudError.invalid("A different file is already stored at \(url.lastPathComponent).")
            }
        } else {
            switch data {
            case .data(let bytes): try bytes.write(to: url, options: .withoutOverwriting)
            case .file(let source): try FileManager.default.copyItem(at: source, to: url)
            }
        }
    }

    func apply(_ id: CloudID, record: CloudRecord, assets: [String: CloudAssetSource], folders available: Set<UUID>) throws {
        if [.notebook, .deck, .zettel].contains(id.kind) {
            for key in ["scheduler.library", "scheduler.group"] where record.fields[key] != nil {
                let scope = key == "scheduler.library" ? nil : id
                let incoming = try record.read(key, as: ReviewPreference.self)
                if let current = try db.reviewPreference(scope) {
                    if current.updated > incoming.updated { continue }
                    if current.updated == incoming.updated,
                       try !CloudRecord.encode(incoming).lexicographicallyPrecedes(CloudRecord.encode(current)) { continue }
                }
                try db.saveReviewPreference(incoming, scope: scope)
            }
        }
        switch id.kind {
        case .folder:
            var folder = try record.value("folder", as: DocumentFolder.self)
            guard folder.id == id.uuid else { throw CloudError.changed }
            if let parent = folder.parentId, !available.contains(parent) { folder.parentId = nil }
            let folders = try db.allFolders()
            var parent = folder.parentId
            var visited: Set<UUID> = [id.uuid]
            while let next = parent {
                if !visited.insert(next).inserted { folder.parentId = nil; break }
                parent = folders.first { $0.id == next }?.parentId
            }
            try db.insertFolder(folder)
        case .document: try applyBook(id, record, assets)
        case .notebook: try applyNotebook(id, record, assets)
        case .deck:
            let deck = try record.value("deck", as: CardDeck.self)
            guard deck.id == id.uuid else { throw CloudError.changed }
            if try db.getDeck(id: deck.id) == nil {
                _ = try db.createDeck(id: deck.id, title: deck.title)
            }
            let previous = try db.reviewDeckMembers(deck.id)
            let members = Set(try record.values("member", as: UUID.self))
            for member in members where try db.getCard(id: member) == nil {
                throw CloudError.invalid("Download the deck’s notebooks first.")
            }
            try db.removeCardsFromDeck(cardIds: Array(previous.subtracting(members)), deckId: deck.id)
            try db.addCardsToDeck(cardIds: Array(members.subtracting(previous)), deckId: deck.id)
            if record.fields["lastReview"] != nil {
                try db.recordDeckReview(id: deck.id, date: record.read("lastReview"))
            }
            try db.withStatement("UPDATE card_decks SET title=?, created_at=?, updated_at=? WHERE id=?") { s in
                db.bind(deck.title, to: 1, in: s)
                db.bind(deck.createdAt.timeIntervalSince1970, to: 2, in: s)
                db.bind(deck.updatedAt.timeIntervalSince1970, to: 3, in: s)
                db.bind(deck.id.uuidString, to: 4, in: s)
                try db.requireDone(s)
            }
        case .zettel:
            guard id == .zettelVault else { throw CloudError.changed }
            try applyVault(record, assets)
        case .bibliography:
            if (try? record.read("mode") as String) == "file",
               let filename: String = try? record.read("filename") {
                let safeName = (filename as NSString).lastPathComponent
                guard !safeName.isEmpty, CloudID.bibliographyFile(safeName) == id else { throw CloudError.changed }
                let asset: CloudAsset = try record.read("asset.bibfile")
                guard let source = assets[asset.digest], try source.digest() == asset.digest else {
                    throw CloudError.invalid("Missing or damaged cloud bibliography file.")
                }
                let url = references[id] ?? storage.appendingPathComponent(safeName)
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let bytes: Data
                switch source {
                case .data(let data): bytes = data
                case .file(let srcURL): bytes = try Data(contentsOf: srcURL)
                }
                try bytes.write(to: url, options: .atomic)
                BibTeXLibrary.invalidateCache(for: url)
                let incomingLinks = try record.values("refLink", as: StudyLink.self)
                let incomingKeys = Set(incomingLinks.map(\.citationKey))
                let localTopics = try db.allTopicIDs()
                let existingLinks = try db.referenceStudyLinks(bibliography: url)
                for old in existingLinks where !incomingKeys.contains(old.citationKey) {
                    try db.removeReferenceStudyLink(bibliography: url, key: old.citationKey)
                }
                for link in incomingLinks where localTopics.contains(link.topicID) {
                    try db.saveReferenceStudyLink(
                        .init(topicID: link.topicID, bookMD5: link.bookMD5),
                        bibliography: url,
                        key: link.citationKey,
                        pinned: link.pinned
                    )
                }
                return
            }
            let key: String = try record.read("key")
            guard CloudID.citation(key) == id else { throw CloudError.changed }
            let url = bibliography(id)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if references[id] == nil && !FileManager.default.fileExists(atPath: url.path) {
                try Data().write(to: url, options: .withoutOverwriting)
            }
            let entry = try entries(at: url).first { $0.key == key }
            var draft = try entry.map(BibTeXEntryDraft.init) ?? BibTeXEntryDraft()
            draft.type = try record.read("type")
            draft.key = key
            let names = record.fields.keys.filter { $0.hasPrefix("bib.") }.map { String($0.dropFirst(4)) }.sorted()
            draft.fields = (entry == nil ? [] : draft.fields.filter { $0.name.lowercased() == "file" })
            for name in names where name.lowercased() != "file" {
                draft.fields.append(.init(name: name, value: try record.read("bib." + name)))
            }
            try BibTeXLibrary.save(draft.entry(), replacing: entry, in: url)
        }
    }

    // CloudSync holds BEGIN IMMEDIATE across the checks, writes and new baseline.
    private func applyVault(_ record: CloudRecord, _ files: [String: CloudAssetSource]) throws {
        var projects = try record.rows("zettelProject", as: ZettelProject.self)
        let notes = try record.rows("zettelNote", as: ZettelNote.self)
        for name in Self.zettelImages(notes) {
            let key = "asset.image-" + name
            if record.fields[key] != nil {
                try install(record.read(key), files: files, to: media.appendingPathComponent(name))
            }
        }

        // Concurrent creation in a deleted project must not orphan its new notes.
        let missing = Set(notes.compactMap(\.projectId)).subtracting(projects.map(\.id))
        for id in missing.sorted() {
            projects.append(ZettelProject(id: id, name: "Recovered \(id)", createdAt: .distantPast))
        }
        // Peers can create the same name offline. Keep both IDs, deterministically.
        var names = Set<String>()
        for index in projects.indices {
            while !names.insert(projects[index].name).inserted {
                projects[index].name += " (\(projects[index].id))"
            }
        }
        let oldProjects = try db.zettelProjects()
        if Set(oldProjects) != Set(projects) {
            // Release unique names before swaps. Deleting a surviving project
            // would cascade through its notes and their local Org sync state.
            for var old in oldProjects {
                old.name = UUID().uuidString
                try db.saveZettelProject(old)
            }
            for project in projects { try db.saveZettelProject(project) }
        }
        let previous = Dictionary(uniqueKeysWithValues: try db.allZettelNotes().map { ($0.id, $0) })
        let ids = Set(notes.map(\.id))
        for id in previous.keys where !ids.contains(id) { try db.deleteZettelNote(id: id) }
        for note in notes where previous[note.id] != note {
            try db.writeZettelNote(note, validate: false)
        }
        let eligible = Set(notes.filter(\.canReview).map(\.id))
        let previousReviews = try db.zettelReviews()
        let current = Dictionary(uniqueKeysWithValues: previousReviews.map { ($0.cardId, $0) })
        for review in previousReviews where record.fields["zettelReview." + review.cardId.uuidString] == nil {
            try db.removeZettelReview(review.cardId)
        }
        for review in try record.values("zettelReview", as: ReviewItem.self) where eligible.contains(review.cardId) {
            guard try record.read("zettelReview." + review.cardId.uuidString, as: ReviewItem.self) == review else {
                throw CloudError.changed
            }
            if current[review.cardId] != review { try db.writeZettelReview(review) }
        }
        let retained = Set(projects.map(\.id))
        for old in oldProjects where !retained.contains(old.id) { try db.deleteZettelProject(id: old.id) }
    }

    private func applyBook(_ id: CloudID, _ record: CloudRecord, _ files: [String: CloudAssetSource]) throws {
        var book = try record.value("book", as: Document.self)
        guard CloudID.book(book) == id, book.id == id.uuid, !book.md5.isEmpty else { throw CloudError.changed }
        let existing = try db.getDocumentByMD5(md5: book.md5)
        if let existing { book.id = existing.id }
        let asset: CloudAsset = try record.read("asset.book")
        let suffix = asset.suffix.lowercased()
        try Self.checkName(suffix)
        guard suffix.allSatisfy({ $0.isLetter || $0.isNumber }) else { throw CloudError.invalid("Invalid file extension.") }
        let old = existing.map(source)
        let keep = try old.map { try CloudAssetSource.file($0).digest() == asset.digest } ?? false
        let local: URL
        #if os(iOS)
        let rawEPUB = suffix == "epub" && book.documentType == "epub" && record.fields["asset.original"] == nil
        let name = book.isMedia || rawEPUB ? book.id.uuidString + "." + suffix : book.id.uuidString + "-" + UUID().uuidString + ".pdf"
        local = keep && !rawEPUB ? old! : root.appendingPathComponent(name)
        book.filePath = local.lastPathComponent
        #else
        let directory = storage.appendingPathComponent("Downloads").appendingPathComponent(book.id.uuidString)
        local = keep ? old! : directory.appendingPathComponent(asset.digest).appendingPathExtension(suffix)
        book.filePath = local.path
        #endif
        if !keep || local != old { try install(asset, files: files, to: local) }
        if record.fields["asset.original"] != nil {
            let other: CloudAsset = try record.read("asset.original")
            try Self.checkName(other.suffix)
            #if os(iOS)
            let output = root.appendingPathComponent(book.id.uuidString).appendingPathExtension(other.suffix)
            try install(other, files: files, to: output)
            #else
            if !keep {
                let output = directory.appendingPathComponent("Source").appendingPathComponent(other.digest).appendingPathExtension(other.suffix)
                try install(other, files: files, to: output)
                try output.path.write(to: local.deletingPathExtension().appendingPathExtension("source_path"), atomically: true, encoding: .utf8)
                try book.documentType.write(to: local.deletingPathExtension().appendingPathExtension("format"), atomically: true, encoding: .utf8)
            }
            #endif
        }
        if let folder = book.folderId, try !db.allFolders().contains(where: { $0.id == folder }) { book.folderId = nil }
        try db.insertDocument(book, deduplicateByTitle: false)
        try db.updateDocumentFolder(documentID: book.id, folderID: book.folderId)
        try db.updateDocumentPosition(md5: book.md5, pageIndex: book.lastPageIndex, pageOffsetY: book.lastPageOffsetY)
        try db.deleteAllBookmarks(for: book.md5)
        for page in try record.values("page", as: Int.self) {
            try db.setBookmark(md5: book.md5, pageIndex: page, isBookmarked: true)
        }
    }

    func applyTopic(_ id: CloudID, _ record: CloudRecord) throws {
        try db.insertTopic(decodedTopic(id, record))
    }

    private func decodedTopic(_ id: CloudID, _ record: CloudRecord) throws -> Topic {
        var topic = try record.value("topic", as: Topic.self)
        guard topic.id == id.uuid else { throw CloudError.changed }
        topic.bookMD5List = try record.values("bookHash", as: OrderedHash.self)
            .sorted { ($0.order, $0.hash) < ($1.order, $1.hash) }.map(\.hash)
        return topic
    }

    private func applyNotebook(_ id: CloudID, _ record: CloudRecord, _ files: [String: CloudAssetSource]) throws {
        let topic = try decodedTopic(id, record)
        let old = (cards: try db.cardsForTopic(id: topic.id), links: try db.linksForTopic(id: topic.id))
        let cards = try record.rows("card", as: NoteCard.self)
        var parents: [UUID: UUID] = [:]
        let ids = Set(cards.map(\.id))
        guard cards.allSatisfy({ $0.topicId == topic.id }) else { throw CloudError.changed }
        for card in cards {
            if let parent = card.groupNoteId, ids.contains(parent) { parents[card.id] = parent }
        }
        // Concurrent moves can make two valid trees cyclic. Cut the same edge
        // on every replica, keeping every node and the rest of the branch.
        var checked = Set<UUID>()
        for card in cards where !checked.contains(card.id) {
            var path: [UUID] = []
            var next: UUID? = card.id
            while let current = next, !checked.contains(current) {
                if let start = path.firstIndex(of: current), let cut = path[start...].min() {
                    parents[cut] = nil
                    break
                }
                path.append(current)
                next = parents[current]
            }
            checked.formUnion(path)
        }
        try db.insertTopic(topic)
        for card in old.cards where !ids.contains(card.id) {
            try db.withStatement("DELETE FROM review_items WHERE card_id=?") { s in
                db.bind(card.id.uuidString, to: 1, in: s); try db.requireDone(s)
            }
            try db.withStatement("DELETE FROM deck_cards WHERE card_id=?") { s in
                db.bind(card.id.uuidString, to: 1, in: s); try db.requireDone(s)
            }
            try db.deleteCard(id: card.id)
        }
        let tags = try record.grouped("tag-", as: String.self)
        let edges = try record.grouped("edge-", as: UUID.self)
        for var card in cards {
            if let other = try db.getCard(id: card.id), other.topicId != topic.id { throw CloudError.changed }
            let key = card.id.uuidString
            card.groupNoteId = parents[card.id]
            card.tags = tags[key] ?? []
            card.mindLinks = edges[key] ?? []
            if let hash = card.highlightPicHash, !hash.isEmpty {
                try Self.checkName(hash)
                try install(record.read("asset.image-" + hash), files: files, to: media.appendingPathComponent(hash))
            }
            try db.writeCardSnapshot(card)
            if record.fields["review." + key] != nil {
                let review: ReviewItem = try record.read("review." + key)
                guard review.cardId == card.id else { throw CloudError.changed }
                try db.upsertReviewItem(review)
            } else if try db.reviewItem(cardId: card.id) != nil {
                // Undo of the first review removes its register from the merged snapshot.
                try db.zettelDelete("DELETE FROM review_items WHERE card_id=?", id: card.id)
            }
        }
        for link in old.links { try db.deleteLink(id: link.id) }
        for link in try record.values("link", as: CardLink.self) where link.topicId == id.uuid &&
            ids.contains(link.sourceCardId) && ids.contains(link.targetCardId) {
            try db.insertLink(link)
        }
        try db.withStatement("DELETE FROM notebook_citations WHERE topic_id=?") { s in
            db.bind(id.uuid.uuidString, to: 1, in: s); try db.requireDone(s)
        }
        if record.fields["citation"] != nil {
            let citation: String = try record.read("citation")
            try db.withStatement("INSERT INTO notebook_citations(topic_id,source) VALUES(?,?)") { s in
                db.bind(id.uuid.uuidString, to: 1, in: s)
                db.bind(citation, to: 2, in: s)
                try db.requireDone(s)
            }
        }
    }
}
