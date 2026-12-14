import Foundation
import GRDB

extension StudyStore {
  static func createSessionTables(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE study_session(
          id BLOB PRIMARY KEY NOT NULL, activity TEXT NOT NULL,
          resourceID BLOB REFERENCES registered_pdf(id), subject TEXT, chapter TEXT,
          zone TEXT NOT NULL, createdMS INTEGER NOT NULL CHECK(typeof(createdMS)='integer'),
          measured INTEGER NOT NULL CHECK(measured IN (0,1)),
          correctedTime INTEGER NOT NULL CHECK(correctedTime IN (0,1)),
          completed INTEGER NOT NULL CHECK(completed IN (0,1)),
          interrupted INTEGER NOT NULL CHECK(interrupted IN (0,1)),
        revision INTEGER NOT NULL CHECK(typeof(revision)='integer' AND revision>=0));
        CREATE UNIQUE INDEX single_session_draft ON study_session(completed) WHERE completed=0;
        CREATE TABLE session_slice(
          sessionID BLOB NOT NULL REFERENCES study_session(id) ON DELETE CASCADE,
          startMS INTEGER NOT NULL CHECK(typeof(startMS)='integer'),
          endMS INTEGER NOT NULL CHECK(typeof(endMS)='integer' AND endMS>startMS),
          day TEXT NOT NULL, PRIMARY KEY(sessionID,startMS));
        CREATE INDEX session_slice_day ON session_slice(day,sessionID);
        CREATE INDEX session_slice_end ON session_slice(endMS);
        """)
  }

  public func unfinishedSession() throws -> SessionDetail? {
    try queue.read(Self.loadDraft)
  }

  public func sessionDetail(_ id: UUID) throws -> SessionDetail? {
    try queue.read { try Self.loadSession(id, in: $0) }
  }

  public func beginSession(
    id: UUID, context: SessionContext, at now: Int64,
    zone: TimeZone
  ) throws -> SessionDetail {
    try queue.write { db in
      if let existing = try Self.loadSession(id, in: db), !existing.session.completed {
        return existing
      }
      try Self.requireNoDraft(db)
      guard try !Self.usedID(id, in: db) else {
        throw StudyError("That session was already saved or discarded.")
      }
      let session = StudySession(
        id: id, context: context, zone: zone, createdMS: now,
        measured: true, completed: false)
      try Self.validateContext(session, in: db)
      try session.insert(db)
      return SessionDetail(session: session, slices: [])
    }
  }

  public func resumeSession(_ original: SessionDetail) throws -> SessionDetail {
    try queue.write { db in
      guard !original.session.completed,
        try Self.loadSession(original.session.id, in: db) == original
      else { throw StudyError("The unfinished session changed. Reopen it before continuing.") }
      var session = original.session
      session.interrupted = session.interrupted || session.spanOpen == true
      session.spanOpen = true
      try Self.advanceRevision(&session)
      try session.update(db)
      return SessionDetail(session: session, slices: original.slices)
    }
  }

  // Compare both the input and exact expected output, including the revision.
  // This also recognizes a retry after the original transaction committed.
  public func checkpoint(
    _ original: SessionDetail, span: SessionSpan?, interrupted: Bool,
    complete: Bool
  ) throws -> SessionDetail {
    try queue.write { db in
      guard !original.session.completed else {
        throw StudyError("This session is already complete.")
      }
      var session = original.session
      session.completed = complete
      session.spanOpen = false
      session.interrupted = session.interrupted || interrupted
      let added = try span?.slices(for: session) ?? []
      let slices = (original.slices + added).sorted { $0.startMS < $1.startMS }
      try Self.validateSlices(slices, of: session)
      let changed = !added.isEmpty || session != original.session
      if changed { try Self.advanceRevision(&session) }
      let result = SessionDetail(session: session, slices: slices)
      let current = try Self.loadSession(session.id, in: db)
      if current == result { return result }
      guard current == original else {
        throw StudyError("The unfinished session changed. Reopen it before continuing.")
      }
      try Self.rejectOverlap(added, excluding: session.id, in: db)
      for slice in added { try slice.insert(db) }
      if changed { try session.update(db) }
      return result
    }
  }

  public func logSession(
    id: UUID, context: SessionContext, span: SessionSpan,
    zone: TimeZone, now: Int64
  ) throws {
    try queue.write { db in
      if try Self.usedID(id, in: db) { return }
      try Self.requireNoDraft(db)
      let session = StudySession(
        id: id, context: context, zone: zone, createdMS: now,
        measured: false, completed: true)
      try Self.validateContext(session, in: db)
      let slices = try Self.manualSlices(span, session: session, now: now)
      try Self.rejectOverlap(slices, excluding: id, in: db)
      try session.insert(db)
      for slice in slices { try slice.insert(db) }
    }
  }

  public func editSession(
    _ original: SessionDetail, context: SessionContext,
    replacement: SessionSpan?, now: Int64
  ) throws {
    try queue.write { db in
      try Self.requireNoDraft(db)
      let id = original.session.id
      guard original.session.completed, try Self.loadSession(id, in: db) == original
      else { throw StudyError("This session changed. Reopen it before saving.") }
      var session = original.session
      session.activity = context.activity
      session.resourceID = context.resourceID
      session.subject = context.subject
      session.chapter = context.chapter
      try Self.validateContext(session, retaining: original.session.resourceID, in: db)
      if let replacement {
        session.correctedTime = true
        session.correctedAtMS = now
        let slices = try Self.manualSlices(replacement, session: session, now: now)
        try Self.rejectOverlap(slices, excluding: id, in: db)
        try db.execute(sql: "DELETE FROM session_slice WHERE sessionID=?", arguments: [id])
        for slice in slices { try slice.insert(db) }
      }
      try Self.advanceRevision(&session)
      try session.update(db)
    }
  }

  public func deleteSession(_ original: SessionDetail) throws {
    try queue.write { db in
      let id = original.session.id
      guard try Self.loadSession(id, in: db) == original
      else { throw StudyError("This session changed. Reopen it before deleting.") }
      try db.execute(sql: "INSERT INTO retired VALUES (?)", arguments: [id])
      try original.session.delete(db)
    }
  }

  static func daySessions(_ day: String, in db: Database) throws -> [SessionDayEntry] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT s.*, b.title AS resourceTitle, SUM(p.endMS-p.startMS) AS activeMS
        FROM session_slice p JOIN study_session s ON p.sessionID=s.id
        LEFT JOIN registered_pdf b ON s.resourceID=b.id
        WHERE p.day=? AND s.completed=1
        GROUP BY s.id ORDER BY MIN(p.startMS) DESC
        """, arguments: [day]
    ).map { row in
      SessionDayEntry(
        session: try StudySession(row: row), activeMS: row["activeMS"],
        resourceTitle: row["resourceTitle"])
    }
  }

  static func validateSessions(_ db: Database, hasBoundaries: Bool, hasProvenance: Bool) throws {
    if hasProvenance {
      guard
        try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM study_session WHERE typeof(legacyBoundaryUnknown)<>'integer'
              OR legacyBoundaryUnknown NOT IN (0,1)
              OR (legacyBoundaryUnknown=1 AND measured=0) LIMIT 1
            """) == nil
      else { throw StudyError("The backup contains invalid session provenance.") }
    }
    if hasBoundaries {
      guard
        try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM study_session WHERE typeof(spanOpen)<>'integer' OR spanOpen NOT IN (0,1)
              OR typeof(correctedAtMS) NOT IN ('integer','null') LIMIT 1
            """) == nil
      else { throw StudyError("The backup contains invalid session boundaries.") }
    }
    guard
      try Int.fetchOne(
        db,
        sql: """
          SELECT 1 FROM study_session s WHERE typeof(createdMS)<>'integer'
            OR typeof(measured)<>'integer' OR typeof(correctedTime)<>'integer'
            OR typeof(completed)<>'integer' OR typeof(interrupted)<>'integer'
            OR typeof(revision)<>'integer'
            OR measured NOT IN (0,1) OR correctedTime NOT IN (0,1)
            OR completed NOT IN (0,1) OR interrupted NOT IN (0,1)
            OR EXISTS(SELECT 1 FROM study WHERE id=s.id)
            OR EXISTS(SELECT 1 FROM retired WHERE id=s.id)
          LIMIT 1
          """) == nil,
      try Int.fetchOne(
        db,
        sql: """
          SELECT 1 FROM session_slice WHERE typeof(startMS)<>'integer' OR typeof(endMS)<>'integer'
          LIMIT 1
          """) == nil,
      try Int.fetchOne(db, sql: "SELECT count(*) FROM study_session WHERE completed=0") ?? 0 <= 1
    else { throw StudyError("The backup contains invalid sessions.") }
    let sessions = try StudySession.fetchCursor(db)
    while let session = try sessions.next() {
      guard session.hasValidMetadata else {
        throw StudyError("The backup contains invalid session details.")
      }
      try validateSlices(slices(session.id, in: db), of: session)
    }
    guard
      try Int.fetchOne(
        db,
        sql: """
          SELECT 1 FROM (
            SELECT startMS, MAX(endMS) OVER (ORDER BY startMS,endMS
              ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS priorEnd FROM session_slice
          ) WHERE priorEnd>startMS LIMIT 1
          """) == nil
    else { throw StudyError("The backup contains overlapping sessions.") }
  }

  private static func loadDraft(_ db: Database) throws -> SessionDetail? {
    guard
      let session = try StudySession.fetchOne(
        db, sql: "SELECT * FROM study_session WHERE completed=0")
    else { return nil }
    return SessionDetail(session: session, slices: try slices(session.id, in: db))
  }

  private static func loadSession(_ id: UUID, in db: Database) throws -> SessionDetail? {
    guard let session = try StudySession.fetchOne(db, key: id) else { return nil }
    return SessionDetail(session: session, slices: try slices(id, in: db))
  }

  private static func slices(_ id: UUID, in db: Database) throws -> [SessionSlice] {
    try SessionSlice.fetchAll(
      db, sql: "SELECT * FROM session_slice WHERE sessionID=? ORDER BY startMS",
      arguments: [id])
  }

  private static func requireNoDraft(_ db: Database) throws {
    guard try Int.fetchOne(db, sql: "SELECT 1 FROM study_session WHERE completed=0 LIMIT 1") == nil
    else { throw StudyError("Finish or discard the unfinished session first.") }
  }

  private static func usedID(_ id: UUID, in db: Database) throws -> Bool {
    if try StudySession.exists(db, key: id) || StudyRecord.exists(db, key: id) { return true }
    return try Int.fetchOne(db, sql: "SELECT 1 FROM retired WHERE id=?", arguments: [id]) != nil
  }

  private static func advanceRevision(_ session: inout StudySession) throws {
    guard session.revision < Int.max - 1 else {
      throw StudyError("Session revision is out of range.")
    }
    session.revision += 1
  }

  private static func validateContext(
    _ session: StudySession, retaining: UUID? = nil,
    in db: Database
  ) throws {
    guard session.hasValidMetadata else { throw StudyError("Check the session date and details.") }
    if let id = session.resourceID, id != retaining {
      guard try RegisteredPDF.fetchOne(db, key: id)?.eligible == true else {
        throw StudyError("Choose a registered PDF marked as eligible for study.")
      }
    }
  }

  private static func manualSlices(
    _ span: SessionSpan, session: StudySession,
    now: Int64
  ) throws -> [SessionSlice] {
    guard SessionSpan.validInstant(now), span.endMS <= now else {
      throw StudyError("A completed session cannot end in the future.")
    }
    let slices = try span.slices(for: session)
    try validateSlices(slices, of: session)
    return slices
  }

  private static func rejectOverlap(
    _ slices: [SessionSlice], excluding id: UUID,
    in db: Database
  ) throws {
    for slice in slices {
      guard
        try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM session_slice WHERE endMS>? AND startMS<? AND sessionID<>? LIMIT 1
            """, arguments: [slice.startMS, slice.endMS, id]) == nil
      else {
        throw SessionIntervalConflict()
      }
    }
  }

  private static func validateSlices(_ slices: [SessionSlice], of session: StudySession) throws {
    guard !session.completed || !slices.isEmpty else {
      throw StudyError("There is no verified time to save. Resume or discard this session.")
    }
    var last: Int64?
    var total: Int64 = 0
    let continuous = !session.measured || session.correctedTime
    // Legacy corrected entries have no recorded correction instant. Original
    // manual entries must end by creation, and new corrections by correction time.
    let latestEnd =
      session.correctedTime
      ? session.correctedAtMS
      : (session.measured ? nil : session.createdMS)
    for slice in slices {
      let span = SessionSpan(startMS: slice.startMS, endMS: slice.endMS)
      if let last, last > slice.startMS { throw SessionIntervalConflict() }
      guard
        !continuous || (last ?? slice.startMS) == slice.startMS,
        latestEnd.map({ slice.endMS <= $0 }) ?? true,
        try span.slices(for: session) == [slice]
      else { throw StudyError("Session intervals overlap or have an invalid day.") }
      total += slice.endMS - slice.startMS
      guard total <= SessionSpan.maximumActiveMS else {
        throw StudyError("A session can contain up to 24 active hours.")
      }
      last = slice.endMS
    }
  }
}
