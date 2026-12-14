import PDFKit
import StudyStore
import SwiftUI

@MainActor @Observable
final class NotebookController: NSViewController {
  let pdf = PDFView()
  var page: Int
  let count: Int
  let outline: [(pageIndex: Int, title: String)]
  private let save: (Int) -> Void
  private var observing = false
  private var stopped = false
  private var observationPaused = false

  init(document: PDFDocument, savedPage: Int, save: @escaping (Int) -> Void) {
    count = document.pageCount
    page = savedPage
    outline = Self.chapterStarts(document)
    self.save = save
    super.init(nibName: nil, bundle: nil)
    pdf.displayMode = .singlePageContinuous
    pdf.displayDirection = .vertical
    pdf.autoScales = true
    pdf.document = document
  }
  required init?(coder: NSCoder) { nil }
  override func loadView() { view = pdf }

  override func viewDidAppear() {
    super.viewDidAppear()
    guard !stopped else { return }
    pdf.layoutDocumentView()
    go(page)
    observePageChanges()
  }
  override func viewWillDisappear() {
    super.viewWillDisappear()
    unobserve()
  }
  private func observePageChanges() {
    guard !stopped, !observing, !observationPaused else { return }
    observing = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdf)
  }

  func pausePositionObservation() {
    observationPaused = true
    unobserve()
  }

  func resumePositionObservation() {
    guard observationPaused, !stopped else { return }
    observationPaused = false
    if pdf.window != nil {
      observePageChanges()
      pageChanged()
    }
  }

  private func unobserve() {
    NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: pdf)
    observing = false
  }
  func stop() {
    stopped = true
    unobserve()
  }
  func go(_ index: Int) {
    if let target = pdf.document?.page(at: index) { pdf.go(to: target) }
  }
  @objc private func pageChanged() {
    guard !stopped, !observationPaused, let current = pdf.currentPage, let document = pdf.document else { return }
    let index = document.index(for: current)
    guard index >= 0, index < document.pageCount, index != page else { return }
    page = index
    save(index)
  }

  var pdfLabel: String? {
    guard let label = pdf.document?.page(at: page)?.label,
      !label.isEmpty, label != String(page + 1)
    else { return nil }
    return label
  }

  func chapter(at index: Int, manual: [ChapterRange]) -> String? {
    manual.first { ($0.firstIndex...$0.lastIndex).contains(index) }?.title
      ?? outline.last { $0.pageIndex <= index }?.title
  }

  private static func chapterStarts(_ document: PDFDocument) -> [(Int, String)] {
    guard let root = document.outlineRoot else { return [] }
    var starts: [Int: String] = [:]
    // Chapter mapping uses top-level in-document destinations. Nested outline
    // entries are subheadings, and external links cannot establish a chapter.
    for index in 0..<root.numberOfChildren {
      guard let entry = root.child(at: index),
        let page = entry.destination?.page,
        let title = entry.label?.trimmingCharacters(in: .whitespacesAndNewlines),
        !title.isEmpty
      else { continue }
      let pageIndex = document.index(for: page)
      if (0..<document.pageCount).contains(pageIndex), starts[pageIndex] == nil {
        starts[pageIndex] = title
      }
    }
    return starts.sorted { $0.key < $1.key }
  }

}

private struct NotebookView: NSViewControllerRepresentable {
  let controller: NotebookController
  func makeNSViewController(context: Context) -> NotebookController { controller }
  func updateNSViewController(_ controller: NotebookController, context: Context) {}
}

struct ReaderPane: View {
  @Bindable var app: AppState
  @ViewState private var details: PDFEditor?
  @ViewState private var chapter: ChapterEditor?
  @ViewState private var tutorPrompt: TutorPromptController?

  var body: some View {
    HSplitView {
      library.frame(minWidth: 180, idealWidth: 216, maxWidth: 295)
      readingView.frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
    }
    .task { await app.enterReader() }
    .onDisappear { _ = app.flushPositions() }
    .sheet(item: $details) { editor in
      PDFDetailsForm(editor: editor) { fields in
        if let book = editor.book {
          try await app.updatePDF(book.id, details: fields)
        } else if let url = editor.url {
          try await app.addPDF(url, details: fields)
        }
      }
    }
    .sheet(item: $chapter) { editor in
      ChapterForm(editor: editor, app: app)
    }
    .sheet(item: $tutorPrompt) { controller in
      TutorPromptSheet(controller: controller)
    }
  }

  private var library: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("PDF Library").font(.headline)
        Spacer()
        Menu {
          if !app.isPilot, !app.isPersonal, let samples = app.pdfSource.samples {
            Button("Practice notebook") { details = PDFEditor(url: samples.notebook) }
            Button("Practice workbook") { details = PDFEditor(url: samples.workbook) }
          }
          Button(app.isPilot || app.isPersonal ? "Choose a PDF…" : "Choose a sample copy…") {
            if let url = chooseFile() { details = PDFEditor(url: url) }
          }
        } label: {
          Label("Register PDF", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
      }.padding(12)
      ReaderLibraryList(
        app: app,
        onEditDetails: { details = PDFEditor(book: $0) },
        onRelink: { relink($0) }
      )
      if let notice = app.libraryNotice {
        Text(notice).font(.caption).foregroundStyle(.secondary).padding(10)
      }
    }
  }

  private var selected: RegisteredPDF? {
    app.library.first { $0.id == app.selectedPDF }
  }

  private var readingView: some View {
    VStack(spacing: 0) {
      if let reader = app.reader, let book = selected {
        ReaderHeaderBar(
          book: book,
          reader: reader,
          manualChapters: app.manualChapters,
          onEditDetails: { details = PDFEditor(book: book) },
          onRelink: { relink(book.id) },
          onAssignChapter: {
            chapter = ChapterEditor(book: book, page: reader.page, chapters: app.manualChapters)
          },
          onTutorPrompt: {
            let snapshot = TutorPromptSnapshot.capture(
              reader: reader, book: book, manualChapters: app.manualChapters)
            tutorPrompt = TutorPromptController(snapshot: snapshot)
          },
          onClosePDF: { app.closeReader() }
        )
        Divider()
        NotebookView(controller: reader).id(ObjectIdentifier(reader))
      } else if let problem = app.readerProblem {
        ReaderUnavailableView(
          problem: problem,
          canActOnSelection: selected != nil,
          onRetry: {
            if let selected { Task { await app.openReader(selected.id) } }
          },
          onRelink: {
            if let selected { relink(selected.id) }
          }
        )
      } else {
        ContentUnavailableView(
          app.library.isEmpty
            ? (app.isPilot || app.isPersonal ? "Register a PDF" : "Register a sample PDF")
            : "Select a PDF",
          systemImage: "book",
          description: Text(
            app.library.isEmpty
              ? app.pdfPickerMessage
              : "Choose a registered document in the library."))
      }
    }
  }

  private func relink(_ id: UUID) {
    if let url = chooseFile() { Task { await app.openReader(id, relink: url) } }
  }

  private func chooseFile() -> URL? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf]
    panel.message = app.pdfPickerMessage
    panel.directoryURL = app.pdfSource.pilotFolder
    return panel.runModal() == .OK ? panel.url : nil
  }
}

struct ReaderLibraryList: View {
  @Bindable var app: AppState
  let onEditDetails: (RegisteredPDF) -> Void
  let onRelink: (UUID) -> Void

  var body: some View {
    List(app.library, selection: librarySelection) { book in
      VStack(alignment: .leading, spacing: 3) {
        Text(book.title).lineLimit(2)
        Text(book.eligible ? "Study eligible" : "Reference only")
          .font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 3)
      .contentShape(Rectangle())
      .contextMenu {
        Button("Edit details…") { onEditDetails(book) }
        Button("Relink…") { onRelink(book.id) }
      }
    }
  }

  var librarySelection: Binding<UUID?> {
    Binding(
      get: { app.selectedPDF },
      set: { newID in
        guard let newID, newID != app.selectedPDF || app.reader == nil else { return }
        Task { await app.openReader(newID) }
      }
    )
  }
}

struct ReaderUnavailableView: View {
  let problem: String
  let canActOnSelection: Bool
  let onRetry: () -> Void
  let onRelink: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label("PDF unavailable", systemImage: "doc.questionmark")
    } description: {
      Text(problem)
    } actions: {
      if canActOnSelection {
        Button("Retry", action: onRetry)
        Button("Relink…", action: onRelink)
      }
    }
  }
}

struct ReaderHeaderBar: View {
  let book: RegisteredPDF
  let reader: NotebookController
  let manualChapters: [ChapterRange]
  let onEditDetails: () -> Void
  let onRelink: () -> Void
  let onAssignChapter: () -> Void
  let onTutorPrompt: () -> Void
  let onClosePDF: () -> Void

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack {
        titleBlock
          .frame(minWidth: 140, alignment: .leading)
        Spacer(minLength: 12)
        pageControls
        tutorPromptButton
        actionsMenu
      }
      VStack(alignment: .leading, spacing: 8) {
        titleBlock
        HStack {
          pageControls
          Spacer(minLength: 8)
          tutorPromptButton
          actionsMenu
        }
      }
    }
    .padding(12)
  }

  private var titleBlock: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(book.title).font(.headline).lineLimit(1)
      let subject = book.subject ?? "Unknown subject"
      let chapterTitle = reader.chapter(at: reader.page, manual: manualChapters) ?? "Unknown chapter"
      Text("\(subject) · \(chapterTitle)").font(.callout).foregroundStyle(.secondary)
        .lineLimit(2)
    }
  }

  @ViewBuilder
  private var pageControls: some View {
    Button {
      reader.go(reader.page - 1)
    } label: {
      Image(systemName: "chevron.left")
    }
    .disabled(reader.page == 0).help("Previous PDF page")
    VStack(spacing: 3) {
      Text("PDF page \(reader.page + 1) of \(reader.count)").monospacedDigit().fixedSize()
      if let label = reader.pdfLabel {
        Text("Label: \(label)").font(.caption).foregroundStyle(.secondary).fixedSize()
      }
    }
    Button {
      reader.go(reader.page + 1)
    } label: {
      Image(systemName: "chevron.right")
    }
    .disabled(reader.page + 1 >= reader.count).help("Next PDF page")
  }

  private var tutorPromptButton: some View {
    Button {
      onTutorPrompt()
    } label: {
      Label("Tutor Prompt", systemImage: "text.bubble")
        .lineLimit(1)
    }
    .fixedSize()
    .help("Prepare an editable tutoring prompt from the selected text")
  }

  private var actionsMenu: some View {
    Menu {
      Button("Edit details…") { onEditDetails() }
      Button("Relink…") { onRelink() }
      Button("Assign chapter…") { onAssignChapter() }
      Button("Zoom in") { reader.pdf.zoomIn(nil) }
      Button("Zoom out") { reader.pdf.zoomOut(nil) }
      Button("Close PDF") { onClosePDF() }
    } label: {
      Label("PDF actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }
    .fixedSize()
  }
}
