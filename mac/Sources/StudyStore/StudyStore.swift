#if RA04_QA_SEED && RA04_PERSONAL_ACTIVATED
  import CryptoKit
#endif
import Darwin
import Foundation
import GRDB
import LensCore

public final class StudyStore: Sendable {
  let queue: DatabaseQueue
  public let url: URL
  public let hasPlanner: Bool
  private let verificationWorkspace: VerificationWorkspace?
  public var isPersonalWorkspace: Bool { verificationWorkspace?.profile == .personal }
  static let applicationID = 0x4D43_4C41
  static let recordsVersion = "01-synthetic-records"
  static let readerVersion = "02-reader-and-deletions"
  static let libraryVersion = "03-registered-pdfs"
  static let sessionVersion = "04-manual-sessions"
  static let sessionEvidenceVersion = "05-session-boundaries"
  static let sessionProvenanceVersion = "06-session-provenance"

  static var migrations: DatabaseMigrator { migrator() }

  static func migrator(
    verificationIdentity: UUID? = nil, profile: WorkspaceProfile = .synthetic
  ) -> DatabaseMigrator {
    var m = DatabaseMigrator()
    m.registerMigration(recordsVersion) { db in
      try db.execute(
        sql: """
          PRAGMA application_id = \(applicationID);
          CREATE TABLE study(
            id BLOB PRIMARY KEY NOT NULL, day TEXT NOT NULL, activity TEXT NOT NULL,
            provider TEXT, subject TEXT, attempt TEXT, correct INTEGER,
            attempted INTEGER, minutes INTEGER,
            CHECK ((activity = 'Practice' AND provider IS NOT NULL AND length(trim(provider)) > 0
              AND attempt IS NOT NULL AND attempt IN ('First','Repeat','Unknown')
              AND correct IS NOT NULL AND attempted IS NOT NULL AND attempted > 0
              AND correct BETWEEN 0 AND attempted AND minutes IS NULL)
              OR (activity IN ('Reading','Anki','CARS') AND minutes IS NOT NULL
              AND minutes BETWEEN 1 AND 1440 AND correct IS NULL AND attempted IS NULL
              AND attempt IS NULL AND subject IS NULL AND provider IS NULL)));
          CREATE INDEX study_day_scope ON study(day, activity, provider, attempt, subject);
          """)
    }
    m.registerMigration(readerVersion) { db in
      try db.execute(
        sql: """
          CREATE TABLE reader(id INTEGER PRIMARY KEY CHECK(id=1), path TEXT NOT NULL,
                              page INTEGER NOT NULL CHECK(page >= 0));
          CREATE TABLE retired(id BLOB PRIMARY KEY NOT NULL);
          """)
    }
    m.registerMigration(libraryVersion) { db in
      try db.execute(
        sql: """
          CREATE TABLE registered_pdf(
            id BLOB PRIMARY KEY NOT NULL, fingerprint TEXT NOT NULL UNIQUE CHECK(length(fingerprint)=64),
            path TEXT NOT NULL CHECK(substr(path,1,1)='/'), pageCount INTEGER NOT NULL CHECK(pageCount>0),
            pageIndex INTEGER NOT NULL CHECK(pageIndex>=0 AND pageIndex<pageCount),
            title TEXT NOT NULL CHECK(length(trim(title))>0), subject TEXT, edition TEXT,
            eligible INTEGER NOT NULL CHECK(eligible IN (0,1)));
          CREATE TABLE pdf_chapter(
            resourceID BLOB NOT NULL REFERENCES registered_pdf(id),
            firstIndex INTEGER NOT NULL CHECK(firstIndex>=0),
            lastIndex INTEGER NOT NULL CHECK(lastIndex>=firstIndex),
            title TEXT NOT NULL CHECK(length(trim(title))>0), PRIMARY KEY(resourceID, firstIndex));
          """)
      if try Int.fetchOne(
        db,
        sql: """
          SELECT 1 FROM reader WHERE typeof(page) <> 'integer' OR page NOT BETWEEN 0 AND 2 LIMIT 1
          """) != nil
      {
        throw StudyError("The previous notebook position is invalid. The store was preserved.")
      }
      if let legacy = try ReadingPosition.fetchOne(db, key: 1) {
        guard legacy.path.hasPrefix("/") else {
          throw StudyError("The previous notebook position is invalid. The store was preserved.")
        }
        try RegisteredPDF(
          id: RegisteredPDF.legacyID, fingerprint: RegisteredPDF.legacyDigest,
          path: legacy.path, pageCount: 3, pageIndex: legacy.page,
          title: "Practice notebook", subject: nil, edition: nil, eligible: false
        ).insert(db)
      }
    }
    m.registerMigration(sessionVersion, migrate: Self.createSessionTables)
    m.registerMigration(sessionEvidenceVersion) { db in
      try db.execute(
        sql: """
          ALTER TABLE study_session ADD COLUMN spanOpen INTEGER NOT NULL DEFAULT 0 CHECK(spanOpen IN (0,1));
          ALTER TABLE study_session ADD COLUMN correctedAtMS INTEGER;
          UPDATE study_session SET spanOpen=1 WHERE completed=0;
          """)
    }
    // Schema 05 cannot identify which open or interrupted flags were
    // inferred from legacy drafts. Keep that evidence explicitly uncertain.
    m.registerMigration(sessionProvenanceVersion) { db in
      try db.execute(
        sql: """
          ALTER TABLE study_session ADD COLUMN legacyBoundaryUnknown INTEGER NOT NULL DEFAULT 0
            CHECK(legacyBoundaryUnknown IN (0,1));
          UPDATE study_session SET legacyBoundaryUnknown=1, spanOpen=0, interrupted=0
            WHERE spanOpen=1 OR interrupted=1;
          """)
    }
    if let verificationIdentity {
      m.registerMigration(permanentIdentityVersion) { db in
        try db.execute(sql: workspaceMetadataSchema())
        try db.execute(
          sql: "INSERT INTO workspace_metadata VALUES (1, ?, ?)",
          arguments: [verificationIdentity, profile.rawValue])
      }
      #if RA04_PERSONAL_ACTIVATED
        if profile == .personal {
          m.registerMigration(personalWorkspaceVersion, migrate: addPersonalEligibility)
        }
      #endif
    }
    return m
  }

  public init(
    at url: URL, workspaceIdentity: Int32? = nil, initializeIdentity: Bool = false,
    includePlanner: Bool = true
  ) throws {
    guard (!initializeIdentity || workspaceIdentity != nil), workspaceIdentity != 0 else {
      throw StudyError("Invalid workspace identity.")
    }
    hasPlanner = includePlanner
    verificationWorkspace = nil
    self.url = url
    queue = try DatabaseQueue(path: url.path)
    let previous = try queue.read { db -> Set<String>? in
      let empty = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") == 0
      if empty, try Int.fetchOne(db, sql: "PRAGMA application_id") == 0 {
        guard workspaceIdentity == nil || initializeIdentity else { throw Self.wrongWorkspace }
        return nil
      }
      if let workspaceIdentity {
        guard !initializeIdentity,
          try Int32.fetchOne(db, sql: "PRAGMA user_version") == workspaceIdentity
        else { throw Self.wrongWorkspace }
      }
      return try Self.checkIdentity(db)
    }
    let migrator = includePlanner ? Self.plannerMigrations : Self.migrations
    if !includePlanner, previous?.contains(Self.plannerVersion) == true { throw Self.wrongWorkspace }
    if let previous, previous != Set(migrator.migrations) {
      _ = try backup(
        in: url.deletingLastPathComponent().appendingPathComponent("Migration Backups"))
    }
    try migrator.migrate(queue)
    if initializeIdentity, let workspaceIdentity {
      // SQLite's existing application-controlled 32-bit field. No schema migration.
      try queue.write { db in try db.execute(sql: "PRAGMA user_version = \(workspaceIdentity)") }
    }
  }

  private init(verifiedQueue: DatabaseQueue, workspace: VerificationWorkspace) {
    hasPlanner = false
    queue = verifiedQueue
    url = workspace.database
    verificationWorkspace = workspace
  }

  deinit {
    if verificationWorkspace != nil { try? queue.close() }
  }

  /// Opens only a disposable schema 07 workspace under the OS user temp directory.
  public static func openSchema07Verification(in folder: URL) throws -> StudyStore {
    try openManagedWorkspace(VerificationWorkspace.acquire(folder))
  }

  // Pure path composition. It does not resolve or inspect the provided directory.
  static func personalDatabaseURL(under support: URL) -> URL {
    support.appendingPathComponent("MCAT Lens", isDirectory: true)
      .appendingPathComponent("Personal", isDirectory: true)
      .appendingPathComponent("Study.sqlite", isDirectory: false)
  }

  static func validatePersonalAnchor(_ support: URL, accountHome: URL) throws {
    let expected = accountHome.appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Application Support", isDirectory: true)
    guard support.isFileURL, accountHome.isFileURL, support.path == expected.standardizedFileURL.path
    else { throw VerificationWorkspace.invalid }
  }

  #if RA04_PERSONAL_ACTIVATED
    /// The activated build has exactly one target. It accepts no path override.
    public static func openPersonalWorkspace() throws -> StudyStore {
      try openManagedWorkspace(VerificationWorkspace.acquirePersonal(under: personalSupport()))
    }

    private static func personalSupport() throws -> URL {
      let support = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
      guard let account = getpwuid(geteuid()), let home = String(validatingCString: account.pointee.pw_dir),
        home.hasPrefix("/")
      else { throw VerificationWorkspace.invalid }
      try validatePersonalAnchor(support, accountHome: URL(fileURLWithPath: home, isDirectory: true))
      return support
    }
  #endif

  #if RA04_QA_SEED && RA04_PERSONAL_ACTIVATED
    /// Seeder-only entry: never builds a workspace or releases ownership before writing.
    public static func openExistingForQASeed(
      uuid: UUID, device: Int64, inode: UInt64, receiptSHA256: String
    ) throws -> StudyStore {
      let workspace = try VerificationWorkspace.acquirePersonal(under: personalSupport(), create: false)
      let receipt = workspace.database.deletingLastPathComponent().appendingPathComponent(".lens-database")
      try workspace.verifyExisting()
      guard let file = try VerificationWorkspace.info(workspace.database),
        Int64(file.st_dev) == device, UInt64(file.st_ino) == inode
      else { throw VerificationWorkspace.invalid }
      let bytes = try Data(contentsOf: receipt)
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      guard String(decoding: bytes, as: UTF8.self).split(separator: "\n").dropFirst().first
              == Substring(uuid.uuidString.lowercased()), digest == receiptSHA256
      else { throw VerificationWorkspace.invalid }
      return StudyStore(
        verifiedQueue: try DatabaseQueue(path: workspace.database.path), workspace: workspace)
    }
  #endif

  private static func openManagedWorkspace(_ workspace: VerificationWorkspace) throws -> StudyStore {
    defer { StartupTiming.finish("workspace.lock-held-startup", since: workspace.lockAcquiredAt) }
    let database = workspace.database
    let hasStore = try VerificationWorkspace.info(database) != nil
    if hasStore {
      try workspace.verifyExisting()
    } else {
      try workspace.requireFresh()
      // Reject before SQLite if the exclusive reservation cannot be made.
      try VerificationWorkspace.reserve(database)
      let identity = UUID()
      do {
        let bootstrap = try DatabaseQueue(path: database.path)
        do {
          try migrator(verificationIdentity: identity, profile: workspace.profile).migrate(bootstrap)
          try bootstrap.close()
        } catch {
          try? bootstrap.close()
          throw error
        }
      }
      try workspace.verifyDatabase(identity: identity)
      try StartupTiming.measure("workspace.publish-receipt") {
        try workspace.publishReceipt(identity: identity)
      }
      try workspace.verifyExisting(phase: "post-receipt")
    }
    return StudyStore(verifiedQueue: try DatabaseQueue(path: database.path), workspace: workspace)
  }

  private static var wrongWorkspace: StudyError {
    StudyError("The database does not belong to this disposable workspace.")
  }

  // A disposable launcher must not initialize an unrelated or empty file.
  public static func verifyExistingIdentity(at url: URL, workspaceIdentity: Int32) throws {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    guard let header = try file.read(upToCount: 100), header.count == 100,
      header.prefix(16) == Data("SQLite format 3\0".utf8),
      header[68..<72].reduce(0, { ($0 << 8) | Int($1) }) == applicationID
    else { throw StudyError("Choose an existing MCAT Lens database.") }
    let headerIdentity = header[60..<64].reduce(UInt32.zero, { ($0 << 8) | UInt32($1) })
    guard workspaceIdentity != 0, Int32(bitPattern: headerIdentity) == workspaceIdentity else {
      throw wrongWorkspace
    }
    var configuration = Configuration()
    configuration.readonly = true
    let database = try DatabaseQueue(path: url.path, configuration: configuration)
    try database.read { db in
      _ = try Self.checkIdentity(db)
      guard try Int32.fetchOne(db, sql: "PRAGMA user_version") == workspaceIdentity else {
        throw wrongWorkspace
      }
    }
    try database.close()
  }

  @discardableResult
  private static func checkIdentity(_ db: Database) throws -> Set<String> {
    try snapshotSchema(db, workspaceProfile: nil).versions
  }

  // Inserting the same command again must never overwrite a later correction or resurrect a deletion.
  public func add(_ record: StudyRecord) throws {
    try addBatch([record])
  }

  func addBatch(_ records: [StudyRecord]) throws {
    try queue.write { db in
      for record in records {
        try record.validate()
        if try Bool.fetchOne(
          db, sql: "SELECT EXISTS(SELECT 1 FROM retired WHERE id=?)", arguments: [record.id])
          == true
        {
          continue
        }
        if try StudyRecord.exists(db, key: record.id) || StudySession.exists(db, key: record.id) {
          continue
        }
        try record.insert(db)
      }
    }
  }

  public func edit(_ original: StudyRecord, to replacement: StudyRecord) throws {
    try replacement.validate()
    try queue.write { db in
      guard original.id == replacement.id,
        try StudyRecord.fetchOne(db, key: original.id) == original
      else { throw StudyError("This record changed. Reopen it before saving.") }
      try replacement.update(db)
    }
  }

  public func delete(_ record: StudyRecord) throws {
    try queue.write { db in
      guard try StudyRecord.fetchOne(db, key: record.id) == record else {
        throw StudyError("This record changed. Reopen it before deleting.")
      }
      try db.execute(sql: "INSERT INTO retired VALUES (?)", arguments: [record.id])
      try record.delete(db)
    }
  }

  public func report(day: String) throws -> DailyReport {
    try queue.read { db in
      let records = try StudyRecord.fetchAll(
        db, sql: "SELECT * FROM study WHERE day=? ORDER BY rowid DESC", arguments: [day])
      let groups = try Row.fetchAll(
        db,
        sql: """
          SELECT provider,subject,attempt,SUM(correct) AS c,SUM(attempted) AS n
          FROM study WHERE day=? AND activity='Practice'
          GROUP BY provider, attempt, subject ORDER BY provider, attempt, subject
          """, arguments: [day])
      let totals: [PracticeTotal] = try groups.map { row in
        guard let counts = Counts(row["c"], row["n"]),
          let attempt = Attempt(rawValue: row["attempt"])
        else { throw StudyError("Stored practice totals are invalid.") }
        return PracticeTotal(
          scope: .init(provider: row["provider"], subject: row["subject"], attempt: attempt),
          counts: counts)
      }
      var durations: [Activity: Int] = [:]
      for record in records {
        if let minutes = record.minutes { durations[record.activity, default: 0] += minutes }
      }
      return DailyReport(
        records: records, practice: totals, minutes: durations,
        sessions: try Self.daySessions(day, in: db))
    }
  }

  public func checkForDiagnostics() throws -> (schema: String, resources: [RegisteredPDF]) {
    try queue.read { db in
      let schema = try verifiedLiveSchema(db)
      if hasPlanner { _ = try Self.readPlanner(db) }
      guard [Self.sessionProvenanceVersion, Self.plannerVersion, Self.permanentIdentityVersion,
             Self.personalWorkspaceVersion].contains(schema.version),
        try String.fetchOne(db, sql: "PRAGMA quick_check(1)") == "ok"
      else { throw StudyError("Database check failed.") }
      return (schema.version, try Self.fetchLibrary(db))
    }
  }

  func verifiedLiveSchema(_ db: Database) throws -> WorkspaceSchema {
    let expected = verificationWorkspace?.profile
    let schema = try Self.snapshotSchema(db, workspaceProfile: expected)
    guard schema.profile == expected, hasPlanner || schema.version != Self.plannerVersion,
      expected != .personal || schema.personalEligibility == Self.personalEligibilityV1
    else { throw Self.wrongWorkspace }
    return schema
  }

  @discardableResult
  private static func validateSnapshot(_ db: Database, schema: WorkspaceSchema) throws -> PlannerHead? {
    let versions = schema.versions
    guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
      try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil
    else { throw StudyError("The backup failed its integrity check.") }
    let rows = try StudyRecord.fetchCursor(db)
    while let record = try rows.next() { try record.validate() }
    if versions.contains(readerVersion) {
      // SQLite affinity permits text and real values in INTEGER columns. Check the
      // stored type before GRDB can convert them into an Int.
      guard
        try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM reader WHERE typeof(page) <> 'integer' OR page < 0 LIMIT 1
            """) == nil
      else { throw StudyError("The backup contains an invalid previous notebook position.") }
      let positions = try ReadingPosition.fetchAll(db)
      guard positions.count <= 1,
        positions.allSatisfy({ $0.id == 1 && $0.page >= 0 && $0.path.hasPrefix("/") }),
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM retired JOIN study USING(id)") == 0
      else { throw StudyError("The backup contains inconsistent records.") }
      _ = try UUID.fetchAll(db, sql: "SELECT id FROM retired")
    }
    if versions.contains(libraryVersion) {
      guard
        try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM registered_pdf
            WHERE typeof(pageCount) <> 'integer' OR typeof(pageIndex) <> 'integer'
              OR pageCount <= 0 OR pageIndex < 0 OR pageIndex >= pageCount
            LIMIT 1
            """) == nil,
        try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM pdf_chapter AS chapter
            JOIN registered_pdf AS pdf ON pdf.id = chapter.resourceID
            WHERE typeof(chapter.firstIndex) <> 'integer' OR typeof(chapter.lastIndex) <> 'integer'
              OR chapter.firstIndex < 0 OR chapter.lastIndex < chapter.firstIndex
              OR chapter.lastIndex >= pdf.pageCount
            LIMIT 1
            """) == nil
      else { throw StudyError("The backup contains invalid PDF page coordinates.") }
      for book in try fetchLibrary(db) {
        try PDFDetails(
          title: book.title, subject: book.subject, edition: book.edition, eligible: book.eligible
        ).validate()
        guard validFingerprint(book.fingerprint), book.path.hasPrefix("/"),
          book.pageCount > 0, (0..<book.pageCount).contains(book.pageIndex)
        else { throw StudyError("The backup contains an invalid PDF reference.") }
        let chapters = try ChapterRange.fetchAll(
          db,
          sql: """
            SELECT * FROM pdf_chapter WHERE resourceID=? ORDER BY firstIndex
            """, arguments: [book.id])
        var end = -1
        for chapter in chapters {
          guard validChapter(chapter, pageCount: book.pageCount), chapter.firstIndex > end
          else { throw StudyError("The backup contains invalid chapter ranges.") }
          end = chapter.lastIndex
        }
      }
    }
    if versions.contains(sessionVersion) {
      try validateSessions(
        db, hasBoundaries: versions.contains(sessionEvidenceVersion),
        hasProvenance: versions.contains(sessionProvenanceVersion))
    }
    return versions.contains(plannerVersion) ? try readPlanner(db) : nil
  }

  public func prepareBackupFolder(_ folder: URL) throws {
    if let verificationWorkspace {
      try verificationWorkspace.prepareBackupFolder(folder)
    } else {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  // Publish a verified snapshot by rename in the destination directory.
  public func backup(in folder: URL) throws -> URL {
    try verifiedBackup(in: folder).url
  }

  private func verifiedBackup(in folder: URL) throws -> (url: URL, planner: PlannerHead?) {
    let fm = FileManager.default
    try prepareBackupFolder(folder)
    let name = UUID().uuidString
    let temp = folder.appendingPathComponent(".\(name).tmp")
    let result = folder.appendingPathComponent("Lens-\(name).sqlite")
    try VerificationWorkspace.reserve(temp)
    defer { try? fm.removeItem(at: temp) }
    let snapshot = try DatabaseQueue(path: temp.path)
    try queue.backup(to: snapshot)
    let planner = try snapshot.read { db in
      try Self.validateSnapshot(db, schema: verifiedLiveSchema(db))
    }
    try snapshot.close()
    try Self.verifyStandaloneBackup(temp)
    try VerificationWorkspace.requirePrivateFile(temp)
    try fm.moveItem(at: temp, to: result)
    return (result, planner)
  }

  static func verifyStandaloneBackup(_ source: URL) throws {
    let invalid = StudyError("Choose a standalone Lens backup without SQLite companion files.")
    guard source.isFileURL else { throw invalid }
    var info = stat()
    guard lstat(source.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_nlink == 1
    else { throw invalid }
    for suffix in ["-wal", "-shm", "-journal"] {
      guard lstat(source.path + suffix, &info) != 0, errno == ENOENT else { throw invalid }
    }
    let file = try FileHandle(forReadingFrom: source)
    defer { try? file.close() }
    guard let header = try file.read(upToCount: 20), header.count == 20,
      header.prefix(16) == Data("SQLite format 3\0".utf8),
      header[18] == 1, header[19] == 1
    else { throw invalid }
  }

  // First inspect and migrate an independent scratch copy. Import validated data in one
  // transaction into the existing schema so source triggers and indexes never replace ours.
  @discardableResult
  public func restore(from source: URL, safetyFolder: URL) throws -> URL {
    try restore(from: source, safetyFolder: safetyFolder, afterAdmission: {})
  }

  // Internal seams for deterministic changes to the source or destination between phases.
  @discardableResult
  func restore(
    from source: URL, safetyFolder: URL, afterAdmission: () throws -> Void,
    afterSafetyBackup: () throws -> Void = {}
  ) throws -> URL {
    if let verificationWorkspace {
      // Check scope without following a source link or inspecting external paths.
      try verificationWorkspace.authorizeBackupInput(source)
      guard source.path != url.path else {
        throw StudyError("Choose a saved backup instead of the open database.")
      }
    } else {
      guard source.resolvingSymlinksInPath().standardizedFileURL
        != url.resolvingSymlinksInPath().standardizedFileURL
      else { throw StudyError("Choose a saved backup instead of the open database.") }
    }
    try Self.verifyStandaloneBackup(source)
    var config = Configuration()
    config.readonly = true
    let input = try DatabaseQueue(path: source.path, configuration: config)
    let profile = verificationWorkspace?.profile
    _ = try input.read { try Self.restoreSourceSchema($0, destination: profile) }
    try afterAdmission()
    // Eligibility can change after the preliminary read. Authorize the exact staged bytes.
    let staged = try DatabaseQueue()
    try input.backup(to: staged)
    let sourceSchema = try staged.read { try Self.restoreSourceSchema($0, destination: profile) }
    if sourceSchema.version == Self.plannerVersion {
      guard hasPlanner else { throw Self.wrongWorkspace }
    } else if sourceSchema.profile == nil {
      try Self.migrations.migrate(staged)
    }
    let (records, positions, retired, books, chapters, sessions, slices, planner) = try staged.read { db in
      let schema = try Self.restoreSourceSchema(db, destination: profile)
      let approved = try Self.validateSnapshot(db, schema: schema)
      return (
        try StudyRecord.fetchAll(db, sql: "SELECT * FROM study ORDER BY rowid"),
        try ReadingPosition.fetchAll(db), try UUID.fetchAll(db, sql: "SELECT id FROM retired"),
        try Self.fetchLibrary(db), try ChapterRange.fetchAll(db),
        try StudySession.fetchAll(db), try SessionSlice.fetchAll(db), approved?.snapshot
      )
    }
    let safety = try verifiedBackup(in: safetyFolder)
    try afterSafetyBackup()
    try queue.write { db in
      // A concurrent approval after the safety snapshot must not be silently lost.
      if hasPlanner {
        guard try Self.readPlanner(db) == safety.planner else {
          throw StudyError("The sample plan changed during restore. Review it before restoring again.")
        }
      }
      try db.execute(
        sql:
          "DELETE FROM session_slice; DELETE FROM study_session; DELETE FROM pdf_chapter; DELETE FROM registered_pdf; DELETE FROM study; DELETE FROM reader; DELETE FROM retired"
      )
      for record in records { try record.insert(db) }
      for position in positions { try position.insert(db) }
      for id in retired { try db.execute(sql: "INSERT INTO retired VALUES (?)", arguments: [id]) }
      for book in books { try book.insert(db) }
      for chapter in chapters { try chapter.insert(db) }
      for session in sessions { try session.insert(db) }
      for slice in slices { try slice.insert(db) }
      if hasPlanner {
        // A pre-planner backup resets the sample to uninitialized. Never transplant
        // the source generation, even if the restored revision equals the live one.
        try Self.writePlanner(PlannerHead(generation: UUID(), snapshot: planner), in: db)
      }
      try Self.validateSnapshot(db, schema: verifiedLiveSchema(db))
    }
    return safety.url
  }
}
