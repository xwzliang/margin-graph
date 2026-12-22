import Foundation
import SQLite3

public extension Notification.Name {
    static let zettelDidChange = Notification.Name("MarginGraph.zettelDidChange")
}

enum NotesSort: String, CaseIterable, Sendable {
    case updated = "Recently Updated"
    case created = "Recently Created"
    case title = "Title A–Z"
    case linked = "Most Linked"
}

struct VaultTag: Equatable, Identifiable, Sendable {
    let name: String
    let count: Int
    var id: String { name }

    static func clean(_ input: String) -> String {
        String(input.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matching(_ catalog: [Self], query: String, excluding assigned: [String]? = nil) -> [Self] {
        let needle = clean(query)
        let excluded = Set((assigned ?? []).map { clean($0).lowercased() })
        let matches = catalog.lazy.filter {
            !excluded.contains($0.name.lowercased()) && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle))
        }
        return assigned == nil ? Array(matches) : Array(matches.prefix(6))
    }
}

extension Database {
    func createZettelSchema() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS zettel_projects(
                id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, created_at REAL NOT NULL, updated_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS zettel_notes(
                id TEXT PRIMARY KEY, kind TEXT NOT NULL CHECK(kind IN ('fleeting','literature','permanent','project')),
                title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', tags TEXT NOT NULL DEFAULT '[]',
                citation_key TEXT, page_or_location TEXT, excerpt TEXT NOT NULL DEFAULT '',
                project_id TEXT REFERENCES zettel_projects(id) ON DELETE CASCADE,
                source_card_id TEXT, source_book_md5 TEXT, extra_org_metadata TEXT,
                created_at REAL NOT NULL, updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_zettel_notes_kind ON zettel_notes(kind, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_zettel_notes_citation ON zettel_notes(citation_key, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_zettel_notes_project ON zettel_notes(project_id, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_zettel_notes_source_card ON zettel_notes(source_card_id);
            CREATE INDEX IF NOT EXISTS idx_reference_study_topic_book ON reference_study_links(topic_id, book_md5, citation_key);
            CREATE TABLE IF NOT EXISTS zettel_links(
                source_id TEXT NOT NULL REFERENCES zettel_notes(id) ON DELETE CASCADE,
                target_id TEXT NOT NULL, target_kind TEXT NOT NULL DEFAULT 'zettel' CHECK(target_kind IN ('zettel','card')),
                label TEXT NOT NULL DEFAULT '', PRIMARY KEY(source_id, target_id, target_kind)
            );
            CREATE INDEX IF NOT EXISTS idx_zettel_links_target ON zettel_links(target_id, target_kind);
            CREATE VIRTUAL TABLE IF NOT EXISTS zettel_notes_fts USING fts5(
                title, body, excerpt, tags, content='zettel_notes', content_rowid='rowid', tokenize='trigram'
            );
            CREATE TRIGGER IF NOT EXISTS zettel_ai AFTER INSERT ON zettel_notes BEGIN
                INSERT INTO zettel_notes_fts(rowid,title,body,excerpt,tags)
                VALUES(new.rowid,new.title,new.body,new.excerpt,new.tags);
            END;
            CREATE TRIGGER IF NOT EXISTS zettel_ad AFTER DELETE ON zettel_notes BEGIN
                INSERT INTO zettel_notes_fts(zettel_notes_fts,rowid,title,body,excerpt,tags)
                VALUES('delete',old.rowid,old.title,old.body,old.excerpt,old.tags);
            END;
            CREATE TRIGGER IF NOT EXISTS zettel_au AFTER UPDATE ON zettel_notes BEGIN
                INSERT INTO zettel_notes_fts(zettel_notes_fts,rowid,title,body,excerpt,tags)
                VALUES('delete',old.rowid,old.title,old.body,old.excerpt,old.tags);
                INSERT INTO zettel_notes_fts(rowid,title,body,excerpt,tags)
                VALUES(new.rowid,new.title,new.body,new.excerpt,new.tags);
            END;
            CREATE TABLE IF NOT EXISTS zettel_org_sync_state(
                note_id TEXT PRIMARY KEY REFERENCES zettel_notes(id) ON DELETE CASCADE,
                relative_path TEXT NOT NULL UNIQUE, last_synced_db_hash TEXT NOT NULL,
                last_synced_org_hash TEXT NOT NULL, last_synced_org_text TEXT NOT NULL, last_synced_at REAL NOT NULL
            );
            """)
    }

    // cards_fts uses unicode61 for the Study shelf. Notes needs infix matching,
    // so its candidates must use the same tokenizer as zettel_notes_fts.
    func createStudySearchIndex() throws {
        try execute("""
            CREATE INDEX IF NOT EXISTS idx_cards_recency ON cards(updated_at DESC, id);
            CREATE INDEX IF NOT EXISTS idx_zettel_recency ON zettel_notes(updated_at DESC, id);
            CREATE VIRTUAL TABLE IF NOT EXISTS study_notes_fts USING fts5(
                title, highlight_text, notes_text, tags, content='cards', content_rowid='rowid', tokenize='trigram'
            );
            CREATE TRIGGER IF NOT EXISTS study_notes_ai AFTER INSERT ON cards BEGIN
                INSERT INTO study_notes_fts(rowid,title,highlight_text,notes_text,tags)
                VALUES(new.rowid,new.title,new.highlight_text,new.notes_text,new.tags);
            END;
            CREATE TRIGGER IF NOT EXISTS study_notes_ad AFTER DELETE ON cards BEGIN
                INSERT INTO study_notes_fts(study_notes_fts,rowid,title,highlight_text,notes_text,tags)
                VALUES('delete',old.rowid,old.title,old.highlight_text,old.notes_text,old.tags);
            END;
            CREATE TRIGGER IF NOT EXISTS study_notes_au AFTER UPDATE ON cards
            WHEN old.title<>new.title OR old.highlight_text<>new.highlight_text
                OR old.notes_text<>new.notes_text OR old.tags<>new.tags BEGIN
                INSERT INTO study_notes_fts(study_notes_fts,rowid,title,highlight_text,notes_text,tags)
                VALUES('delete',old.rowid,old.title,old.highlight_text,old.notes_text,old.tags);
                INSERT INTO study_notes_fts(rowid,title,highlight_text,notes_text,tags)
                VALUES(new.rowid,new.title,new.highlight_text,new.notes_text,new.tags);
            END;
            INSERT INTO study_notes_fts(study_notes_fts) VALUES('rebuild');
            """)
    }

    func zettelRows<T>(_ sql: String, _ values: [String] = [],
                       decode: (OpaquePointer) throws -> T?) throws -> [T] {
        try withStatement(sql) { statement in
            for (index, value) in values.enumerated() { bind(value, to: Int32(index + 1), in: statement) }
            var rows = [T]()
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    if let row = try decode(statement) { rows.append(row) }
                case SQLITE_DONE: return rows
                default: throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(sqlite3_db_handle(statement))))
                }
            }
        }
    }

    func zettelDelete(_ sql: String, id: UUID) throws {
        try withStatement(sql) { statement in
            bind(id.uuidString, to: 1, in: statement)
            try requireDone(statement)
        }
    }

    func zettelID(_ row: OpaquePointer, _ column: Int32) throws -> UUID {
        guard let id = text(row, column).flatMap(UUID.init(uuidString:)) else { throw DatabaseError.encoding }
        return id
    }

    private func zettelDate(_ row: OpaquePointer, _ column: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(row, column))
    }

    public func saveZettelProject(_ project: ZettelProject) throws {
        try writeZettelProject(project)
        NotificationCenter.default.post(name: .zettelDidChange, object: self)
    }

    func writeZettelProject(_ project: ZettelProject) throws {
        try withStatement("""
            INSERT INTO zettel_projects(id,name,created_at,updated_at,outline) VALUES(?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET name=excluded.name,updated_at=excluded.updated_at,outline=excluded.outline
            """) { statement in
            bind(project.id.uuidString, to: 1, in: statement)
            bind(project.name, to: 2, in: statement)
            bind(project.createdAt.timeIntervalSince1970, to: 3, in: statement)
            bind(project.updatedAt.timeIntervalSince1970, to: 4, in: statement)
            if let outline = project.outline {
                bind(String(decoding: try JSONEncoder().encode(outline), as: UTF8.self), to: 5, in: statement)
            }
            try requireDone(statement)
        }
    }

    private func decodeProject(_ row: OpaquePointer) throws -> ZettelProject {
        var project = try ZettelProject(id: zettelID(row, 0), name: text(row, 1) ?? "",
                                        createdAt: zettelDate(row, 2), updatedAt: zettelDate(row, 3))
        if let json = text(row, 4) {
            project.outline = try JSONDecoder().decode(ZettelProject.Outline.self, from: Data(json.utf8))
        }
        return project
    }

    public func getZettelProject(id: UUID) throws -> ZettelProject? {
        try zettelRows("SELECT * FROM zettel_projects WHERE id=?", [id.uuidString], decode: decodeProject).first
    }

    public func zettelProjects() throws -> [ZettelProject] {
        try zettelRows("SELECT * FROM zettel_projects ORDER BY name COLLATE NOCASE", decode: decodeProject)
    }

    // Keep list badges and exports consistent, even if a source was deleted.
    private static let outlineMembers = """
        SELECT project_id AS owner, id AS member FROM zettel_notes WHERE project_id IS NOT NULL
        UNION SELECT n.project_id,l.target_id FROM zettel_notes n JOIN zettel_links l ON l.source_id=n.id
            WHERE n.project_id IS NOT NULL AND l.target_kind='zettel'
        UNION SELECT p.id,j.value FROM zettel_projects p,json_each(p.outline,'$.order') j
        EXCEPT SELECT p.id,j.value FROM zettel_projects p,json_each(p.outline,'$.omitted') j
        """

    func outlineNotes(_ project: ZettelProject) throws -> [ZettelNote] {
        let items = try notes(where: "id IN (SELECT member FROM (\(Self.outlineMembers)) WHERE owner=?)",
                              [project.id.uuidString])
        var rank = [UUID: Int]()
        for (index, id) in (project.outline?.order ?? []).enumerated() { rank[id] = index }
        return items.sorted {
            let a = rank[$0.id, default: .max], b = rank[$1.id, default: .max]
            if a != b { return a < b }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    public func zettelProjectCounts(tag: String? = nil) throws -> [UUID: Int] {
        let condition = tag == nil ? "" : "AND id IN (SELECT owner FROM (\(Self.tagRows("zettel_notes"))) WHERE tag=? COLLATE NOCASE)"
        let rows: [(UUID, Int)] = try zettelRows("""
            SELECT owner, count(*) FROM (\(Self.outlineMembers)) JOIN zettel_notes ON member=id
            WHERE 1 \(condition) GROUP BY owner
            """, tag.map { [$0] } ?? []) { row in
            try (zettelID(row, 0), Int(sqlite3_column_int64(row, 1)))
        }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    public func deleteZettelProject(id: UUID) throws {
        try zettelDelete("DELETE FROM zettel_projects WHERE id=?", id: id)
        NotificationCenter.default.post(name: .zettelDidChange, object: self)
    }

    public func saveZettelNote(_ note: ZettelNote, validate: Bool = true) throws {
        try saveZettelNote(note, validate: validate, alongside: {})
    }

    // Keep related Study writes under the same BEGIN IMMEDIATE as the note and its links.
    func saveZettelNote(_ note: ZettelNote, validate: Bool, expected: ZettelNote? = nil, alongside: () throws -> Void) throws {
        try transaction(immediate: true) {
            // The editor can hold an unsaved draft while the CLI or cloud commits
            // another version. Recheck inside the same transaction as the write.
            if let expected {
                guard let current = try getZettelNote(id: note.id),
                      try ZettelOrgCodec.dbHash(current) == ZettelOrgCodec.dbHash(expected) else {
                    throw ZettelValidationError(message: "This note changed elsewhere. Copy your draft, then reopen the note to merge your changes.")
                }
            }
            try writeZettelNote(note, validate: validate, alongside: alongside)
        }
        NotificationCenter.default.post(name: .zettelDidChange, object: self)
    }

    // The caller owns the transaction, including during a multi-note cloud merge.
    func writeZettelNote(_ note: ZettelNote, validate: Bool, alongside: () throws -> Void = {}) throws {
        if validate, let message = note.validationError { throw ZettelValidationError(message: message) }
        let tags = String(decoding: try JSONEncoder().encode(note.tags), as: UTF8.self)
        let links = ZettelLinkSyntax.links(in: note)
        try withStatement("""
            INSERT INTO zettel_notes(id,kind,title,body,tags,citation_key,page_or_location,excerpt,
                project_id,source_card_id,source_book_md5,extra_org_metadata,created_at,updated_at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,title=excluded.title,body=excluded.body,
                tags=excluded.tags,citation_key=excluded.citation_key,page_or_location=excluded.page_or_location,
                excerpt=excluded.excerpt,project_id=excluded.project_id,source_card_id=excluded.source_card_id,
                source_book_md5=excluded.source_book_md5,extra_org_metadata=excluded.extra_org_metadata,
                updated_at=excluded.updated_at
            """) { statement in
            let fields: [String?] = [note.id.uuidString, note.kind.rawValue, note.title, note.body, tags,
                note.citationKey, note.pageOrLocation, note.excerpt, note.projectId?.uuidString,
                note.sourceCardId?.uuidString, note.sourceBookMD5, note.extraOrgMetadata]
            for (index, value) in fields.enumerated() { bind(value, to: Int32(index + 1), in: statement) }
            bind(note.createdAt.timeIntervalSince1970, to: 13, in: statement)
            bind(note.updatedAt.timeIntervalSince1970, to: 14, in: statement)
            try requireDone(statement)
        }
        try zettelDelete("DELETE FROM zettel_links WHERE source_id=?", id: note.id)
        if !note.canReview { try removeZettelReview(note.id) }
        try alongside()
        // Resolve target visibility on read, so import order and later conversions don't lose edges.
        guard !links.isEmpty else { return }
        // Org IDs share a namespace with Study. An explicit and an Org link
        // to the same card must collapse to one edge, keeping the first label.
        try withStatement("""
            INSERT INTO zettel_links(source_id,target_id,target_kind,label)
            VALUES(?1,?2,CASE WHEN EXISTS(SELECT 1 FROM zettel_notes WHERE id=?2) THEN 'zettel'
                              WHEN EXISTS(SELECT 1 FROM cards WHERE id=?2) THEN 'card'
                              ELSE ?3 END,?4)
            ON CONFLICT(source_id,target_id,target_kind) DO NOTHING
            """) { statement in
            bind(note.id.uuidString, to: 1, in: statement)
            for link in links {
                bind(link.targetId.uuidString, to: 2, in: statement)
                bind(link.targetKind.rawValue, to: 3, in: statement)
                bind(link.label, to: 4, in: statement)
                try requireDone(statement)
                sqlite3_reset(statement)
            }
        }
    }

    /// Resolve earlier references after a batch. OR REPLACE coalesces
    /// previously distinct Org and app URLs with the same destination.
    @discardableResult
    public func reconcileZettelLinkTargets() throws -> Int {
        try withStatement("""
            UPDATE OR REPLACE zettel_links SET target_kind=CASE target_kind
                WHEN 'card' THEN 'zettel' ELSE 'card' END
            WHERE (target_kind='card' AND EXISTS(SELECT 1 FROM zettel_notes WHERE id=target_id))
               OR (target_kind='zettel' AND NOT EXISTS(SELECT 1 FROM zettel_notes WHERE id=target_id)
                   AND EXISTS(SELECT 1 FROM cards WHERE id=target_id))
            """) { statement in
            try requireDone(statement)
            return Int(sqlite3_changes(sqlite3_db_handle(statement)))
        }
    }

    public func deleteZettelNote(id: UUID) throws {
        try zettelDelete("DELETE FROM zettel_notes WHERE id=?", id: id)
        NotificationCenter.default.post(name: .zettelDidChange, object: self)
    }

    private func notes(where predicate: String, _ values: [String] = []) throws -> [ZettelNote] {
        let decoder = JSONDecoder()
        return try zettelRows("""
            SELECT id,kind,title,body,tags,citation_key,page_or_location,excerpt,project_id,source_card_id,
                   source_book_md5,extra_org_metadata,created_at,updated_at
            FROM zettel_notes WHERE \(predicate) ORDER BY updated_at DESC, id
            """, values) { row in
            guard let kind = text(row, 1).flatMap(ZettelNoteKind.init(rawValue:)),
                  let tags = text(row, 4) else { throw DatabaseError.encoding }
            return try ZettelNote(id: zettelID(row, 0), kind: kind, title: text(row, 2) ?? "", body: text(row, 3) ?? "",
                tags: decoder.decode([String].self, from: Data(tags.utf8)), citationKey: text(row, 5),
                pageOrLocation: text(row, 6), excerpt: text(row, 7) ?? "",
                projectId: text(row, 8).flatMap(UUID.init(uuidString:)),
                sourceCardId: text(row, 9).flatMap(UUID.init(uuidString:)),
                sourceBookMD5: text(row, 10), extraOrgMetadata: text(row, 11),
                createdAt: zettelDate(row, 12), updatedAt: zettelDate(row, 13))
        }
    }

    public func getZettelNote(id: UUID) throws -> ZettelNote? {
        try notes(where: "id=?", [id.uuidString]).first
    }

    func allZettelNotes() throws -> [ZettelNote] { try notes(where: "1") }

    public func zettelNotes(kind: ZettelNoteKind) throws -> [ZettelNote] {
        try notes(where: "kind=?", [kind.rawValue])
    }

    public func zettelNotes(citationKey: String) throws -> [ZettelNote] {
        try notes(where: "citation_key=?", [citationKey])
    }

    public func zettelNotesLinkedToCard(cardId: UUID) throws -> [ZettelNote] {
        try notes(where: """
            kind<>'fleeting' AND (source_card_id=?1 OR id IN (
                SELECT source_id FROM zettel_links WHERE target_id=?1 AND target_kind='card'
            ))
            """, [cardId.uuidString])
    }

    public func zettelNotes(projectId: UUID) throws -> [ZettelNote] {
        try notes(where: "project_id=?", [projectId.uuidString])
    }

    public func permanentAndLiteratureZettelNotes(includeLiterature: Bool = true) throws -> [ZettelNote] {
        try notes(where: includeLiterature ? "kind IN ('permanent','literature')" : "kind='permanent'")
    }

    public func linkableZettelNotes(for note: ZettelNote, projectId: UUID? = nil) throws -> [ZettelNote] {
        if note.kind == .project, let project = note.projectId ?? projectId {
            return try notes(where: "id<>? AND (kind IN ('permanent','literature') OR (kind='project' AND project_id=?))",
                             [note.id.uuidString, project.uuidString])
        }
        return try notes(where: "id<>? AND kind IN ('permanent','literature')", [note.id.uuidString])
    }

    public func searchZettelNotes(query: String, scope: ZettelSearchScope = .all) throws -> [ZettelNote] {
        let matcher = ZettelSearchMatcher(query: query)
        var predicate = "kind<>'fleeting'"
        var values = [String]()
        switch scope {
        case .all: break
        case .allIncludingFleeting: predicate = "1"
        case .kind(let kind):
            predicate += " AND kind=?"
            values.append(kind.rawValue)
        case .permanent(let literature):
            predicate += literature ? " AND kind IN ('permanent','literature')" : " AND kind='permanent'"
        case .project(let id):
            predicate += " AND kind='project' AND project_id=?"
            values.append(id.uuidString)
        }
        if let fts = matcher.ftsQuery {
            predicate += " AND rowid IN (SELECT rowid FROM zettel_notes_fts WHERE zettel_notes_fts MATCH ?)"
            values.append(fts)
        }
        return try notes(where: predicate, values).filter(matcher.matches)
    }

    public func searchAllZettelNotes(query: String) throws -> [ZettelNote] {
        try searchZettelNotes(query: query, scope: .allIncludingFleeting)
    }

    private func zettelLinks(where predicate: String, id: UUID) throws -> [ZettelLink] {
        try zettelRows("""
            SELECT l.source_id,l.target_id,l.target_kind,l.label FROM zettel_links l
            JOIN zettel_notes s ON s.id=l.source_id
            LEFT JOIN zettel_notes t ON l.target_kind='zettel' AND t.id=l.target_id
            WHERE \(predicate) AND (l.target_kind='card' OR t.kind IN ('permanent','literature')
                OR (t.kind='project' AND s.kind='project' AND s.project_id=t.project_id))
            ORDER BY s.updated_at DESC,l.rowid
            """, [id.uuidString]) { row in
            guard let kind = text(row, 2).flatMap(ZettelLinkTargetKind.init(rawValue:)) else { throw DatabaseError.encoding }
            return try ZettelLink(sourceId: zettelID(row, 0), targetId: zettelID(row, 1), targetKind: kind,
                                  label: text(row, 3) ?? "")
        }
    }

    public func forwardLinks(forZettelId id: UUID) throws -> [ZettelLink] {
        try zettelLinks(where: "l.source_id=?", id: id)
    }

    public func backlinks(forZettelId id: UUID) throws -> [ZettelLink] {
        let notes = try zettelLinks(where: "l.target_id=? AND l.target_kind='zettel' AND s.kind<>'fleeting'", id: id)
        guard let kind = try getZettelNote(id: id)?.kind, kind == .permanent || kind == .literature else { return notes }
        return try notes + studyLinks(to: [id])
    }

    public func backlinks(forCardId id: UUID) throws -> [ZettelLink] {
        try zettelRows("""
            SELECT n.id,l.label FROM zettel_notes n LEFT JOIN zettel_links l
              ON l.source_id=n.id AND l.target_kind='card' AND l.target_id=?1
            WHERE n.kind<>'fleeting' AND (n.source_card_id=?1 OR n.id IN (
                SELECT source_id FROM zettel_links WHERE target_id=?1 AND target_kind='card'
            ))
            ORDER BY n.updated_at DESC,n.id
            """, [id.uuidString]) { row in
            try ZettelLink(sourceId: zettelID(row, 0), targetId: id, targetKind: .card, label: text(row, 1) ?? "")
        }
    }

    public func fleetingMindMapExcerpts() throws -> [FleetingExcerptItem] {
        try fleetingMindMapExcerpts(offset: 0, limit: -1).items
    }

    func fleetingMindMapExcerpts(offset: Int, limit: Int) throws -> (items: [FleetingExcerptItem], next: Int?) {
        let page = try notesPage(.excerpts, offset: offset, limit: limit)
        return (page.items.compactMap(\.study), page.next)
    }

    public func studyLiteratureCards(offset: Int, limit: Int, query: String = "") throws
        -> (items: [FleetingExcerptItem], next: Int?) {
        try withReadSnapshot(cancellable: true) { reader in
            let page = try reader.notesPage(.titled, offset: offset, limit: limit, query: query)
            return (page.items.compactMap(\.study), page.next)
        }
    }

    // The nonempty predicate matches the two partial covering indexes. Count
    // a repeated tag once per owner, keeping the two source namespaces distinct.
    private static func tagRows(_ table: String) -> String {
        """
        SELECT n.id AS owner,trim(ltrim(trim(j.value),'#')) AS tag
        FROM \(table) n CROSS JOIN json_each(n.tags) j
        WHERE n.tags<>'[]' AND j.type='text'
        """
    }

    func vaultTags() throws -> [VaultTag] {
        try zettelRows("""
            SELECT min(tag), count(*) AS uses FROM (
                SELECT DISTINCT owner,tag COLLATE NOCASE AS tag FROM (\(Self.tagRows("cards")))
                UNION ALL
                SELECT DISTINCT owner,tag COLLATE NOCASE AS tag FROM (\(Self.tagRows("zettel_notes")))
            ) WHERE tag<>'' GROUP BY tag COLLATE NOCASE ORDER BY uses DESC,tag COLLATE NOCASE
            """) { row in
            try Task.checkCancellation()
            return VaultTag(name: text(row, 0) ?? "", count: Int(sqlite3_column_int64(row, 1)))
        }
    }

    enum NotesList: Equatable, Sendable {
        case excerpts, titled, literature, all, zettels, quick, permanent(Bool), project(UUID)
    }

    // One cursor across both sources. Page narrow keys before decoding map
    // payloads, advancing past rejected regex candidates and synthetic roots too.
    func notesPage(_ scope: NotesList, offset: Int, limit: Int, query: String = "",
                   tag: String? = nil, sort: NotesSort = .updated, literal: Bool = false) throws
        -> (items: [ZettelListItem], next: Int?) {
        guard limit != 0 else { return ([], nil) }
        let whitespace = "\t\n\u{b}\u{c}\r \u{85}\u{a0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200a}\u{200b}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}"
        let matcher = ZettelSearchMatcher(query: query, literal: literal)
        let study = [.all, .literature, .titled, .excerpts].contains(scope)
        var values = study ? [whitespace] : []
        func parameter(_ value: String) -> String {
            values.append(value)
            return "?\(values.count)"
        }
        func filter(_ table: String, fts: String) -> String {
            var sql = ""
            if let tag {
                sql += " AND id IN (SELECT owner FROM (\(Self.tagRows(table))) WHERE tag=\(parameter(tag)) COLLATE NOCASE)"
            }
            if let match = matcher.ftsQuery {
                sql += " AND \(table).rowid IN (SELECT rowid FROM \(fts) WHERE \(fts) MATCH \(parameter(match)))"
            }
            return sql
        }
        let titled = """
            trim(title,?1)<>'' AND NOT EXISTS (
                SELECT 1 FROM zettel_notes n WHERE n.source_card_id=cards.id AND n.kind='literature')
            """
        let excerpt = """
            trim(title,?1)='' AND (trim(highlight_text,?1)<>'' OR excerpt_segments<>'[]'
                OR highlight_pic_hash<>'' OR media_type IN ('audio','video') OR video_start_time IS NOT NULL)
            """
        var prefix = "", join = "", extra = ""
        let order: String
        switch sort {
        case .updated: order = "updated_at DESC"
        case .created:
            extra = ",created_at"
            order = "created_at DESC"
        case .title:
            extra = ",title AS sort_title"
            order = "sort_title COLLATE NOCASE"
        case .linked:
            // Aggregate the same directed edges as the graph, including Study
            // comments and implicit source links. Join only the sparse degrees.
            let visible: [UUID] = try zettelRows("SELECT id FROM zettel_notes WHERE kind IN ('permanent','literature')") {
                try zettelID($0, 0)
            }
            var degrees = [String: Int]()
            for edge in try graphEdges(visible: Set(visible)) {
                try Task.checkCancellation()
                degrees[edge.source.uuidString, default: 0] += 1
                degrees[edge.target.uuidString, default: 0] += 1
            }
            // Project and fleeting notes are outside the permanent graph.
            let extraLinks = try zettelRows("""
                SELECT l.source_id, l.target_id FROM zettel_links l
                JOIN zettel_notes s ON s.id=l.source_id
                WHERE s.kind IN ('project','fleeting') AND
                    (EXISTS (SELECT 1 FROM zettel_notes t WHERE t.id=l.target_id)
                     OR EXISTS (SELECT 1 FROM cards c WHERE c.id=l.target_id))
                """) { (text($0, 0) ?? "", text($0, 1) ?? "") }
            for (source, target) in extraLinks {
                degrees[source, default: 0] += 1
                degrees[target, default: 0] += 1
            }
            let json = String(decoding: try JSONEncoder().encode(degrees), as: UTF8.self)
            prefix = "WITH counts AS MATERIALIZED (SELECT key AS owner,value AS degree FROM json_each(\(parameter(json)))) "
            join = " LEFT JOIN counts ON owner=id"
            extra = ",coalesce(degree,0) AS links"
            order = "links DESC,updated_at DESC"
        }
        var sources = [String]()
        if study {
            let predicate = scope == .all ? "(\(titled)) OR (\(excerpt))" : scope == .excerpts ? excerpt : titled
            let text = query.isEmpty ? "" : ",title,notes_text,highlight_text,tags"
            sources.append("""
                SELECT id,1 AS study,updated_at\(text)\(extra) FROM cards\(join)
                WHERE cards.topic_id \(try activeTopicSQL) AND (\(predicate))\(filter("cards", fts: "study_notes_fts"))
                """)
        }
        let predicate: String? = switch scope {
        case .titled, .excerpts: nil
        case .literature: "kind='literature'"
        case .quick: "kind='fleeting'"
        case .permanent(let include): include ? "kind IN ('permanent','literature')" : "kind='permanent'"
        case .project(let id): "project_id=" + parameter(id.uuidString)
        case .all, .zettels: "1"
        }
        if let predicate {
            let text = query.isEmpty ? "" : ",title,body,excerpt,tags"
            sources.append("""
                SELECT id,0 AS study,updated_at\(text)\(extra) FROM zettel_notes\(join)
                WHERE \(predicate)\(filter("zettel_notes", fts: "zettel_notes_fts"))
                """)
        }
        // A constant discriminator forces an extra sort on single-table pages.
        let tieBreak = sources.count > 1 ? ",id,study" : ",id"
        let sql = prefix + sources.joined(separator: " UNION ALL ") + " ORDER BY \(order)\(tieBreak) LIMIT -1 OFFSET ?"
        return try withStatement(sql) { row in
            for (index, value) in values.enumerated() { bind(value, to: Int32(index + 1), in: row) }
            bind(max(0, offset), to: Int32(values.count + 1), in: row)
            return try readNotesPage(row, offset: max(0, offset), limit: limit, matcher: query.isEmpty ? nil : matcher)
        }
    }

    private func readNotesPage(_ row: OpaquePointer, offset: Int, limit: Int, matcher: ZettelSearchMatcher?) throws
        -> (items: [ZettelListItem], next: Int?) {
        let decoder = JSONDecoder()
        var items = [ZettelListItem]()
        var cursor = max(0, offset)
        var roots = [UUID: Set<UUID>]()
        while true {
            try Task.checkCancellation()
            // Regex-only misses must not decode thousands of card geometries.
            let batchSize = limit < 0 ? 128 : min(128, limit - items.count)
            var keys = [(id: UUID, study: Bool)]()
            var exhausted = false
            while keys.count < batchSize {
                try Task.checkCancellation()
                let result = sqlite3_step(row)
                if result == SQLITE_DONE { exhausted = true; break }
                guard result == SQLITE_ROW else {
                    throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(sqlite3_db_handle(row))))
                }
                cursor += 1
                if let matcher {
                    let json = text(row, 6) ?? "[]"
                    let tags = json == "[]" ? "" : try decoder.decode([String].self, from: Data(json.utf8)).joined(separator: " ")
                    let fields = [text(row, 3) ?? "", text(row, 4) ?? "", text(row, 5) ?? "", tags]
                    guard matcher.matches(fields.joined(separator: "\n")) else { continue }
                }
                keys.append(try (zettelID(row, 0), sqlite3_column_int(row, 1) != 0))
            }
            let noteIDs = keys.filter { !$0.study }.map { $0.id.uuidString }
            let cardIDs = keys.filter(\.study).map { $0.id.uuidString }
            var notesByID = [UUID: ZettelNote]()
            var cardsByID = [UUID: FleetingExcerptItem]()
            if !noteIDs.isEmpty {
                let params = Array(repeating: "?", count: noteIDs.count).joined(separator: ",")
                for note in try notes(where: "id IN (\(params))", noteIDs) {
                    notesByID[note.id] = note
                }
            }
            if !cardIDs.isEmpty {
                for item in try studyItems(ids: cardIDs) {
                    try Task.checkCancellation()
                    let card = item.card
                    guard !MindMapLayers.isAnchor(card), item.note.kind != .fleeting || card.isFleetingExcerpt else { continue }
                    if card.groupNoteId == nil, card.mapOrder == nil, card.startPage == nil,
                       card.highlightPicHash == nil, card.highlightRects.isEmpty,
                       card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       card.notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if roots[card.topicId] == nil { roots[card.topicId] = try documentRoots(topic: card.topicId) }
                        if roots[card.topicId]?.contains(card.id) == true { continue }
                    }
                    cardsByID[card.id] = item
                }
            }
            for key in keys {
                if key.study, let item = cardsByID[key.id] { items.append(.study(item)) }
                if !key.study, let note = notesByID[key.id] { items.append(.note(note)) }
            }
            if exhausted { return (items, nil) }
            if items.count == limit {
                switch sqlite3_step(row) {
                case SQLITE_DONE: return (items, nil)
                case SQLITE_ROW: return (items, cursor)
                default: throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(sqlite3_db_handle(row))))
                }
            }
        }
    }

    func studyItems(ids: [String]) throws -> [FleetingExcerptItem] {
        let params = Array(repeating: "?", count: ids.count).joined(separator: ",")
        return try zettelRows("""
            SELECT c.*,t.title,d.title,coalesce(
                (SELECT min(citation_key) FROM reference_study_links WHERE topic_id=c.topic_id AND book_md5=c.book_md5),
                (SELECT min(citation_key) FROM reference_study_links WHERE topic_id=c.topic_id AND book_md5 IS NULL))
            FROM cards c JOIN topics t ON t.id=c.topic_id
            LEFT JOIN documents d ON d.md5=c.book_md5 WHERE c.id IN (\(params))
            """, ids) { row in
            guard let card = try decodeCard(row) else { return nil }
            let start = sqlite3_column_count(row) - 3
            return FleetingExcerptItem(card: card, topicTitle: text(row, start) ?? "",
                                       documentTitle: text(row, start + 1), citationKey: text(row, start + 2))
        }
    }

    // Only topology and root eligibility matter here. Never load an entire
    // notebook's images, rich comments or passage geometry to display one row.
    private func documentRoots(topic: UUID) throws -> Set<UUID> {
        let cards: [NoteCard] = try zettelRows("""
            SELECT id,book_md5,group_note_id,mind_x,mind_y,mind_links,map_order,start_page,highlight_pic_hash,
                   highlight_rects='[]',trim(highlight_text)='',trim(notes_text)='',title LIKE 'Child Map %'
            FROM cards WHERE topic_id=?
            """, [topic.uuidString]) { row in
            try Task.checkCancellation()
            let links = (try? JSONDecoder().decode([UUID].self, from: Data((text(row, 5) ?? "[]").utf8))) ?? []
            var card = try NoteCard(id: zettelID(row, 0), topicId: topic, bookMD5: text(row, 1),
                title: int(row, 12) == 1 ? "Child Map " : "",
                highlightText: int(row, 10) == 1 ? "" : "x", notesText: int(row, 11) == 1 ? "" : "x",
                groupNoteId: text(row, 2).flatMap(UUID.init(uuidString:)),
                mindPos: CGPoint(x: double(row, 3) ?? 0, y: double(row, 4) ?? 0),
                mindLinks: links, startPage: int(row, 7), highlightPicHash: text(row, 8))
            card.mapOrder = int(row, 9) == 1 ? int(row, 6) : 0
            return card
        }
        return Set(cards.map(\.id)).subtracting(NoteCard.filterMarginNoteDocumentRootCard(from: cards).map(\.id))
    }

    public func zettelGraphData() throws -> ZettelGraphData {
        try transaction { try zettelGraphDataInSnapshot() }
    }

    func zettelGraphDataInSnapshot() throws -> ZettelGraphData {
        var nodes: [ZettelGraphNode] = try zettelRows("""
            SELECT n.id,n.title,n.kind,n.citation_key,d.title FROM zettel_notes n
            LEFT JOIN documents d ON d.md5=n.source_book_md5
            WHERE n.kind IN ('permanent','literature') ORDER BY n.id
            """) { row in
            guard let kind = text(row, 2).flatMap(ZettelGraphKind.init(rawValue:)) else { throw DatabaseError.encoding }
            return try ZettelGraphNode(id: zettelID(row, 0), label: text(row, 1) ?? "", kind: kind,
                                       group: kind == .permanent ? 1 : 2, citationKey: text(row, 3), source: text(row, 4))
        }
        let visible = Set(nodes.map(\.id))
        let links = try graphEdges(visible: visible)
        let cards = Set(links.flatMap { [$0.source, $0.target] }).subtracting(visible)
        let ids = cards.map(\.uuidString).sorted()
        for start in stride(from: 0, to: ids.count, by: 500) {
            nodes += try studyGraphNodes(ids: Array(ids[start...].prefix(500)))
        }
        return ZettelGraphData(nodes: nodes, links: links)
    }

    private func graphEdges(visible: Set<UUID>) throws -> [ZettelGraphEdge] {
        var links: [ZettelGraphEdge] = try zettelRows("""
            SELECT l.source_id,l.target_id FROM zettel_links l
            JOIN zettel_notes s ON s.id=l.source_id
            WHERE s.kind IN ('permanent','literature') AND (
                (l.target_kind='zettel' AND EXISTS (
                    SELECT 1 FROM zettel_notes t WHERE t.id=l.target_id AND t.kind IN ('permanent','literature')))
                OR (l.target_kind='card' AND EXISTS (SELECT 1 FROM cards WHERE id=l.target_id)))
            UNION
            SELECT n.id,c.id FROM zettel_notes n JOIN cards c ON c.id=n.source_card_id
            WHERE n.kind IN ('permanent','literature') AND n.id<>c.id
            ORDER BY 1,2
            """) { row in
            try ZettelGraphEdge(source: zettelID(row, 0), target: zettelID(row, 1))
        }
        for link in try studyLinks(to: visible) {
            links.append(.init(source: link.sourceId, target: link.targetId))
        }
        return links
    }

    private func studyLinks(to visible: Set<UUID>) throws -> [ZettelLink] {
        guard !visible.isEmpty else { return [] }
        // Study comments have no zettel_links source row. Use the trigram
        // index to avoid loading every card and its geometry on graph open.
        let pattern: String
        if visible.count == 1, let id = visible.first { pattern = "\"\(id)\"" }
        else { pattern = "(\"[[id:\" OR \"margin-graph://zettel/\")" }
        let comments: [(UUID, String, String)] = try zettelRows("""
            SELECT id,notes_text,highlight_text FROM cards WHERE rowid IN (
                SELECT rowid FROM study_notes_fts
                WHERE study_notes_fts MATCH ?
            ) ORDER BY id
            """, ["{notes_text highlight_text} : " + pattern]) { row in
            try (zettelID(row, 0), text(row, 1) ?? "", text(row, 2) ?? "")
        }
        var result = [ZettelLink]()
        for (source, body, excerpt) in comments {
            try Task.checkCancellation()
            let note = ZettelNote(id: source, kind: .literature, body: body, excerpt: excerpt)
            for link in ZettelLinkSyntax.links(in: note) where link.targetKind == .zettel && visible.contains(link.targetId) {
                result.append(link)
            }
        }
        return result
    }

    func studyGraphNodes(ids: [String]) throws -> [ZettelGraphNode] {
        let params = Array(repeating: "?", count: ids.count).joined(separator: ",")
        return try zettelRows("""
            SELECT c.id,c.title,c.highlight_text,c.notes_text,coalesce(
                (SELECT min(citation_key) FROM reference_study_links WHERE topic_id=c.topic_id AND book_md5=c.book_md5),
                (SELECT min(citation_key) FROM reference_study_links WHERE topic_id=c.topic_id AND book_md5 IS NULL)),
                coalesce(nullif(d.title,''),t.title)
            FROM cards c LEFT JOIN topics t ON t.id=c.topic_id
            LEFT JOIN documents d ON d.md5=c.book_md5 WHERE c.id IN (\(params)) ORDER BY c.id
            """, ids) { row in
            let preview = (1...3).lazy.compactMap { self.text(row, Int32($0))?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Study Card"
            let label = NoteTextLinks.displayText(preview).prefix(512).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return try ZettelGraphNode(id: zettelID(row, 0), label: label, kind: .study,
                                       group: 2, citationKey: text(row, 4), source: text(row, 5))
        }
    }

    private func decodeOrgState(_ row: OpaquePointer) throws -> ZettelOrgSyncState {
        try ZettelOrgSyncState(noteId: zettelID(row, 0), relativePath: text(row, 1) ?? "",
            lastSyncedDBHash: text(row, 2) ?? "", lastSyncedOrgHash: text(row, 3) ?? "",
            lastSyncedOrgText: text(row, 4) ?? "", lastSyncedAt: zettelDate(row, 5))
    }

    public func zettelOrgSyncState(noteId: UUID) throws -> ZettelOrgSyncState? {
        try zettelRows("SELECT * FROM zettel_org_sync_state WHERE note_id=?", [noteId.uuidString], decode: decodeOrgState).first
    }

    public func allZettelOrgSyncStates() throws -> [ZettelOrgSyncState] {
        try zettelRows("SELECT * FROM zettel_org_sync_state ORDER BY relative_path", decode: decodeOrgState)
    }

    public func saveZettelOrgSyncState(_ state: ZettelOrgSyncState) throws {
        try withStatement("""
            INSERT INTO zettel_org_sync_state(note_id,relative_path,last_synced_db_hash,last_synced_org_hash,
                last_synced_org_text,last_synced_at) VALUES(?,?,?,?,?,?)
            ON CONFLICT(note_id) DO UPDATE SET relative_path=excluded.relative_path,
                last_synced_db_hash=excluded.last_synced_db_hash,last_synced_org_hash=excluded.last_synced_org_hash,
                last_synced_org_text=excluded.last_synced_org_text,last_synced_at=excluded.last_synced_at
            """) { statement in
            bind(state.noteId.uuidString, to: 1, in: statement)
            bind(state.relativePath, to: 2, in: statement)
            bind(state.lastSyncedDBHash, to: 3, in: statement)
            bind(state.lastSyncedOrgHash, to: 4, in: statement)
            bind(state.lastSyncedOrgText, to: 5, in: statement)
            bind(state.lastSyncedAt.timeIntervalSince1970, to: 6, in: statement)
            try requireDone(statement)
        }
    }

    public func deleteZettelOrgSyncState(noteId: UUID) throws {
        try zettelDelete("DELETE FROM zettel_org_sync_state WHERE note_id=?", id: noteId)
    }

    // The v19 FK cascades on note and project deletion, including cloud deletes.
    // Keep a local baseline until the mirror has acknowledged that deletion.
    func prepareOrgMirror(identity: String) throws {
        try transaction(immediate: true) {
            try execute("""
                CREATE TABLE IF NOT EXISTS zettel_org_mirror(identity TEXT PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS zettel_org_deleted(
                    note_id TEXT PRIMARY KEY, relative_path TEXT NOT NULL, last_synced_db_hash TEXT NOT NULL,
                    last_synced_org_hash TEXT NOT NULL, last_synced_org_text TEXT NOT NULL, last_synced_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS zettel_org_deleted_path ON zettel_org_deleted(relative_path);
                CREATE TRIGGER IF NOT EXISTS zettel_org_before_delete BEFORE DELETE ON zettel_notes BEGIN
                    INSERT OR REPLACE INTO zettel_org_deleted SELECT * FROM zettel_org_sync_state WHERE note_id=old.id;
                END;
                """)
            let prior = try zettelRows("SELECT identity FROM zettel_org_mirror") { text($0, 0) }.first
            guard prior != identity else { return }
            if prior != nil {
                // A new or replaced directory is not evidence of file deletions.
                try execute("DELETE FROM zettel_org_sync_state; DELETE FROM zettel_org_deleted; DELETE FROM zettel_org_mirror;")
            }
            try withStatement("INSERT INTO zettel_org_mirror VALUES(?)") { statement in
                bind(identity, to: 1, in: statement)
                try requireDone(statement)
            }
        }
    }

    func orgDeletion(id: UUID) throws -> ZettelOrgSyncState? {
        try zettelRows("SELECT * FROM zettel_org_deleted WHERE note_id=?", [id.uuidString], decode: decodeOrgState).first
    }

    func orgMirrorIDs() throws -> [UUID] {
        try zettelRows("SELECT id FROM zettel_notes UNION SELECT note_id FROM zettel_org_deleted") { try zettelID($0, 0) }
    }

    func orgPathOwner(_ path: String) throws -> UUID? {
        try zettelRows("""
            SELECT note_id FROM zettel_org_sync_state WHERE relative_path=?1
            UNION SELECT note_id FROM zettel_org_deleted WHERE relative_path=?1
            """, [path]) { try zettelID($0, 0) }.first
    }

    func clearOrgDeletion(id: UUID) throws {
        try zettelDelete("DELETE FROM zettel_org_deleted WHERE note_id=?", id: id)
    }
}

extension Database {
    // Resolve each distinct target once per snapshot. The editor, inspector
    // and list use different fallbacks for notes without a title.
    func linkLabels(_ targets: Set<UUID>, format: (String, String) -> String) throws
        -> [UUID: (title: String, icon: String)] {
        var labels = [UUID: (title: String, icon: String)]()
        let ids = Array(targets)
        for start in stride(from: 0, to: ids.count, by: 500) {
            try Task.checkCancellation()
            let batch = ids[start...].prefix(500)
            let params = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let rows = try zettelRows("""
                SELECT id,kind,title,CASE WHEN title='' THEN body END FROM zettel_notes WHERE id IN (\(params))
                """, batch.map(\.uuidString)) { row in
                guard let kind = text(row, 1).flatMap(ZettelNoteKind.init(rawValue:)) else { throw DatabaseError.encoding }
                return try (zettelID(row, 0), kind, format(text(row, 2) ?? "", text(row, 3) ?? ""))
            }
            for (id, kind, title) in rows { labels[id] = (title, kind.symbol) }
            let missing = batch.filter { labels[$0] == nil }.map(\.uuidString)
            if !missing.isEmpty {
                for node in try studyGraphNodes(ids: missing) { labels[node.id] = (node.label, "arrow.triangle.branch") }
            }
        }
        return labels
    }

    // Run inside the list's cancellable read snapshot. Only cache rows with markup.
    func rowPreviews(_ items: [ZettelListItem]) throws -> [String: ZettelRowPreview] {
        var targets = Set<UUID>()
        var linked = [ZettelListItem]()
        for item in items {
            try Task.checkCancellation()
            var hasMarkup = false
            for text in [item.note.title, ZettelRowPreview.source(item)] where text.contains("[[") || text.contains("://") {
                hasMarkup = true
                for ref in ZettelLinkSyntax.references(in: text) where ref.label.trimmingCharacters(in: .whitespaces).isEmpty {
                    if let id = ref.targetId { targets.insert(id) }
                }
            }
            if hasMarkup { linked.append(item) }
        }
        let labels = try linkLabels(targets) { title, body in title.isEmpty ? body : title }
        let titles = labels.mapValues { ZettelRowPreview.prose($0.title) }.filter { !$0.value.isEmpty }
        var previews = [String: ZettelRowPreview]()
        for item in linked {
            try Task.checkCancellation()
            previews[item.id] = ZettelRowPreview(item, titles: titles)
        }
        return previews
    }

    func zettelCandidates(for note: ZettelNote, query: String) async throws -> [ZettelNote] {
        try await zettelRead { try $0.filteredCandidates(for: note, query: query) }
    }

    func filteredCandidates(for note: ZettelNote, query: String) throws -> [ZettelNote] {
        let notes = try linkableZettelNotes(for: note)
        guard !query.isEmpty else { return notes }
        let matcher = ZettelSearchMatcher(query: query)
        return try notes.filter {
            try Task.checkCancellation()
            return matcher.matches($0)
        }
    }

    func zettelConnections(for note: ZettelNote, study: Bool, backwards: Bool) throws -> [ZettelConnection] {
        let links: [ZettelLink]
        if backwards {
            links = try study ? backlinks(forCardId: note.id) : backlinks(forZettelId: note.id)
        } else {
            links = try study ? ZettelLinkSyntax.links(in: note) : forwardLinks(forZettelId: note.id)
        }
        guard !links.isEmpty else { return [] }
        func peerID(_ link: ZettelLink) -> UUID { backwards ? link.sourceId : link.targetId }
        var seen = Set<UUID>()
        let unique = links.filter { seen.insert(peerID($0)).inserted }
        var notes = [UUID: ZettelNote]()
        var cards = [UUID: FleetingExcerptItem]()
        var titles = [UUID: String]()
        if !note.title.isEmpty { titles[note.id] = note.title }
        let ids = Array(seen)
        for start in stride(from: 0, to: ids.count, by: 500) {
            try Task.checkCancellation()
            let batch = ids[start...].prefix(500)
            let params = Array(repeating: "?", count: batch.count).joined(separator: ",")
            for peer in try self.notes(where: "id IN (\(params))", batch.map(\.uuidString)) { notes[peer.id] = peer }
            let missing = batch.filter { notes[$0] == nil }.map(\.uuidString)
            if !missing.isEmpty {
                for item in try studyItems(ids: missing) { cards[item.id] = item }
            }
        }
        var passages = [UUID: ZettelConnection.Passage]()
        if !backwards {
            passages = ZettelConnection.Passage.find(in: note.body + "\n" + note.excerpt, targets: seen)
        }
        for link in unique {
            try Task.checkCancellation()
            let id = peerID(link)
            let other = notes[id]
            let card = cards[id]
            let peer = other ?? card?.note
            let title: String
            if let name = peer?.title, !name.isEmpty { title = name }
            else { title = String(NoteTextLinks.displayText(card?.preview ?? other?.body ?? link.label).prefix(100)) }
            if !title.isEmpty { titles[id] = title }
            if backwards, let peer {
                passages[id] = ZettelConnection.Passage.find(in: peer.body + "\n" + peer.excerpt,
                                                              targets: [link.targetId])[link.targetId]
            }
        }
        // A passage may mention other notes besides the selected target.
        // Batch their labels too, including unresolved and deleted links.
        var additional = Set<UUID>()
        for passage in passages.values {
            for ref in passage.references {
                if let id = ref.targetId, titles[id] == nil { additional.insert(id) }
            }
        }
        let labels = try linkLabels(additional) { title, body in
            title.isEmpty ? String(NoteTextLinks.displayText(body).prefix(100)) : title
        }
        for (id, label) in labels { titles[id] = label.title }
        return try unique.map { link in
            try Task.checkCancellation()
            let id = peerID(link)
            let other = notes[id]
            let card = cards[id]
            let title = titles[id] ?? "Untitled"
            let source = backwards ? other ?? card?.note : note
            var snippet = passages[id]?.snippet(target: link.targetId) { titles[$0] } ?? ""
            if snippet.isEmpty, let source, source.sourceCardId == link.targetId {
                snippet = source.excerpt.isEmpty ? "Source card" : String(NoteTextLinks.displayText(source.excerpt).prefix(128))
            }
            return ZettelConnection(id: id, title: title.isEmpty ? "Untitled" : title,
                                    icon: other?.kind.symbol ?? "arrow.triangle.branch",
                                    source: card?.documentTitle ?? card?.topicTitle ?? other?.citationKey, snippet: snippet)
        }
    }
}

/// A citation can have both independent vault notes and cards in several live notebooks.
struct ReferenceLiterature: Sendable {
    struct Card: Identifiable, Sendable {
        let id: UUID
        let title: String
        let location: String?
        let updated: Date
        let tags: [String]
    }

    var cards: [Card] = []
    var notes: [ZettelNote] = []
    var count: Int { cards.isEmpty ? notes.count : cards.count }

    static func title(_ title: String, excerpt: String, body: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for value in [trimmed.lowercased() == "untitled" ? "" : trimmed, excerpt, body] {
            let preview = ZettelRowPreview.prose(value.trimmingCharacters(in: .whitespacesAndNewlines))
            if !preview.isEmpty { return preview }
        }
        return nil
    }
}

extension Database {
    struct MergedFragmentAlias: Sendable {
        let ownerID: UUID
        let topicID: UUID
        let bookMD5: String?
        let title: String
        let highlightText: String
        let notesText: String

        func contains(_ fragmentText: String) -> Bool {
            let needle = Self.normalized(fragmentText)
            guard !needle.isEmpty else { return true }
            let haystack = [title, highlightText, notesText]
                .map(Self.normalized).filter { !$0.isEmpty }.joined(separator: " ")
            return (" " + haystack + " ").contains(" " + needle + " ")
        }

        private static func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    func mergedFragmentAliases(for ids: [UUID], activeOnly: Bool = true) throws -> [UUID: MergedFragmentAlias] {
        guard !ids.isEmpty else { return [:] }
        let topicClause = activeOnly ? " AND c.topic_id \(try activeTopicSQL)" : ""
        var result = [UUID: MergedFragmentAlias]()
        for start in stride(from: 0, to: ids.count, by: 500) {
            try Task.checkCancellation()
            let batch = ids[start...].prefix(500).map(\.uuidString)
            let params = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let rows: [(UUID, MergedFragmentAlias)] = try zettelRows("""
                SELECT a.fragment_id, a.owner_id, c.topic_id, c.book_md5, c.title, c.highlight_text, c.notes_text
                FROM imported_note_aliases a
                JOIN cards c ON c.id = a.owner_id AND c.topic_id = a.topic_id
                WHERE a.fragment_id IN (\(params))\(topicClause)
                """, batch) { row in
                try Task.checkCancellation()
                return try (zettelID(row, 0), MergedFragmentAlias(
                    ownerID: zettelID(row, 1),
                    topicID: zettelID(row, 2),
                    bookMD5: text(row, 3),
                    title: text(row, 4) ?? "",
                    highlightText: text(row, 5) ?? "",
                    notesText: text(row, 6) ?? ""
                ))
            }
            for (fragmentID, alias) in rows { result[fragmentID] = alias }
        }
        return result
    }

    func referenceLiterature(key: String, book: String?, epub: Bool) throws -> ReferenceLiterature {
        var result = ReferenceLiterature()
        result.notes = try zettelNotes(citationKey: key).filter { note in
            guard note.kind == .literature else { return false }
            // Some old Org exports contain only a link to a missing MarginNote node.
            // Keep authored notes and location-only records. Never mutate the vault.
            guard let metadata = note.extraOrgMetadata, metadata.contains(":MARGINNOTE_LINK:"),
                  note.sourceCardId == nil, (note.pageOrLocation ?? "").isEmpty,
                  note.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "untitled"
            else { return true }
            return !note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                   !note.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard let book, !book.isEmpty else { return result }
        let active = try activeTopicSQL
        // Read preview columns only. Load the full card in Notes on selection.
        func rows(_ predicate: String) throws -> [ReferenceLiterature.Card] {
            try zettelRows("""
                SELECT id,topic_id,title,substr(highlight_text,1,512),substr(notes_text,1,512),
                       start_page,end_page,media_type,video_start_time,video_end_time,
                       citation_location,updated_at,tags,highlight_pic_hash
                FROM cards WHERE \(predicate) AND topic_id \(active)
                ORDER BY start_page IS NULL,start_page,video_start_time,created_at,id
                """, [book]) { row in
                try Task.checkCancellation()
                var card = try NoteCard(id: zettelID(row, 0), topicId: zettelID(row, 1),
                                        startPage: int(row, 5), endPage: int(row, 6),
                                        mediaType: text(row, 7) ?? "pdf", videoStartTime: double(row, 8),
                                        videoEndTime: double(row, 9))
                card.citationLocation = text(row, 10)
                let location = ZettelStudyBridge.location(for: card)
                let title = ReferenceLiterature.title(text(row, 2) ?? "", excerpt: text(row, 3) ?? "",
                                                      body: text(row, 4) ?? "")
                let tags = try? JSONDecoder().decode([String].self, from: Data((text(row, 12) ?? "[]").utf8))
                return .init(id: card.id, title: title ?? (text(row, 13) == nil ? "Study card" : "Image excerpt"),
                             location: location, updated: zettelDate(row, 11), tags: tags ?? [])
            }
        }
        result.cards = try rows("book_md5 = ?1")
        if result.cards.isEmpty {
            // Like the document shelf, prefer exact identities over legacy shortened hashes.
            result.cards = try rows("book_md5 <> '' AND (instr(book_md5,?1)=1 OR instr(?1,book_md5)=1)")
        } else if epub {
            let hidden = try hiddenHeadingIDs(book: book)
            result.cards.removeAll { hidden.contains($0.id) }
        }
        if !result.cards.isEmpty, !result.notes.isEmpty {
            let cardIDs = Set(result.cards.map(\.id))
            let aliases = try mergedFragmentAliases(for: result.notes.map(\.id))
            if !aliases.isEmpty {
                // Suppress unedited, unlinked Org-imported MarginNote fragments whose
                // content is already merged into a live Study card shown above.
                result.notes = try result.notes.filter { note in
                    guard let alias = aliases[note.id], cardIDs.contains(alias.ownerID),
                          note.sourceCardId == nil,
                          note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          alias.contains(note.excerpt)
                    else { return true }
                    return try !forwardLinks(forZettelId: note.id).isEmpty || !backlinks(forZettelId: note.id).isEmpty
                }
            }
        }
        return result
    }
}
