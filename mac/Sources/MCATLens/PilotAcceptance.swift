#if PHASE1_ACCEPTANCE
  import AppKit
  import StudyStore

  @MainActor
  func runPilotAcceptance(_ app: AppState, window: NSWindow, folder: URL) {
    let stage = ProcessInfo.processInfo.environment["LENS_FIXTURE_STEP"] ?? ""
    let date = "2026-12-10"
    let sessionID = UUID(uuidString: "00000000-0000-4000-8000-000000000404")!
    func check(_ condition: Bool, _ message: String) throws {
      if !condition { throw StudyError(message) }
    }
    func resource(_ filename: String) -> URL { folder.appendingPathComponent(filename) }
    func book(_ title: String) throws -> RegisteredPDF {
      guard let book = try app.io.store.registeredPDFs().first(where: { $0.title == title })
      else { throw StudyError("Missing synthetic resource: \(title)") }
      return book
    }
    func add(_ filename: String, _ title: String, eligible: Bool = false) async throws {
      try await app.addPDF(
        resource(filename),
        details: PDFDetails(title: title, subject: "Synthetic", edition: nil, eligible: eligible))
    }
    func go(_ page: Int) async throws {
      for _ in 0..<60 {
        if let reader = app.reader, reader.pdf.window === window {
          reader.go(page)
          if reader.page == page { return }
        }
        try await Task.sleep(for: .milliseconds(30))
      }
      throw StudyError("Pilot PDF did not display the requested page.")
    }
    func emit(_ line: String) {
      FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    Task {
      do {
        for _ in 0..<80 {
          if window.isVisible && app.report != nil { break }
          try await Task.sleep(for: .milliseconds(25))
        }
        try check(window.isVisible && app.report != nil, "Pilot did not open Today.")
        emit("READY")
        app.screen = .reader
        if stage == "seed" {
          try await add("Practice notebook.pdf", "Notebook", eligible: true)
          let notebook = try book("Notebook")
          try await go(1)
          try app.io.store.saveChapter(
            ChapterRange(resourceID: notebook.id, firstIndex: 1, lastIndex: 1, title: "Pilot chapter"))
          let start = try SessionSpan.milliseconds(StudyRecord.date(for: date, zone: .gmt)!)
          try app.io.store.logSession(
            id: sessionID, context: SessionContext(activity: .reading, resourceID: notebook.id),
            span: SessionSpan(startMS: start, endMS: start + 60_000), zone: .gmt, now: start + 60_000)

          try await add("practice-notebook-copy.pdf", "Duplicate")
          try check(app.library.count == 1 && app.selectedPDF == notebook.id, "Duplicate was registered.")
          try await add("practice-notebook-modified-edition.pdf", "Edition")
          let edition = try book("Edition")
          try check(edition.id != notebook.id && !edition.eligible, "Edition identity or eligibility changed.")
          try await add("no-selectable-text.pdf", "Textless")
          try await go(2)
          let selected = app.reader
          await app.openReader(notebook.id, relink: resource("practice-notebook-modified-edition.pdf"))
          try check(app.reader === selected && app.errorMessage != nil, "Failed relink displaced open PDF.")
          app.errorMessage = nil
          for filename in ["corrupted-invalid.pdf", "missing.pdf"] {
            var rejected = false
            do { try await add(filename, "Invalid") } catch { rejected = true }
            try check(
              rejected && app.library.count == 3 && app.reader === selected,
              "Invalid input was accepted or altered reader or library.")
          }
          try await add("representative-long-manual.pdf", "Long")
          try await go(117)
          try await add("representative-image-rich-textbook.pdf", "Image-rich")
          try await go(58)
          await app.backup()
          try check(app.errorMessage == nil, "Pilot backup failed.")
          emit("PASS ordinary PDF identities, invalid rejection, larger PDF navigation and backup")
        } else if stage == "reopen" {
          let notebook = try book("Notebook")
          let textless = try book("Textless")
          let long = try book("Long")
          let image = try book("Image-rich")
          try check(
            notebook.pageIndex == 1 && textless.pageIndex == 2 && long.pageIndex == 117 && image.pageIndex == 58,
            "Independent positions did not survive quit.")
          let renamed = resource("Renamed notebook.pdf")
          try FileManager.default.moveItem(at: resource("Practice notebook.pdf"), to: renamed)
          await app.openReader(notebook.id, relink: renamed)
          try check(app.selectedPDF == notebook.id && app.reader?.page == 1, "Exact relink did not resume.")
          let linked = try book("Notebook")
          try check(linked.id == notebook.id && linked.path == renamed.path, "Relink changed identity or failed.")
          try FileManager.default.moveItem(at: renamed, to: resource("Practice notebook.pdf"))
          try await go(2)
          let files = try FileManager.default.contentsOfDirectory(
            at: app.backupFolder, includingPropertiesForKeys: nil)
          guard let snapshot = files.first(where: { $0.pathExtension == "sqlite" })
          else { throw StudyError("Missing verified backup.") }
          await app.restore(snapshot)
          let restored = try book("Notebook")
          let chapter = try app.io.store.chapters(notebook.id)
          let session = try app.io.store.sessionDetail(sessionID)
          try check(
            app.errorMessage == nil && restored == notebook && chapter.first?.title == "Pilot chapter"
              && session?.session.resourceID == notebook.id && session?.activeMS == 60_000,
            "Restore did not preserve the backup position, chapter and session relationship.")
          emit("PASS independent resume, exact relink and staged restore of positions and history")
        } else {
          throw StudyError("Unknown pilot acceptance step.")
        }
        emit("PASS \(stage)")
        NSApp.terminate(nil)
      } catch {
        emit("FAILED \(error.localizedDescription)")
        exit(1)
      }
    }
  }
#endif
