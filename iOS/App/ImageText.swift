import ImageIO
import PDFKit
import SwiftUI
import Vision

enum ExcerptImage: Sendable {
  case crop(Data)
  case saved(URL)

  // Apply EXIF orientation exactly once, including for images transferred from a Mac.
  func pixels(limit: Int) throws -> CGImage {
    let source: CGImageSource?
    switch self {
    case .crop(let data): source = CGImageSourceCreateWithData(data as CFData, nil)
    case .saved(let url):
      if let direct = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(direct) > 0 {
        source = direct
      } else {
        // Old transfer folders can contain a binary plist at the exact
        // image filename. Decode it in place and preserve the original.
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= Library.maxRecoveredImageBytes,
              let bytes = MediaStorage.extractImageData(from: try Data(contentsOf: url)) else {
          throw DatabaseError.open("This image could not be opened.")
        }
        source = CGImageSourceCreateWithData(bytes as CFData, nil)
      }
    }
    guard let source, CGImageSourceGetCount(source) > 0,
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: limit,
        ] as CFDictionary)
    else { throw DatabaseError.open("This image could not be opened.") }
    return image
  }
}

// Serialize large image decodes and Vision requests away from the main actor.
actor ImageText {
  static let shared = ImageText()

  func languages() throws -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    return try request.supportedRecognitionLanguages()
  }

  func load(_ source: ExcerptImage) throws -> CGImage {
    try Task.checkCancellation()
    return try source.pixels(limit: 3000)
  }

  func read(_ source: ExcerptImage, language: String = "") throws -> String {
    try read(load(source), language: language)
  }

  func read(_ image: CGImage, language: String) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = language.isEmpty
    if !language.isEmpty {
      let supported = try request.supportedRecognitionLanguages()
      guard supported.contains(language) else {
        throw DatabaseError.open("Choose a language available on this device.")
      }
      request.recognitionLanguages = [language]
      if language != "en-US", supported.contains("en-US") {
        request.recognitionLanguages.append("en-US")
      }
    }
    try Task.checkCancellation()
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func combining(_ text: String, with old: String, replace: Bool) -> String {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.isEmpty || clean == old.trimmingCharacters(in: .whitespacesAndNewlines) { return old }
    return replace || old.isEmpty ? clean : old + "\n\n" + clean
  }
}

// The user may open recognition while the editor thumbnail is still loading.
struct CardImageTextReview: View {
  let key: String
  let topicID: UUID
  let existing: String
  let apply: (String) throws -> Void
  @EnvironmentObject private var store: Store
  @State private var file: URL?
  @State private var finished = false

  var body: some View {
    if let file {
      ImageTextReview(source: .saved(file), existing: existing, savingImage: false, apply: apply)
    } else if finished {
      ContentUnavailableView("Image unavailable", systemImage: "photo",
        description: Text("Import a library folder that includes this card’s image."))
    } else {
      ProgressView("Loading image").task {
        let url = await CardImageRecovery.shared.resolve(key, in: topicID, library: store.library, db: store.db)
        guard !Task.isCancelled else { return }
        file = url
        finished = true
      }
    }
  }
}

struct ImageTextReview: View {
  let source: ExcerptImage
  let existing: String
  let savingImage: Bool
  let apply: (String) throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var preview: CGImage?
  @State private var languages: [String] = []
  @State private var language = ""
  @State private var run = 0
  @State private var completedRun: Int?
  @State private var busy = true
  @State private var text = ""
  @State private var original = ""
  @State private var replace = false
  @State private var confirmScan = false
  @State private var message: String?
  @State private var failure: String?

  private func scan() async {
    // Returning from the language list must never rescan over manual corrections.
    guard completedRun != run else { return }
    let currentRun = run
    busy = true
    message = nil
    do {
      if preview == nil {
        let image = try await ImageText.shared.load(source)
        try Task.checkCancellation()
        preview = image
      }
      guard let preview else { return }
      languages = try await ImageText.shared.languages()
      let result = try await ImageText.shared.read(preview, language: language)
      try Task.checkCancellation()
      if result.isEmpty {
        message = "No text found. Try another language or a closer crop, or type the text below."
      } else {
        original = result
        text = result
      }
    } catch {
      guard !Task.isCancelled else { return }
      message = "Recognition failed. " + error.localizedDescription
    }
    completedRun = currentRun
    busy = false
  }

  var body: some View {
    Form {
      if !existing.isEmpty {
        Section("Existing excerpt") {
          Picker("Existing excerpt", selection: $replace) {
            Text("Append").tag(false)
            Text("Replace").tag(true)
          }.pickerStyle(.segmented)
          Text(existing).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      Section {
        if let preview {
          NavigationLink {
            ImageDetail(image: preview)
              .navigationTitle("Source image").navigationBarTitleDisplayMode(.inline)
          } label: {
            Image(decorative: preview, scale: 1).resizable().scaledToFit().frame(
              maxHeight: existing.isEmpty ? 220 : 140
            )
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: "plus.magnifyingglass").padding(6)
                .background(.regularMaterial, in: Circle()).padding(4)
            }
          }.accessibilityLabel("Enlarge source image")
        }
        Picker("Language", selection: $language) {
          Text("Automatic").tag("")
          ForEach(languages, id: \.self) { code in
            Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
          }
        }.pickerStyle(.navigationLink).disabled(busy)
        if busy {
          ProgressView("Reading text on this device…")
        } else {
          Button("Recognize again") {
            if text != original { confirmScan = true } else { run += 1 }
          }
        }
        if let message { Text(message).foregroundStyle(.secondary) }
      } footer: {
        Text("Recognition runs on this device. After changing language, tap Recognize again.")
      }
      Section {
        TextField("Recognized text", text: $text, axis: .vertical)
          .lineLimit(4...).disabled(busy).accessibilityIdentifier("Recognized text")
      } header: {
        Text("Check the text")
      } footer: {
        Text(
          savingImage
            ? "Save keeps the image and adds searchable excerpt text."
            : "Apply updates the draft. Save the card to keep the changes. The image stays unchanged."
        )
      }
    }
    .navigationTitle("Recognize text").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button(savingImage ? "Save" : "Apply") {
          do {
            try apply(ImageText.combining(text, with: existing, replace: replace))
            if !savingImage { dismiss() }
          } catch { failure = error.localizedDescription }
        }.disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .task(id: run) { await scan() }
    .alert("Replace your edits?", isPresented: $confirmScan) {
      Button("Keep edits", role: .cancel) {}
      Button("Replace edits", role: .destructive) { run += 1 }
    } message: {
      Text("Recognizing the image again will replace your corrections if text is found.")
    }
    .alert(
      "Could not save",
      isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(failure ?? "")
    }
  }
}

// PDFKit supplies pinch, pan and fit-to-window for a single in-memory image.
// No temporary file or change to the original PDF is needed.
private struct ImageDetail: UIViewRepresentable {
  let image: CGImage

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    let document = PDFDocument()
    if let page = PDFPage(image: UIImage(cgImage: image)) { document.insert(page, at: 0) }
    view.displayMode = .singlePage
    view.document = document
    view.autoScales = true
    return view
  }

  func updateUIView(_ view: PDFView, context: Context) {}
}
