import AppKit
import PDFKit
import StudyStore
import SwiftUI
import Testing

@testable import MCATLens

@MainActor struct ReaderUITests {
  private var assetsFolder: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Assets")
  }

  private func makeBook(
    id: UUID = UUID(),
    title: String,
    subject: String? = "Chemistry",
    pageCount: Int,
    pageIndex: Int = 0
  ) throws -> RegisteredPDF {
    let payload: [String: Any] = [
      "id": id.uuidString,
      "fingerprint": String(repeating: "f", count: 64),
      "path": "/private/synthetic/\(id.uuidString).pdf",
      "pageCount": pageCount,
      "pageIndex": pageIndex,
      "title": title,
      "subject": subject as Any,
      "edition": "Synthetic 1",
      "eligible": true,
    ].compactMapValues { $0 is NSNull ? nil : $0 }
    let data = try JSONSerialization.data(withJSONObject: payload)
    return try JSONDecoder().decode(RegisteredPDF.self, from: data)
  }

  private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
    var result: [T] = []
    if let match = root as? T {
      result.append(match)
    }
    for subview in root.subviews {
      result.append(contentsOf: descendants(of: type, in: subview))
    }
    return result
  }

  private func host<V: View>(_ view: V, size: NSSize) -> NSHostingView<V> {
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    return hosting
  }

  @Test func tutorPromptToolbarAdaptsWithoutOverflowAtMinimumReaderWidth() throws {
    let url = assetsFolder.appendingPathComponent("Practice notebook.pdf")
    let document = try #require(PDFDocument(url: url))
    let controller = NotebookController(document: document, savedPage: 0) { _ in }
    let book = try makeBook(
      title: "MCAT Comprehensive Biochemistry & General Chemistry Notebook",
      subject: "Biochemistry",
      pageCount: document.pageCount
    )

    let header = ReaderHeaderBar(
      book: book,
      reader: controller,
      manualChapters: [],
      onEditDetails: {},
      onRelink: {},
      onAssignChapter: {},
      onTutorPrompt: {},
      onClosePDF: {}
    )

    let narrow = host(header.frame(width: 390), size: NSSize(width: 390, height: 160))
    let wide = host(header.frame(width: 900), size: NSSize(width: 900, height: 160))

    // At 390pt (minimum readingView width), ViewThatFits selects the 2-row layout
    // which fits within 390pt and is taller than the 1-row wide layout.
    #expect(narrow.fittingSize.width <= 390)
    #expect(narrow.fittingSize.height > wide.fittingSize.height)
    #expect(wide.fittingSize.width <= 900)
  }

  @Test func tutorPromptSheetFitsWithinConfiguredWidth() throws {
    let url = assetsFolder.appendingPathComponent("Practice notebook.pdf")
    let document = try #require(PDFDocument(url: url))
    let match = try #require(document.findString("Reading a graph", withOptions: []).first)
    let book = try makeBook(title: "Notebook", subject: "Chemistry", pageCount: document.pageCount)
    let snapshot = TutorPromptSnapshot.capture(
      selection: match, document: document, book: book, chapterAtPage: { _ in "Graphs" })
    let controller = TutorPromptController(
      snapshot: snapshot,
      copyToClipboard: { _ in true },
      openURL: { _ in true }
    )

    let hosting = host(TutorPromptSheet(controller: controller), size: NSSize(width: 640, height: 480))
    #expect(hosting.fittingSize.width <= 640)
  }

  @Test func libraryListCoversFullRowWidthAndRestoresSavedPageViaSelectionBinding() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let notebookURL = assetsFolder.appendingPathComponent("Practice notebook.pdf")
    let workbookURL = assetsFolder.appendingPathComponent("Practice workbook.pdf")
    let samples = SyntheticPDFs(notebook: notebookURL, workbook: workbookURL)
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())

    try await app.addPDF(
      notebookURL,
      details: PDFDetails(title: "Notebook A", subject: "Chemistry", edition: "1", eligible: true))
    try await app.addPDF(
      workbookURL,
      details: PDFDetails(title: "Workbook B", subject: "Physics", edition: "1", eligible: true))
    #expect(app.library.count == 2)

    let firstBook = app.library[0]
    let secondBook = app.library[1]

    // Host ReaderLibraryList to verify headless NSTableView full-row geometry.
    let libraryList = ReaderLibraryList(app: app, onEditDetails: { _ in }, onRelink: { _ in })
    let hosting = host(libraryList, size: NSSize(width: 240, height: 400))
    let tableView = try #require(descendants(of: NSTableView.self, in: hosting).first)
    #expect(tableView.numberOfRows == 2)
    let row0Rect = tableView.rect(ofRow: 0)
    let row1Rect = tableView.rect(ofRow: 1)
    #expect(row0Rect.width == tableView.bounds.width)
    #expect(row1Rect.width == tableView.bounds.width)
    #expect(row0Rect.height > 0)
    #expect(row1Rect.height > 0)

    // Exercise the List selection binding to open, persist page via StudyStore, switch, and restore.
    libraryList.librarySelection.wrappedValue = firstBook.id
    for _ in 0..<40 {
      if app.selectedPDF == firstBook.id, app.reader != nil { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(app.selectedPDF == firstBook.id)
    #expect(app.reader?.page == 0)

    // Persist page 2 for firstBook using the supported StudyStore page-position API.
    _ = try await app.io.perform { try $0.savePage(2, for: firstBook.id) }

    libraryList.librarySelection.wrappedValue = secondBook.id
    for _ in 0..<40 {
      if app.selectedPDF == secondBook.id, app.reader != nil { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(app.selectedPDF == secondBook.id)

    libraryList.librarySelection.wrappedValue = firstBook.id
    for _ in 0..<40 {
      if app.selectedPDF == firstBook.id, app.reader?.page == 2 { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(app.selectedPDF == firstBook.id)
    #expect(app.reader?.page == 2)
    app.closeReader()
  }

  @Test func unavailableSelectedDocumentCanRetryViaSelectionBindingAndUnavailableView() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let notebookSource = assetsFolder.appendingPathComponent("Practice notebook.pdf")
    let tempPDF = folder.appendingPathComponent("Retryable.pdf")
    try FileManager.default.copyItem(at: notebookSource, to: tempPDF)

    let samples = SyntheticPDFs(notebook: notebookSource, workbook: notebookSource)
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
    try await app.addPDF(
      tempPDF,
      details: PDFDetails(title: "Retryable PDF", subject: "Biology", edition: "1", eligible: true))
    let book = try #require(app.library.first)

    // Remove the file so opening fails while AppState retains selectedPDF and reader == nil.
    try FileManager.default.removeItem(at: tempPDF)
    await app.openReader(book.id)
    #expect(app.selectedPDF == book.id)
    #expect(app.reader == nil)
    #expect(app.readerProblem != nil)

    // Verify ReaderUnavailableView hosts cleanly with the problem text.
    let unavailable = ReaderUnavailableView(
      problem: app.readerProblem ?? "",
      canActOnSelection: true,
      onRetry: {},
      onRelink: {}
    )
    let unavailableHosting = host(unavailable, size: NSSize(width: 420, height: 260))
    #expect(unavailableHosting.fittingSize.width <= 420)

    // Restore the file and retry via the selection binding for the same selectedPDF.
    try FileManager.default.copyItem(at: notebookSource, to: tempPDF)
    let libraryList = ReaderLibraryList(app: app, onEditDetails: { _ in }, onRelink: { _ in })
    libraryList.librarySelection.wrappedValue = book.id
    for _ in 0..<40 {
      if app.reader != nil, app.readerProblem == nil { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(app.selectedPDF == book.id)
    #expect(app.reader != nil)
    #expect(app.readerProblem == nil)
    app.closeReader()
  }

  @Test func registrationReplayReportsRetainedDetailsAndPreservesSavedPage() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let notebook = assetsFolder.appendingPathComponent("Practice notebook.pdf")
    let workbook = assetsFolder.appendingPathComponent("Practice workbook.pdf")
    let copy = folder.appendingPathComponent("Notebook copy.pdf")
    try FileManager.default.copyItem(at: notebook, to: copy)
    let samples = SyntheticPDFs(notebook: notebook, workbook: workbook)
    let original = PDFDetails(title: "Notebook", subject: "Chemistry", edition: "1", eligible: true)
    let changed = PDFDetails(title: "Other title", subject: "Physics", edition: "2", eligible: false)
    let originalID: UUID
    do {
      let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
      try await app.addPDF(notebook, details: original)
      let book = try #require(app.library.first)
      originalID = book.id
      #expect(app.library.count == 1)
      #expect(app.libraryNotice == nil)
      app.closeReader()
      _ = try await app.io.perform { try $0.savePage(2, for: book.id) }
    }

    // A fresh AppState has not yet refreshed its in-memory library.
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
    #expect(app.library.isEmpty)
    let books = try await app.io.perform { try $0.registeredPDFs() }
    let saved = try #require(books.first)
    #expect(saved.id == originalID)
    #expect(saved.pageIndex == 2)
    let message = "Already registered. Existing details were kept. Use Edit details… to change them."

    try await app.addPDF(notebook, details: original)
    #expect(app.libraryNotice == message)
    #expect(app.library == [saved])
    #expect(app.selectedPDF == saved.id)
    #expect(app.reader?.page == 2)

    try await app.addPDF(notebook, details: changed)
    #expect(app.libraryNotice == message)
    #expect(app.library == [saved])
    #expect(app.selectedPDF == saved.id)
    #expect(app.reader?.page == 2)

    try await app.addPDF(copy, details: changed)
    #expect(app.libraryNotice == message + " Use Relink… to change its location.")
    #expect(app.library == [saved])
    #expect(app.selectedPDF == saved.id)
    #expect(app.reader?.page == 2)

    try await app.addPDF(workbook, details: changed)
    #expect(app.libraryNotice == nil)
    #expect(app.library.count == 2)
    #expect(app.library.contains(saved))
    let selected = try #require(app.library.first { $0.id == app.selectedPDF })
    #expect(selected.id != saved.id)
    #expect(selected.title == changed.title)
    #expect(app.reader?.page == 0)
    app.closeReader()
  }

  @Test func registrationNoticeClearsOnSubsequentReaderActions() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let notebook = assetsFolder.appendingPathComponent("Practice notebook.pdf")
    let workbook = assetsFolder.appendingPathComponent("Practice workbook.pdf")
    let copy = folder.appendingPathComponent("Notebook copy.pdf")
    try FileManager.default.copyItem(at: notebook, to: copy)
    let samples = SyntheticPDFs(notebook: notebook, workbook: workbook)
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
    let original = PDFDetails(title: "Notebook", subject: "Chemistry", edition: "1", eligible: true)
    let changed = PDFDetails(title: "Edited", subject: nil, edition: "2", eligible: false)
    try await app.addPDF(notebook, details: original)
    let book = try #require(app.library.first)
    try await app.addPDF(workbook, details: changed)
    let otherID = try #require(app.selectedPDF)

    try await app.addPDF(notebook, details: original)
    #expect(app.libraryNotice != nil)
    await app.openReader(otherID)
    #expect(app.selectedPDF == otherID)
    #expect(app.libraryNotice == nil)

    try await app.addPDF(notebook, details: changed)
    #expect(app.libraryNotice != nil)
    try await app.updatePDF(book.id, details: changed)
    #expect(app.libraryNotice == nil)
    let edited = try #require(app.library.first { $0.id == book.id })
    #expect(edited.title == changed.title)
    #expect(edited.subject == changed.subject)
    #expect(edited.edition == changed.edition)
    #expect(edited.eligible == changed.eligible)

    try await app.addPDF(copy, details: original)
    #expect(app.libraryNotice != nil)
    await app.openReader(book.id, relink: copy)
    #expect(app.libraryNotice == nil)
    #expect(app.library.first { $0.id == book.id }?.path == copy.path)
    #expect(app.reader != nil)

    try await app.addPDF(copy, details: changed)
    #expect(app.libraryNotice != nil)
    app.closeReader()
    #expect(app.libraryNotice == nil)

    try await app.addPDF(copy, details: changed)
    #expect(app.libraryNotice != nil)
    let missing = folder.appendingPathComponent("Missing.pdf")
    do {
      try await app.addPDF(missing, details: changed)
      Issue.record("Registration of a missing PDF unexpectedly succeeded.")
    } catch {
      #expect(app.libraryNotice == nil)
    }
    app.closeReader()
  }
}
