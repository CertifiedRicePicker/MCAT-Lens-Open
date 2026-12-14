import Darwin
import Foundation
import StudyStore

final class DisposableWorkspace {
  // Reserved for a future owner-authorized install. This pilot has no launcher
  // that resolves or opens the permanent Application Support path.
  static let personalBundleID = "local.mcatlens.personal"
  static let personalSupportDirectory = "MCAT Lens/Personal"
  static let personalDatabase = "Study.sqlite"

  let folder: URL
  private let database: URL
  private let receipt: URL
  private let descriptor: Int32
  private let identity: Int32
  private let fresh: Bool
  private let pilot: Bool
  private var opened = false

  private init(
    folder: URL, database: URL, receipt: URL, descriptor: Int32, identity: Int32, fresh: Bool, pilot: Bool
  ) {
    self.folder = folder
    self.database = database
    self.receipt = receipt
    self.descriptor = descriptor
    self.identity = identity
    self.fresh = fresh
    self.pilot = pilot
  }

  deinit { close(descriptor) }

  static func acquire(
    path: String?, build: URL, pilot: Bool, openPreview: Bool = false
  ) throws -> DisposableWorkspace {
    guard !openPreview || !pilot else { throw invalid }
    let mode = openPreview ? "open-preview" : (pilot ? "pilot" : "fixture")
    guard let path, path.hasPrefix("/") else { throw invalid }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    let build = build.standardizedFileURL
    guard build.lastPathComponent == "build",
      path == folder.standardizedFileURL.path,
      folder.deletingLastPathComponent().path == build.path,
      folder.lastPathComponent.hasPrefix("lens-\(mode)-"),
      folder.resolvingSymlinksInPath().path == path,
      let info = try node(folder), kind(info) == S_IFDIR,
      info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700
    else { throw invalid }

    // Lock the directory vnode, avoiding a replaceable lock-file path.
    let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw invalid }
    var acquired = false
    defer { if !acquired { close(descriptor) } }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      if errno == EWOULDBLOCK { throw StudyError("This disposable workspace is already open.") }
      throw invalid
    }
    var locked = stat()
    guard fstat(descriptor, &locked) == 0, let current = try node(folder),
      locked.st_dev == info.st_dev, locked.st_ino == info.st_ino,
      locked.st_dev == current.st_dev, locked.st_ino == current.st_ino
    else { throw invalid }

    let marker = folder.appendingPathComponent(".lens-disposable")
    guard let info = try node(marker), safeFile(info),
      info.st_size == mode.utf8.count + 1,
      try Data(contentsOf: marker) == Data((mode + "\n").utf8)
    else { throw invalid }

    let database = folder.appendingPathComponent(pilot ? personalDatabase : "Practice.sqlite")
    let databaseInfo = try node(database)
    if let databaseInfo {
      guard safeFile(databaseInfo), databaseInfo.st_size >= 100 else { throw invalid }
    }
    for suffix in ["-wal", "-shm", "-journal"] {
      if let info = try node(URL(fileURLWithPath: database.path + suffix)) {
        guard databaseInfo != nil, safeFile(info) else { throw invalid }
      }
    }
    for name in ["Backups", "Migration Backups"] {
      if let info = try node(folder.appendingPathComponent(name)) {
        guard kind(info) == S_IFDIR, info.st_uid == geteuid(),
          info.st_mode & 0o022 == 0
        else { throw invalid }
      }
    }
    let receipt = folder.appendingPathComponent(".lens-database")
    let identity: Int32
    if let databaseInfo {
      guard let info = try node(receipt), safeFile(info), info.st_size <= 128,
        let text = String(data: try Data(contentsOf: receipt), encoding: .utf8),
        let last = text.split(separator: ":", omittingEmptySubsequences: false).last,
        let recorded = Int32(last.dropLast()), recorded != 0,
        text == receiptText(databaseInfo, identity: recorded)
      else { throw invalid }
      try StudyStore.verifyExistingIdentity(at: database, workspaceIdentity: recorded)
      identity = recorded
    } else {
      guard try node(receipt) == nil else { throw invalid }
      identity = Int32.random(in: 1...Int32.max) * (Bool.random() ? 1 : -1)
    }
    acquired = true
    return DisposableWorkspace(
      folder: folder, database: database, receipt: receipt, descriptor: descriptor,
      identity: identity, fresh: databaseInfo == nil, pilot: pilot)
  }

  func openStore() throws -> StudyStore {
    guard !opened else { throw Self.invalid }
    opened = true
    if fresh {
      let file = open(database.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_WRONLY, 0o600)
      guard file >= 0 else { throw Self.invalid }
      close(file)
    }
    let store = try StudyStore(
      at: database, workspaceIdentity: identity, initializeIdentity: fresh, includePlanner: !pilot)
    if fresh {
      guard let info = try Self.node(database), Self.safeFile(info) else { throw Self.invalid }
      try Data(Self.receiptText(info, identity: identity).utf8).write(
        to: receipt, options: .withoutOverwriting)
    }
    return store
  }

  private static func receiptText(_ info: stat, identity: Int32) -> String {
    "\(info.st_dev):\(info.st_ino):\(identity)\n"
  }

  // Pilot input is confined to the private disposable workspace and cannot
  // accidentally open a personal PDF or backup through Finder aliases or links.
  static func contains(_ file: URL, in folder: URL) -> Bool {
    let path = file.standardizedFileURL.path
    guard file.isFileURL, path.hasPrefix(folder.path + "/"),
      file.resolvingSymlinksInPath().path == path,
      let info = try? node(file)
    else { return false }
    return safeFile(info)
  }

  private static var invalid: StudyError {
    StudyError("The verification workspace is missing, unsafe or belongs to another mode.")
  }

  private static func node(_ url: URL) throws -> stat? {
    var info = stat()
    if lstat(url.path, &info) == 0 { return info }
    if errno == ENOENT { return nil }
    throw invalid
  }

  private static func kind(_ info: stat) -> mode_t { info.st_mode & S_IFMT }

  private static func safeFile(_ info: stat) -> Bool {
    kind(info) == S_IFREG && info.st_uid == geteuid() && info.st_nlink == 1
      && info.st_mode & 0o022 == 0
  }
}
