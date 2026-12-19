import Foundation

public enum ZettelNoteKind: String, Codable, CaseIterable, Hashable, Sendable {
    case fleeting, literature, permanent, project
}

public struct ZettelProject: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String

    // Old vault records have no outline. Project notes and their outgoing
    // links form the default membership until an explicit move or removal.
    struct Outline: Codable, Hashable, Sendable {
        var order: [UUID] = []
        var omitted: [UUID] = []
    }
    var outline: Outline?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

public struct ZettelNote: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: ZettelNoteKind
    public var title: String
    public var body: String
    public var tags: [String]
    public var citationKey: String?
    public var pageOrLocation: String?
    public var excerpt: String
    public var projectId: UUID?
    public var sourceCardId: UUID?
    public var sourceBookMD5: String?
    public var extraOrgMetadata: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), kind: ZettelNoteKind, title: String = "", body: String = "",
                tags: [String] = [], citationKey: String? = nil, pageOrLocation: String? = nil,
                excerpt: String = "", projectId: UUID? = nil, sourceCardId: UUID? = nil,
                sourceBookMD5: String? = nil, extraOrgMetadata: String? = nil,
                createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.tags = tags
        self.citationKey = citationKey
        self.pageOrLocation = pageOrLocation
        self.excerpt = excerpt
        self.projectId = projectId
        self.sourceCardId = sourceCardId
        self.sourceBookMD5 = sourceBookMD5
        self.extraOrgMetadata = extraOrgMetadata
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public var validationError: String? {
        switch kind {
        case .fleeting: nil
        case .literature, .permanent: NoteAbstractValidator.validateAbstract(title).errorMessage
        case .project: NoteAbstractValidator.validateProjectNote(title: title, body: body).errorMessage
        }
    }
}

public struct ZettelValidationError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum ZettelLinkTargetKind: String, Codable, Hashable, Sendable { case zettel, card }

public struct ZettelLink: Codable, Hashable, Sendable, Identifiable {
    public let sourceId: UUID
    public let targetId: UUID
    public let targetKind: ZettelLinkTargetKind
    public let label: String
    public var id: String { "\(sourceId):\(targetKind.rawValue):\(targetId)" }

    public init(sourceId: UUID, targetId: UUID, targetKind: ZettelLinkTargetKind, label: String = "") {
        self.sourceId = sourceId
        self.targetId = targetId
        self.targetKind = targetKind
        self.label = label
    }
}

public enum ZettelLinkDirection: String, Sendable { case forward, backward }

public struct ZettelOrgSyncState: Codable, Hashable, Sendable {
    public let noteId: UUID
    public var relativePath: String
    public var lastSyncedDBHash: String
    public var lastSyncedOrgHash: String
    public var lastSyncedOrgText: String
    public var lastSyncedAt: Date

    public init(noteId: UUID, relativePath: String, lastSyncedDBHash: String, lastSyncedOrgHash: String,
                lastSyncedOrgText: String, lastSyncedAt: Date = Date()) {
        self.noteId = noteId
        self.relativePath = relativePath
        self.lastSyncedDBHash = lastSyncedDBHash
        self.lastSyncedOrgHash = lastSyncedOrgHash
        self.lastSyncedOrgText = lastSyncedOrgText
        self.lastSyncedAt = lastSyncedAt
    }
}

public struct FleetingExcerptItem: Hashable, Sendable, Identifiable {
    public var id: UUID { card.id }
    public let card: NoteCard
    public var topicId: UUID { card.topicId }
    public let topicTitle: String
    public let documentTitle: String?
    public let citationKey: String?
}

public enum ZettelGraphKind: String, Codable, Sendable, CaseIterable {
    case permanent, literature, study, fleeting
}

public struct ZettelGraphNode: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let label: String
    public let kind: ZettelGraphKind
    public let group: Int
    public let citationKey: String?
    public let source: String?
}

public struct ZettelGraphEdge: Codable, Hashable, Sendable {
    public let source: UUID
    public let target: UUID
}

public struct ZettelGraphData: Codable, Hashable, Sendable {
    public let nodes: [ZettelGraphNode]
    public let links: [ZettelGraphEdge]
}

extension FleetingExcerptItem {
    var note: ZettelNote {
        let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ZettelNote(id: id, kind: title.isEmpty ? .fleeting : .literature,
                          title: title, body: card.notesText, tags: card.tags,
                          citationKey: citationKey, pageOrLocation: ZettelStudyBridge.location(for: card),
                          excerpt: card.highlightText, sourceCardId: id, sourceBookMD5: card.bookMD5,
                          createdAt: card.createdAt, updatedAt: card.updatedAt)
    }
}

enum ZettelListItem: Identifiable, Sendable {
    case note(ZettelNote)
    case study(FleetingExcerptItem)

    var id: String {
        switch self {
        case .note(let note): "note-\(note.id)"
        case .study(let item): "study-\(item.id)"
        }
    }
    var study: FleetingExcerptItem? {
        if case .study(let item) = self { return item }
        return nil
    }
    var note: ZettelNote {
        switch self {
        case .note(let note): note
        case .study(let item): item.note
        }
    }
}
