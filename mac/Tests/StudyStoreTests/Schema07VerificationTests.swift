import Darwin
import Foundation
import GRDB
import Testing

@testable import StudyStore

struct Schema07VerificationTests {
  private let day = "2026-12-10"

  private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("lens-perm-verify-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return folder
  }

  private func schema(_ store: StudyStore) throws -> WorkspaceSchema {
    try store.queue.read { try StudyStore.snapshotSchema($0, workspaceProfile: .synthetic) }
  }

  private func mode(_ url: URL) throws -> Int {
    let info = try #require(try VerificationWorkspace.info(url))
    return Int(info.st_mode & 0o777)
  }

  private func record(_ minutes: Int) -> StudyRecord {
    StudyRecord(day: day, activity: .reading, minutes: minutes)
  }

  private func edit(_ url: URL, _ sql: String) throws {
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try queue.write { try $0.execute(sql: sql) }
  }

  @Test func freshWorkspacePublishesPrivateFilesAndReopensSameIdentity() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let backups = folder.appendingPathComponent("Backups")
    let receipt = folder.appendingPathComponent(".lens-database")
    let saved = record(12)
    let uuid: UUID
    do {
      let store = try StudyStore.openSchema07Verification(in: folder)
      let details = try schema(store)
      uuid = try #require(details.uuid)
      #expect(details.profile == .synthetic)
      #expect(details.version == "07-permanent-workspace-identity")
      #expect(details.personalEligibility == nil)
      #expect(try mode(folder) == 0o700)
      #expect(try mode(store.url) == 0o600)
      #expect(try mode(receipt) == 0o600)
      #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".lens-database.pending").path))
      try store.queue.write { db in
        try saved.insert(db)
        let journal = URL(fileURLWithPath: store.url.path + "-journal")
        #expect(try mode(journal) == 0o600)
      }
      let snapshot = try store.backup(in: backups)
      #expect(try mode(backups) == 0o700)
      #expect(try mode(snapshot) == 0o600)
      #expect(try store.checkForDiagnostics().schema == details.version)
      #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    }
    let reopened = try StudyStore.openSchema07Verification(in: folder)
    #expect(try schema(reopened).uuid == uuid)
    #expect(try reopened.report(day: day).records == [saved])
  }

  @Test func rejectsUnexpectedContentsAndInterruptedPublication() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = folder.appendingPathComponent("Study.sqlite")
    let receipt = folder.appendingPathComponent(".lens-database")
    let pending = folder.appendingPathComponent(".lens-database.pending")
    let unexpected = folder.appendingPathComponent("sentinel")
    let sentinel = Data("keep exactly".utf8)
    try sentinel.write(to: unexpected)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: unexpected) == sentinel)
    #expect(try VerificationWorkspace.info(database) == nil)
    try FileManager.default.removeItem(at: unexpected)

    // After exclusive reservation but before any committed identity.
    try VerificationWorkspace.reserve(database)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database).isEmpty)

    // An interrupted migration may leave schema 06 without workspace metadata.
    do { _ = try StudyStore(at: database, includePlanner: false) }
    let legacy = try Data(contentsOf: database)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database) == legacy)

    // Identity migration committed, but publication has not completed.
    do {
      let queue = try DatabaseQueue(path: database.path)
      try StudyStore.migrator(verificationIdentity: UUID()).migrate(queue)
      try queue.close()
    }
    let initialized = try Data(contentsOf: database)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    try VerificationWorkspace.reserve(pending)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database) == initialized)
    #expect(try Data(contentsOf: pending).isEmpty)
    #expect(try VerificationWorkspace.info(receipt) == nil)
  }

  @Test(arguments: [
    "DELETE FROM workspace_metadata",
    "DROP TABLE workspace_metadata",
    "PRAGMA ignore_check_constraints = ON; UPDATE workspace_metadata SET workspace_uuid = 'malformed'",
    "PRAGMA ignore_check_constraints = ON; UPDATE workspace_metadata SET workspace_uuid = zeroblob(16)",
    "CREATE TABLE duplicate AS SELECT * FROM workspace_metadata; INSERT INTO duplicate SELECT * FROM workspace_metadata; DROP TABLE workspace_metadata; ALTER TABLE duplicate RENAME TO workspace_metadata",
    "PRAGMA ignore_check_constraints = ON; UPDATE workspace_metadata SET profile = 'unsupported'",
    "UPDATE workspace_metadata SET workspace_uuid = randomblob(16)"
  ])
  func rejectsUnverifiedDatabaseMetadataWithoutModification(_ sql: String) throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    do { _ = try StudyStore.openSchema07Verification(in: folder) }
    let database = folder.appendingPathComponent("Study.sqlite")
    let receipt = folder.appendingPathComponent(".lens-database")
    let originalReceipt = try Data(contentsOf: receipt)
    try edit(database, sql)
    let damaged = try Data(contentsOf: database)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database) == damaged)
    #expect(try Data(contentsOf: receipt) == originalReceipt)
  }

  @Test func rejectsSubstitutedStoreAndMalformedReceipt() throws {
    let folder = try scratch()
    let other = try scratch()
    defer {
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.removeItem(at: other)
    }
    do { _ = try StudyStore.openSchema07Verification(in: folder) }
    do { _ = try StudyStore.openSchema07Verification(in: other) }
    let receipt = folder.appendingPathComponent(".lens-database")
    let original = try Data(contentsOf: receipt)
    let bad = Data("malformed\n".utf8)
    try bad.write(to: receipt)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: receipt) == bad)
    try original.write(to: receipt)
    let database = folder.appendingPathComponent("Study.sqlite")
    let inode = try #require(try VerificationWorkspace.info(database)).st_ino
    let foreign = try Data(contentsOf: other.appendingPathComponent("Study.sqlite"))
    // Deliberately simulate the accidental substitution while retaining the inode.
    try foreign.write(to: database)
    #expect(try VerificationWorkspace.info(database)?.st_ino == inode)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database) == foreign)
    #expect(try Data(contentsOf: receipt) == original)
  }

  @Test func verifierRejectsOutsideRootsAndBackupPaths() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let outside = folder.appendingPathComponent("Library/Application Support/MCAT Lens/Personal")
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: outside) }
    #expect(try VerificationWorkspace.info(outside) == nil)
    let store = try StudyStore.openSchema07Verification(in: folder)
    #expect(throws: StudyError.self) { try store.backup(in: outside) }
    #expect(throws: StudyError.self) {
      try store.restore(from: outside.appendingPathComponent("Study.sqlite"), safetyFolder: outside)
    }
    #expect(try VerificationWorkspace.info(outside) == nil)
  }

  @Test func legacyAndSyntheticBackupsRestoreRecordsWithoutImportingIdentity() throws {
    let folder = try scratch()
    let other = try scratch()
    let legacyFolder = try scratch()
    defer {
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.removeItem(at: other)
      try? FileManager.default.removeItem(at: legacyFolder)
    }
    let backups = folder.appendingPathComponent("Backups")
    let receipt = folder.appendingPathComponent(".lens-database")
    let legacyInput = folder.appendingPathComponent("legacy.sqlite")
    let syntheticInput = folder.appendingPathComponent("synthetic.sqlite")
    let olderInput = folder.appendingPathComponent("older.sqlite")
    let target = try StudyStore.openSchema07Verification(in: folder)
    let retired = record(9)
    let book: RegisteredPDF
    let chapter: ChapterRange
    let sessionID = UUID()
    let a = record(6)
    let b = record(7)
    do {
      let legacy = try StudyStore(
        at: legacyFolder.appendingPathComponent("Legacy.sqlite"), includePlanner: false)
      try legacy.add(a)
      let backup = try legacy.backup(in: legacyFolder)
      try FileManager.default.copyItem(at: backup, to: legacyInput)
      let older = try DatabaseQueue(path: olderInput.path)
      try StudyStore.migrations.migrate(older, upTo: StudyStore.sessionVersion)
      try older.write { db in try a.insert(db) }
      try older.close()
    }
    do {
      let synthetic = try StudyStore.openSchema07Verification(in: other)
      try synthetic.add(b)
      try synthetic.add(retired)
      try synthetic.delete(retired)
      book = try synthetic.registerPDF(
        fingerprint: String(repeating: "a", count: 64), path: "/synthetic/chapter.pdf", pageCount: 3,
        details: PDFDetails(title: "Synthetic study", subject: nil, edition: nil, eligible: true))
      try synthetic.savePage(1, for: book.id)
      chapter = ChapterRange(resourceID: book.id, firstIndex: 1, lastIndex: 2, title: "Synthetic chapter")
      try synthetic.saveChapter(chapter)
      let now = try SessionSpan.milliseconds(StudyRecord.date(for: day, zone: .gmt)!)
      try synthetic.logSession(
        id: sessionID, context: SessionContext(activity: .reading, resourceID: book.id),
        span: SessionSpan(startMS: now, endMS: now + 60_000), zone: .gmt, now: now + 60_000)
      let backup = try synthetic.backup(in: other.appendingPathComponent("Backups"))
      try FileManager.default.copyItem(at: backup, to: syntheticInput)
    }

    let uuid = try schema(target).uuid
    let bytes = try Data(contentsOf: receipt)
    let inode = try #require(try VerificationWorkspace.info(target.url)).st_ino
    for (backup, value) in [(olderInput, a), (legacyInput, a), (syntheticInput, b)] {
      try target.restore(from: backup, safetyFolder: backups)
      #expect(try target.report(day: day).records == [value])
      #expect(try schema(target).uuid == uuid)
      #expect(try schema(target).profile == .synthetic)
      #expect(try schema(target).versions.count == 7)
      #expect(try VerificationWorkspace.info(target.url)?.st_ino == inode)
      #expect(try Data(contentsOf: receipt) == bytes)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 3)
    #expect(try target.registeredPDF(book.id)?.pageIndex == 1)
    #expect(try target.chapters(book.id) == [chapter])
    #expect(try target.sessionDetail(sessionID)?.session.resourceID == book.id)
    try target.add(retired)
    #expect(try target.report(day: day).records == [b])
    #expect(try schema(target).uuid == uuid)
  }

  @Test func invalidProfileAndFutureSourceLeaveDestinationAndSafetyBackupsUntouched() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try StudyStore.openSchema07Verification(in: folder)
    try store.add(record(8))
    let backups = folder.appendingPathComponent("Backups")
    let source = try store.backup(in: backups)
    let original = try Data(contentsOf: store.url)
    let receipt = folder.appendingPathComponent(".lens-database")
    let identity = try Data(contentsOf: receipt)
    let bad = folder.appendingPathComponent("input.sqlite")
    for sql in [
      "PRAGMA ignore_check_constraints = ON; UPDATE workspace_metadata SET profile = ''",
      "DELETE FROM workspace_metadata",
      "INSERT INTO grdb_migrations VALUES ('08-unknown')"
    ] {
      try FileManager.default.copyItem(at: source, to: bad)
      try edit(bad, sql)
      #expect(throws: StudyError.self) { try store.restore(from: bad, safetyFolder: backups) }
      #expect(try Data(contentsOf: store.url) == original)
      #expect(try Data(contentsOf: receipt) == identity)
      #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path) == [source.lastPathComponent])
      try FileManager.default.removeItem(at: bad)
    }
  }

  @Test func preliminaryAdmissionCannotAuthorizeChangedStagedProfile() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try StudyStore.openSchema07Verification(in: folder)
    try store.add(record(12))
    let backups = folder.appendingPathComponent("Backups")
    let source = try store.backup(in: backups)
    let before = try Data(contentsOf: store.url)
    let receipt = folder.appendingPathComponent(".lens-database")
    let expectedReceipt = try Data(contentsOf: receipt)
    var admitted = false
    var changed: Data?
    #expect(throws: StudyError.self) {
      try store.restore(from: source, safetyFolder: backups) {
        admitted = true
        try edit(source, """
          PRAGMA ignore_check_constraints = ON;
          UPDATE workspace_metadata SET profile = 'unsupported';
          """)
        changed = try Data(contentsOf: source)
      }
    }
    #expect(admitted)
    let sourceAfter = try Data(contentsOf: source)
    #expect(changed == sourceAfter)
    #expect(try Data(contentsOf: store.url) == before)
    #expect(try Data(contentsOf: receipt) == expectedReceipt)
    #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path) == [source.lastPathComponent])
  }

  @Test func eligibleRestoreRollsBackOnApplyFailure() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try StudyStore.openSchema07Verification(in: folder)
    let backups = folder.appendingPathComponent("Backups")
    try store.add(record(7))
    let snapshot = try store.backup(in: backups)
    let before = record(9)
    try store.add(before)
    let uuid = try schema(store).uuid
    try store.queue.write { db in
      try db.execute(sql: """
        CREATE TRIGGER stop_restore BEFORE INSERT ON study
        BEGIN SELECT RAISE(ABORT, 'synthetic restore failure'); END;
        """)
    }
    #expect(throws: DatabaseError.self) { try store.restore(from: snapshot, safetyFolder: backups) }
    #expect(try store.report(day: day).records.contains(before))
    #expect(try schema(store).uuid == uuid)
    #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 2)
  }

  @Test func competingFirstOpenRespectsAnotherProcessDirectoryLock() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let owner = Process()
    let input = Pipe()
    let output = Pipe()
    owner.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    owner.arguments = ["-B", "-c", """
      import fcntl, os, sys
      fd = os.open(sys.argv[1], os.O_RDONLY)
      fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
      print("locked", flush=True)
      sys.stdin.readline()
      """, folder.path]
    owner.standardInput = input
    owner.standardOutput = output
    try owner.run()
    defer {
      if owner.isRunning { owner.terminate(); owner.waitUntilExit() }
    }
    let ready = output.fileHandleForReading.availableData
    #expect(String(decoding: ready, as: UTF8.self) == "locked\n")
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    try input.fileHandleForWriting.close()
    owner.waitUntilExit()
    #expect(owner.terminationStatus == 0)
    _ = try StudyStore.openSchema07Verification(in: folder)
  }

  @Test func readOnlyPreflightPreservesFutureSchemaAndRealHotJournal() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    do { _ = try StudyStore.openSchema07Verification(in: folder) }
    let database = folder.appendingPathComponent("Study.sqlite")
    try edit(database, """
      INSERT INTO grdb_migrations VALUES ('08-unknown');
      CREATE TABLE pressure(id INTEGER PRIMARY KEY, payload BLOB);
      WITH RECURSIVE counted(n) AS (
          VALUES(1) UNION ALL SELECT n + 1 FROM counted WHERE n < 500
      )
      INSERT INTO pressure SELECT n, zeroblob(3900) FROM counted;
      """)
    let receipt = folder.appendingPathComponent(".lens-database")
    let originalReceipt = try Data(contentsOf: receipt)
    let cold = try Data(contentsOf: database)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database) == cold)

    // Spill an uncommitted synthetic transaction, as in ARCH-REV-01.
    let writer = Process()
    writer.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    writer.arguments = ["-B", "-c", """
      import os, sqlite3, sys
      db = sqlite3.connect(sys.argv[1])
      db.execute('PRAGMA journal_mode=DELETE')
      db.execute('PRAGMA synchronous=FULL')
      db.execute('PRAGMA cache_size=8')
      db.execute('PRAGMA cache_spill=1')
      db.execute('BEGIN IMMEDIATE')
      for i in range(1, 501):
          db.execute('UPDATE pressure SET payload=randomblob(3900) WHERE id=?', (i,))
      os._exit(0)
      """, database.path]
    try writer.run()
    writer.waitUntilExit()
    try #require(writer.terminationStatus == 0)
    let journal = URL(fileURLWithPath: database.path + "-journal")
    let hot = try Data(contentsOf: journal)
    let spilled = try Data(contentsOf: database)
    try #require(hot.prefix(8) == Data([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7]))
    try #require(spilled != cold)
    #expect(try mode(journal) == 0o600)
    #expect(throws: StudyError.self) { try StudyStore.openSchema07Verification(in: folder) }
    #expect(try Data(contentsOf: database) == spilled)
    #expect(try Data(contentsOf: journal) == hot)
    #expect(try Data(contentsOf: receipt) == originalReceipt)
  }

  @Test func personalAdmissionIsExercisedOnlyWithInMemoryTestInputs() throws {
    let memory = try DatabaseQueue()
    try StudyStore.migrations.migrate(memory)
    #expect(throws: StudyError.self) {
      try memory.read { try StudyStore.restoreSourceSchema($0, destination: .personal) }
    }
    try StudyStore.migrator(verificationIdentity: UUID()).migrate(memory)
    #expect(throws: StudyError.self) {
      try memory.read { try StudyStore.restoreSourceSchema($0, destination: .personal) }
    }
    #expect(throws: StudyError.self) {
      try memory.write { try StudyStore.addPersonalEligibility($0) }
    }
    // Even a valid schema 07 UUID and a personal profile are insufficient.
    try memory.write { try $0.execute(sql: "UPDATE workspace_metadata SET profile = 'personal'") }
    #expect(throws: StudyError.self) {
      try memory.read { try StudyStore.restoreSourceSchema($0, destination: .personal) }
    }
    #expect(throws: StudyError.self) {
      try memory.read { try StudyStore.restoreSourceSchema($0, destination: .synthetic) }
    }
    let identity = try memory.read { try StudyStore.snapshotSchema($0, workspaceProfile: .personal).uuid }
    try issueEligibility(in: memory)
    let eligible = try memory.read { try StudyStore.restoreSourceSchema($0, destination: .personal) }
    #expect(eligible.uuid == identity)
    #expect(eligible.profile == .personal)
    #expect(eligible.personalEligibility == StudyStore.personalEligibilityV1)
    #expect(eligible.version == StudyStore.personalWorkspaceVersion)
    #expect(throws: StudyError.self) {
      try memory.read { try StudyStore.restoreSourceSchema($0, destination: .synthetic) }
    }
    #expect(throws: StudyError.self) {
      try memory.read { try StudyStore.restoreSourceSchema($0, destination: nil) }
    }
    #expect(throws: DatabaseError.self) {
      try memory.write { db in
        try db.execute(sql: """
          REPLACE INTO workspace_metadata (singleton, workspace_uuid, profile)
            VALUES (1, ?, 'personal')
          """, arguments: [UUID()])
      }
    }
    #expect(try memory.read { try StudyStore.restoreSourceSchema($0, destination: .personal).uuid } == identity)
  }

  private func issueEligibility(in memory: DatabaseQueue) throws {
    // Exercise the exact production migration body without using any disk file.
    try memory.write { db in
      try StudyStore.addPersonalEligibility(db)
      try db.execute(sql: "INSERT INTO grdb_migrations VALUES (?)",
        arguments: [StudyStore.personalWorkspaceVersion])
    }
  }

  @Test(arguments: [
        "UPDATE workspace_metadata SET personal_eligibility='mcatlens-personal-v2'",
        "UPDATE workspace_metadata SET personal_eligibility=X'0102'",
        "UPDATE workspace_metadata SET personal_eligibility='', profile='personal'",
        "UPDATE workspace_metadata SET personal_eligibility='mcatlens-personal-v1', profile='synthetic'",
        "ALTER TABLE workspace_metadata RENAME COLUMN personal_eligibility TO other_marker",
        "DELETE FROM workspace_metadata",
  ]) func personalEligibilityRejectsIndependentInvalidInputs(_ mutation: String) throws {
    let memory = try DatabaseQueue()
    let identity = UUID()
    try StudyStore.migrator(verificationIdentity: identity).migrate(memory)
    try memory.write { try $0.execute(sql: "UPDATE workspace_metadata SET profile = 'personal'") }
    try issueEligibility(in: memory)
    try memory.write { db in
      let valid = try StudyStore.restoreSourceSchema(db, destination: .personal)
      try #require(valid.uuid == identity)
      try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
      try db.execute(sql: mutation)
      #expect(throws: StudyError.self) { try StudyStore.restoreSourceSchema(db, destination: .personal) }
    }
  }

  @Test func personalLayoutLocksDisposableAnchorAndRejectsForeignDatabase() throws {
    let home = try scratch()
    defer { try? FileManager.default.removeItem(at: home) }
    let support = home.appendingPathComponent("Library/Application Support")
    try StudyStore.validatePersonalAnchor(support, accountHome: home)
    #expect(throws: StudyError.self) {
      try StudyStore.validatePersonalAnchor(home.appendingPathComponent("fixture"), accountHome: home)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    #expect(throws: StudyError.self) {
      try VerificationWorkspace.acquirePersonal(under: support, create: false)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: support.path).isEmpty)
    let expected = support.appendingPathComponent("MCAT Lens/Personal/Study.sqlite")
    #expect(StudyStore.personalDatabaseURL(under: support).path == expected.path)
    let fake = try scratch()
    defer { try? FileManager.default.removeItem(at: fake) }
    let foreign = try StudyStore.openSchema07Verification(in: fake)
    let details = try schema(foreign)
    let workspace = try VerificationWorkspace.acquirePersonal(under: support)
    #expect(workspace.database.path == expected.path)
    #expect(try mode(expected.deletingLastPathComponent()) == 0o700)
    try workspace.requireFresh()
    #expect(throws: StudyError.self) {
      try VerificationWorkspace.acquirePersonal(under: support)
    }
    try FileManager.default.copyItem(at: foreign.url, to: expected)
    let before = try Data(contentsOf: expected)
    #expect(throws: StudyError.self) { try workspace.requireFresh() }
    #expect(throws: StudyError.self) { try workspace.verifyDatabase(identity: #require(details.uuid)) }
    #expect(throws: StudyError.self) { try workspace.verifyExisting() }
    #expect(try Data(contentsOf: expected) == before)
    #expect(try VerificationWorkspace.info(
      expected.deletingLastPathComponent().appendingPathComponent(".lens-database")) == nil)
    withExtendedLifetime(workspace) {}
  }

  @Test func personalLayoutRefusesParentLinksAndWritableDirectories() throws {
    let support = try scratch()
    defer { try? FileManager.default.removeItem(at: support) }
    let outside = try scratch()
    defer { try? FileManager.default.removeItem(at: outside) }
    let parent = support.appendingPathComponent("MCAT Lens")
    try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)
    #expect(throws: StudyError.self) { try VerificationWorkspace.acquirePersonal(under: support) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    try FileManager.default.removeItem(at: parent)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    #expect(chmod(parent.path, 0o772) == 0)
    #expect(throws: StudyError.self) { try VerificationWorkspace.acquirePersonal(under: support) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
  }
}
