import ImageIO
import SwiftUI
import Vision

/// One on-device request at a time, including image decoding. The main actor
/// never waits synchronously for a language model or a full-resolution bitmap.
public actor ImageTextRecognizer {
    public static let shared = ImageTextRecognizer()
    static let preferred = ["en-US", "zh-Hans", "zh-Hant"]

    public func languages() throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return try request.supportedRecognitionLanguages()
    }

    // VNRequest.cancel is designed to interrupt a request from another thread.
    // Only cancellation crosses actor isolation, never configuration or results.
    private final class Scan: @unchecked Sendable {
        let request = VNRecognizeTextRequest()
    }

    public func read(_ image: CGImage, language: String = "") async throws -> String {
        try Task.checkCancellation()
        let scan = Scan()
        let request = scan.request
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        if language.isEmpty {
            let automatic = Self.preferred.filter(supported.contains)
            if !automatic.isEmpty { request.recognitionLanguages = automatic }
            request.automaticallyDetectsLanguage = true
        } else {
            guard supported.contains(language) else {
                throw DatabaseError.open("Choose a language available on this device.")
            }
            request.recognitionLanguages = [language]
            if language != "en-US", supported.contains("en-US") { request.recognitionLanguages.append("en-US") }
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            do { try VNImageRequestHandler(cgImage: image).perform([request]) }
            catch { try Task.checkCancellation(); throw error }
            try Task.checkCancellation()
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        } onCancel: { scan.request.cancel() }
    }

    public func read(data: Data) async throws -> String {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3000
              ] as CFDictionary) else { throw DatabaseError.open("This image could not be opened.") }
        return try await read(image)
    }

    public func read(card: NoteCard, media: MediaStorage, database: Database) async throws -> String {
        try Task.checkCancellation()
        guard let key = card.highlightPicHash, !key.isEmpty else { throw DatabaseError.open("Image unavailable.") }
        #if os(iOS)
        guard let file = await CardImageRecovery.shared.resolve(key, in: card.topicId, library: media.library, db: database)
        else { throw DatabaseError.open("Image unavailable. Download the notebook with its images.") }
        return try await read(.saved(file))
        #else
        guard let data = media.loadImage(hash: key) else {
            throw DatabaseError.open("Image unavailable. Download the notebook with its images.")
        }
        return try await read(data: data)
        #endif
    }

    static func combining(_ text: String, with old: String, replace: Bool) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean == old.trimmingCharacters(in: .whitespacesAndNewlines) { return old }
        return replace || old.isEmpty ? clean : old + "\n\n" + clean
    }
}

extension NoteCard {
    /// Only use automatic replacement on a freshly captured, unchanged image.
    /// A user can edit or undo the card while Vision is still working.
    public func applyingCaptureOCR(_ text: String, to current: NoteCard?) -> NoteCard? {
        guard let hash = highlightPicHash, !hash.isEmpty, var current, current.id == id,
              current.topicId == topicId, current.highlightPicHash == hash,
              current.updatedAt == updatedAt, current.highlightText == highlightText,
              current.highlightRects == highlightRects else { return nil }
        let result = ImageTextRecognizer.combining(text, with: current.highlightText, replace: true)
        guard result != current.highlightText else { return nil }
        current.highlightText = result
        current.updatedAt = Date()
        return current
    }
}

/// Work belongs to this draft. Leaving the editor cancels the scan. A late
/// result appends to the current draft so corrections made meanwhile survive.
struct ExcerptRecognition: View {
    let card: NoteCard
    let media: MediaStorage
    let database: Database
    @Binding var text: String
    @Binding var scanning: Bool
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { scanning.toggle() } label: {
                Label(scanning ? "Cancel OCR" : "Recognize Text (OCR)", systemImage: "text.viewfinder")
                    .frame(minHeight: 36).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: scanning) {
            guard scanning else { return }
            message = nil
            do {
                let result = try await ImageTextRecognizer.shared.read(card: card, media: media, database: database)
                try Task.checkCancellation()
                let next = ImageTextRecognizer.combining(result, with: text, replace: false)
                if result.isEmpty { message = "No text found. Try a closer crop." }
                else if next == text { message = "The excerpt already contains this text." }
                else { text = next; message = "Review the excerpt and save to keep the text." }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            scanning = false
        }
    }
}
