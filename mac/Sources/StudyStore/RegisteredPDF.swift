import Foundation
import GRDB

public struct RegisteredPDF: Codable, FetchableRecord, PersistableRecord, Equatable, Identifiable,
  Sendable
{
  public static let databaseTableName = "registered_pdf"
  public let id: UUID
  public let fingerprint: String
  public let path: String
  public let pageCount: Int
  public let pageIndex: Int
  public let title: String
  public let subject: String?
  public let edition: String?
  public let eligible: Bool

  static let legacyID = UUID(uuidString: "a1febea1-f31c-425a-9561-8ae93bd8af03")!
  // The Phase 1A app accepted only byte-identical copies of this registered fixture.
  static let legacyDigest = "8bf00c5c9eea85489a699124ed8c19d10a5659763d06859083ca0ef6dc84692f"
}

public struct PDFDetails: Sendable {
  public let title: String
  public let subject: String?
  public let edition: String?
  public let eligible: Bool

  public init(title: String, subject: String?, edition: String?, eligible: Bool) {
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.subject = Self.optional(subject)
    self.edition = Self.optional(edition)
    self.eligible = eligible
  }

  private static func optional(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }

  func validate() throws {
    guard !title.isEmpty, [title, subject ?? "", edition ?? ""].allSatisfy({ $0.count <= 160 })
    else { throw StudyError("Enter a title. Each detail can be up to 160 characters.") }
  }
}

public struct ChapterRange: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
  public static let databaseTableName = "pdf_chapter"
  public let resourceID: UUID
  public let firstIndex: Int
  public let lastIndex: Int
  public let title: String

  public init(resourceID: UUID, firstIndex: Int, lastIndex: Int, title: String) {
    self.resourceID = resourceID
    self.firstIndex = firstIndex
    self.lastIndex = lastIndex
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

extension StudyStore {
  public func registeredPDFs() throws -> [RegisteredPDF] {
    try queue.read { try Self.fetchLibrary($0) }
  }

  static func fetchLibrary(_ db: Database) throws -> [RegisteredPDF] {
    try RegisteredPDF.fetchAll(
      db, sql: "SELECT * FROM registered_pdf ORDER BY title COLLATE NOCASE, id")
  }

  public func registeredPDF(_ id: UUID) throws -> RegisteredPDF? {
    try queue.read { try RegisteredPDF.fetchOne($0, key: id) }
  }

  // Byte-identical registration is a replay; it never changes an existing location or metadata.
  public func registerPDF(
    fingerprint: String, path: String, pageCount: Int, details: PDFDetails
  ) throws -> RegisteredPDF {
    try details.validate()
    guard path.hasPrefix("/"), pageCount > 0, Self.validFingerprint(fingerprint)
    else { throw StudyError("This PDF could not be registered.") }
    return try queue.write { db in
      if let existing = try RegisteredPDF.fetchOne(
        db, sql: "SELECT * FROM registered_pdf WHERE fingerprint = ?", arguments: [fingerprint])
      {
        return existing
      }
      let record = RegisteredPDF(
        id: UUID(), fingerprint: fingerprint, path: path, pageCount: pageCount, pageIndex: 0,
        title: details.title, subject: details.subject, edition: details.edition,
        eligible: details.eligible)
      try record.insert(db)
      return record
    }
  }

  public func updatePDF(_ id: UUID, details: PDFDetails) throws {
    try details.validate()
    try queue.write { db in
      try db.execute(
        sql: "UPDATE registered_pdf SET title=?, subject=?, edition=?, eligible=? WHERE id=?",
        arguments: [details.title, details.subject, details.edition, details.eligible, id])
      guard db.changesCount == 1 else { throw StudyError("This PDF is no longer registered.") }
    }
  }

  public func relinkPDF(_ id: UUID, fingerprint: String, pageCount: Int, path: String) throws {
    guard path.hasPrefix("/") else { throw StudyError("Choose a local file.") }
    try queue.write { db in
      try db.execute(
        sql: "UPDATE registered_pdf SET path=? WHERE id=? AND fingerprint=? AND pageCount=?",
        arguments: [path, id, fingerprint, pageCount])
      guard db.changesCount == 1 else {
        throw StudyError(
          "This file differs from the registered PDF. Register it separately to preserve the original position and chapter mapping."
        )
      }
    }
  }

  @discardableResult
  public func savePage(_ pageIndex: Int, for id: UUID) throws -> Bool {
    try queue.write { db in
      guard let book = try RegisteredPDF.fetchOne(db, key: id),
        (0..<book.pageCount).contains(pageIndex)
      else { throw StudyError("The reading position could not be saved.") }
      guard book.pageIndex != pageIndex else { return false }
      try db.execute(
        sql: "UPDATE registered_pdf SET pageIndex=? WHERE id=?", arguments: [pageIndex, id])
      return true
    }
  }

  public func chapters(_ id: UUID) throws -> [ChapterRange] {
    try queue.read { db in
      try ChapterRange.fetchAll(
        db, sql: "SELECT * FROM pdf_chapter WHERE resourceID=? ORDER BY firstIndex", arguments: [id]
      )
    }
  }

  public func saveChapter(_ chapter: ChapterRange) throws {
    try queue.write { db in
      guard let book = try RegisteredPDF.fetchOne(db, key: chapter.resourceID),
        Self.validChapter(chapter, pageCount: book.pageCount)
      else { throw StudyError("Enter a chapter name and a valid page range.") }
      let overlap =
        try Bool.fetchOne(
          db,
          sql: """
            SELECT EXISTS(SELECT 1 FROM pdf_chapter WHERE resourceID=? AND firstIndex <= ?
              AND lastIndex >= ? AND NOT (firstIndex=? AND lastIndex=?))
            """,
          arguments: [
            chapter.resourceID, chapter.lastIndex, chapter.firstIndex,
            chapter.firstIndex, chapter.lastIndex,
          ]) == true
      guard !overlap else {
        throw StudyError(
          "This range overlaps a manual chapter. Edit or remove the existing range first.")
      }
      try chapter.save(db)
    }
  }

  public func removeChapter(_ chapter: ChapterRange) throws {
    try queue.write { db in
      try db.execute(
        sql:
          "DELETE FROM pdf_chapter WHERE resourceID=? AND firstIndex=? AND lastIndex=? AND title=?",
        arguments: [chapter.resourceID, chapter.firstIndex, chapter.lastIndex, chapter.title])
    }
  }

  static func validFingerprint(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  static func validChapter(_ chapter: ChapterRange, pageCount: Int) -> Bool {
    chapter.firstIndex >= 0 && chapter.lastIndex >= chapter.firstIndex
      && chapter.lastIndex < pageCount
      && !chapter.title.isEmpty && chapter.title.count <= 160
  }
}
