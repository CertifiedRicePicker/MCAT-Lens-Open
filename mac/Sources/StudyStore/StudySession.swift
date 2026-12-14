import Foundation
import GRDB

public enum SessionActivity: String, CaseIterable, Codable, Sendable {
  case reading = "Reading"
  case practice = "Practice"
  case anki = "Anki"
  case cars = "CARS"
  case video = "Video"
  case other = "Other"
}

public struct SessionContext: Equatable, Sendable {
  public let activity: SessionActivity
  public let resourceID: UUID?
  public let subject: String?
  public let chapter: String?

  public init(
    activity: SessionActivity, resourceID: UUID? = nil, subject: String? = nil,
    chapter: String? = nil
  ) {
    self.activity = activity
    self.resourceID = resourceID
    self.subject = Self.cleaned(subject)
    self.chapter = Self.cleaned(chapter)
  }

  private static func cleaned(_ value: String?) -> String? {
    guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
    else { return nil }
    return text
  }
}

public struct StudySession: Codable, FetchableRecord, PersistableRecord, Equatable, Identifiable,
  Sendable
{
  public static let databaseTableName = "study_session"
  public let id: UUID
  public var activity: SessionActivity
  public var resourceID: UUID?
  public var subject: String?
  public var chapter: String?
  public let zone: String
  public let createdMS: Int64
  public let measured: Bool
  public var correctedTime: Bool
  public var completed: Bool
  public var interrupted: Bool
  public var revision: Int
  public var spanOpen: Bool?
  public var legacyBoundaryUnknown: Bool?
  public var correctedAtMS: Int64?

  init(
    id: UUID, context: SessionContext, zone: TimeZone, createdMS: Int64,
    measured: Bool, completed: Bool
  ) {
    self.id = id
    self.zone = zone.identifier
    self.createdMS = createdMS
    self.measured = measured
    self.completed = completed
    correctedTime = false
    interrupted = false
    revision = 0
    spanOpen = measured && !completed
    legacyBoundaryUnknown = false
    correctedAtMS = nil
    activity = context.activity
    resourceID = context.resourceID
    subject = context.subject
    chapter = context.chapter
  }

  var hasValidMetadata: Bool {
    TimeZone(identifier: zone) != nil && SessionSpan.validInstant(createdMS)
      && (0..<Int.max).contains(revision)
      && [subject, chapter].compactMap { $0 }.allSatisfy { !$0.isEmpty && $0.count <= 160 }
      && (resourceID == nil || activity == .reading)
      && (!correctedTime || completed)
      && (spanOpen != true || (measured && !completed))
      && (correctedAtMS.map { correctedTime && SessionSpan.validInstant($0) } ?? true)
      && (measured || (completed && !interrupted))
  }
}

public struct SessionIntervalConflict: LocalizedError, Sendable {
  public init() {}
  public var errorDescription: String? {
    "This time overlaps a saved interval. Resolve the overlap before saving."
  }
}

public struct SessionSpan: Sendable {
  public let startMS: Int64
  public let endMS: Int64
  static let maximumActiveMS: Int64 = 86_400_000

  public init(startMS: Int64, endMS: Int64) {
    self.startMS = startMS
    self.endMS = endMS
  }

  public static func milliseconds(_ date: Date) throws -> Int64 {
    let value = (date.timeIntervalSince1970 * 1000).rounded(.down)
    guard value.isFinite, value >= 946_684_800_000, value <= 4_102_444_800_000
    else { throw StudyError("Use a date from 2000 through 2099.") }
    return Int64(value)
  }

  static func validInstant(_ value: Int64) -> Bool {
    (946_684_800_000...4_102_444_800_000).contains(value)
  }

  public static func date(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  func slices(for session: StudySession) throws -> [SessionSlice] {
    guard Self.validInstant(startMS), Self.validInstant(endMS),
      startMS < endMS, endMS - startMS <= Self.maximumActiveMS,
      let zone = TimeZone(identifier: session.zone)
    else { throw StudyError("Use a positive session of up to 24 hours and valid dates.") }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    var cursor = startMS
    var result: [SessionSlice] = []
    while cursor < endMS {
      let date = Self.date(cursor)
      guard let day = calendar.dateInterval(of: .day, for: date) else {
        throw StudyError("Could not resolve the session date.")
      }
      let next = min(endMS, try Self.milliseconds(day.end))
      guard next > cursor else { throw StudyError("Could not resolve the session boundary.") }
      result.append(
        SessionSlice(
          sessionID: session.id, startMS: cursor, endMS: next,
          day: StudyRecord.dayKey(date, zone: zone)))
      cursor = next
    }
    return result
  }
}

public struct SessionSlice: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
  public static let databaseTableName = "session_slice"
  public let sessionID: UUID
  public let startMS: Int64
  public let endMS: Int64
  public let day: String
}

public struct SessionDetail: Equatable, Sendable {
  public let session: StudySession
  public let slices: [SessionSlice]
  public var activeMS: Int64 { slices.reduce(0) { $0 + ($1.endMS - $1.startMS) } }
}

public struct SessionDayEntry: Identifiable, Sendable {
  public let session: StudySession
  public let activeMS: Int64
  public let resourceTitle: String?
  public var id: UUID { session.id }
}
