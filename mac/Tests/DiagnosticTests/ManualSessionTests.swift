import Foundation
import StudyStore
import Testing

@testable import MCATLens

@MainActor struct ManualSessionTests {
  private func withStore(_ run: (StoreIO) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try run(StoreIO(try StudyStore(at: folder.appendingPathComponent("test.sqlite"))))
  }

  @Test func controlledClockExcludesPauseAndCrashGap() throws {
    try withStore { io in
      let t: Int64 = 1_797_000_000_000
      var now = SessionClockReading(wallMS: t, awakeMS: 0, continuousMS: 0)
      func advance(_ seconds: Int64) {
        now = SessionClockReading(
          wallMS: t + seconds * 1000, awakeMS: seconds * 1000,
          continuousMS: seconds * 1000)
      }
      let id = UUID()
      do {
        let first = try ManualSessions(io: io, sample: { now })
        try first.start(id: id, context: SessionContext(activity: .reading), zone: .gmt)
        advance(120)
        try first.pause()
        #expect(first.draft?.activeMS == 120_000)
        advance(420)
        try first.resume()
        advance(480)
        // Simulate process loss without another checkpoint.
      }
      let recovery = try ManualSessions(io: io, sample: { now })
      #expect(recovery.recovered && !recovery.running)
      #expect(recovery.draft?.activeMS == 120_000)
      advance(600)
      try recovery.resume()
      advance(660)
      try recovery.stop()
      #expect(try io.store.sessionDetail(id)?.activeMS == 180_000)
      #expect(try io.store.sessionDetail(id)?.session.interrupted == true)
    }
  }

  @Test func backwardsClockAndSleepGapExcludeAmbiguousSpans() throws {
    try withStore { io in
      let t: Int64 = 1_797_000_000_000
      var now = SessionClockReading(wallMS: t, awakeMS: 0, continuousMS: 0)
      let timer = try ManualSessions(io: io, sample: { now })
      let id = UUID()
      try timer.start(id: id, context: SessionContext(activity: .practice), zone: .gmt)
      now = SessionClockReading(wallMS: t + 60_000, awakeMS: 60_000, continuousMS: 60_000)
      try timer.pause()
      try timer.resume()
      now = SessionClockReading(wallMS: t - 120_000, awakeMS: 65_000, continuousMS: 65_000)
      try timer.pause()
      #expect(timer.draft?.activeMS == 60_000 && timer.warning != nil)
      try timer.resume()
      now = SessionClockReading(wallMS: t + 300_000, awakeMS: 70_000, continuousMS: 485_000)
      try timer.stop()
      #expect(try io.store.sessionDetail(id)?.activeMS == 60_000)
      #expect(try io.store.sessionDetail(id)?.session.interrupted == true)
    }
  }
}
