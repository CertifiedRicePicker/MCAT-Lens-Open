import AppKit
import OSLog
import StudyStore

enum DiagnosticEvent: String {
  case launchResource = "LENS-101"
  case launchStore = "LENS-102"
  case dailyRead = "LENS-201"
  case sessionWrite = "LENS-204"
  case recordWrite = "LENS-202"
  case recordDelete = "LENS-203"
  case readerOpen = "LENS-301"
  case readerSave = "LENS-302"
  case backup = "LENS-401"
  case restore = "LENS-402"
  case restoreRefresh = "LENS-404"
  case backupFolder = "LENS-403"
  case diagnosticRead = "LENS-501"

  var operation: String {
    switch self {
    case .launchResource: "Reader / Locate bundled notebook"
    case .launchStore: "Storage / Open at launch"
    case .dailyRead: "Storage / Read daily report"
    case .sessionWrite: "Storage / Save or update study session"
    case .recordWrite: "Storage / Save record"
    case .recordDelete: "Storage / Delete record"
    case .readerOpen: "Reader / Open or relink notebook"
    case .readerSave: "Reader / Save reading position"
    case .backup: "Backup / Create and verify snapshot"
    case .restore: "Backup / Restore snapshot"
    case .restoreRefresh: "Backup / Read committed restore"
    case .backupFolder: "Backup / Open backup folder"
    case .diagnosticRead: "Diagnostics / Check database"
    }
  }
}

enum DiagnosticDatabase {
  case notChecked
  case unavailable
  case verified(schema: String)

  var summary: String {
    switch self {
    case .notChecked: "Not checked"
    case .unavailable: "Unavailable or check failed"
    case .verified(let schema): "Verified SQLite quick check and app schema (\(schema))"
    }
  }
}

struct DiagnosticFacts {
  var database = DiagnosticDatabase.notChecked
  var accessibleResources: Int?
  var totalResources: Int?
  var lastVerifiedBackup: Date?
}

@MainActor final class DiagnosticHistory {
  static let capacity = 20
  private let logger = Logger(subsystem: "local.mcatlens", category: "diagnostics")
  private var entries: [(event: DiagnosticEvent, time: Date)] = []

  // Keep the input closed over safe values. Raw errors, filenames and record data
  // never enter either the log or the report.
  func record(_ event: DiagnosticEvent, at time: Date = .now) {
    logger.error("\(event.rawValue, privacy: .public) \(event.operation, privacy: .public)")
    if entries.count == Self.capacity { entries.removeFirst() }
    entries.append((event, time))
  }

  func report(_ facts: DiagnosticFacts, bundle: Bundle = .main) -> String {
    let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unavailable"
    let version =
      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "Unavailable"
    let revision =
      bundle.object(forInfoDictionaryKey: "LensSourceRevision") as? String
      ?? "Unavailable"
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let timestamp = ISO8601DateFormatter()
    let backup =
      facts.lastVerifiedBackup.map {
        "Verified when created at \(timestamp.string(from: $0)). Current copy not rechecked."
      } ?? "Not checked. No verified creation observed in this app session."
    let resources =
      facts.accessibleResources.flatMap { count in
        facts.totalResources.map { "\(count) of \($0) registered PDFs accessible" }
      } ?? "Not checked"
    let failures =
      entries.isEmpty
      ? "None recorded in this app session."
      : entries.map {
        "\(timestamp.string(from: $0.time))  \($0.event.rawValue)  \($0.event.operation) failed"
      }.joined(separator: "\n")
    return """
      MCAT Lens diagnostic report
      Generated: \(timestamp.string(from: .now))
      Version: \(version) (build \(build))
      Source revision: \(revision)
      macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
      Database: \(facts.database.summary)
      Backup: \(backup)
      Reader: \(resources)

      Recent failures (this app session, up to \(Self.capacity))
      \(failures)

      For observations and reproduction steps, use the separate troubleshooting report.
      """
  }

  func preview(_ report: String) {
    let alert = NSAlert()
    alert.messageText = "Diagnostic Report"
    alert.informativeText = "Review the local report before copying it."
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 265))
    scroll.hasVerticalScroller = true
    let text = NSTextView(frame: scroll.bounds)
    text.isEditable = false
    text.isSelectable = true
    text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    text.autoresizingMask = [.width]
    text.isVerticallyResizable = true
    text.textContainer?.widthTracksTextView = true
    text.string = report
    scroll.documentView = text
    alert.accessoryView = scroll
    alert.addButton(withTitle: "Close")
    alert.addButton(withTitle: "Copy Report")
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(report, forType: .string)
  }
}
