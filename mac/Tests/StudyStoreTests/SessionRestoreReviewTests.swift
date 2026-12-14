import Foundation
import GRDB
import Testing

@testable import StudyStore

struct SessionRestoreReviewTests {
  private let t: Int64 = 1_797_000_000_000
  private let context = SessionContext(activity: .practice)

  private func withStore(_ run: (StudyStore, URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try run(StudyStore(at: folder.appendingPathComponent("active.sqlite")), folder)
  }

  @Test func restoreRejectsImpossibleOriginalManualIntervalButAcceptsLaterCorrection() throws {
    try withStore { active, folder in
      let source = try StudyStore(at: folder.appendingPathComponent("source.sqlite"))
      let id = UUID()
      try source.logSession(
        id: id, context: context, span: SessionSpan(startMS: t - 60_000, endMS: t),
        zone: .gmt, now: t)
      let backup = try source.backup(in: folder)
      let changed = try DatabaseQueue(path: backup.path)
      let future = try #require(StudyRecord.date(for: "2090-01-02", zone: .gmt))
      let futureMS = try SessionSpan.milliseconds(future)
      try changed.write { db in
        try db.execute(
          sql: "UPDATE session_slice SET startMS=?, endMS=?, day=?",
          arguments: [futureMS, futureMS + 60_000, "2090-01-02"])
      }
      try changed.close()
      let span = SessionSpan(startMS: futureMS, endMS: futureMS + 60_000)
      #expect(throws: (any Error).self) {
        try active.logSession(id: UUID(), context: context, span: span, zone: .gmt, now: t)
      }
      let retained = UUID()
      try active.logSession(
        id: retained, context: context,
        span: SessionSpan(startMS: t - 60_000, endMS: t), zone: .gmt, now: t)
      #expect(throws: (any Error).self) { try active.restore(from: backup, safetyFolder: folder) }
      #expect(try active.sessionDetail(retained)?.activeMS == 60_000)
      #expect(try active.report(day: "2090-01-02").sessions.isEmpty)
      let original = try #require(try source.sessionDetail(id))
      try source.editSession(original, context: context, replacement: span, now: futureMS + 60_000)
      let corrected = try source.backup(in: folder)
      try active.restore(from: corrected, safetyFolder: folder)
      let result = try #require(try active.sessionDetail(id))
      #expect(result.activeMS == 60_000 && result.session.correctedTime)
      #expect(result.session.createdMS == t && result.session.correctedAtMS == futureMS + 60_000)
      let invalidCorrection = try DatabaseQueue(path: corrected.path)
      try invalidCorrection.write { db in
        try db.execute(sql: "UPDATE session_slice SET endMS=endMS+1000")
      }
      try invalidCorrection.close()
      #expect(throws: (any Error).self) {
        try active.restore(from: corrected, safetyFolder: folder)
      }
      #expect(try active.sessionDetail(id) == result)

    }
  }

  @Test func ra02CrossDayCorrectionConflictRollbackAndDeletion() throws {
    try withStore { store, _ in
      let zone = try #require(TimeZone(identifier: "America/Chicago"))
      let mid = try #require(StudyRecord.date(for: "2026-12-11", zone: zone))
      var cal = Calendar(identifier: .gregorian)
      cal.timeZone = zone
      let pivot = try SessionSpan.milliseconds(cal.startOfDay(for: mid))
      let today = "2026-12-11"
      let prior = "2026-12-10"
      let legacy = StudyRecord(day: prior, activity: .reading, minutes: 20)
      try store.add(legacy)
      try store.add(
        StudyRecord(
          day: today, activity: .practice, provider: "Generated", attempt: .first,
          correct: 4, attempted: 5))
      let id = UUID()
      try store.logSession(
        id: id, context: context,
        span: SessionSpan(startMS: pivot - 60_000, endMS: pivot + 60_000),
        zone: zone, now: pivot + 300_000)
      try store.logSession(
        id: UUID(), context: SessionContext(activity: .other),
        span: SessionSpan(startMS: pivot + 120_000, endMS: pivot + 180_000),
        zone: zone, now: pivot + 300_000)
      let original = try #require(try store.sessionDetail(id))
      #expect(try store.report(day: prior).sessions.map(\.activeMS) == [60_000])
      #expect(throws: (any Error).self) {
        try store.editSession(
          original, context: context,
          replacement: SessionSpan(startMS: pivot, endMS: pivot + 180_000), now: pivot + 300_000)
      }
      #expect(try store.sessionDetail(id) == original)
      try store.editSession(
        original, context: context,
        replacement: SessionSpan(startMS: pivot, endMS: pivot + 120_000), now: pivot + 300_000)
      #expect(try store.report(day: prior).sessions.isEmpty)
      #expect(try store.report(day: prior).minutes == [.reading: 20])
      #expect(try store.report(day: today).sessions.map(\.activeMS) == [60_000, 120_000])
      let revised = try #require(try store.sessionDetail(id))
      try store.deleteSession(revised)
      #expect(try store.report(day: today).sessions.map(\.activeMS) == [60_000])
      #expect(try store.report(day: today).practice.first?.counts.correct == 4)
      #expect(try store.report(day: today).practice.first?.counts.total == 5)
    }
  }

  @Test func ra02SessionRestoreApplyFailureKeepsDraftAndVerifiedSafetyCopy() throws {
    try withStore { active, folder in
      let draft = try active.beginSession(id: UUID(), context: context, at: t, zone: .gmt)
      let saved = try active.checkpoint(
        draft, span: SessionSpan(startMS: t, endMS: t + 60_000),
        interrupted: false, complete: false)
      let source = try StudyStore(at: folder.appendingPathComponent("source.sqlite"))
      let incoming = UUID()
      try source.logSession(
        id: incoming, context: context, span: SessionSpan(startMS: t, endMS: t + 60_000),
        zone: .gmt, now: t + 60_000)
      let backup = try source.backup(in: folder)
      let safety = folder.appendingPathComponent("safety")
      try active.queue.write { db in
        try db.execute(
          sql: """
            CREATE TRIGGER fail_restore BEFORE INSERT ON study_session
            BEGIN SELECT RAISE(ABORT, 'synthetic apply failure'); END
            """)
      }
      #expect(throws: (any Error).self) { try active.restore(from: backup, safetyFolder: safety) }
      #expect(try active.unfinishedSession() == saved)
      #expect(try active.sessionDetail(incoming) == nil)
      let copies = try FileManager.default.contentsOfDirectory(
        at: safety, includingPropertiesForKeys: nil)
      #expect(copies.count == 1)
      let safetyCopy = try #require(copies.first)
      let verified = try StudyStore(at: safetyCopy)
      #expect(try verified.unfinishedSession() == saved)
      try active.queue.write { try $0.execute(sql: "DROP TRIGGER fail_restore") }
      try active.restore(from: backup, safetyFolder: safety)
      #expect(try active.unfinishedSession() == nil)
      #expect(try active.sessionDetail(incoming)?.activeMS == 60_000)
    }
  }

  @Test func matchingCommittedCheckpointRetryDoesNotDuplicateSlices() throws {
    try withStore { store, _ in
      let draft = try store.beginSession(id: UUID(), context: context, at: t, zone: .gmt)
      let span = SessionSpan(startMS: t, endMS: t + 30_000)
      let result = try store.checkpoint(draft, span: span, interrupted: false, complete: true)
      let retry = try store.checkpoint(draft, span: span, interrupted: false, complete: true)
      #expect(retry == result && retry.activeMS == 30_000 && retry.slices.count == 1)
    }
  }

  @Test func schema04MigrationKeepsLegacyDraftAndCorrectedHistory() throws {
    try withStore { _, folder in
      let url = folder.appendingPathComponent("v4.sqlite")
      let v4 = try DatabaseQueue(path: url.path)
      try StudyStore.migrations.migrate(v4, upTo: StudyStore.sessionVersion)
      let oldID = UUID()
      let draftID = UUID()
      try v4.write { db in
        for (id, finished) in [(oldID, true), (draftID, false)] {
          try db.execute(
            sql: """
              INSERT INTO study_session(id,activity,zone,createdMS,measured,correctedTime,completed,interrupted,revision)
              VALUES (?, 'Practice', 'GMT', ?, ?, ?, ?, 0, 0)
              """, arguments: [id, t, !finished, finished, finished])
        }
        try db.execute(
          sql: "INSERT INTO session_slice VALUES (?,?,?,?)",
          arguments: [oldID, t, t + 60_000, StudyRecord.dayKey(SessionSpan.date(t), zone: .gmt)])
      }
      let upgraded = try StudyStore(at: url)
      #expect(try upgraded.sessionDetail(oldID)?.activeMS == 60_000)
      #expect(try upgraded.sessionDetail(oldID)?.session.correctedAtMS == nil)
      let migrated = try #require(try upgraded.unfinishedSession())
      #expect(migrated.session.spanOpen == false && migrated.session.legacyBoundaryUnknown == true)
      let reopened = try upgraded.resumeSession(migrated)
      #expect(reopened.session.spanOpen == true && !reopened.session.interrupted)
      #expect(reopened.session.legacyBoundaryUnknown == true)
      let copies = try FileManager.default.contentsOfDirectory(
        at: folder.appendingPathComponent("Migration Backups"), includingPropertiesForKeys: nil)
      #expect(copies.count == 1)
      let snapshot = try DatabaseQueue(path: try #require(copies.first).path)
      let versions = try snapshot.read { try StudyStore.migrations.appliedIdentifiers($0) }
      #expect(
        versions.contains(StudyStore.sessionVersion)
          && !versions.contains(StudyStore.sessionEvidenceVersion))
    }
  }

  @Test func schema05RestorePreservesUncertainAndCleanProvenance() throws {
    try withStore { active, folder in
      let source = folder.appendingPathComponent("v5.sqlite")
      let v5 = try DatabaseQueue(path: source.path)
      try StudyStore.migrations.migrate(v5, upTo: StudyStore.sessionEvidenceVersion)
      let ambiguous = UUID()
      let clean = UUID()
      let draft = UUID()
      let date = StudyRecord.dayKey(SessionSpan.date(t), zone: .gmt)
      try v5.write { db in
        for (index, id) in [ambiguous, clean, draft].enumerated() {
          try db.execute(
            sql: """
              INSERT INTO study_session(id,activity,zone,createdMS,measured,correctedTime,completed,interrupted,revision,spanOpen)
              VALUES (?, 'Practice', 'GMT', ?, 1, 0, ?, ?, 0, ?)
              """, arguments: [id, t, id != draft, id == ambiguous, id == draft])
          let start = t + Int64(index) * 60_000
          try db.execute(
            sql: "INSERT INTO session_slice VALUES (?,?,?,?)",
            arguments: [id, start, start + 60_000, date])
        }
      }
      _ = try active.restore(from: source, safetyFolder: folder)
      let uncertain = try #require(try active.sessionDetail(ambiguous))
      #expect(uncertain.session.legacyBoundaryUnknown == true && !uncertain.session.interrupted)
      #expect(uncertain.activeMS == 60_000)
      #expect(try active.sessionDetail(clean)?.session.legacyBoundaryUnknown == false)
      let paused = try #require(try active.unfinishedSession())
      #expect(paused.session.legacyBoundaryUnknown == true && paused.session.spanOpen == false)
      #expect(paused.activeMS == 60_000)
      let opened = try active.resumeSession(paused)
      #expect(opened.session.spanOpen == true && !opened.session.interrupted)
      let lost = try active.checkpoint(opened, span: nil, interrupted: true, complete: true)
      #expect(lost.session.interrupted && lost.session.legacyBoundaryUnknown == true)
      #expect(lost.activeMS == 60_000)
      #expect(
        try v5.read { try Int.fetchOne($0, sql: "SELECT sum(interrupted) FROM study_session") } == 1
      )
      try v5.write { db in
        try db.execute(
          sql: """
            CREATE TRIGGER fail_provenance BEFORE UPDATE OF spanOpen ON study_session
            BEGIN SELECT RAISE(ABORT, 'synthetic schema-06 migration fault'); END
            """)
      }
      #expect(throws: (any Error).self) { try StudyStore(at: source) }
      let oldState = try v5.read { db in
        (
          try StudyStore.migrations.appliedIdentifiers(db),
          try db.columns(in: "study_session").map(\.name),
          try Int.fetchOne(db, sql: "SELECT count(*) FROM session_slice")
        )
      }
      #expect(oldState.0.contains(StudyStore.sessionEvidenceVersion))
      #expect(!oldState.0.contains(StudyStore.sessionProvenanceVersion))
      #expect(!oldState.1.contains("legacyBoundaryUnknown") && oldState.2 == 3)
    }

  }

}
