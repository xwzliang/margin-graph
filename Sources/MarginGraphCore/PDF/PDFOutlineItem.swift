import PDFKit

public struct PDFOutlineItem: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var pageIndex: Int?
    public var children: [PDFOutlineItem]
    private(set) var destinationY: CGFloat?
    private var path: [Int] = []

    public init(id: UUID = UUID(), title: String, pageIndex: Int?, children: [PDFOutlineItem] = []) {
        self.id = id
        self.title = title
        self.pageIndex = pageIndex
        self.children = children
    }

    public static func sections(in document: PDFDocument) -> [Self] {
        func children(of parent: PDFOutline, path: [Int]) -> [Self] {
            guard path.count < 64 else { return [] }
            return (0..<parent.numberOfChildren).compactMap { index in
                guard let node = parent.child(at: index) else { return nil }
                let childPath = path + [index]
                let target = destination(of: node)
                let page = target?.page.map { document.index(for: $0) }
                var item = Self(title: node.label ?? "Untitled",
                                pageIndex: page.flatMap { (0..<document.pageCount).contains($0) ? $0 : nil },
                                children: children(of: node, path: childPath))
                item.destinationY = target?.point.y
                item.path = childPath
                return item
            }
        }
        return document.outlineRoot.map { children(of: $0, path: []) } ?? []
    }

    // Page ranges alone cannot distinguish headings on a continuous ebook page.
    static func current(in items: [Self], page: Int, topY: CGFloat?) -> UUID? {
        var preceding: Self?
        var firstOnPage: Self?
        var visibleHeading: Self?
        func visit(_ item: Self) {
            if let start = item.pageIndex {
                if start < page, start >= (preceding?.pageIndex ?? -1) { preceding = item }
                if start == page {
                    if firstOnPage == nil { firstOnPage = item }
                    if let topY, let y = item.destinationY, y.isFinite, y + 2 >= topY,
                       y <= (visibleHeading?.destinationY ?? .greatestFiniteMagnitude) { visibleHeading = item }
                }
            }
            item.children.forEach(visit)
        }
        items.forEach(visit)
        return (visibleHeading ?? firstOnPage ?? preceding)?.id
    }

    private static func destination(of node: PDFOutline) -> PDFDestination? {
        node.destination ?? (node.action as? PDFActionGoTo)?.destination
    }

    // Multiple headings on one page can point to different lines.
    func destination(in document: PDFDocument) -> PDFDestination? {
        var node = document.outlineRoot
        for index in path { node = node?.child(at: index) }
        return node.flatMap(Self.destination(of:))
    }
}
