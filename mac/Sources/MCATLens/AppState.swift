import AppKit
import Observation
import PDFKit
import StudyStore

final class StoreIO: Sendable {
  private let queue = DispatchQueue(label: "local.mcatlens.study-data", qos: .userInitiated)
  let store: StudyStore
  init(_ store: StudyStore) { self.store = store }

  func perform<T: Sendable>(_ action: @escaping @Sendable (StudyStore) throws -> T) async throws
    -> T
  {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try action(self.store) }) }
    }
  }

  @discardableResult
  func finish<T>(_ action: (StudyStore) throws -> T) rethrows -> T {
    try queue.sync { try action(store) }
  }

  func flush() { queue.sync {} }
}

enum Screen: String, CaseIterable, Identifiable {
  case today = "Today"
  case reader = "Reader"
  case history = "History"
  case backups = "Backups"
  case planner = "Sample Planner"
  var id: Self { self }
  var symbol: String {
    switch self {
    case .today: "sun.max"
    case .reader: "book"
    case .history: "clock.arrow.circlepath"
    case .backups: "externaldrive"
    case .planner: "calendar"
    }
  }
}

@MainActor @Observable
final class AppState {
  let io: StoreIO
  let pdfSource: PDFSource
  private let plannerEnabled: Bool
  private(set) var planner: StudyPlanner?
  var screens: [Screen] { Screen.allCases.filter { $0 != .planner || planner != nil } }
  var isPilot: Bool { pdfSource.pilotFolder != nil }
  var isPersonal: Bool { io.store.isPersonalWorkspace }
  var pdfPickerMessage: String {
    if isPersonal { return "Choose a local, unlocked PDF up to 128 MiB." }
    if isPilot { return "Choose a generated PDF from this disposable workspace." }
    return "Choose one of the supplied synthetic PDFs or a copy."
  }
  var library: [RegisteredPDF] = []
  var libraryNotice: String?
  var selectedPDF: UUID?
  var manualChapters: [ChapterRange] = []
  @ObservationIgnored private lazy var positions = ReadingPositionSaver(io: io) {
    [weak self] error in
    self?.positionFailed(error)
  }
  let backupFolder: URL
  let diagnostics: DiagnosticHistory
  let sessionTimer: ManualSessions
  private var lastVerifiedBackup: Date?
  var screen = Screen.today
  var historyDate = Date()
  var report: DailyReport?
  var reportDay = ""
  var errorMessage: String?
  var notice: String?
  @ObservationIgnored var afterWrite: (() -> Void)?
  var busy = false {
    didSet {
      if !busy {
        afterWrite?()
        afterWrite = nil
      }
    }
  }
  var editor: EditorItem?
  var sessionEditor: SessionEditorItem?
  var reader: NotebookController?
  var readerProblem: String?
  private var generation = 0
  private(set) var restoreRevision = 0
  private(set) var restoreRefreshRequired = false
  private var restoring = false
  var canChangeRecords: Bool { !busy && !restoreRefreshRequired }
  private var restoredStateUnavailable: StudyError {
    StudyError("Finish the current action or reload the restored records first.")
  }

  convenience init(
    folder: URL, samples: SyntheticPDFs, diagnostics: DiagnosticHistory,
    pilot: Bool = false, workspace: DisposableWorkspace? = nil,
    sessionSample: (() throws -> SessionClockReading)? = nil
  ) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let filename = pilot ? DisposableWorkspace.personalDatabase : "Practice.sqlite"
    let store = try workspace?.openStore()
      ?? StudyStore(at: folder.appendingPathComponent(filename), includePlanner: !pilot)
    try self.init(
      store: store, samples: samples, diagnostics: diagnostics, pilotFolder: pilot ? folder : nil,
      sessionSample: sessionSample)
  }

  init(
    store: StudyStore, samples: SyntheticPDFs?, diagnostics: DiagnosticHistory,
    pilotFolder: URL? = nil, sessionSample: (() throws -> SessionClockReading)? = nil
  ) throws {
    self.diagnostics = diagnostics
    let io = StoreIO(store)
    self.io = io
    plannerEnabled = samples != nil && pilotFolder == nil && !store.isPersonalWorkspace && store.hasPlanner
    if plannerEnabled {
      do {
        planner = try StudyPlanner.loaded(io.finish { try $0.loadPlanner() })
      } catch {
        // Keep unrelated study data usable. Never seed over an unreadable planner.
        errorMessage = "The sample planner could not be verified. Keep the workspace and backups intact."
      }
    }
    sessionTimer = try ManualSessions(io: io, sample: sessionSample)
    pdfSource = PDFSource(
      samples: samples, pilotFolder: pilotFolder, allowsPersonalPDFs: store.isPersonalWorkspace)
    backupFolder = store.url.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
  }

  var date: Date { screen == .history ? historyDate : Date() }

  func refresh() async {
    guard !restoring, !restoreRefreshRequired else { return }
    generation += 1
    let token = generation
    let day = StudyRecord.dayKey(date)
    if reportDay != day { report = nil }
    do {
      let result = try await io.perform { try $0.report(day: day) }
      if generation == token && !restoring {
        report = result
        reportDay = day
      }
    } catch {
      diagnostics.record(.dailyRead)
      if generation == token && !restoring {
        report = nil
        errorMessage = error.localizedDescription
      }
    }
  }

  func save(_ value: StudyRecord, original: StudyRecord?) async throws {
    guard canChangeRecords else { throw restoredStateUnavailable }
    busy = true
    defer { busy = false }
    do {
      try await io.perform { store in
        if let original { try store.edit(original, to: value) } else { try store.add(value) }
      }
    } catch {
      diagnostics.record(.recordWrite)
      throw error
    }
    if screen == .history || value.day != StudyRecord.dayKey(Date()) {
      historyDate = StudyRecord.date(for: value.day) ?? historyDate
      screen = .history
    }
    await refresh()
    editor = nil
  }

  func delete(_ record: StudyRecord) async {
    guard canChangeRecords else { return }
    busy = true
    defer { busy = false }
    do {
      try await io.perform { try $0.delete(record) }
      await refresh()
    } catch {
      diagnostics.record(.recordDelete)
      errorMessage = error.localizedDescription
    }
  }

  func presentSession(_ mode: SessionEditorItem.Mode) async {
    guard canChangeRecords else { return }
    busy = true
    defer { busy = false }
    do {
      try await refreshLibrary()
      sessionEditor = SessionEditorItem(mode: mode)
    } catch { sessionFailure(error) }
  }

  func presentEditSession(_ id: UUID) async {
    guard canChangeRecords else { return }
    busy = true
    defer { busy = false }
    do {
      guard let detail = try await io.perform({ try $0.sessionDetail(id) })
      else { throw StudyError("This session is no longer available.") }
      try await refreshLibrary()
      sessionEditor = SessionEditorItem(mode: .edit(detail))
    } catch { sessionFailure(error) }
  }

  func saveSession(
    _ item: SessionEditorItem, context: SessionContext, start: Date,
    minutes: Int?, replaceTime: Bool, zone: TimeZone
  ) async throws {
    guard canChangeRecords else { throw restoredStateUnavailable }
    busy = true
    defer { busy = false }
    do {
      if case .start = item.mode {
        try sessionTimer.start(id: item.id, context: context, zone: zone)
      } else {
        let span: SessionSpan?
        if replaceTime {
          guard let minutes, (1...1440).contains(minutes)
          else { throw StudyError("Enter a duration from 1 through 1,440 minutes.") }
          let startMS = try SessionSpan.milliseconds(start)
          span = SessionSpan(startMS: startMS, endMS: startMS + Int64(minutes) * 60_000)
        } else {
          span = nil
        }
        let now = try SessionSpan.milliseconds(.now)
        let day = StudyRecord.dayKey(start, zone: zone)
        try await io.perform { store in
          if case .edit(let detail) = item.mode {
            try store.editSession(detail, context: context, replacement: span, now: now)
          } else if let span {
            try store.logSession(id: item.id, context: context, span: span, zone: zone, now: now)
          } else {
            throw StudyError("Enter a session duration.")
          }
        }
        if replaceTime, screen != .reader, day != StudyRecord.dayKey(.now) {
          historyDate = StudyRecord.date(for: day) ?? historyDate
          screen = .history
        }
      }
      sessionEditor = nil
      await refresh()
    } catch {
      diagnostics.record(.sessionWrite)
      throw error
    }
  }

  func removeCompletedSession(_ entry: SessionDayEntry) async {
    guard canChangeRecords else { return }
    busy = true
    defer { busy = false }
    do {
      try await io.perform { store in
        guard let current = try store.sessionDetail(entry.id), current.session == entry.session
        else { throw StudyError("This session changed. Reopen History before deleting.") }
        try store.deleteSession(current)
      }
      await refresh()
    } catch { sessionFailure(error) }
  }

  func sessionFailure(_ error: Error) {
    diagnostics.record(.sessionWrite)
    errorMessage = error.localizedDescription
  }

  func pauseForBoundary() -> Bool {
    // At this boundary there is no usable session state to write.
    guard !restoring, !restoreRefreshRequired else { return true }
    do {
      try sessionTimer.pause()
      return true
    } catch {
      sessionFailure(error)
      return false
    }
  }

  private func positionFailed(_ error: Error) {
    diagnostics.record(.readerSave)
    errorMessage = "Reading position is still unsaved. " + error.localizedDescription
  }

  func flushPositions() -> Bool {
    do {
      try positions.flush()
      return true
    } catch {
      positionFailed(error)
      return false
    }
  }

  func refreshLibrary() async throws {
    guard !restoring, !restoreRefreshRequired else { return }
    let revision = restoreRevision
    let books = try await io.perform { try $0.registeredPDFs() }
    guard revision == restoreRevision, !restoring else { return }
    library = books
  }

  func enterReader() async {
    guard canChangeRecords, reader == nil else { return }
    let revision = restoreRevision
    do {
      try await refreshLibrary()
      guard revision == restoreRevision, canChangeRecords else { return }
      if let book = library.first(where: { $0.id == selectedPDF }) ?? library.first {
        await openReader(book.id)
      }
    } catch {
      guard revision == restoreRevision, canChangeRecords else { return }
      diagnostics.record(.readerOpen)
      readerProblem = error.localizedDescription
    }
  }

  func addPDF(_ url: URL, details: PDFDetails) async throws {
    guard canChangeRecords, flushPositions() else { throw StudyError("Finish the current Reader operation first.") }
    libraryNotice = nil
    busy = true
    defer { busy = false }
    let pdf = try await pdfSource.load(url)
    let (result, wasRegistered) = try await io.perform { store in
      // Check persisted identity, not the possibly unrefreshed library.
      let wasRegistered = try store.registeredPDFs().contains { $0.fingerprint == pdf.fingerprint }
      let result = try store.registerPDF(
        fingerprint: pdf.fingerprint, path: url.path, pageCount: pdf.pageCount, details: details)
      return (result, wasRegistered)
    }
    try await refreshLibrary()
    let differentPath = result.path != url.path
    if wasRegistered || differentPath {
      libraryNotice =
        "Already registered. Existing details were kept. Use Edit details… to change them."
        + (differentPath ? " Use Relink… to change its location." : "")
    }
    if differentPath {
      await loadReader(result.id, relink: nil)
    } else {
      let chapters = try await io.perform { try $0.chapters(result.id) }
      try showPDF(pdf, book: result, chapters: chapters)
    }
  }

  func updatePDF(_ id: UUID, details: PDFDetails) async throws {
    guard canChangeRecords else { throw restoredStateUnavailable }
    libraryNotice = nil
    busy = true
    defer { busy = false }
    try await io.perform { try $0.updatePDF(id, details: details) }
    try await refreshLibrary()
  }

  func openReader(_ id: UUID, relink: URL? = nil) async {
    guard canChangeRecords, flushPositions() else { return }
    libraryNotice = nil
    busy = true
    defer { busy = false }
    await loadReader(id, relink: relink)
  }

  private func loadReader(_ id: UUID, relink: URL?) async {
    do {
      let (book, chapters) = try await io.perform { store in
        guard let book = try store.registeredPDF(id) else {
          throw StudyError("This PDF is no longer registered.")
        }
        return (book, try store.chapters(id))
      }
      let pdf = try await pdfSource.load(relink ?? URL(fileURLWithPath: book.path))
      guard pdf.fingerprint == book.fingerprint else {
        throw StudyError("This file is a different PDF or edition. Register it separately.")
      }
      guard pdf.pageCount == book.pageCount else {
        throw StudyError("The PDF page count no longer matches its registration.")
      }
      if let relink {
        try await io.perform {
          try $0.relinkPDF(
            id, fingerprint: book.fingerprint, pageCount: book.pageCount, path: relink.path)
        }
        try await refreshLibrary()
      }
      try showPDF(pdf, book: book, chapters: chapters)
    } catch {
      diagnostics.record(.readerOpen)
      if relink != nil && reader != nil {
        errorMessage = error.localizedDescription
      } else if flushPositions() {
        reader?.stop()
        reader = nil
        selectedPDF = id
        manualChapters = []
        readerProblem = error.localizedDescription
      }
    }
  }

  private func showPDF(_ pdf: PDFSource.Validated, book: RegisteredPDF, chapters: [ChapterRange])
    throws
  {
    guard let document = PDFDocument(data: pdf.data), document.pageCount == book.pageCount else {
      throw StudyError("The PDF could not be displayed.")
    }
    guard flushPositions() else { return }
    // A layout notification may have saved another page while the load ran.
    let page = selectedPDF == book.id ? reader?.page ?? book.pageIndex : book.pageIndex
    let next = NotebookController(document: document, savedPage: page) { [weak self] pageIndex in
      self?.positions.schedule(pageIndex, for: book.id)
    }
    reader?.stop()
    selectedPDF = book.id
    manualChapters = chapters
    reader = next
    readerProblem = nil
  }

  func closeReader() {
    guard canChangeRecords, flushPositions() else { return }
    libraryNotice = nil
    reader?.stop()
    reader = nil
    selectedPDF = nil
    manualChapters = []
    readerProblem = nil
  }

  func saveChapter(_ chapter: ChapterRange) async throws {
    guard canChangeRecords else { throw restoredStateUnavailable }
    busy = true
    defer { busy = false }
    try await io.perform { try $0.saveChapter(chapter) }
    manualChapters = try await io.perform { try $0.chapters(chapter.resourceID) }
  }

  func removeChapter(_ chapter: ChapterRange) async throws {
    guard canChangeRecords else { throw restoredStateUnavailable }
    busy = true
    defer { busy = false }
    try await io.perform { try $0.removeChapter(chapter) }
    manualChapters = try await io.perform { try $0.chapters(chapter.resourceID) }
  }

  @discardableResult
  func approvePlanner(_ id: UUID, afterCommit: @Sendable @escaping () throws -> Void = {}) async -> Bool {
    guard canChangeRecords, let planner, let expected = planner.head,
      let review = planner.review(id) else { return false }
    busy = true
    defer { busy = false }
    let candidate = review.snapshot
    do {
      let saved = try await io.perform { store in
        let saved = try store.approvePlanner(candidate, replacing: expected, decision: id)
        try afterCommit()
        return saved
      }
      planner.publish(review, saved: saved)
      return true
    } catch {
      // A lost acknowledgement is not proof of rollback. Read once, never replay.
      planner.invalidatePreview()
      do {
        let actual = try await io.perform { try $0.loadPlanner() }
        if actual.generation == id && actual.snapshot == candidate {
          planner.publish(review, saved: actual)
          return true
        }
        if actual == expected {
          errorMessage = "The plan was not saved. Your approved plan is unchanged. Preview again to retry."
        } else {
          self.planner = try StudyPlanner.loaded(actual)
          errorMessage = "The saved plan changed. Review the reloaded plan before editing."
        }
      } catch {
        self.planner = nil
        if screen == .planner { screen = .today }
        errorMessage = "Could not confirm the saved plan. Reopen the workspace before editing the planner."
      }
      return false
    }
  }

  func backup() async {
    guard canChangeRecords, pauseForBoundary(), flushPositions() else { return }
    busy = true
    defer { busy = false }
    do {
      let folder = backupFolder
      let url = try await io.perform { try $0.backup(in: folder) }
      lastVerifiedBackup = .now
      notice = "Verified backup saved as " + url.lastPathComponent
    } catch {
      diagnostics.record(.backup)
      errorMessage = error.localizedDescription
    }
  }

  func restore(_ url: URL) async {
    guard canChangeRecords else { return }
    if let folder = pdfSource.pilotFolder, !DisposableWorkspace.contains(url, in: folder) {
      errorMessage = "Choose a backup from this disposable workspace."
      return
    }
    guard sessionTimer.draft == nil else {
      errorMessage = "Save or discard the unfinished session before restoring a backup."
      return
    }
    guard flushPositions() else { return }
    busy = true
    restoring = true
    generation += 1
    let displayed = reader
    displayed?.pausePositionObservation()
    defer {
      displayed?.resumePositionObservation()
      restoring = false
      busy = false
    }

    let safety: URL
    do {
      let folder = backupFolder
      safety = try await io.perform { try $0.restore(from: url, safetyFolder: folder) }
    } catch {
      diagnostics.record(.restore)
      errorMessage = error.localizedDescription
      return
    }

    // StudyStore returns only after GRDB's synchronous write confirms commit.
    // Publish the result and invalidate prior data before any refresh can suspend.
    displayed?.stop()
    reader = nil
    selectedPDF = nil
    manualChapters = []
    readerProblem = nil
    libraryNotice = nil
    library = []
    report = nil
    reportDay = ""
    planner?.invalidatePreview()
    planner = nil
    sessionTimer.replaceLoadedDraft(nil)
    editor = nil
    sessionEditor = nil
    errorMessage = nil
    lastVerifiedBackup = .now
    notice = "Backup restored. Previous records are in " + safety.lastPathComponent
    restoreRevision += 1
    restoreRefreshRequired = true
    await reloadRestoredState()
  }

  func retryRestoreRefresh() async {
    guard !busy, restoreRefreshRequired else { return }
    busy = true
    defer { busy = false }
    await reloadRestoredState()
  }

  private func reloadRestoredState() async {
    let day = StudyRecord.dayKey(date)
    do {
      let loadPlanner = plannerEnabled
      let (draft, books, theReport, head) = try await io.perform { store in
        (try store.unfinishedSession(), try store.registeredPDFs(), try store.report(day: day),
         loadPlanner ? try store.loadPlanner() : nil)
      }
      planner = try head.map(StudyPlanner.loaded)
      sessionTimer.replaceLoadedDraft(draft)
      library = books
      if day == StudyRecord.dayKey(date) {
        report = theReport
        reportDay = day
      }
      restoreRefreshRequired = false
      if reportDay != StudyRecord.dayKey(date) {
        Task { await refresh() }
      }
    } catch {
      // Retry reads only. Keep the committed notice and backup location visible.
      diagnostics.record(.restoreRefresh)
    }
  }

  func diagnosticFacts() async -> DiagnosticFacts {
    var facts = DiagnosticFacts(lastVerifiedBackup: lastVerifiedBackup)
    do {
      let (schema, books) = try await io.perform { try $0.checkForDiagnostics() }
      var accessible = 0
      for book in books {
        let pdf = try? await pdfSource.load(URL(fileURLWithPath: book.path))
        if pdf?.fingerprint == book.fingerprint { accessible += 1 }
      }
      facts.database = .verified(schema: schema)
      facts.accessibleResources = accessible
      facts.totalResources = books.count
    } catch {
      diagnostics.record(.diagnosticRead)
      facts.database = .unavailable
    }
    return facts
  }

}

struct EditorItem: Identifiable {
  let id = UUID()
  var original: StudyRecord?
}
