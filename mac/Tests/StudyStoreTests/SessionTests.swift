import Foundation
import GRDB
import Testing

@testable import StudyStore

struct SessionTests {
  private let day = "2026-12-10"
  private let t: Int64 = 1_797_000_000_000
  private let practice = SessionContext(activity: .practice)

  private func withStore(_ run: (StudyStore, URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try run(StudyStore(at: folder.appendingPathComponent("active.sqlite")), folder)
  }

  private func span(_ start: Int64, _ end: Int64) -> SessionSpan {
    SessionSpan(startMS: t + start * 1_000, endMS: t + end * 1_000)
  }

  @Test func pauseIntervalsOverlapReplayCorrectionAndDeletion() throws {
    try withStore { store, _ in
      let date = StudyRecord.dayKey(SessionSpan.date(t), zone: .gmt)
      let id = UUID()
      let draft = try store.beginSession(id: id, context: practice, at: t, zone: .gmt)
      #expect(try store.beginSession(id: id, context: practice, at: t, zone: .gmt) == draft)
      #expect(throws: (any Error).self) {
        try store.beginSession(id: UUID(), context: practice, at: t, zone: .gmt)
      }
      #expect(throws: (any Error).self) {
        try store.checkpoint(draft, span: nil, interrupted: false, complete: true)
      }
      let paused = try store.checkpoint(
        draft, span: span(0, 120), interrupted: false, complete: false)
      #expect(paused.activeMS == 120_000)
      #expect(try store.report(day: date).sessions.isEmpty)
      #expect(throws: (any Error).self) {
        try store.logSession(
          id: UUID(), context: practice, span: span(130, 190), zone: .gmt, now: t + 1_000_000)
      }
      let done = try store.checkpoint(
        paused, span: span(420, 480), interrupted: false, complete: true)
      #expect(done.activeMS == 180_000)
      let legacy = StudyRecord(day: date, activity: .reading, minutes: 20)
      try store.add(legacy)
      try store.add(
        StudyRecord(
          day: date, activity: .practice, provider: "Synthetic",
          attempt: .first, correct: 4, attempted: 5))
      try store.logSession(
        id: id, context: practice, span: span(0, 480), zone: .gmt, now: t + 1_000_000)
      #expect(throws: (any Error).self) {
        try store.logSession(
          id: UUID(), context: SessionContext(activity: .anki),
          span: span(119, 150), zone: .gmt, now: t + 1_000_000)
      }
      try store.logSession(
        id: UUID(), context: practice, span: span(480, 500), zone: .gmt, now: t + 1_000_000)
      let report = try store.report(day: date)
      #expect(report.sessions.reduce(0) { $0 + $1.activeMS } == 200_000)
      #expect(report.minutes == [.reading: 20])
      #expect(
        report.practice.first?.counts.correct == 4 && report.practice.first?.counts.total == 5)

      try store.editSession(done, context: practice, replacement: span(0, 240), now: t + 1_000_000)
      let corrected = try #require(try store.sessionDetail(id))
      #expect(corrected.activeMS == 240_000)
      #expect(corrected.session.measured && corrected.session.correctedTime)
      #expect(throws: (any Error).self) { try store.deleteSession(done) }
      try store.deleteSession(corrected)
      try store.logSession(
        id: id, context: practice, span: span(0, 240), zone: .gmt, now: t + 1_000_000)
      #expect(try store.report(day: date).sessions.map(\.activeMS) == [20_000])
    }
  }

  @Test func eligibleResourcesUnknownContextAndInvalidCompletedInput() throws {
    try withStore { store, _ in
      let book = try store.registerPDF(
        fingerprint: String(repeating: "a", count: 64),
        path: "/synthetic/sample.pdf", pageCount: 3,
        details: PDFDetails(title: "Synthetic", subject: nil, edition: nil, eligible: false))
      let context = SessionContext(
        activity: .reading, resourceID: book.id, subject: " ", chapter: nil)
      for invalid in [
        context, SessionContext(activity: .reading, resourceID: UUID()),
        SessionContext(activity: .practice, resourceID: book.id),
      ] {
        #expect(throws: (any Error).self) {
          try store.beginSession(id: UUID(), context: invalid, at: t, zone: .gmt)
        }
      }
      try store.updatePDF(
        book.id, details: PDFDetails(title: "Synthetic", subject: nil, edition: nil, eligible: true)
      )
      #expect(throws: (any Error).self) {
        try store.logSession(
          id: UUID(), context: context, span: span(0, 0), zone: .gmt, now: t + 60_000)
      }
      #expect(throws: (any Error).self) {
        try store.logSession(
          id: UUID(), context: context, span: span(0, 61), zone: .gmt, now: t + 60_000)
      }
      let id = UUID()
      try store.logSession(id: id, context: context, span: span(0, 60), zone: .gmt, now: t + 60_000)
      let reopened = try StudyStore(at: store.url)
      let entry = try #require(try reopened.sessionDetail(id))
      #expect(entry.session.resourceID == book.id && entry.activeMS == 60_000)
      #expect(entry.session.subject == nil && entry.session.chapter == nil)
      try reopened.updatePDF(
        book.id, details: PDFDetails(title: "Renamed", subject: nil, edition: nil, eligible: false))
      try reopened.editSession(entry, context: context, replacement: nil, now: t + 60_000)
      #expect(try reopened.sessionDetail(id)?.session.resourceID == book.id)
    }
  }

  @Test func midnightAndChicagoDaylightSavingUseCivilDaysAndElapsedTime() throws {
    try withStore { store, _ in
      let zone = try #require(TimeZone(identifier: "America/Chicago"))
      var cal = Calendar(identifier: .gregorian)
      cal.timeZone = zone
      let midnight = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 11)))
      let pivot = try SessionSpan.milliseconds(midnight)
      try store.logSession(
        id: UUID(), context: practice,
        span: SessionSpan(startMS: pivot - 60_000, endMS: pivot + 60_000),
        zone: zone, now: pivot + 60_000)
      #expect(try store.report(day: day).sessions.map(\.activeMS) == [60_000])
      #expect(try store.report(day: "2026-12-11").sessions.map(\.activeMS) == [60_000])
      for (month, date, hours) in [(3, 8, 23), (11, 1, 25)] {
        let start = try #require(
          cal.date(from: DateComponents(year: 2026, month: month, day: date)))
        let end = try #require(cal.date(byAdding: .day, value: 1, to: start))
        let startMS = try SessionSpan.milliseconds(start)
        let endMS = try SessionSpan.milliseconds(end)
        #expect(endMS - startMS == Int64(hours) * 3_600_000)
        try store.logSession(
          id: UUID(), context: practice,
          span: SessionSpan(startMS: endMS - 30_000, endMS: endMS + 30_000), zone: zone,
          now: endMS + 30_000)
        #expect(
          try store.report(day: StudyRecord.dayKey(start, zone: zone)).sessions.map(\.activeMS) == [
            30_000
          ])
        #expect(
          try store.report(day: StudyRecord.dayKey(end, zone: zone)).sessions.map(\.activeMS) == [
            30_000
          ])
      }
    }
  }

  @Test func olderStoreBackedUpBeforeMigrationAndRecoveredOnFailure() throws {
    try withStore { _, folder in
      let path = folder.appendingPathComponent("v3.sqlite")
      let legacy = StudyRecord(day: day, activity: .anki, minutes: 45)
      let old = try DatabaseQueue(path: path.path)
      try StudyStore.migrations.migrate(old, upTo: StudyStore.libraryVersion)
      try old.write { db in
        try legacy.insert(db)
        // Simulate an unexpected schema object so migration fails after verifying its backup.
        try db.execute(sql: "CREATE TABLE session_slice(legacy INTEGER)")
      }
      #expect(throws: (any Error).self) { try StudyStore(at: path) }
      let state = try old.read { db in
        (
          try StudyStore.migrations.appliedIdentifiers(db), try db.tableExists("study_session"),
          try StudyRecord.fetchAll(db)
        )
      }
      #expect(!state.0.contains(StudyStore.sessionVersion) && !state.1 && state.2 == [legacy])
      let backups = try FileManager.default.contentsOfDirectory(
        at: folder.appendingPathComponent("Migration Backups"), includingPropertiesForKeys: nil)
      #expect(backups.count == 1)
      let copy = try DatabaseQueue(path: try #require(backups.first).path)
      #expect(try copy.read { try StudyRecord.fetchAll($0) } == [legacy])
      try old.write { try $0.execute(sql: "DROP TABLE session_slice") }
      let upgraded = try StudyStore(at: path)
      #expect(try upgraded.report(day: day).records == [legacy])
      #expect(try upgraded.report(day: day).sessions.isEmpty)
    }
  }

  @Test func verifiedRestoreKeepsDraftAndRejectsOverlappingOrMalformedSnapshots() throws {
    try withStore { active, folder in
      let activeID = UUID()
      try active.logSession(
        id: activeID, context: practice, span: span(0, 90), zone: .gmt, now: t + 900_000)
      let source = try StudyStore(at: folder.appendingPathComponent("source.sqlite"))
      try source.logSession(
        id: UUID(), context: practice, span: span(100, 200), zone: .gmt, now: t + 900_000)
      let draftID = UUID()
      let draft = try source.beginSession(
        id: draftID, context: practice, at: t + 200_000, zone: .gmt)
      let paused = try source.checkpoint(
        draft, span: span(200, 260), interrupted: false, complete: false)
      let good = try source.backup(in: folder)
      let overlap = folder.appendingPathComponent("overlap.sqlite")
      try FileManager.default.copyItem(at: good, to: overlap)
      let edit = try DatabaseQueue(path: overlap.path)
      try edit.write { db in
        try db.execute(
          sql: "UPDATE session_slice SET startMS=startMS-1000 WHERE sessionID=?",
          arguments: [draftID])
      }
      #expect(throws: (any Error).self) { try active.restore(from: overlap, safetyFolder: folder) }
      let malformed = folder.appendingPathComponent("malformed.sqlite")
      try FileManager.default.copyItem(at: good, to: malformed)
      let editAgain = try DatabaseQueue(path: malformed.path)
      try editAgain.write { try $0.execute(sql: "UPDATE session_slice SET day='2099-01-01'") }
      #expect(throws: (any Error).self) {
        try active.restore(from: malformed, safetyFolder: folder)
      }
      #expect(try active.sessionDetail(activeID)?.activeMS == 90_000)
      let emergency = try active.restore(from: good, safetyFolder: folder)
      #expect(try active.unfinishedSession() == paused)
      #expect(try active.sessionDetail(activeID) == nil)
      _ = try active.restore(from: emergency, safetyFolder: folder)
      #expect(try active.sessionDetail(activeID)?.activeMS == 90_000)
    }
  }
}
