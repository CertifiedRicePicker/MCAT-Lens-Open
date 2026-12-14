import Foundation
import GRDB
import LensCore

public enum Activity: String, Codable, CaseIterable, Sendable {
  case practice = "Practice"
  case reading = "Reading"
  case anki = "Anki"
  case cars = "CARS"
}

public enum Attempt: String, Codable, CaseIterable, Sendable {
  case first = "First"
  case repeated = "Repeat"
  case unknown = "Unknown"
}

public struct StudyError: LocalizedError {
  public let errorDescription: String?
  public init(_ message: String) { errorDescription = message }
}

public struct StudyRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable,
  Sendable
{
  public static let databaseTableName = "study"
  public var id: UUID
  public var day: String
  public var activity: Activity
  public var provider: String?
  public var subject: String?
  public var attempt: Attempt?
  public var correct: Int?
  public var attempted: Int?
  public var minutes: Int?

  public init(
    id: UUID = UUID(), day: String, activity: Activity, provider: String? = nil,
    subject: String? = nil, attempt: Attempt? = nil, correct: Int? = nil,
    attempted: Int? = nil, minutes: Int? = nil
  ) {
    self.id = id
    self.day = day
    self.activity = activity
    self.provider = provider
    self.subject = subject
    self.attempt = attempt
    self.correct = correct
    self.attempted = attempted
    self.minutes = minutes
  }

  // A manually selected civil date stays on the same day across timezone changes.
  public static func dayKey(_ date: Date, zone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }

  public static func date(for key: String, zone: TimeZone = .current) -> Date? {
    guard key.utf8.count == 10 else { return nil }
    let parts = key.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let date = calendar.date(
      from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    guard let date, dayKey(date, zone: zone) == key else { return nil }
    return date
  }

  func validate() throws {
    guard Self.date(for: day, zone: .gmt) != nil else { throw StudyError("Choose a valid date.") }
    if activity == .practice {
      guard let provider, !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        attempt != nil, let correct, let attempted, attempted > 0,
        Counts(correct, attempted) != nil, minutes == nil
      else {
        throw StudyError(
          "Enter a provider and whole counts, with 0 ≤ correct ≤ attempted and at least one attempt."
        )
      }
    } else {
      guard let minutes, (1...1440).contains(minutes), correct == nil, attempted == nil,
        attempt == nil, provider == nil, subject == nil
      else { throw StudyError("Enter a session length between 1 and 1,440 minutes.") }
    }
  }
}

public struct PracticeTotal: Identifiable, Sendable {
  public struct Scope: Hashable, Sendable {
    public let provider: String
    public let subject: String?
    public let attempt: Attempt
  }
  public var id: Scope { scope }
  public let scope: Scope
  public let counts: Counts
}

public struct DailyReport: Sendable {
  public let records: [StudyRecord]
  public let practice: [PracticeTotal]
  public let minutes: [Activity: Int]
  public let sessions: [SessionDayEntry]
}

public struct ReadingPosition: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
  public static let databaseTableName = "reader"
  public let id: Int
  public let path: String
  public let page: Int
  public init(path: String, page: Int) {
    id = 1
    self.path = path
    self.page = page
  }
}
