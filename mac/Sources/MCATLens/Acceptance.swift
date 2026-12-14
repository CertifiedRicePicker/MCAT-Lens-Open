#if PHASE1_ACCEPTANCE
  import AppKit
  import StudyStore

  @MainActor final class AcceptanceSessionClock {
    static let shared = AcceptanceSessionClock()
    var seconds: Int64 = 0
    var wallOffset: Int64 = 0
    func sample() throws -> SessionClockReading {
      let date = StudyRecord.date(for: "2026-12-10", zone: .gmt)!
      return SessionClockReading(
        wallMS: try SessionSpan.milliseconds(date) + (seconds + wallOffset) * 1000,
        awakeMS: seconds * 1000, continuousMS: seconds * 1000)
    }
  }

  // Only the separate verification bundle includes this driver. Both launches
  // use the real window, PDFView, save/edit actions and normal quit path.
  @MainActor
  func runAcceptance(_ app: AppState, window: NSWindow, folder: URL) {
    func emit(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
    func check(_ value: Bool, _ issue: String) throws { if !value { throw StudyError(issue) } }
    func readPage() -> Int? {
      guard let view = app.reader?.pdf, let current = view.currentPage else { return nil }
      return view.document?.index(for: current)
    }
    func waitForReader(id: UUID, page: Int) async throws {
      for _ in 0..<60 {
        if app.selectedPDF == id, app.reader?.pdf.window === window, readPage() == page { return }
        try await Task.sleep(for: .milliseconds(50))
      }
      throw StudyError("Reader expected page \(page+1), found \(String(describing:readPage())).")
    }
    func requireBook(_ title: String) throws -> RegisteredPDF {
      guard let book = try app.io.store.registeredPDFs().first(where: { $0.title == title }) else {
        throw StudyError("Test registration missing.")
      }
      return book
    }
    Task {
      do {
        // SwiftUI and activation each schedule a first refresh. Wait for the visible result.
        for _ in 0..<80 {
          if window.isVisible && app.report != nil { break }
          try await Task.sleep(for: .milliseconds(25))
        }
        try check(
          window.isVisible && app.report != nil, app.errorMessage ?? "Today failed to open.")
        emit("READY")
        let day = "2026-12-10"
        let first = StudyRecord(
          id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, day: day,
          activity: .practice, provider: "Sample A", subject: "Graph reading", attempt: .first,
          correct: 3, attempted: 4)
        var second = first
        second.id = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        second.correct = 1
        second.attempted = 6
        let stage = ProcessInfo.processInfo.environment["LENS_FIXTURE_STEP"]
        @MainActor func verify(_ numerator: Int, _ denominator: Int) throws {
          let report = try app.io.store.report(day: day)
          guard
            let scope = report.practice.first(where: {
              $0.scope.provider == "Sample A" && $0.scope.attempt == .first
            })
          else { throw StudyError("Comparable group missing.") }
          try check(
            scope.counts.correct == numerator && scope.counts.total == denominator,
            "Incorrect daily totals.")
        }
        if stage == "seed" {
          try check(try app.io.store.report(day: day).records.isEmpty, "Requires an empty fixture.")
          let start = ContinuousClock.now
          try await app.save(first, original: nil)
          try await app.save(second, original: nil)
          try verify(4, 10)
          emit("Two saves, refresh and 4/10 check: \(start.duration(to:.now))")
          app.screen = .reader
          let setup = ContinuousClock.now
          let copy = folder.appendingPathComponent("Notebook copy.pdf")
          let workbook = folder.appendingPathComponent("Workbook copy.pdf")
          guard let samples = app.pdfSource.samples else { throw StudyError("Missing practice PDFs.") }
          try FileManager.default.copyItem(at: samples.notebook, to: copy)
          try FileManager.default.copyItem(at: samples.workbook, to: workbook)
          try await app.addPDF(
            copy,
            details: PDFDetails(
              title: "Notebook", subject: "Chemistry", edition: "Synthetic 1", eligible: true))
          let notebookID = try requireBook("Notebook").id
          try await waitForReader(id: notebookID, page: 0)
          guard let reader = app.reader else { throw StudyError("No reader.") }
          try check(
            reader.chapter(at: 0, manual: []) == "Measuring a sample",
            "First outline destination missing.")
          let navigation = ContinuousClock.now
          reader.go(1)
          try await waitForReader(id: notebookID, page: 1)
          try check(reader.chapter(at: 1, manual: []) == "Reading a graph", "Outline failed.")
          let matches = reader.pdf.document?.findString("Reading a graph", withOptions: [])
          try check(
            matches?.first?.pages.first === reader.pdf.currentPage,
            "Text search selected the wrong page.")
          reader.pdf.setCurrentSelection(matches?.first, animate: false)
          let prompt = TutorPromptSnapshot.capture(
            reader: reader, book: try requireBook("Notebook"), manualChapters: app.manualChapters)
          guard case .ready(let context) = prompt.content else {
            throw StudyError("Tutor Prompt did not capture the visible PDF selection.")
          }
          try check(
            context.oneBasedPages == [2] && context.excerpt == "Reading a graph",
            "Tutor Prompt changed the selected excerpt or page.")
          let pasteboard = NSPasteboard.withUniqueName()
          defer { pasteboard.releaseGlobally() }
          var opened: URL?
          let tutor = TutorPromptController(
            snapshot: prompt,
            copyToClipboard: { TutorPromptController.writeDraft($0, to: pasteboard) },
            openURL: {
              opened = $0
              return true
            })
          let edit = tutor.draftText + "\nExplain the graph units.  \n"
          tutor.draftText = edit
          tutor.copyPrompt()
          try check(
            pasteboard.string(forType: .string) == edit, "The clipboard changed the edited draft.")
          tutor.openSelectedSite()
          try check(
            opened == tutor.selectedSite.entryURL && pasteboard.string(forType: .string) == edit,
            "Opening the selected provider changed the clipboard or used a different URL.")
          emit(
            "PASS visible Reader selection, exact edited draft on named pasteboard and separate fake opener"
          )

          let scale = reader.pdf.scaleFactor
          reader.pdf.zoomIn(nil)
          try check(reader.pdf.scaleFactor > scale, "PDF failed to zoom.")
          reader.go(1)
          try await waitForReader(id: notebookID, page: 1)
          emit("One PDF navigation, text selection and zoom: \(navigation.duration(to: .now))")

          try await app.addPDF(
            workbook,
            details: PDFDetails(
              title: "Workbook", subject: nil, edition: nil, eligible: false))
          let workbookID = try requireBook("Workbook").id
          try await waitForReader(id: workbookID, page: 0)
          try check(
            try app.io.store.registeredPDF(notebookID)?.pageIndex == 1,
            "Switch did not flush notebook.")
          try check(
            app.reader?.chapter(at: 0, manual: []) == nil,
            "Workbook should start without a chapter.")
          try await app.saveChapter(
            ChapterRange(resourceID: workbookID, firstIndex: 2, lastIndex: 2, title: "Manual table")
          )
          app.reader?.go(2)
          try await waitForReader(id: workbookID, page: 2)
          try check(
            app.reader?.chapter(at: 2, manual: app.manualChapters) == "Manual table",
            "Manual range not applied.")
          app.closeReader()
          try check(
            try app.io.store.registeredPDF(workbookID)?.pageIndex == 2,
            "Document close did not flush workbook.")
          await app.openReader(workbookID)
          try await waitForReader(id: workbookID, page: 2)
          try check(
            try app.io.store.registeredPDF(workbookID)?.eligible == false,
            "Reference document became eligible.")
          emit("Register and exercise both library fixtures: \(setup.duration(to: .now))")
          let clock = AcceptanceSessionClock.shared
          let timer = app.sessionTimer
          let readingID = UUID()
          try timer.start(
            id: readingID,
            context: SessionContext(activity: .reading, resourceID: notebookID), zone: .gmt)
          clock.seconds = 120
          try timer.pause()
          clock.seconds = 420
          try timer.resume()
          clock.seconds = 480
          try timer.stop()
          let timed = try app.io.store.report(day: day)
          try check(
            timed.sessions.first?.activeMS == 180_000,
            "Manual session should save 180 active seconds after pause.")
          try verify(4, 10)
          clock.seconds = 600
          try timer.start(id: UUID(), context: SessionContext(activity: .practice), zone: .gmt)
          clock.seconds = 645
          emit("PASS timed reading 180 active seconds with paused time excluded")
          // Move again immediately before normal quit. The next process checks this page.
          app.reader?.go(3)
          try await waitForReader(id: workbookID, page: 3)
        } else if stage == "reopen" {
          try verify(4, 10)
          let timer = app.sessionTimer
          try check(
            timer.recovered && !timer.running && timer.draft?.activeMS == 45_000,
            "Expected the normal-quit checkpoint to restore a paused 45-second draft.")
          try check(!timer.recoveredInterrupted, "A clean quit must not look interrupted.")
          try timer.stop()
          let persistedSessions = try app.io.store.report(day: day).sessions
          try check(
            persistedSessions.map(\.activeMS) == [45_000, 180_000],
            "Reopened session totals should be 45 and 180 seconds.")
          try check(
            persistedSessions.allSatisfy { !$0.session.interrupted },
            "A clean checkpoint was mislabeled as interrupted.")
          emit("PASS normal quit checkpoint and clean paused recovery; 225 completed seconds")

          app.screen = .reader
          let notebook = try requireBook("Notebook")
          let workbook = try requireBook("Workbook")
          try await waitForReader(id: notebook.id, page: 1)
          await app.openReader(workbook.id)
          try await waitForReader(id: workbook.id, page: 3)
          try check(
            app.reader?.chapter(at: 3, manual: app.manualChapters) == nil,
            "A manual chapter leaked beyond its range.")
          try check(
            app.reader?.chapter(at: 2, manual: app.manualChapters) == "Manual table",
            "Manual chapter did not persist.")
          let old = URL(fileURLWithPath: notebook.path)
          let moved = folder.appendingPathComponent("Renamed notebook.pdf")
          try FileManager.default.moveItem(at: old, to: moved)
          await app.openReader(notebook.id)
          try check(
            app.reader == nil && app.readerProblem != nil,
            "Missing document should show a recovery state.")
          await app.openReader(notebook.id, relink: URL(fileURLWithPath: workbook.path))
          try check(app.reader == nil, "A different edition was attached to the same ID.")
          try check(
            try app.io.store.registeredPDF(notebook.id)?.path == old.path,
            "Rejected relink changed its path.")
          await app.openReader(notebook.id, relink: moved)
          try await waitForReader(id: notebook.id, page: 1)
          try check(
            try app.io.store.registeredPDF(notebook.id)?.path == moved.path,
            "Exact copy did not relink.")
          emit(
            "PASS independent positions, quit flush, manual chapter, missing file and exact-copy relink"
          )
          try await app.save(first, original: nil)
          try verify(4, 10)
          var corrected = second
          corrected.correct = 2
          try await app.save(corrected, original: second)
          try verify(5, 10)
          let snapshot = try app.io.store.backup(in: app.backupFolder)
          let other = try StudyStore(at: folder.appendingPathComponent("separate.sqlite"))
          try other.restore(from: snapshot, safetyFolder: app.backupFolder)
          let counts = try other.report(day: day).practice.first?.counts
          try check(
            counts?.correct == 5 && counts?.total == 10, "Separate restore lost correction.")
          try check(
            try other.report(day: day).sessions.map(\.activeMS) == [45_000, 180_000],
            "Separate restore lost completed session time.")
          try check(
            try other.registeredPDFs() == app.io.store.registeredPDFs(),
            "Restore lost library references.")
          try check(
            try other.chapters(workbook.id) == app.io.store.chapters(workbook.id),
            "Restore lost manual chapter.")
          app.screen = .reader
          if ProcessInfo.processInfo.environment["LENS_SKIP_IDLE_SAMPLE"] != "1" {
            try await Task.sleep(for: .milliseconds(500))
            emit("IDLE")
            try await Task.sleep(for: .seconds(8))
            emit("END-IDLE")
          }
          // The shell may hide the window during the optional idle sample.
          window.makeKeyAndOrderFront(nil)
          let empty = try StudyStore(at: folder.appendingPathComponent("empty-library.sqlite"))
          let emptyBackup = try empty.backup(in: app.backupFolder)
          var changed = try Data(contentsOf: moved)
          changed[changed.index(before: changed.endIndex)] ^= 1
          try changed.write(to: moved)
          await app.openReader(notebook.id)
          try check(app.readerProblem != nil, "Changed PDF should show a Reader error.")
          await app.restore(emptyBackup)
          await app.enterReader()
          try check(app.errorMessage == nil, "Empty restore failed: \(app.errorMessage ?? "")")
          try check(
            app.library.isEmpty && app.selectedPDF == nil && app.reader == nil,
            "Empty restore left a resource or selection.")
          try check(
            app.readerProblem == nil && app.libraryNotice == nil,
            "Empty restore left obsolete Reader feedback.")
          try check(window.isVisible, "The window was no longer visible after empty restore.")
          emit("PASS changed-file rejection and empty restore registration state")
          let clock = AcceptanceSessionClock.shared
          clock.seconds = 0
          let time = try clock.sample().wallMS
          let existingID = UUID()
          let context = SessionContext(activity: .practice)
          try app.io.store.logSession(
            id: existingID, context: context,
            span: SessionSpan(startMS: time - 120_000, endMS: time - 60_000),
            zone: .gmt, now: time)
          let draftID = UUID()
          try timer.start(id: draftID, context: context, zone: .gmt)
          clock.seconds = 60
          try timer.pause()
          clock.wallOffset = -180
          try timer.resume()
          clock.seconds = 90
          do {
            try timer.stop()
            throw StudyError("Expected a conflicting interval.")
          } catch is SessionIntervalConflict {}
          try check(timer.conflictingMS == 30_000, "Expected 30 conflicting seconds.")
          try timer.discardConflictingSpan()
          let saved = try app.io.store.sessionDetail(draftID)
          try check(
            saved?.activeMS == 60_000 && saved?.session.completed == true,
            "Conflict resolution should save just the earlier 60 seconds.")
          try check(
            try app.io.store.sessionDetail(existingID)?.activeMS == 60_000,
            "Conflict resolution must leave the other session untouched.")
          emit("PASS conflict excluded 30 seconds and retained both committed 60-second records")

        } else {
          throw StudyError("Unknown acceptance step.")
        }
        emit("PASS \(stage ?? "")")
        NSApp.terminate(nil)
      } catch {
        emit("FAILED \(error.localizedDescription)")
        exit(1)
      }
    }
  }
#endif
