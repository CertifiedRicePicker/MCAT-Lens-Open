import Foundation
import StudyStore
import Testing

@testable import MCATLens

@MainActor struct DiagnosticTests {
  private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }

  @Test func reportIsBoundedAndLabelsUncheckedFacts() {
    let history = DiagnosticHistory()
    history.record(.launchResource)
    for _ in 0..<DiagnosticHistory.capacity { history.record(.readerOpen) }
    let report = history.report(DiagnosticFacts())
    #expect(report.contains("Database: Not checked"))
    #expect(report.contains("Backup: Not checked"))
    #expect(report.contains("Reader: Not checked"))
    #expect(!report.contains("LENS-101"))
    #expect(report.components(separatedBy: "LENS-301").count - 1 == 20)
  }

  @Test func corruptDatabaseUsesStartupFallbackWithoutLeakingErrorOrChangingFile() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = folder.appendingPathComponent("Practice.sqlite")
    let poison = Data("private-note-seed sk-fake-token-123".utf8)
    try poison.write(to: database)
    let app = AppDelegate()
    let resource = folder.appendingPathComponent("private-book-title-seed.pdf")
    #expect(
      app.loadWorkspace(
        folder: folder, samples: SyntheticPDFs(notebook: resource, workbook: resource)) == nil)
    let text = app.diagnostics.report(app.startupFacts)
    #expect(text.contains("LENS-102"))
    #expect(text.contains("Database: Unavailable"))
    #expect(text.contains("Reader: Not checked"))
    for secret in [
      folder.path, "private-note-seed", "sk-fake-token-123", "private-book-title-seed",
    ] {
      #expect(!text.contains(secret))
    }
    #expect(try Data(contentsOf: database) == poison)
  }

  @Test func missingBundledResourceLeavesDatabaseUnchecked() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = AppDelegate()
    #expect(app.loadWorkspace(folder: folder, samples: nil) == nil)
    let text = app.diagnostics.report(app.startupFacts)
    #expect(text.contains("LENS-101"))
    #expect(text.contains("Database: Not checked"))
    #expect(text.contains("Reader: Not checked"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  }

  @Test func runtimeChecksAndFailureReportsExcludePrivateFields() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let book = folder.appendingPathComponent("synthetic-title-sensitive-seed.pdf")
    let fixtures = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Assets")
    try FileManager.default.copyItem(
      at: fixtures.appendingPathComponent("Practice notebook.pdf"), to: book)
    let history = DiagnosticHistory()
    let app = try AppState(
      folder: folder,
      samples: SyntheticPDFs(
        notebook: book, workbook: fixtures.appendingPathComponent("Practice workbook.pdf")),
      diagnostics: history)
    try await app.addPDF(
      book,
      details: PDFDetails(title: "private-page-seed", subject: nil, edition: nil, eligible: false))
    let day = StudyRecord.dayKey(.now)
    let invalid = StudyRecord(
      day: day, activity: .practice, provider: "private-provider-seed",
      subject: "private-subject-seed", attempt: .first, correct: 9, attempted: 1)
    await #expect(throws: (any Error).self) { try await app.save(invalid, original: nil) }
    let missing = folder.appendingPathComponent("private-backup-seed.sqlite")
    await app.restore(missing)
    await app.backup()
    let facts = await app.diagnosticFacts()
    let text = history.report(facts)
    #expect(text.contains("Database: Verified SQLite quick check and app schema"))
    #expect(text.contains("Verified when created"))
    #expect(text.contains("Current copy not rechecked"))
    #expect(text.contains("1 of 1 registered PDFs accessible"))
    #expect(text.contains("LENS-202"))
    #expect(text.contains("LENS-402"))
    for secret in [
      folder.path, "private-page-seed", "sensitive-seed", "private-provider-seed",
      "private-subject-seed", "private-backup-seed",
    ] {
      #expect(!text.contains(secret))
    }
    try FileManager.default.moveItem(at: book, to: folder.appendingPathComponent("moved.pdf"))
    let movedFacts = await app.diagnosticFacts()
    #expect(history.report(movedFacts).contains("0 of 1 registered PDFs accessible"))
  }

  @Test func debouncedPositionAndFailedFlushKeepLatestPendingPage() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try StudyStore(at: folder.appendingPathComponent("reader.sqlite"))
    let book = try db.registerPDF(
      fingerprint: String(repeating: "a", count: 64),
      path: "/synthetic/book.pdf", pageCount: 4,
      details: PDFDetails(title: "Test PDF", subject: nil, edition: nil, eligible: false))
    var failures = 0
    let saver = ReadingPositionSaver(io: StoreIO(db)) { _ in failures += 1 }
    saver.schedule(1, for: book.id)
    saver.schedule(2, for: book.id)
    #expect(try db.registeredPDF(book.id)?.pageIndex == 0)
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while try db.registeredPDF(book.id)?.pageIndex != 2, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try db.registeredPDF(book.id)?.pageIndex == 2)
    #expect(failures == 0)

    saver.schedule(9, for: book.id)
    #expect(throws: (any Error).self) { try saver.flush() }
    #expect(throws: (any Error).self) { try saver.flush() }
    #expect(try db.registeredPDF(book.id)?.pageIndex == 2)
    saver.schedule(3, for: book.id)
    try saver.flush()
    #expect(try db.registeredPDF(book.id)?.pageIndex == 3)
  }

  @Test func emptyRestoreClearsStaleReaderStateButFailedRestorePreservesIt() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let assets = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Assets")
    let notebook = assets.appendingPathComponent("Practice notebook.pdf")
    let copy = folder.appendingPathComponent("Sample copy.pdf")
    try FileManager.default.copyItem(at: notebook, to: copy)
    let app = try AppState(
      folder: folder,
      samples: SyntheticPDFs(
        notebook: notebook, workbook: assets.appendingPathComponent("Practice workbook.pdf")),
      diagnostics: DiagnosticHistory())
    let empty = try app.io.store.backup(in: app.backupFolder)
    let details = PDFDetails(title: "Sample", subject: nil, edition: nil, eligible: false)
    try await app.addPDF(copy, details: details)
    try await app.addPDF(notebook, details: details)
    let book = try #require(app.library.first)
    #expect(app.libraryNotice != nil)
    var bytes = try Data(contentsOf: copy)
    bytes[bytes.index(before: bytes.endIndex)] ^= 1
    try bytes.write(to: copy)
    await app.openReader(book.id)
    let previousError = try #require(app.readerProblem)
    await app.restore(folder.appendingPathComponent("missing.sqlite"))
    #expect(app.readerProblem == previousError)
    #expect(app.errorMessage != nil)
    #expect(app.library == [book])

    await app.restore(empty)
    await app.enterReader()
    #expect(app.library.isEmpty)
    #expect(app.selectedPDF == nil)
    #expect(app.reader == nil)
    #expect(app.readerProblem == nil)
    #expect(app.libraryNotice == nil)
    #expect(app.errorMessage == nil)
  }

}
