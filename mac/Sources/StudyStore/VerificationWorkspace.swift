import Darwin
import Foundation
import GRDB

/// Lifetime ownership shared by the disposable verifier and the fixed personal launcher.
final class VerificationWorkspace: Sendable {
  private let folder: URL
  private let descriptor: Int32
  private let receipt: URL
  private let pendingReceipt: URL
  let database: URL
  let profile: WorkspaceProfile
  let lockAcquiredAt: UInt64?
  private static let managedDirectories = ["Backups", "Migration Backups"]

  static var invalid: StudyError {
    StudyError("The Lens workspace is unsafe, incomplete or out of scope.")
  }

  static func acquire(_ folder: URL) throws -> VerificationWorkspace {
    // confstr obtains the OS user temporary directory independently of TMPDIR.
    let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
    guard size > 1 else { throw invalid }
    var buffer = [CChar](repeating: 0, count: size)
    guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, size) == size,
      let path = buffer.withUnsafeBufferPointer({ String(validatingUTF8: $0.baseAddress!) })
    else { throw invalid }
    let temp = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    guard folder.isFileURL, folder.path == folder.standardizedFileURL.path,
      folder.deletingLastPathComponent().path == temp.path,
      folder.lastPathComponent.hasPrefix("lens-perm-verify-")
    else { throw invalid }

    return try lock(folder, fd: open(folder.path, directoryFlags), profile: .synthetic)
  }

  private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

  #if RA04_PERSONAL_ACTIVATED || DEBUG
    // The launcher supplies the native user-domain anchor. Tests exercise this same
    // check with their own disposable anchor and never bootstrap a personal database.
    static func acquirePersonal(under support: URL, create: Bool = true) throws -> VerificationWorkspace {
      guard support.isFileURL, support.path == support.standardizedFileURL.path,
        support.resolvingSymlinksInPath().path == support.path
      else { throw invalid }
      let anchor = open(support.path, directoryFlags)
      guard anchor >= 0 else { throw invalid }
      defer { close(anchor) }
      try requireLocalOwnedDirectory(anchor)
      let folder = StudyStore.personalDatabaseURL(under: support).deletingLastPathComponent()
      let parent = try openChild(folder.deletingLastPathComponent().lastPathComponent, in: anchor, create: create)
      defer { close(parent) }
      try requireLocalOwnedDirectory(parent)
      let fd = try openChild(folder.lastPathComponent, in: parent, create: create)
      return try lock(folder, fd: fd, profile: .personal)
    }

    private static func openChild(_ name: String, in parent: Int32, create: Bool) throws -> Int32 {
      if create, mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw invalid }
      let fd = openat(parent, name, directoryFlags)
      guard fd >= 0 else { throw invalid }
      return fd
    }

    private static func requireLocalOwnedDirectory(_ fd: Int32) throws {
      var details = stat()
      var volume = statfs()
      guard fstat(fd, &details) == 0, details.st_uid == geteuid(),
        details.st_mode & 0o022 == 0, fstatfs(fd, &volume) == 0,
        volume.f_flags & UInt32(MNT_LOCAL) != 0
      else { throw invalid }
    }
  #endif

  private static func lock(
    _ folder: URL, fd: Int32, profile: WorkspaceProfile
  ) throws -> VerificationWorkspace {
    guard fd >= 0 else { throw invalid }
    var acquired = false
    defer { if !acquired { close(fd) } }
    let lockStart = StartupTiming.begin()
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      throw StudyError("The Lens workspace is already open or unavailable.")
    }
    let lockAcquiredAt = StartupTiming.begin()
    StartupTiming.finish("workspace.lock", since: lockStart)
    #if RA04_PERSONAL_ACTIVATED || DEBUG
      if profile == .personal { try requireLocalOwnedDirectory(fd) }
    #endif
    var locked = stat()
    guard fstat(fd, &locked) == 0, let named = try info(folder),
      locked.st_dev == named.st_dev, locked.st_ino == named.st_ino,
      isPrivateDirectory(locked)
    else { throw invalid }
    acquired = true
    return VerificationWorkspace(
      folder: folder, descriptor: fd, profile: profile, lockAcquiredAt: lockAcquiredAt)
  }

  private init(folder: URL, descriptor: Int32, profile: WorkspaceProfile, lockAcquiredAt: UInt64?) {
    self.lockAcquiredAt = lockAcquiredAt
    self.folder = folder
    self.descriptor = descriptor
    self.profile = profile
    database = folder.appendingPathComponent("Study.sqlite")
    receipt = folder.appendingPathComponent(".lens-database")
    pendingReceipt = folder.appendingPathComponent(".lens-database.pending")
  }

  deinit { close(descriptor) }

  func requireFresh() throws {
    let fm = FileManager.default
    for name in try fm.contentsOfDirectory(atPath: folder.path) {
      let child = folder.appendingPathComponent(name)
      guard Self.managedDirectories.contains(name), let details = try Self.info(child),
        Self.isPrivateDirectory(details), try fm.contentsOfDirectory(atPath: child.path).isEmpty
      else { throw Self.invalid }
    }
  }

  func verifyExisting(phase: String = "reopen") throws {
    guard try Self.info(pendingReceipt) == nil,
      let stat = try Self.info(receipt), Self.isPrivateFile(stat), stat.st_size <= 128,
      let value = String(data: try Data(contentsOf: receipt), encoding: .utf8)
    else { throw Self.invalid }
    let fields = value.split(separator: "\n", omittingEmptySubsequences: false)
    guard fields.count == 4, let uuid = UUID(uuidString: String(fields[1])),
      value == (try receiptText(uuid))
    else { throw Self.invalid }
    for name in Self.managedDirectories {
      if let details = try Self.info(folder.appendingPathComponent(name)),
        !Self.isPrivateDirectory(details)
      { throw Self.invalid }
    }
    try verifyDatabase(identity: uuid, phase: phase)
  }

  func verifyDatabase(identity: UUID, phase: String = "pre-receipt") throws {
    let start = StartupTiming.begin()
    defer { StartupTiming.finish("\(phase).verify", since: start) }
    try Self.requirePrivateFile(database)
    // Reject every companion and WAL header before opening SQLite. A hot journal
    // is recovery evidence, not permission to recover a live verification store.
    try StudyStore.verifyStandaloneBackup(database)
    var config = Configuration()
    config.readonly = true
    let reader = try DatabaseQueue(path: database.path, configuration: config)
    defer { try? reader.close() }
    try reader.read { db in
      let schema = try StudyStore.snapshotSchema(db, workspaceProfile: profile)
      guard schema.uuid == identity, schema.profile == profile else { throw Self.invalid }
      if profile == .personal {
        guard schema.personalEligibility == StudyStore.personalEligibilityV1,
          try StartupTiming.measure("\(phase).quick_check", {
            try String.fetchOne(db, sql: "PRAGMA quick_check(1)")
          }) == "ok",
          try StartupTiming.measure("\(phase).foreign_key_check", {
            try Row.fetchOne(db, sql: "PRAGMA foreign_key_check")
          }) == nil
        else { throw Self.invalid }
      }
    }
  }

  func publishReceipt(identity: UUID) throws {
    let value = try receiptText(identity)
    let fd = try Self.reserveFile(pendingReceipt)
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    try file.write(contentsOf: Data(value.utf8))
    try file.synchronize()
    try file.close()
    guard renamex_np(pendingReceipt.path, receipt.path, UInt32(RENAME_EXCL)) == 0,
      fsync(descriptor) == 0
    else { throw Self.invalid }
    try Self.requirePrivateFile(receipt)
  }

  private func receiptText(_ uuid: UUID) throws -> String {
    guard let details = try Self.info(database), Self.isPrivateFile(details) else {
      throw Self.invalid
    }
    let format = profile == .personal ? "mcatlens-personal-receipt-v1" : "mcatlens-verification-v1"
    return "\(format)\n\(uuid.uuidString.lowercased())\n\(details.st_dev):\(details.st_ino)\n"
  }

  func prepareBackupFolder(_ url: URL) throws {
    guard isManagedDirectory(url) else { throw Self.invalid }
    guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw Self.invalid }
    guard let details = try Self.info(url), Self.isPrivateDirectory(details) else {
      throw Self.invalid
    }
  }

  func authorizeBackupInput(_ source: URL) throws {
    if profile == .personal {
      guard source.isFileURL, source.path == source.standardizedFileURL.path,
        source.resolvingSymlinksInPath().path == source.path
      else { throw Self.invalid }
      try Self.requirePrivateFile(source)
      return
    }
    let parent = source.deletingLastPathComponent()
    guard source.isFileURL, source.path == source.standardizedFileURL.path,
      parent.path == folder.path || isManagedDirectory(parent),
      let details = try Self.info(parent), Self.isPrivateDirectory(details)
    else { throw Self.invalid }
  }

  private func isManagedDirectory(_ url: URL) -> Bool {
    url.isFileURL && url.path == url.standardizedFileURL.path
      && url.deletingLastPathComponent().path == folder.path
      && Self.managedDirectories.contains(url.lastPathComponent)
  }

  static func reserve(_ url: URL) throws { close(try reserveFile(url)) }

  private static func reserveFile(_ url: URL) throws -> Int32 {
    let fd = open(url.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_WRONLY, 0o600)
    guard fd >= 0 else { throw invalid }
    return fd
  }

  static func requirePrivateFile(_ url: URL) throws {
    guard let details = try info(url), isPrivateFile(details) else { throw invalid }
  }

  static func info(_ url: URL) throws -> stat? {
    var details = stat()
    if lstat(url.path, &details) == 0 { return details }
    if errno == ENOENT { return nil }
    throw invalid
  }

  private static func isPrivateFile(_ details: stat) -> Bool {
    details.st_mode & S_IFMT == S_IFREG && details.st_mode & 0o7777 == 0o600
      && details.st_uid == geteuid() && details.st_nlink == 1
  }

  private static func isPrivateDirectory(_ details: stat) -> Bool {
    details.st_mode & S_IFMT == S_IFDIR && details.st_mode & 0o7777 == 0o700
      && details.st_uid == geteuid()
  }
}
