import CryptoKit
import Foundation
import GRDB
import LensCore

/// A Gregorian date identity. UTC is used only to perform calendar arithmetic
/// and bridge to DatePicker. The persisted number carries no time or time zone.
public struct PlannerDate: Codable, Equatable, Sendable, CustomStringConvertible {
  private let key: Int
  public static let weekLength = 7

  public static var calendar: Calendar {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = TimeZone(secondsFromGMT: 0)!
    return result
  }

  private var components: DateComponents {
    DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100)
  }

  public init?(year: Int, month: Int, day: Int) {
    guard (1900...9999).contains(year), (1...12).contains(month), (1...31).contains(day)
    else { return nil }
    let components = DateComponents(year: year, month: month, day: day)
    let calendar = Self.calendar
    guard let date = calendar.date(from: components),
      calendar.dateComponents([.year, .month, .day], from: date) == components
    else { return nil }
    key = year * 10_000 + month * 100 + day
  }

  public init?(dayContaining date: Date, in timeZone: TimeZone) {
    var calendar = Self.calendar
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.era, .year, .month, .day], from: date)
    guard components.era == 1, let year = components.year, let month = components.month,
      let day = components.day else { return nil }
    self.init(year: year, month: month, day: day)
  }

  public var pickerDate: Date { Self.calendar.date(from: components)! }
  public var description: String {
    String(format: "%04d-%02d-%02d", key / 10_000, key / 100 % 100, key % 100)
  }

  public static let pickerStartRange: ClosedRange<Date> = {
    let first = PlannerDate(year: 1900, month: 1, day: 1)!.pickerDate
    let last = PlannerDate(year: 9999, month: 12, day: 25)!.pickerDate
    return first...last
  }()

  func week() throws -> [PlannerDate] {
    let calendar = Self.calendar
    return try (0..<Self.weekLength).map { offset in
      guard let date = calendar.date(byAdding: .day, value: offset, to: pickerDate),
        let day = PlannerDate(dayContaining: date, in: calendar.timeZone)
      else { throw StudyStore.invalidPlanner }
      return day
    }
  }

  public init(from decoder: Decoder) throws {
    let key = try decoder.singleValueContainer().decode(Int.self)
    guard let date = PlannerDate(year: key / 10_000, month: key / 100 % 100, day: key % 100)
    else { throw StudyStore.invalidPlanner }
    self = date
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(key)
  }
}

/// The reviewed value. Drafts and pending decisions have no storage representation.
public struct PlannerSnapshot: Codable, Equatable, Sendable {
  public let formatVersion: Int
  public let policyVersion: Int
  public let revision: Int
  public let days: [Day]
  public let tasks: [LensCore.Task]
  public let taskNames: [String: String]
  public let commitments: [StudyCommitment]
  public let plan: Plan
  public let conflicts: [StudyDayPreview.Conflict]
  public let nextTaskSequence: Int
  /// Dates correspond to the seven day indices in ascending order.
  public let calendarDates: [PlannerDate]?

  public init(
    revision: Int, days: [Day], tasks: [LensCore.Task], taskNames: [String: String] = [:],
    commitments: [StudyCommitment], plan: Plan, conflicts: [StudyDayPreview.Conflict],
    nextTaskSequence: Int? = nil, policyVersion: Int = 1, calendarDates: [PlannerDate]? = nil
  ) {
    formatVersion = calendarDates == nil ? 1 : 2
    self.policyVersion = policyVersion
    self.revision = revision
    self.days = days
    self.tasks = tasks
    var names: [String: String] = [:]
    for task in tasks { names[task.id] = taskNames[task.id] ?? task.id }
    self.taskNames = names
    self.commitments = commitments
    self.plan = plan
    self.conflicts = conflicts
    self.calendarDates = calendarDates
    // Reserve the numeric namespace above any seed task or fixed commitment.
    self.nextTaskSequence = nextTaskSequence ?? (tasks.map(\.id) + commitments.map(\.id))
      .reduce(1) { next, id in
        guard id.hasPrefix("task-"), let n = Int(id.dropFirst(5)), n < Int.max else { return next }
        return max(next, n + 1)
      }
  }

  public func displayName(for taskID: String) -> String { taskNames[taskID] ?? taskID }

  public var orderedDays: [Day] { days.sorted { $0.index < $1.index } }

  public func date(for dayIndex: Int) -> PlannerDate? {
    guard let calendarDates,
      let position = orderedDays.firstIndex(where: { $0.index == dayIndex }),
      calendarDates.indices.contains(position) else { return nil }
    return calendarDates[position]
  }

  /// Assign dates to the existing days, then append empty days. Keep the exact
  /// reviewed allocations, including a placement the allocator may not repeat.
  public func assigningDates(starting start: PlannerDate) throws -> PlannerSnapshot {
    guard formatVersion == 1, !days.isEmpty, days.count <= PlannerDate.weekLength,
      var last = days.map(\.index).max(), last <= Int.max - (PlannerDate.weekLength - days.count),
      revision < Int.max - 1 else { throw StudyStore.invalidPlanner }
    var expanded = days
    while expanded.count < PlannerDate.weekLength {
      last += 1
      expanded.append(Day(index: last, capacity: 0))
    }
    let dated = PlannerSnapshot(
      revision: revision + 1, days: expanded, tasks: tasks, taskNames: taskNames,
      commitments: commitments, plan: plan, conflicts: conflicts, nextTaskSequence: nextTaskSequence,
      policyVersion: policyVersion, calendarDates: try start.week())
    try dated.validate()
    return dated
  }

  private enum CodingKeys: String, CodingKey {
    case formatVersion, policyVersion, revision, days, tasks, taskNames, commitments, plan, conflicts
    case nextTaskSequence, calendarDates
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    formatVersion = try values.decode(Int.self, forKey: .formatVersion)
    switch formatVersion {
    case 1:
      guard !values.contains(.calendarDates) else { throw StudyStore.invalidPlanner }
      calendarDates = nil
    case 2:
      calendarDates = try values.decode([PlannerDate].self, forKey: .calendarDates)
    default: throw StudyStore.invalidPlanner
    }
    policyVersion = try values.decode(Int.self, forKey: .policyVersion)
    revision = try values.decode(Int.self, forKey: .revision)
    days = try values.decode([Day].self, forKey: .days)
    tasks = try values.decode([LensCore.Task].self, forKey: .tasks)
    taskNames = try values.decode([String: String].self, forKey: .taskNames)
    commitments = try values.decode([StudyCommitment].self, forKey: .commitments)
    plan = try values.decode(Plan.self, forKey: .plan)
    conflicts = try values.decode([StudyDayPreview.Conflict].self, forKey: .conflicts)
    nextTaskSequence = try values.decode(Int.self, forKey: .nextTaskSequence)
  }

  func validate() throws {
    switch (formatVersion, calendarDates) {
    case (1, nil): break
    case (2, .some(let dates)):
      guard days.count == PlannerDate.weekLength, let start = dates.first, try start.week() == dates
      else { throw StudyStore.invalidPlanner }
    default: throw StudyStore.invalidPlanner
    }
    guard policyVersion == 1, (1..<Int.max).contains(revision),
      (1..<Int.max).contains(nextTaskSequence),
      days.allSatisfy({ (0...1440).contains($0.capacity) && (0...1440).contains($0.reserved) }),
      Set(taskNames.keys) == Set(tasks.map(\.id)), Set(taskNames.values).count == tasks.count,
      taskNames.values.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    else { throw StudyStore.invalidPlanner }

    let indices = Set(days.map(\.index))
    for task in tasks {
      guard (1...1440).contains(task.minutes), (1...3).contains(task.priority),
        indices.contains(task.earliest), indices.contains(task.deadline)
      else { throw StudyStore.invalidPlanner }
    }
    for id in tasks.map(\.id) + commitments.map(\.id) {
      if id.hasPrefix("task-"), let n = Int(id.dropFirst(5)), id == "task-\(n)" {
        guard n > 0, n < nextTaskSequence else { throw StudyStore.invalidPlanner }
      }
    }
    try validateStudyPlan(days: days, tasks: tasks, accepted: plan, commitments: commitments)
    var expected: [StudyDayPreview.Conflict] = []
    for day in orderedDays {
      if day.rest && day.reserved > 0 {
        expected.append(.protectedWorkOnRestDay(day: day.index, minutes: day.reserved))
      }
      if day.reserved > day.capacity {
        expected.append(.protectedWorkOverCapacity(day: day.index, excessMinutes: day.reserved - day.capacity))
      }
    }
    guard conflicts == expected else { throw StudyStore.invalidPlanner }
  }
}

/// Generation changes on every approval and every restore, including a restore of identical bytes.
public struct PlannerHead: Equatable, Sendable {
  public let generation: UUID
  public let snapshot: PlannerSnapshot?
}

extension StudyStore {
  static let plannerVersion = "07-synthetic-planner"
  static let invalidPlanner = StudyError(
    "The saved sample planner is incomplete or incompatible. Keep the workspace and backups intact.")
  static let plannerTable = """
    CREATE TABLE approved_planner (
      singleton INTEGER NOT NULL PRIMARY KEY CHECK(singleton = 1),
      generation BLOB NOT NULL CHECK(typeof(generation) = 'blob' AND length(generation) = 16),
      payload BLOB NOT NULL CHECK(typeof(payload) = 'blob'),
      digest BLOB NOT NULL CHECK(typeof(digest) = 'blob' AND length(digest) = 32)
    ) WITHOUT ROWID
    """

  static var plannerMigrations: DatabaseMigrator {
    var result = migrations
    result.registerMigration(plannerVersion) { db in
      try db.execute(sql: plannerTable)
      try writePlanner(PlannerHead(generation: UUID(), snapshot: nil), in: db, initialize: true)
    }
    return result
  }

  // A missing row or truncated payload must never be interpreted as a new sample.
  private enum Payload: Codable {
    case uninitialized
    case approved(PlannerSnapshot)

    init(from decoder: Decoder) throws {
      // Synthesized enum decoding ignores unexpected keys, even a whole snapshot
      // under the empty case. Check both levels of the existing wire format.
      let container = try decoder.singleValueContainer()
      let envelope = try container.decode([String: [String: PlannerSnapshot]].self)
      guard envelope.count == 1 else { throw invalidPlanner }
      if let body = envelope["uninitialized"], body.isEmpty {
        self = .uninitialized
      } else if let body = envelope["approved"], body.count == 1, let snapshot = body["_0"] {
        self = .approved(snapshot)
      } else {
        throw invalidPlanner
      }
    }
  }

  // Check wire constraints that JSONDecoder can erase. It still owns JSON grammar and types.
  private static func validatePayloadTokens(_ data: Data) throws {
    // JSONEncoder writes UTF-8. Exclude raw NULs so encoding auto-detection cannot
    // interpret these bytes as UTF-16/32 after the scan.
    let bytes = Array(data)
    guard !bytes.contains(0), String(data: data, encoding: .utf8) != nil else {
      throw invalidPlanner
    }
    var scopes: [Set<String>] = []
    let decoder = JSONDecoder()
    var i = 0
    while i < bytes.count {
      let token = bytes[i]
      i += 1
      switch token {
      case UInt8(ascii: "{"):
        scopes.append([])
      case UInt8(ascii: "}"):
        guard scopes.popLast() != nil else { throw invalidPlanner }
      case UInt8(ascii: "\""):
        let start = i - 1
        while i < bytes.count && bytes[i] != UInt8(ascii: "\"") {
          // Skip the escaped byte, including an escaped quote or backslash.
          i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1
        }
        guard i < bytes.count else { throw invalidPlanner }
        i += 1
        let end = i
        while i < bytes.count && [9, 10, 13, 32].contains(bytes[i]) { i += 1 }
        if i < bytes.count && bytes[i] == UInt8(ascii: ":") {
          let key = try decoder.decode(String.self, from: Data(bytes[start..<end]))
          guard !scopes.isEmpty, scopes[scopes.count - 1].insert(key).inserted else {
            throw invalidPlanner
          }
          if scopes.count == 3, key == "calendarDates" {
            // approved._0.calendarDates contains plain YYYYMMDD integers.
            // Decoding Int first can round a fractional token into a valid date.
            let value = bytes[(i + 1)...].drop(while: { [9, 10, 13, 32].contains($0) })
            guard value.first == UInt8(ascii: "["), let end = value.firstIndex(of: UInt8(ascii: "]")),
              value[(value.startIndex + 1)..<end].allSatisfy({
                (48...57).contains($0) || [9, 10, 13, 32, 44].contains($0)
              })
            else { throw invalidPlanner }
            i = end + 1
          }
        }
      default: break
      }
    }
    guard scopes.isEmpty else { throw invalidPlanner }
  }

  static func readPlanner(_ db: Database) throws -> PlannerHead {
    let rows = try Row.fetchAll(db, sql: """
      SELECT singleton, generation, payload, digest FROM approved_planner LIMIT 2
      """)
    guard rows.count == 1, let row = rows.first,
      case .int64(1) = (row["singleton"] as DatabaseValue).storage,
      case .blob(let bytes) = (row["generation"] as DatabaseValue).storage,
      bytes.count == 16, bytes.contains(where: { $0 != 0 }),
      let generation = UUID.fromDatabaseValue(row["generation"]),
      case .blob(let data) = (row["payload"] as DatabaseValue).storage,
      case .blob(let digest) = (row["digest"] as DatabaseValue).storage,
      digest == Data(SHA256.hash(data: data))
    else { throw invalidPlanner }
    do {
      try validatePayloadTokens(data)
      switch try JSONDecoder().decode(Payload.self, from: data) {
      case .uninitialized:
        return PlannerHead(generation: generation, snapshot: nil)
      case .approved(let snapshot):
        try snapshot.validate()
        return PlannerHead(generation: generation, snapshot: snapshot)
      }
    } catch { throw invalidPlanner }
  }

  static func writePlanner(_ head: PlannerHead, in db: Database, initialize: Bool = false) throws {
    try head.snapshot?.validate()
    let data = try JSONEncoder().encode(head.snapshot.map(Payload.approved) ?? .uninitialized)
    try db.execute(
      sql: initialize ? "INSERT INTO approved_planner VALUES (1, ?, ?, ?)"
        : "UPDATE approved_planner SET generation=?, payload=?, digest=? WHERE singleton=1",
      arguments: [head.generation, data, Data(SHA256.hash(data: data))])
    guard db.changesCount == 1, try readPlanner(db) == head else { throw invalidPlanner }
  }

  private func livePlanner(_ db: Database) throws -> PlannerHead {
    guard hasPlanner, try verifiedLiveSchema(db).version == Self.plannerVersion else { throw Self.invalidPlanner }
    return try Self.readPlanner(db)
  }

  public func loadPlanner() throws -> PlannerHead {
    try queue.read { try livePlanner($0) }
  }

  public func approvePlanner(
    _ candidate: PlannerSnapshot, replacing expected: PlannerHead, decision: UUID
  ) throws -> PlannerHead {
    try queue.write { db in
      let current = try livePlanner(db)
      guard current == expected, current.generation != decision,
        candidate.revision == (current.snapshot?.revision ?? 0) + 1,
        candidate.nextTaskSequence >= (current.snapshot?.nextTaskSequence ?? 1)
      else { throw StudyError("The sample plan changed. Review the current plan again.") }
      if let previous = current.snapshot {
        if let dates = previous.calendarDates {
          guard candidate.calendarDates == dates, candidate.orderedDays.map(\.index) == previous.orderedDays.map(\.index)
          else { throw Self.invalidPlanner }
        } else if let dates = candidate.calendarDates {
          guard let start = dates.first, try previous.assigningDates(starting: start) == candidate
          else { throw Self.invalidPlanner }
        }
      }
      let updated = PlannerHead(generation: decision, snapshot: candidate)
      try Self.writePlanner(updated, in: db)
      return updated
    }
  }
}
