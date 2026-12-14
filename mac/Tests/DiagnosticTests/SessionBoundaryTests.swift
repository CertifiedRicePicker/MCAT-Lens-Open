import Foundation
import GRDB
import Testing

@testable import MCATLens
@testable import StudyStore

@MainActor struct SessionBoundaryTests {
  let t: Int64 = 1_797_000_000_000

  private func makeApp(_ folder: URL, sample: @escaping () -> SessionClockReading) throws
    -> AppState
  {
    let unusedFixture = folder.appendingPathComponent("unused.pdf")
    return try AppState(
      folder: folder, samples: SyntheticPDFs(notebook: unusedFixture, workbook: unusedFixture),
      diagnostics: DiagnosticHistory(), sessionSample: sample)
  }

  private func reading(_ awake: Int64, wall: Int64? = nil) -> SessionClockReading {
    SessionClockReading(wallMS: t + (wall ?? awake), awakeMS: awake, continuousMS: awake)
  }

  @Test func boundaryRetriesRetainAllMeasuredTime() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = reading(0)
    let app = try makeApp(folder) { now }
    let timer = app.sessionTimer
    let id = UUID()
    try timer.start(id: id, context: SessionContext(activity: .practice), zone: .gmt)
    now = reading(60_000)
    try timer.pause()
    try timer.resume()
    now = reading(90_000)
    try app.io.store.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_checkpoint BEFORE INSERT ON session_slice
          BEGIN SELECT RAISE(ABORT, 'synthetic transient checkpoint failure'); END
          """)
    }
    #expect(!app.pauseForBoundary())
    #expect(timer.warning != nil && !timer.running)
    #expect(try app.io.store.unfinishedSession()?.activeMS == 60_000)
    try app.io.store.queue.write { try $0.execute(sql: "DROP TRIGGER fail_checkpoint") }
    now = reading(120_000)
    #expect(app.pauseForBoundary())
    #expect(app.pauseForBoundary())
    #expect(try app.io.store.unfinishedSession()?.activeMS == 90_000)
    try timer.stop()
    #expect(try app.io.store.sessionDetail(id)?.activeMS == 90_000)
    #expect(try app.io.store.sessionDetail(id)?.session.interrupted == false)
  }

  @Test func cleanCheckpointRetainsProvenanceOnReopen() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = reading(0)
    let id = UUID()
    do {
      let app = try makeApp(folder) { now }
      try app.sessionTimer.start(id: id, context: SessionContext(activity: .reading), zone: .gmt)
      now = reading(45_000)
      #expect(app.pauseForBoundary())
      #expect(try app.io.store.unfinishedSession()?.session.interrupted == false)
    }
    now = reading(300_000)
    let reopened = try makeApp(folder) { now }
    #expect(reopened.sessionTimer.draft?.activeMS == 45_000)
    #expect(!reopened.sessionTimer.running && reopened.sessionTimer.recovered)
    try reopened.sessionTimer.stop()
    #expect(try reopened.io.store.sessionDetail(id)?.activeMS == 45_000)
    #expect(try reopened.io.store.sessionDetail(id)?.session.interrupted == false)
  }

  @Test func adjacentCheckpointPreservesBothMeasuredSpans() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = reading(0)
    let app = try makeApp(folder) { now }
    let timer = app.sessionTimer
    let id = UUID()
    try timer.start(id: id, context: SessionContext(activity: .reading), zone: .gmt)
    now = reading(60_000, wall: 59_000)
    try timer.pause()
    #expect(timer.draft?.slices.last?.endMS == t + 60_000)
    #expect(timer.warning == nil)
    try timer.resume()
    now = reading(120_000, wall: 119_000)
    try timer.stop()
    let complete = try #require(try app.io.store.sessionDetail(id))
    #expect(complete.activeMS == 120_000)
    #expect(complete.slices.count == 2)
    #expect(complete.slices.first?.endMS == complete.slices.last?.startMS)
    #expect(try app.io.store.sessionDetail(id)?.session.interrupted == false)
  }

  @Test func failedStopRetriesFrozenSpanAndCompletesOnlyOnce() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = reading(0)
    let app = try makeApp(folder) { now }
    let timer = app.sessionTimer
    let id = UUID()
    try timer.start(id: id, context: SessionContext(activity: .practice), zone: .gmt)
    now = reading(30_000)
    try app.io.store.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_stop BEFORE UPDATE OF completed ON study_session WHEN NEW.completed=1
          BEGIN SELECT RAISE(ABORT, 'synthetic stop failure'); END
          """)
    }
    #expect(throws: (any Error).self) { try timer.stop() }
    #expect(timer.savePending)
    #expect(try app.io.store.unfinishedSession()?.activeMS == 0)
    try app.io.store.queue.write { try $0.execute(sql: "DROP TRIGGER fail_stop") }
    now = reading(120_000)
    try timer.stop()
    try timer.stop()
    #expect(try app.io.store.sessionDetail(id)?.activeMS == 30_000)
    #expect(try app.io.store.sessionDetail(id)?.session.completed == true)
  }

  @Test func conflictExclusionFinishesOnlyThePreviouslySavedTime() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let t: Int64 = 1_797_000_000_000
    var awake: Int64 = 0
    var wall: Int64 = 0
    let pdf = folder.appendingPathComponent("unused.pdf")
    let app = try AppState(
      folder: folder, samples: SyntheticPDFs(notebook: pdf, workbook: pdf),
      diagnostics: DiagnosticHistory(),
      sessionSample: {
        SessionClockReading(wallMS: t + wall, awakeMS: awake, continuousMS: awake)
      })
    let db = app.io.store
    let timer = app.sessionTimer
    let context = SessionContext(activity: .practice)
    let existingID = UUID()
    try db.logSession(
      id: existingID, context: context,
      span: SessionSpan(startMS: t - 120_000, endMS: t - 60_000), zone: .gmt, now: t)
    let id = UUID()
    try timer.start(id: id, context: context, zone: .gmt)
    awake = 60_000
    wall = 60_000
    try db.queue.write {
      try $0.execute(
        sql: """
          CREATE TRIGGER fault BEFORE INSERT ON session_slice
          BEGIN SELECT RAISE(ABORT, 'review pause fault'); END
          """)
    }
    #expect(throws: (any Error).self) { try timer.pause() }
    #expect(!app.pauseForBoundary() && timer.savePending && !timer.running)
    #expect(throws: (any Error).self) { try timer.resume() }
    try db.queue.write { try $0.execute(sql: "DROP TRIGGER fault") }
    awake = 90_000
    wall = 90_000
    try timer.pause()
    try timer.pause()
    #expect(timer.draft?.activeMS == 60_000)
    #expect(timer.draft?.slices.count == 1 && !timer.savePending)

    // A backwards wall change during a pause can place a valid new measurement
    // on top of a different, already completed interval.
    wall = -120_000
    try timer.resume()
    awake = 120_000
    wall = -90_000
    #expect(throws: SessionIntervalConflict.self) { try timer.stop() }
    #expect(throws: SessionIntervalConflict.self) { try timer.stop() }
    #expect(!app.pauseForBoundary() && timer.savePending)
    #expect(try db.unfinishedSession()?.activeMS == 60_000)
    #expect(try db.sessionDetail(id)?.session.completed == false)
    let existing = try #require(try db.sessionDetail(existingID))
    #expect(throws: (any Error).self) {
      try db.editSession(
        existing, context: context,
        replacement: SessionSpan(startMS: t - 240_000, endMS: t - 180_000), now: t)
    }
    #expect(timer.conflictingMS == 30_000)
    try db.queue.write {
      try $0.execute(
        sql: """
          CREATE TRIGGER fault_resolution BEFORE UPDATE OF completed ON study_session
          WHEN NEW.completed=1 BEGIN SELECT RAISE(ABORT, 'review resolution write fault'); END
          """)
    }
    #expect(throws: (any Error).self) { try timer.discardConflictingSpan() }
    #expect(timer.conflictingMS == nil && timer.savePending)
    #expect(try db.unfinishedSession()?.activeMS == 60_000)
    try db.queue.write { try $0.execute(sql: "DROP TRIGGER fault_resolution") }
    try timer.stop()
    #expect(app.pauseForBoundary())
    #expect(timer.conflictingMS == nil && timer.draft == nil)
    #expect(timer.warning?.contains("30 sec") == true)
    let saved = try #require(try db.sessionDetail(id))
    #expect(saved.session.completed && saved.activeMS == 60_000 && saved.slices.count == 1)
    #expect(try db.sessionDetail(existingID) == existing)
  }

}
