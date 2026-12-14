import CoreGraphics
import Foundation
import GRDB
import SQLite3
import Testing

@testable import MCATLens
@testable import StudyStore

@MainActor struct PilotTests {
  @Test func launcherRequiresMatchingCompiledModeAndBundleMetadata() {
    let modes = LauncherMode.allCases
    #expect(Set(modes.map(\.bundleIdentifier)).count == modes.count)
    for executable in modes {
      for bundle in modes {
        let permitted = executable == bundle && executable != .personalReview
        #expect(executable.permitsLaunch(
          bundleIdentifier: bundle.bundleIdentifier, declaredMode: bundle.rawValue) == permitted)
      }
      #expect(!executable.permitsLaunch(bundleIdentifier: nil, declaredMode: executable.rawValue))
      #expect(!executable.permitsLaunch(bundleIdentifier: executable.bundleIdentifier, declaredMode: nil))
      #expect(!executable.permitsLaunch(bundleIdentifier: executable.bundleIdentifier, declaredMode: "unknown"))
      #expect(!executable.permitsLaunch(
        bundleIdentifier: executable.bundleIdentifier, declaredMode: LauncherMode.personalReview.rawValue))
    }
  }

  private func scratch() throws -> URL {
    let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    return path
  }

  private func folder(_ root: URL, mode: String = "pilot") throws -> URL {
    let build = root.appendingPathComponent("build")
    let folder = build.appendingPathComponent("lens-\(mode)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try Data((mode + "\n").utf8).write(to: folder.appendingPathComponent(".lens-disposable"))
    return folder
  }

  @Test func environmentPathAndModeFailClosed() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = try folder(root)
    let build = folder.deletingLastPathComponent()
    #expect(try DisposableWorkspace.acquire(path: folder.path, build: build, pilot: true).folder.path == folder.path)
    for path in [nil, "build/relative", "/tmp", root.path, folder.path + "/.."] {
      #expect(throws: StudyError.self) {
        try DisposableWorkspace.acquire(path: path, build: build, pilot: true)
      }
    }
    #expect(throws: StudyError.self) {
      try DisposableWorkspace.acquire(path: folder.path, build: build, pilot: false)
    }
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Study.sqlite").path))
  }

  @Test func linksUnexpectedFilesAndSentinelsAreNotOpened() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = try folder(root)
    let build = folder.deletingLastPathComponent()
    let linkedFolder = build.appendingPathComponent("lens-pilot-linked")
    let sentinel = root.appendingPathComponent("untouched.sqlite")
    let payload = Data(repeating: 0x53, count: 256)
    try payload.write(to: sentinel)
    let fileManager = FileManager.default
    try fileManager.createSymbolicLink(at: linkedFolder, withDestinationURL: folder)
    #expect(throws: StudyError.self) {
      try DisposableWorkspace.acquire(path: linkedFolder.path, build: build, pilot: true)
    }
    for name in ["Study.sqlite", "Study.sqlite-wal", "Study.sqlite-shm", "Backups"] {
      let path = folder.appendingPathComponent(name)
      try fileManager.createSymbolicLink(at: path, withDestinationURL: sentinel)
      #expect(throws: StudyError.self) {
        try DisposableWorkspace.acquire(path: folder.path, build: build, pilot: true)
      }
      try fileManager.removeItem(at: path)
    }
    let database = folder.appendingPathComponent("Study.sqlite")
    for bytes in [Data(), payload] {
      try bytes.write(to: database)
      #expect(throws: StudyError.self) {
        try DisposableWorkspace.acquire(path: folder.path, build: build, pilot: true)
      }
      #expect(try Data(contentsOf: database) == bytes)
    }
    #expect(try Data(contentsOf: sentinel) == payload)
  }

  @Test func existingStoreMustHaveItsOwnReceiptAndSchema() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try folder(root)
    let build = workspace.deletingLastPathComponent()
    let database = workspace.appendingPathComponent("Study.sqlite")
    let unowned = root.appendingPathComponent("unowned.sqlite")
    _ = try StudyStore(at: unowned)
    try FileManager.default.copyItem(at: unowned, to: database)
    #expect(throws: StudyError.self) {
      try DisposableWorkspace.acquire(path: workspace.path, build: build, pilot: true)
    }
    try FileManager.default.removeItem(at: database)
    do {
      let lease = try DisposableWorkspace.acquire(path: workspace.path, build: build, pilot: true)
      _ = try lease.openStore()
    }
    #expect(try DisposableWorkspace.acquire(path: workspace.path, build: build, pilot: true).folder.path == workspace.path)
    // Retain the old inode to prevent the filesystem recycling it during this test.
    try FileManager.default.moveItem(at: database, to: root.appendingPathComponent("previous.sqlite"))
    try FileManager.default.copyItem(at: unowned, to: database)
    #expect(throws: StudyError.self) {
      try DisposableWorkspace.acquire(path: workspace.path, build: build, pilot: true)
    }
  }

  @Test func sameInodeSubstitutionAndMissingReceiptAreRejected() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = try folder(root)
    let build = target.deletingLastPathComponent()
    let db = target.appendingPathComponent("Study.sqlite")
    let receipt = target.appendingPathComponent(".lens-database")
    do {
      let owner = try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
      _ = try owner.openStore()
    }
    let originalReceipt = try Data(contentsOf: receipt)
    let independent = root.appendingPathComponent("separate.sqlite")
    do {
      let other = try StudyStore(at: independent)
      try other.add(StudyRecord(
        day: "2026-12-10", activity: .reading, minutes: 5))
    }
    let foreign = try Data(contentsOf: independent)
    let beforeNumber = try FileManager.default.attributesOfItem(atPath: db.path)[.systemFileNumber] as? NSNumber
    let file = try FileHandle(forWritingTo: db)
    try file.write(contentsOf: foreign)
    try file.truncate(atOffset: UInt64(foreign.count))
    try file.close()
    #expect(try FileManager.default.attributesOfItem(atPath: db.path)[.systemFileNumber] as? NSNumber == beforeNumber)
    #expect(throws: StudyError.self) {
      try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
    }
    #expect(try Data(contentsOf: receipt) == originalReceipt)
    #expect(try Data(contentsOf: db) == foreign)
    try FileManager.default.removeItem(at: receipt)
    #expect(throws: StudyError.self) {
      try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
    }
    #expect(!FileManager.default.fileExists(atPath: receipt.path))
  }

  @Test func restorePreservesLiveReaderOnFailureAndUsesBackupPositionOnSuccess() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = try folder(root)
    let build = target.deletingLastPathComponent()
    let assets = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Assets")
    let notebook = target.appendingPathComponent("Notebook.pdf")
    try FileManager.default.copyItem(
      at: assets.appendingPathComponent("Practice notebook.pdf"), to: notebook)
    let backupIdentity: Data
    let receipt = target.appendingPathComponent(".lens-database")
    do {
      let lease = try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
      let app = try AppState(
        folder: target, samples: SyntheticPDFs(notebook: notebook, workbook: notebook),
        diagnostics: DiagnosticHistory(), pilot: true, workspace: lease)
      backupIdentity = try Data(contentsOf: receipt)
      try await app.addPDF(notebook, details: PDFDetails(
        title: "Notebook", subject: nil, edition: nil, eligible: true))
      let book = try #require(app.library.first)
      try app.io.store.savePage(1, for: book.id)
      let snapshot = try app.io.store.backup(in: app.backupFolder)
      app.closeReader()
      try app.io.store.savePage(2, for: book.id)
      await app.openReader(book.id)
      let reader = try #require(app.reader)
      try #require(reader.page == 2)
      let invalid = target.appendingPathComponent("invalid.sqlite")
      try Data("generated invalid backup".utf8).write(to: invalid)
      let sentinel = target.appendingPathComponent("sentinel")
      let bytes = Data("untouched".utf8)
      try bytes.write(to: sentinel)
      let companion = URL(fileURLWithPath: snapshot.path + "-wal")
      try FileManager.default.createSymbolicLink(at: companion, withDestinationURL: sentinel)
      for candidate in [invalid, snapshot] {
        await app.restore(candidate)
        #expect(app.reader === reader)
        #expect(app.selectedPDF == book.id && reader.page == 2)
        #expect(try app.io.store.registeredPDF(book.id)?.pageIndex == 2)
        #expect(app.errorMessage != nil)
      }
      #expect(try Data(contentsOf: sentinel) == bytes)
      try FileManager.default.removeItem(at: companion)
      await app.restore(snapshot)
      #expect(app.reader == nil && app.selectedPDF == nil)
      #expect(app.errorMessage == nil)
      #expect(try app.io.store.registeredPDF(book.id)?.pageIndex == 1)
      #expect(try Data(contentsOf: receipt) == backupIdentity)
    }
    let reopened = try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
    #expect(try reopened.openStore().registeredPDFs().first?.pageIndex == 1)
  }

  @Test(arguments: ["study_session", "registered_pdf", "study"])
  func committedRestoreReadFailureCanRetryWithoutRestoringAgain(_ blockedTable: String) async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = try folder(root)
    let build = target.deletingLastPathComponent()
    let assets = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Assets")
    let notebook = target.appendingPathComponent("Synthetic.pdf")
    try FileManager.default.copyItem(
      at: assets.appendingPathComponent("Practice notebook.pdf"), to: notebook)
    let day = StudyRecord.dayKey(.now)
    let draftID = UUID()
    do {
      let workspace = try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
      let app = try AppState(
        folder: target, samples: SyntheticPDFs(notebook: notebook, workbook: notebook),
        diagnostics: DiagnosticHistory(), pilot: true, workspace: workspace)
      let restored = StudyRecord(day: day, activity: .reading, minutes: 12)
      try app.io.store.add(restored)
      let draft = try app.io.store.beginSession(
        id: draftID, context: SessionContext(activity: .reading),
        at: SessionSpan.milliseconds(.now), zone: .gmt)
      let source = try app.io.store.backup(in: app.backupFolder)
      try app.io.store.deleteSession(draft)
      let prior = StudyRecord(day: day, activity: .reading, minutes: 5)
      try app.io.store.add(prior)
      try await app.addPDF(notebook, details: PDFDetails(
        title: "Obsolete", subject: nil, edition: nil, eligible: true))
      await app.refresh()
      #expect(app.report?.minutes[.reading] == 17)
      try #require(app.reader != nil)
      app.notice = "Previous operation status"
      let table = try #require(strdup(blockedTable))
      let tableAddress = Int(bitPattern: table)
      defer { free(table) }
      app.io.store.queue.inDatabase { db in
        db.afterNextTransaction(onCommit: { committed in
          sqlite3_set_authorizer(committed.sqliteConnection, { context, action, name, _, _, _ in
            guard action == SQLITE_READ, let context, let name,
              strcmp(context.assumingMemoryBound(to: CChar.self), name) == 0
            else { return SQLITE_OK }
            return SQLITE_DENY
          }, UnsafeMutableRawPointer(bitPattern: tableAddress))
        })
      }
      defer { _ = app.io.store.queue.inDatabase { sqlite3_set_authorizer($0.sqliteConnection, nil, nil) } }
      await app.restore(source)
      #expect(app.restoreRefreshRequired)
      #expect(app.errorMessage == nil)
      let committedNotice = try #require(app.notice)
      #expect(committedNotice.hasPrefix("Backup restored. Previous records are in Lens-"))
      #expect(app.reader == nil && app.selectedPDF == nil && app.library.isEmpty)
      #expect(app.report == nil && app.sessionTimer.draft == nil && !app.canChangeRecords)
      await #expect(throws: StudyError.self) { try await app.save(prior, original: nil) }
      await app.refresh()
      #expect(app.report == nil)
      let backups = try FileManager.default.contentsOfDirectory(atPath: app.backupFolder.path)
      #expect(backups.count == 2)
      #expect(backups.contains { $0 != source.lastPathComponent && committedNotice.hasSuffix($0) })

      // Replacing the authorizer makes the same connection readable again.
      _ = app.io.store.queue.inDatabase { sqlite3_set_authorizer($0.sqliteConnection, nil, nil) }
      await app.retryRestoreRefresh()
      #expect(!app.restoreRefreshRequired && app.canChangeRecords)
      #expect(app.notice == committedNotice && app.library.isEmpty)
      #expect(app.report?.records == [restored])
      #expect(app.sessionTimer.draft?.session.id == draftID && app.sessionTimer.recovered)
      #expect(try FileManager.default.contentsOfDirectory(atPath: app.backupFolder.path).sorted() == backups.sorted())
    }
    let workspace = try DisposableWorkspace.acquire(path: target.path, build: build, pilot: true)
    let store = try workspace.openStore()
    #expect(try store.report(day: day).minutes[.reading] == 12)
    #expect(try store.registeredPDFs().isEmpty)
    #expect(try store.unfinishedSession()?.session.id == draftID)
    withExtendedLifetime(workspace) {}
  }

  @Test func sameSizeMutationAndOversizeAreRejected() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("mutation.pdf")
    let size = 512 * 1_024
    try Data(repeating: 42, count: size).write(to: file)
    #expect(throws: StudyError.self) { try PDFSource.snapshot(file, limit: size - 1) }
    var changed = false
    #expect(throws: StudyError.self) {
      try PDFSource.snapshot(file, limit: size) {
        guard !changed else { return }
        changed = true
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seek(toOffset: 0)
        try writer.write(contentsOf: Data([7]))
        // Give the change a predictable distinct mtime even on a coarse filesystem.
        try FileManager.default.setAttributes(
          [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: file.path)
      }
    }
    #expect(changed)
    #expect(try Data(contentsOf: file).count == size)
  }

  @Test func lockedPDFAndEscapedPilotInputAreRejected() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try folder(root)
    let locked = workspace.appendingPathComponent("locked.pdf")
    var bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    let options = [kCGPDFContextOwnerPassword as String: "synthetic-owner",
                   kCGPDFContextUserPassword as String: "synthetic-user"] as CFDictionary
    let writer = try #require(CGContext(locked as CFURL, mediaBox: &bounds, options))
    writer.beginPDFPage(nil)
    writer.endPDFPage()
    writer.closePDF()
    let source = PDFSource(samples: SyntheticPDFs(notebook: locked, workbook: locked),
                           pilotFolder: workspace)
    await #expect(throws: StudyError.self) { try await source.load(locked) }
    let escaped = root.appendingPathComponent("escaped.pdf")
    try FileManager.default.copyItem(at: locked, to: escaped)
    let link = workspace.appendingPathComponent("outside.pdf")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: escaped)
    #expect(!DisposableWorkspace.contains(link, in: workspace))
    await #expect(throws: StudyError.self) { try await source.load(link) }
  }

  @Test func personalPDFPolicyOpensGeneratedLocalFileWithoutBundledFixtures() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let pdf = root.appendingPathComponent("generated.pdf")
    var bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    let writer = try #require(CGContext(pdf as CFURL, mediaBox: &bounds, nil))
    writer.beginPDFPage(nil)
    writer.endPDFPage()
    writer.closePDF()
    let personal = PDFSource(samples: nil, pilotFolder: nil, allowsPersonalPDFs: true)
    #expect(try await personal.load(pdf).pageCount == 1)
    let development = PDFSource(samples: nil, pilotFolder: nil)
    await #expect(throws: StudyError.self) { try await development.load(pdf) }
    let symlink = root.appendingPathComponent("link.pdf")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: pdf)
    await #expect(throws: StudyError.self) { try await personal.load(symlink) }
  }
}
