import CryptoKit
import Darwin
import Foundation
import PDFKit
import StudyStore

struct SyntheticPDFs: Sendable {
  let notebook: URL
  let workbook: URL

  var fixtures: [URL] { [notebook, workbook] }

  func load(_ url: URL) throws -> (data: Data, fingerprint: String) {
    let pdf = try PDFSource.snapshot(url, limit: 23_669)
    let supported = [
      23_669: "8bf00c5c9eea85489a699124ed8c19d10a5659763d06859083ca0ef6dc84692f",
      18_220: "8bb7efbbe018642a2e1301e9046b0f5140d0d9b26ba4eef76c68ee9d02b069d2",
    ]
    guard supported[pdf.data.count] == pdf.fingerprint else {
      throw StudyError("Choose one of the two generated PDFs or an exact copy.")
    }
    return pdf
  }
}

struct PDFSource: Sendable {
  let samples: SyntheticPDFs?
  let pilotFolder: URL?
  var allowsPersonalPDFs = false
  private static let queue = DispatchQueue(label: "local.mcatlens.pdf-read", qos: .userInitiated)
  // PDFKit receives a single in-memory snapshot in this pilot.
  static let byteLimit = 128 * 1_024 * 1_024

  struct Validated: Sendable {
    let data: Data
    let fingerprint: String
    let pageCount: Int
  }

  func load(_ url: URL) async throws -> Validated {
    try await withCheckedThrowingContinuation { continuation in
      Self.queue.async {
        continuation.resume(with: Result { try validated(url) })
      }
    }
  }

  private func validated(_ url: URL) throws -> Validated {
    let pdf: (data: Data, fingerprint: String)
    if let pilotFolder {
      guard DisposableWorkspace.contains(url, in: pilotFolder) else {
        throw StudyError("Choose a generated PDF from this disposable workspace.")
      }
      pdf = try Self.snapshot(url, limit: Self.byteLimit)
    } else if allowsPersonalPDFs {
      pdf = try Self.snapshot(url, limit: Self.byteLimit)
    } else if let samples {
      pdf = try samples.load(url)
    } else {
      throw StudyError("The generated practice PDFs are unavailable.")
    }
    guard let document = PDFDocument(data: pdf.data) else {
      throw StudyError("The PDF could not be opened.")
    }
    guard !document.isEncrypted, !document.isLocked else {
      throw StudyError("Encrypted or locked PDFs are unsupported.")
    }
    guard document.pageCount > 0 else { throw StudyError("The PDF has no readable pages.") }
    return Validated(data: pdf.data, fingerprint: pdf.fingerprint, pageCount: document.pageCount)
  }

  // Read and hash the same bytes. Test injection is used to deterministically
  // mutate a same-size file between chunks.
  static func snapshot(
    _ url: URL, limit: Int, afterChunk: (() throws -> Void)? = nil
  ) throws -> (data: Data, fingerprint: String) {
    guard url.isFileURL else { throw StudyError("Choose a local PDF.") }
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw StudyError("The PDF is unavailable. Try Relink.") }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? file.close() }

    var before = stat()
    guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
      before.st_size > 0, before.st_size <= limit
    else { throw StudyError("Choose a nonempty regular PDF within the supported file size.") }

    let size = Int(before.st_size)
    var data = Data()
    data.reserveCapacity(size)
    var hash = SHA256()
    while data.count < size {
      guard let chunk = try file.read(upToCount: min(256 * 1_024, size - data.count)),
        !chunk.isEmpty
      else { break }
      data.append(chunk)
      hash.update(data: chunk)
      try afterChunk?()
    }

    var after = stat()
    var current = stat()
    guard data.count == size, fstat(descriptor, &after) == 0,
      lstat(url.path, &current) == 0,
      sameVersion(before, after), sameVersion(after, current)
    else { throw StudyError("The PDF changed while opening. Try again when it is stable.") }
    let fingerprint = hash.finalize().map { String(format: "%02x", $0) }.joined()
    return (data, fingerprint)
  }

  private static func sameVersion(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
      && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec
      && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
      && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec
      && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
  }
}
