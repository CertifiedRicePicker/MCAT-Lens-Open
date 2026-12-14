import Foundation
import GRDB
import Testing

@testable import StudyStore

private let day = "2026-12-10"
private func practice(_ c: Int, _ n: Int, provider: String = "Sample A", attempt: Attempt = .first)
  -> StudyRecord
{
  StudyRecord(
    day: day, activity: .practice, provider: provider, subject: "Chemistry", attempt: attempt,
    correct: c, attempted: n)
}
private func fixture(_ run: (URL, URL) throws -> Void) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  try run(folder, folder.appendingPathComponent("store.sqlite"))
}

struct StoreTests {
  @Test func restoringDifferentWorkspacePreservesDestinationIdentity() throws {
    try fixture { folder, path in
      let original = try StudyStore(
        at: folder.appendingPathComponent("source.sqlite"), workspaceIdentity: -202,
        initializeIdentity: true)
      let record = practice(3, 4)
      try original.add(record)
      let backup = try original.backup(in: folder)
      let target = try StudyStore(at: path, workspaceIdentity: 121, initializeIdentity: true)
      try target.restore(from: backup, safetyFolder: folder)
      #expect(try target.report(day: day).records == [record])
      try StudyStore.verifyExistingIdentity(at: path, workspaceIdentity: 121)
      #expect(throws: StudyError.self) {
        try StudyStore.verifyExistingIdentity(at: path, workspaceIdentity: -202)
      }
    }
  }

  @Test func fullAcceptanceAcrossReopenAndSeparateRestore() throws {
    try fixture { folder, path in
      let a = practice(3, 4)
      let b = practice(1, 6)
      var registeredID: UUID?
      do {
        let db = try StudyStore(at: path)
        try db.addBatch([a, b])
        let book = try db.registerPDF(
          fingerprint: RegisteredPDF.legacyDigest,
          path: "/synthetic/sample.pdf", pageCount: 3,
          details: PDFDetails(title: "Sample", subject: nil, edition: nil, eligible: false))
        registeredID = book.id
        try db.savePage(1, for: book.id)
        #expect(try db.report(day: day).practice.first?.counts.rate == 0.4)
      }
      let db = try StudyStore(at: path)
      try db.add(a)
      let original = try db.report(day: day)
      #expect(original.records.count == 2)
      #expect(original.practice[0].counts.correct == 4)
      #expect(original.practice[0].counts.total == 10)
      var edited = b
      edited.correct = 2
      try db.edit(b, to: edited)
      try db.add(b)
      try db.add(practice(3, 4, provider: "Sample B"))
      try db.add(practice(3, 4, attempt: .repeated))
      let snapshot = try db.backup(in: folder)
      let other = try StudyStore(at: folder.appendingPathComponent("other.sqlite"))
      try other.restore(from: snapshot, safetyFolder: folder)
      let result = try other.report(day: day)
      #expect(result.practice.count == 3)
      let scope = try #require(
        result.practice.first { $0.scope.provider == "Sample A" && $0.scope.attempt == .first })
      #expect(scope.counts.correct == 5 && scope.counts.total == 10)
      #expect(scope.counts.rate == 0.5)
      let book = try #require(other.registeredPDFs().first)
      #expect(book.id == registeredID)
      #expect(book.path == "/synthetic/sample.pdf" && book.pageIndex == 1)
    }
  }

  @Test func rollbackAndInvalidInput() throws {
    try fixture { _, path in
      let db = try StudyStore(at: path)
      #expect(throws: (any Error).self) { try db.addBatch([practice(1, 1), practice(5, 4)]) }
      for invalid in [practice(-1, 1), practice(0, 0), practice(0, 1, provider: " ")] {
        #expect(throws: (any Error).self) { try db.add(invalid) }
      }
      var invalidDay = practice(0, 1)
      invalidDay.day = "2026-02-30"
      #expect(throws: (any Error).self) { try db.add(invalidDay) }
      #expect(throws: (any Error).self) {
        try db.add(StudyRecord(day: day, activity: .anki, minutes: 0))
      }
      #expect(try db.report(day: day).records.isEmpty)
    }
  }

  @Test func correctionsDeletionReplayAndDistinctSessions() throws {
    try fixture { _, path in
      let db = try StudyStore(at: path)
      let a = practice(0, 5)
      let b = practice(0, 5)
      try db.addBatch([a, b])
      #expect(try db.report(day: day).practice[0].counts.total == 10)
      var moved = a
      moved.day = "2026-12-09"
      try db.edit(a, to: moved)
      #expect(throws: (any Error).self) { try db.edit(a, to: a) }
      #expect(try db.report(day: day).practice[0].counts.rate == 0)
      #expect(try db.report(day: moved.day).records == [moved])
      try db.delete(b)
      try db.add(b)
      #expect(try db.report(day: day).practice.isEmpty)
    }
  }

  @Test func durationsSubjectAndCivilDate() throws {
    try fixture { _, path in
      let db = try StudyStore(at: path)
      var one = practice(2, 3)
      var two = practice(1, 2)
      one.subject = nil
      two.attempt = .unknown
      try db.addBatch([
        one, two, StudyRecord(day: day, activity: .reading, minutes: 12),
        StudyRecord(day: day, activity: .anki, minutes: 25),
        StudyRecord(day: day, activity: .cars, minutes: 10),
      ])
      let report = try db.report(day: day)
      #expect(report.practice.count == 2)
      #expect(report.minutes == [.anki: 25, .reading: 12, .cars: 10])
      let zone = try #require(TimeZone(identifier: "America/Chicago"))
      for key in ["2026-03-08", "2026-11-01"] {
        let date = try #require(StudyRecord.date(for: key, zone: zone))
        #expect(StudyRecord.dayKey(date, zone: zone) == key)
      }
    }
  }

  @Test func migrationsPreserveRecordsAndRejectFutureVersion() throws {
    try fixture { _, path in
      let a = practice(1, 2)
      let queue = try DatabaseQueue(path: path.path)
      try StudyStore.migrations.migrate(queue, upTo: StudyStore.recordsVersion)
      try queue.write { try a.insert($0) }
      let db = try StudyStore(at: path)
      #expect(try db.report(day: day).records == [a])
      try queue.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('future')") }
      #expect(throws: (any Error).self) { try StudyStore(at: path) }
    }
  }

  @Test func failedRestorePreservesActiveAndRecoveryBackup() throws {
    try fixture { folder, path in
      let db = try StudyStore(at: path)
      let a = practice(3, 4)
      try db.add(a)
      let good = try db.backup(in: folder)
      let bad = folder.appendingPathComponent("broken.sqlite")
      try Data("damaged".utf8).write(to: bad)
      for file in [path, bad, folder.appendingPathComponent("absent.sqlite")] {
        #expect(throws: (any Error).self) { try db.restore(from: file, safetyFolder: folder) }
        #expect(try db.report(day: day).records == [a])
      }
      let extra = practice(1, 6)
      try db.add(extra)
      let safety = try db.restore(from: good, safetyFolder: folder)
      #expect(try db.report(day: day).records == [a])
      try db.restore(from: safety, safetyFolder: folder)
      #expect(try db.report(day: day).records.count == 2)
    }
  }

  @Test func interruptedReplacementRollsBackToActiveRecords() throws {
    try fixture { folder, path in
      let db = try StudyStore(at: path)
      let old = practice(3, 4)
      try db.add(old)
      let snapshot = try db.backup(in: folder)
      try db.delete(old)
      let current = practice(2, 6)
      try db.add(current)
      try db.queue.write { database in
        try database.execute(
          sql: """
            CREATE TRIGGER simulate_write_failure BEFORE INSERT ON study
            BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
            """)
      }
      #expect(throws: (any Error).self) { try db.restore(from: snapshot, safetyFolder: folder) }
      #expect(try db.report(day: day).records == [current])
      try db.add(old)
      #expect(try db.report(day: day).records == [current])
    }
  }

  @Test func registeredResourceReplayRelinkAndSeparateRestore() throws {
    try fixture { folder, path in
      let db = try StudyStore(at: path)
      let first = try register(db, digest: "a", title: "Notebook")
      let second = try register(db, digest: "b", title: "Workbook")
      try db.updatePDF(
        first.id,
        details: PDFDetails(
          title: first.title, subject: "Chemistry", edition: "Fixture 1", eligible: true))
      #expect(try db.savePage(2, for: first.id))
      #expect(try !db.savePage(2, for: first.id))
      try db.savePage(1, for: second.id)
      let chapter = ChapterRange(resourceID: first.id, firstIndex: 1, lastIndex: 2, title: "Data")
      try db.saveChapter(chapter)
      #expect(throws: (any Error).self) {
        try db.saveChapter(
          ChapterRange(resourceID: first.id, firstIndex: 0, lastIndex: 1, title: "Overlap"))
      }
      #expect(throws: (any Error).self) {
        try db.saveChapter(
          ChapterRange(resourceID: second.id, firstIndex: 0, lastIndex: 3, title: "Outside"))
      }
      let replay = try register(db, digest: "a", title: "Different title")
      #expect(replay.id == first.id && replay.eligible && replay.pageIndex == 2)
      #expect(replay.path == first.path)
      #expect(throws: (any Error).self) {
        try db.relinkPDF(first.id, fingerprint: second.fingerprint, pageCount: 3, path: second.path)
      }
      #expect(try db.registeredPDF(first.id)?.path == first.path)
      try db.relinkPDF(
        first.id, fingerprint: first.fingerprint, pageCount: 3, path: "/synthetic/moved.pdf")
      let reopened = try StudyStore(at: path)
      #expect(try reopened.registeredPDF(first.id)?.pageIndex == 2)
      #expect(try reopened.registeredPDF(second.id)?.pageIndex == 1)
      #expect(try reopened.registeredPDF(second.id)?.eligible == false)
      let snapshot = try reopened.backup(in: folder)
      let other = try StudyStore(at: folder.appendingPathComponent("other.pdf-library.sqlite"))
      try other.restore(from: snapshot, safetyFolder: folder)
      #expect(try other.registeredPDFs() == reopened.registeredPDFs())
      #expect(try other.chapters(first.id) == [chapter])
    }
  }

  @Test func phaseOneMigrationRetainsIDsRecordsTombstonesAndRecoverableV2Copy() throws {
    try fixture { folder, path in
      let (active, deleted) = try seedV2(path, page: 2)
      let db = try StudyStore(at: path)
      let migrated = try #require(db.registeredPDFs().first)
      #expect(migrated.id == RegisteredPDF.legacyID && migrated.pageIndex == 2)
      #expect(migrated.fingerprint == RegisteredPDF.legacyDigest && !migrated.eligible)
      try db.add(deleted)
      #expect(try db.report(day: day).records == [active])
      let backups = try FileManager.default.contentsOfDirectory(
        at: folder.appendingPathComponent("Migration Backups"), includingPropertiesForKeys: nil)
      #expect(backups.count == 1)
      let oldFile = try #require(backups.first)
      let v2 = try DatabaseQueue(path: oldFile.path)
      #expect(
        try v2.read { try StudyStore.migrations.appliedIdentifiers($0) } == [
          StudyStore.recordsVersion, StudyStore.readerVersion,
        ])
      let restored = try StudyStore(at: folder.appendingPathComponent("restored.sqlite"))
      try restored.restore(from: oldFile, safetyFolder: folder)
      #expect(try restored.registeredPDF(migrated.id) == migrated)
      #expect(try restored.report(day: day).records == [active])
    }
  }

  @Test func invalidLegacyPositionRollsBackMigrationAndLeavesBackup() throws {
    try fixture { folder, path in
      let (active, _) = try seedV2(path, page: 99)
      #expect(throws: (any Error).self) { try StudyStore(at: path) }
      let database = try DatabaseQueue(path: path.path)
      let (versions, hasLibrary, legacy, records) = try database.read { db in
        (
          try StudyStore.migrations.appliedIdentifiers(db), try db.tableExists("registered_pdf"),
          try ReadingPosition.fetchOne(db, key: 1), try StudyRecord.fetchAll(db)
        )
      }
      #expect(versions == [StudyStore.recordsVersion, StudyStore.readerVersion])
      #expect(!hasLibrary)
      #expect(legacy?.page == 99)
      #expect(records == [active])
      let recovered = try FileManager.default.contentsOfDirectory(
        at: folder.appendingPathComponent("Migration Backups"), includingPropertiesForKeys: nil)
      #expect(recovered.count == 1)
      let oldCopy = try DatabaseQueue(path: try #require(recovered.first).path)
      #expect(try oldCopy.read { try ReadingPosition.fetchOne($0, key: 1)?.page } == 99)
    }
  }

  @Test func unavailableMigrationBackupPreventsUpgrade() throws {
    try fixture { folder, path in
      let (active, _) = try seedV2(path, page: 1)
      let blocker = folder.appendingPathComponent("Migration Backups")
      try Data("unavailable directory".utf8).write(to: blocker)
      #expect(throws: (any Error).self) { try StudyStore(at: path) }
      let old = try DatabaseQueue(path: path.path)
      let (versions, records) = try old.read { db in
        (try StudyStore.migrations.appliedIdentifiers(db), try StudyRecord.fetchAll(db))
      }
      #expect(versions == [StudyStore.recordsVersion, StudyStore.readerVersion])
      #expect(records == [active])
    }
  }

  @Test func malformedLegacyStorageIsRejectedBeforeMigration() throws {
    try fixture { _, path in
      let (active, deleted) = try seedV2(path, page: 2)
      let old = try DatabaseQueue(path: path.path)
      // Schema 02 used an INTEGER-affinity column and the app bound Swift Ints.
      // A SQLite text value can still pass the original CHECK constraint.
      try old.write { try $0.execute(sql: "UPDATE reader SET page='unknown'") }
      #expect(throws: (any Error).self) { try StudyStore(at: path) }
      let (versions, rawPage, records, retired) = try old.read { db in
        (
          try StudyStore.migrations.appliedIdentifiers(db),
          try String.fetchOne(db, sql: "SELECT typeof(page) || ':' || page FROM reader"),
          try StudyRecord.fetchAll(db), try UUID.fetchAll(db, sql: "SELECT id FROM retired")
        )
      }
      #expect(versions == [StudyStore.recordsVersion, StudyStore.readerVersion])
      #expect(rawPage == "text:unknown")
      #expect(records == [active])
      #expect(retired == [deleted.id])

      // Numeric text that SQLite stores as a true integer remains compatible.
      try old.write { try $0.execute(sql: "UPDATE reader SET page='2'") }
      let migrated = try StudyStore(at: path)
      #expect(try migrated.registeredPDFs().first?.pageIndex == 2)
      #expect(try migrated.report(day: day).records == [active])
    }
  }

  @Test func restoreRejectsEachMalformedCoordinateAndKeepsActiveLibrary() throws {
    try fixture { folder, path in
      let active = try StudyStore(at: path)
      let record = practice(3, 4)
      try active.add(record)
      let retained = try register(active, digest: "a", title: "Retained")
      try active.savePage(2, for: retained.id)
      let chapter = ChapterRange(
        resourceID: retained.id, firstIndex: 1, lastIndex: 2, title: "Retained range")
      try active.saveChapter(chapter)
      let source = try StudyStore(at: folder.appendingPathComponent("source.sqlite"))
      let book = try register(source, digest: "b", title: "Restore fixture")
      try source.savePage(1, for: book.id)
      try source.saveChapter(
        ChapterRange(resourceID: book.id, firstIndex: 1, lastIndex: 2, title: "Fixture"))
      let valid = try source.backup(in: folder)
      let mutations = [
        "UPDATE registered_pdf SET pageIndex=1.5",
        "UPDATE registered_pdf SET pageCount=3.5",
        "UPDATE registered_pdf SET pageCount=9223372036854775808",
        "UPDATE pdf_chapter SET firstIndex=1.5",
        "UPDATE pdf_chapter SET lastIndex=2.5",
        "UPDATE pdf_chapter SET lastIndex=3",
      ]
      for (index, sql) in mutations.enumerated() {
        let damaged = folder.appendingPathComponent("damaged-\(index).sqlite")
        try FileManager.default.copyItem(at: valid, to: damaged)
        let connection = try DatabaseQueue(path: damaged.path)
        try connection.write { try $0.execute(sql: sql) }
        let integrity = try connection.read {
          try String.fetchOne($0, sql: "PRAGMA integrity_check")
        }
        #expect(integrity == "ok")
        #expect(throws: (any Error).self) {
          try active.restore(from: damaged, safetyFolder: folder)
        }
        #expect(try active.registeredPDFs().map(\.id) == [retained.id])
        #expect(try active.registeredPDF(retained.id)?.pageIndex == 2)
        #expect(try active.chapters(retained.id) == [chapter])
        #expect(try active.report(day: day).records == [record])
      }
      _ = try active.restore(from: valid, safetyFolder: folder)
      #expect(try active.registeredPDFs() == source.registeredPDFs())
      #expect(try active.chapters(book.id) == source.chapters(book.id))
    }
  }

  private func register(_ store: StudyStore, digest: String, title: String) throws -> RegisteredPDF
  {
    try store.registerPDF(
      fingerprint: String(repeating: digest, count: 64),
      path: "/synthetic/\(title).pdf", pageCount: 3,
      details: PDFDetails(title: title, subject: nil, edition: nil, eligible: false))
  }

  private func seedV2(_ url: URL, page: Int) throws -> (StudyRecord, StudyRecord) {
    let active = practice(4, 6)
    let deleted = practice(1, 2)
    let queue = try DatabaseQueue(path: url.path)
    try StudyStore.migrations.migrate(queue, upTo: StudyStore.readerVersion)
    try queue.write { db in
      try active.insert(db)
      try db.execute(sql: "INSERT INTO retired VALUES (?)", arguments: [deleted.id])
      try ReadingPosition(path: "/synthetic/missing.pdf", page: page).insert(db)
    }
    return (active, deleted)
  }
}
