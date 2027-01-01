import PDFKit
import SwiftUI

public final class DottedLineAnnotation: PDFAnnotation {
    public var lineStartPoint: CGPoint = .zero
    public var lineEndPoint: CGPoint = .zero
    #if canImport(AppKit)
    public var strokeColor: NSColor = MarginNoteTheme.nsCursorColor
    #else
    public var strokeColor = UIColor(MarginNoteTheme.cursorBlue)
    #endif
    public var strokeLineWidth: CGFloat = 2.5
    public var dashPattern: [CGFloat] = [2.5, 3.5]

    convenience init(line: HighlightRect) {
        let y = line.y - 1
        self.init(bounds: CGRect(x: line.x - 2, y: y - 3, width: line.width + 4, height: 6),
                  forType: .square, withProperties: nil)
        lineStartPoint = CGPoint(x: line.x, y: y)
        lineEndPoint = CGPoint(x: line.x + line.width, y: y)
        marginGraphTag = "MarginGraph-card-emphasis"
    }

    public override init(bounds: CGRect, forType type: PDFAnnotationSubtype, withProperties properties: [AnyHashable : Any]?) {
        super.init(bounds: bounds, forType: type, withProperties: properties)
        self.color = strokeColor
        self.interiorColor = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        self.border = border
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.color = strokeColor
        self.interiorColor = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        self.border = border
    }

    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(strokeLineWidth)
        context.setLineCap(.round)
        context.setLineDash(phase: 0, lengths: dashPattern)
        context.beginPath()

        let clip = context.boundingBoxOfClipPath
        let isLocalSpace = clip.origin.x < 1.0 && clip.origin.y < 1.0 && (lineStartPoint.x > clip.maxX || lineStartPoint.y > clip.maxY)
        let p1 = isLocalSpace ? CGPoint(x: lineStartPoint.x - bounds.origin.x, y: lineStartPoint.y - bounds.origin.y) : lineStartPoint
        let p2 = isLocalSpace ? CGPoint(x: lineEndPoint.x - bounds.origin.x, y: lineEndPoint.y - bounds.origin.y) : lineEndPoint

        context.move(to: p1)
        context.addLine(to: p2)
        context.strokePath()
        context.restoreGState()
    }
}
