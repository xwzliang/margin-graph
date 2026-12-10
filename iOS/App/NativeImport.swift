import AVFoundation
import UIKit
import ZIPFoundation

// The shared importer hands decoded image bytes to the platform's library.
public struct MediaStorage {
  let library: Library

  func saveImportedImage(_ data: Data) throws -> String {
    guard let png = UIImage(data: Self.extractImageData(from: data) ?? data)?.pngData() else {
      throw DatabaseError.open("Unreadable MarginNote image.")
    }
    return try library.saveImage(png)
  }

  func generateVideoPosterFrame(url: URL, timestampSeconds: Double) throws -> String {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 1280, height: 1280)
    let image = try generator.copyCGImage(at: CMTime(seconds: timestampSeconds, preferredTimescale: 600), actualTime: nil)
    guard let png = UIImage(cgImage: image).pngData() else { throw DatabaseError.open("Missing video frame.") }
    return try library.saveImage(png)
  }
}

extension Library {
  var originalPackage: URL? {
    let directory = root.appending(path: "Original")
    return (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.first
  }

  // Only a fresh library may be removed on failure. Never merge by title
  // without asking the user how to resolve notebook and document conflicts.
  func importMarginNote(_ input: URL) throws -> (Database, Int) {
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    do {
      let originals = root.appending(path: "Original")
      try fm.createDirectory(at: originals, withIntermediateDirectories: false)
      let original = originals.appending(path: input.lastPathComponent)
      try ReferenceUpdate.coordinated(input, writing: false) { try Self.copyFile($0, to: original) }
      let staging = root.appending(path: "Unpacked")
      try fm.createDirectory(at: staging, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: staging) }
      let files: [URL]
      if ["sqlite", "marginnotes"].contains(original.pathExtension.lowercased()) {
        let notes = staging.appending(path: "Notes.sqlite")
        try Self.copyFile(original, to: notes)
        files = [notes]
      } else {
        files = try Self.unpack(original, into: staging)
      }
      let notes = files.filter { ["sqlite", "marginnotes"].contains($0.pathExtension.lowercased()) }
      guard notes.count == 1 else { throw DatabaseError.open("Choose a package with one MarginNote database.") }
      let documents = files.filter { ["pdf", "mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
      let importer = MarginNoteImporter(url: original, documentsDestinationDirectory: staging,
                                        mediaStorage: MediaStorage(library: self))
      var result = try importer.readDatabase(from: notes[0], extractedDocuments: documents)
      guard !result.cards.isEmpty || !result.documents.isEmpty else {
        throw DatabaseError.open("No supported documents or notes found in this package.")
      }
      var hashes = Set<String>()
      var available = Set<String>()
      var used = Set<String>()
      for i in result.documents.indices {
        let book = result.documents[i]
        guard hashes.insert(book.md5).inserted else {
          throw DatabaseError.open("Several documents have the same MarginNote identity.")
        }
        let destination = source(book)
        guard used.insert(book.filePath).inserted else {
          throw DatabaseError.open("Several books refer to the same packaged file.")
        }
        if fm.fileExists(atPath: book.filePath) {
          try fm.moveItem(at: URL(fileURLWithPath: book.filePath), to: destination)
          available.insert(book.md5)
        }
        result.documents[i].filePath = destination.lastPathComponent
      }
      let db = try open()
      try MarginNoteImporter.insertIntoNewLibrary(result, database: db)
      let missing = Set(result.cards.compactMap(\.bookMD5) + result.topics.flatMap(\.bookMD5List)).union(hashes).subtracting(available)
      let images = Set(result.cards.compactMap(\.highlightPicHash)).filter { !$0.isEmpty && imageURL($0) == nil }
      return (db, missing.count + images.count)
    } catch {
      try? fm.removeItem(at: root)
      throw error
    }
  }

  private static func unpack(_ url: URL, into directory: URL) throws -> [URL] {
    let archive = try Archive(url: url, accessMode: .read)
    let fm = FileManager.default
    let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
    var remaining = max(0, (capacity ?? 512_000_000) - 64_000_000)
    var files: [URL] = []
    for entry in archive {
      try Task.checkCancellation()
      let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
      guard entry.type != .symlink, !entry.path.contains("\\"), !entry.path.contains("\0"),
            !parts.dropLast().contains(""), !parts.contains(".."), !parts.contains(".") else {
        throw DatabaseError.open("Unsafe path in MarginNote package.")
      }
      guard entry.type == .file, !parts.contains("__MACOSX"), !entry.path.contains("/._"),
            !entry.path.hasPrefix("._") else { continue }
      guard !parts.isEmpty, parts.last != "", files.count < 100_000,
            entry.uncompressedSize <= UInt64(remaining) else {
        throw DatabaseError.open("The package is too large or incomplete. Check available storage.")
      }
      let output = parts.reduce(directory) { $0.appendingPathComponent(String($1)) }
      try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: output, options: .withoutOverwriting)
      let handle = try FileHandle(forWritingTo: output)
      defer { try? handle.close() }
      var written: UInt64 = 0
      let checksum = try archive.extract(entry) { chunk in
        guard UInt64(chunk.count) <= entry.uncompressedSize - written else {
          throw DatabaseError.open("Incorrect file size in MarginNote package.")
        }
        try handle.write(contentsOf: chunk)
        written += UInt64(chunk.count)
      }
      guard checksum == entry.checksum, written == entry.uncompressedSize else {
        throw DatabaseError.open("Damaged MarginNote package.")
      }
      remaining -= Int(written)
      files.append(output)
    }
    return files
  }
}

#if DEBUG
@MainActor func sampleMarginNote(in folder: URL, extraPath: String? = nil) throws -> URL {
  let db = try Database(inMemory: true)
  try db.execute("""
    CREATE TABLE ZTOPIC(ZTOPICID, ZTITLE);
    INSERT INTO ZTOPIC VALUES('topic','Archive notebook');
    CREATE TABLE ZBOOKCONFIG(ZFILE, ZMD5LONG, ZFILEPATH);
    INSERT INTO ZBOOKCONFIG VALUES('Field notes.pdf','book','/unavailable/source.pdf');
    CREATE TABLE ZBOOKNOTE(ZNOTEID,ZTOPICID,ZBOOKMD5,ZNOTETITLE,ZHIGHLIGHT_TEXT,ZSTARTPAGE,ZMINDLINKS,ZHIGHLIGHTPICHASH);
    INSERT INTO ZBOOKNOTE VALUES('one','topic','book','Archive card','Active recall',2,'two','picture');
    INSERT INTO ZBOOKNOTE VALUES('two','topic','book','Linked card','Field notes',1,NULL,NULL);
    CREATE TABLE ZACTIVITY(ZACTION,ZNOTEID,ZINFO);
    INSERT INTO ZACTIVITY VALUES('Review','one','{"reps":3}');
    """)
  let dir = folder.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let notes = dir.appending(path: "Notes.marginnotes")
  try db.writeSnapshot(to: notes)
  let package = dir.appending(path: "Sample.marginpkg")
  let archive = try Archive(url: package, accessMode: .create)
  try archive.addEntry(with: "Notebook/Notes.marginnotes", fileURL: notes, compressionMethod: .deflate)
  let pdf = try samplePDF()
  try archive.addEntry(with: "Notebook/Field notes.pdf", fileURL: pdf)
  let image = dir.appending(path: "picture.png")
  guard let png = UIImage(systemName: "book")?.pngData() else { throw DatabaseError.open("Missing sample image.") }
  try png.write(to: image)
  try archive.addEntry(with: "Notebook/files/picture.png", fileURL: image)
  if let extraPath { try archive.addEntry(with: extraPath, fileURL: image) }
  return package
}
#endif
