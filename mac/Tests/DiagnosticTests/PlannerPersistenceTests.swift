import CryptoKit
import Foundation
import GRDB
import LensCore
import SQLite3
import Testing

@testable import MCATLens
@testable import StudyStore

@MainActor struct PlannerPersistenceTests {
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  private func open() throws -> AppState {
    let pdf = folder.appendingPathComponent("sample.pdf")
    return try AppState(
      folder: folder, samples: SyntheticPDFs(notebook: pdf, workbook: pdf), diagnostics: DiagnosticHistory())
  }

  private func approve(_ app: AppState) async throws {
    let model = try #require(app.planner)
    model.preview()
    let decision = try #require(model.pending)
    let original = model.accepted
    #expect(await app.approvePlanner(decision.id))
    #expect(model.accepted.revision == original.revision + 1)
    #expect(model.accepted.plan == decision.proposed)
    #expect(model.accepted.conflicts == decision.conflicts)
    #expect(model.accepted.commitments == original.commitments)
    #expect(try app.io.store.loadPlanner().snapshot == model.accepted)
    #expect(!(await app.approvePlanner(decision.id)))
  }

  @Test func onlyApprovedStateReopensExactly() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let model = try #require(app.planner)
    let fresh = try app.io.store.loadPlanner()
    #expect(fresh.snapshot == nil && model.accepted.revision == 0)
    model.draft.capacity = 75
    model.preview()
    let rejected = try #require(model.pending)
    model.reject(rejected.id)
    #expect(!(await app.approvePlanner(rejected.id)))
    #expect(model.selectTask("Biology chapter"))
    model.taskDraft.minutesText = "040"
    model.preview()
    #expect(model.pending == nil)
    model.taskDraft.minutesText = "-2"
    model.preview()
    #expect(model.pending == nil && model.errorMessage != nil)
    #expect(try app.io.store.loadPlanner() == fresh)

    model.selectDay(0)
    model.draft.capacity = 40
    model.draft.rest = true
    try await approve(app)
    model.editMode = .addTask
    model.addDraft.name = "Atomic review"
    model.addDraft.minutesText = "70"
    model.addDraft.earliest = 1
    model.addDraft.deadline = 2
    model.addDraft.splittable = false
    model.addDraft.priority = 3
    try await approve(app)
    let approved = try app.io.store.loadPlanner()
    #expect(model.accepted.conflicts.count == 2)
    #expect(model.accepted.plan.unplaced.contains { $0.task == "task-1" && $0.minutes == 70 })
    #expect(model.accepted.taskNames["task-1"] == "Atomic review")
    model.selectDay(1)
    model.draft.capacity = 80
    model.preview()
    let abandoned = try #require(model.pending)
    try app.io.store.queue.close()
    let reopened = try open()
    #expect(reopened.planner?.pending == nil)
    #expect(reopened.planner?.accepted == model.accepted)
    #expect(!(await reopened.approvePlanner(abandoned.id)))
    #expect(try reopened.io.store.loadPlanner() == approved)
  }

  @Test func cancellationAndEmptyPlanRetainIdentityHighWaterMark() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let model = try #require(app.planner)
    model.editMode = .addTask
    model.addDraft.name = "Repeatable label"
    try await approve(app)
    let id = try #require(model.accepted.tasks.last?.id)
    model.editMode = .removeTask
    while let next = model.accepted.tasks.first {
      model.removeTaskID = next.id
      try await approve(app)
    }
    try app.io.store.queue.close()
    let reopened = try open()
    let empty = try #require(reopened.planner)
    #expect(empty.accepted == model.accepted)
    #expect(empty.accepted.tasks.isEmpty && empty.accepted.taskNames.isEmpty)
    #expect(empty.accepted.plan.allocations.isEmpty && empty.accepted.plan.unplaced.isEmpty)
    #expect(try reopened.io.store.report(day: StudyRecord.dayKey(.now)).records.isEmpty)
    empty.editMode = .addTask
    empty.addDraft.name = "Repeatable label"
    try await approve(reopened)
    #expect(empty.accepted.tasks.count == 1 && empty.accepted.tasks.first?.id != id)
  }

  @Test func renameKeepsLegalNonGreedyPlanAcrossTwoReopens() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try open().io.store
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 40)]
    let block = LensCore.Task(id: "block", minutes: 60, earliest: 0, deadline: 1,
                              priority: 1, splittable: false)
    let flex = LensCore.Task(id: "flex", minutes: 40, earliest: 0, deadline: 1, priority: 2)
    let later = LensCore.Task(id: "flex", minutes: 40, earliest: 1, deadline: 1, priority: 2)
    let witness = try plan(days: days, tasks: [block, later])
    #expect(witness.unplaced.isEmpty)
    #expect(try plan(days: days, tasks: [block, flex]) != witness)
    let seed = PlannerSnapshot(revision: 1, days: days, tasks: [block, flex],
      commitments: [], plan: witness, conflicts: [])
    _ = try store.approvePlanner(seed, replacing: store.loadPlanner(), decision: UUID())
    try store.queue.close()
    let app = try open()
    let model = try #require(app.planner)
    #expect(model.accepted == seed)
    #expect(model.selectTask("flex"))
    model.taskDraft.name = "New label"
    try await approve(app)
    try app.io.store.queue.close()
    let reopened = try open()
    let legacyModel = try #require(reopened.planner)
    let renamed = legacyModel.accepted
    #expect(renamed.plan == witness && renamed.revision == 2)
    #expect(renamed.taskNames["flex"] == "New label" && renamed.tasks == seed.tasks)

    let legacyHead = try reopened.io.store.loadPlanner()
    let legacyBackup = try reopened.io.store.backup(in: reopened.backupFolder)
    #expect(renamed.formatVersion == 1 && renamed.calendarDates == nil)
    legacyModel.startDateSelection = try #require(PlannerDate(year: 2028, month: 2, day: 27)).pickerDate
    legacyModel.previewDates()
    let rejected = try #require(legacyModel.pending)
    legacyModel.reject(rejected.id)
    #expect(!(await reopened.approvePlanner(rejected.id)))
    #expect(try reopened.io.store.loadPlanner() == legacyHead)
    legacyModel.previewDates()
    let interrupted = try #require(legacyModel.pending)
    let candidate = try #require(legacyModel.review(interrupted.id)?.snapshot)
    #expect(candidate.plan == witness && candidate.tasks == renamed.tasks)
    #expect(candidate.taskNames == renamed.taskNames && candidate.commitments == renamed.commitments)
    #expect(candidate.nextTaskSequence == renamed.nextTaskSequence)
    #expect(Array(candidate.days.prefix(renamed.days.count)) == renamed.days)
    let altered = PlannerSnapshot(
      revision: candidate.revision, days: candidate.days, tasks: candidate.tasks,
      taskNames: ["flex": "Unreviewed rename", "block": "block"], commitments: candidate.commitments,
      plan: candidate.plan, conflicts: candidate.conflicts, nextTaskSequence: candidate.nextTaskSequence,
      calendarDates: candidate.calendarDates)
    #expect(throws: StudyError.self) {
      try reopened.io.store.approvePlanner(altered, replacing: legacyHead, decision: UUID())
    }
    try await reopened.io.store.queue.write { db in
      try db.execute(sql: """
        CREATE TEMP TRIGGER interrupt_conversion AFTER UPDATE ON approved_planner
        BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END
        """)
    }
    #expect(!(await reopened.approvePlanner(interrupted.id)))
    #expect(try reopened.io.store.loadPlanner() == legacyHead && legacyModel.accepted == renamed)
    try await reopened.io.store.queue.write { db in
      try db.execute(sql: "DROP TRIGGER interrupt_conversion")
    }
    legacyModel.previewDates()
    let reviewed = try #require(legacyModel.pending)
    #expect(await reopened.approvePlanner(reviewed.id) { throw StudyError("lost acknowledgement") })
    #expect(legacyModel.accepted == candidate && legacyModel.pending == nil)
    let datedBackup = try reopened.io.store.backup(in: reopened.backupFolder)
    await reopened.restore(legacyBackup)
    let restored = try reopened.io.store.loadPlanner()
    #expect(restored.snapshot == renamed && restored.generation != legacyHead.generation)
    #expect(reopened.planner?.accepted == renamed)
    #expect(throws: StudyError.self) {
      try reopened.io.store.approvePlanner(candidate, replacing: legacyHead, decision: reviewed.id)
    }
    await reopened.restore(datedBackup)
    #expect(reopened.planner?.accepted == candidate)
    #expect(try reopened.io.store.loadPlanner().generation != reviewed.id)
  }

  @Test(arguments: [
    (2026, 12, 29, ["2026-12-29", "2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02", "2027-01-03", "2027-01-04"]),
    (2028, 2, 26, ["2028-02-26", "2028-02-27", "2028-02-28", "2028-02-29", "2028-03-01", "2028-03-02", "2028-03-03"]),
    (2026, 3, 6, ["2026-03-06", "2026-03-07", "2026-03-08", "2026-03-09", "2026-03-10", "2026-03-11", "2026-03-12"]),
    (2026, 10, 30, ["2026-10-30", "2026-10-31", "2026-11-01", "2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05"]),
    (2011, 12, 27, ["2011-12-27", "2011-12-28", "2011-12-29", "2011-12-30", "2011-12-31", "2012-01-01", "2012-01-02"]),
  ])
  func dateMapping(year: Int, month: Int, day: Int, expected: [String]) throws {
    let start = try #require(PlannerDate(year: year, month: month, day: day))
    let planner = try StudyPlanner.sample()
    planner.startDateSelection = start.pickerDate
    planner.previewDates()
    let pending = try #require(planner.pending)
    #expect(planner.approve(pending.id))
    #expect(planner.accepted.calendarDates?.map(\.description) == expected)
    #expect(planner.accepted.orderedDays.compactMap { planner.accepted.date(for: $0.index)?.description } == expected)
  }

  @Test func datedEditsPersistAndRestoreAcrossTimeZones() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let store = app.io.store
    let model = try #require(app.planner)
    let virgin = try store.loadPlanner()
    let west = try #require(TimeZone(identifier: "America/Chicago"))
    let east = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
    let march8 = try #require(PlannerDate(year: 2026, month: 3, day: 8))
    let instant = march8.pickerDate
    #expect(PlannerDate(dayContaining: instant, in: west)?.description == "2026-03-07")
    #expect(PlannerDate(dayContaining: instant, in: east) == march8)
    model.startDateSelection = instant
    model.previewDates()
    let oldSelection = try #require(model.pending)
    model.startDateSelection = try #require(PlannerDate(dayContaining: instant, in: west)).pickerDate
    #expect(model.pending == nil)
    #expect(!(await app.approvePlanner(oldSelection.id)))
    #expect(try store.loadPlanner() == virgin)
    model.previewDates()
    let dates = try #require(model.pending)
    #expect(await app.approvePlanner(dates.id))
    #expect(model.accepted.calendarDates?.first?.description == "2026-03-07")
    #expect(model.accepted.date(for: 6)?.description == "2026-03-13")

    model.selectDay(6)
    model.draft.capacity = 55
    try await approve(app)
    model.editMode = .addTask
    model.addDraft.name = "Date-bound review"
    model.addDraft.earliest = 6
    model.addDraft.deadline = 5
    model.preview()
    #expect(model.pending == nil && model.errorMessage != nil)
    model.addDraft.deadline = 6
    try await approve(app)
    let task = try #require(model.accepted.tasks.last)
    let day = try #require(model.accepted.days.last)
    let load = StudyPlanner.DailyLoad(day: day, plan: model.accepted.plan)
    #expect(task.earliest == 6 && task.deadline == 6)
    #expect(model.accepted.plan.allocations.filter { $0.task == task.id }.map(\.day) == [6])
    #expect(load.planned == 30 && load.remaining == 25)
    #expect(model.selectTask(task.id))
    model.taskDraft.minutesText = "45"
    model.preview()
    let edit = try #require(model.pending)
    model.reject(edit.id)
    #expect(!(await app.approvePlanner(edit.id)))
    #expect(model.accepted.tasks.last?.minutes == 30)

    model.selectDay(0)
    model.draft.capacity = 40
    model.draft.rest = true
    try await approve(app)
    let rest = StudyPlanner.DailyLoad(day: try #require(model.accepted.days.first), plan: model.accepted.plan)
    #expect(rest.planned == 60 && rest.remaining == 0 && model.accepted.conflicts.count == 2)
    let exact = try store.loadPlanner()
    let current = model.accepted
    let undated = PlannerSnapshot(
      revision: current.revision + 1, days: current.days, tasks: current.tasks, taskNames: current.taskNames,
      commitments: current.commitments, plan: current.plan, conflicts: current.conflicts,
      nextTaskSequence: current.nextTaskSequence)
    let tomorrow = try #require(PlannerDate(year: 2026, month: 3, day: 8))
    let shifted = try undated.assigningDates(starting: tomorrow)
    let remapped = PlannerSnapshot(
      revision: current.revision + 1, days: current.days, tasks: current.tasks, taskNames: current.taskNames,
      commitments: current.commitments, plan: current.plan, conflicts: current.conflicts,
      nextTaskSequence: current.nextTaskSequence, calendarDates: shifted.calendarDates)
    for forbidden in [undated, remapped] {
      #expect(throws: StudyError.self) {
        try store.approvePlanner(forbidden, replacing: exact, decision: UUID())
      }
    }
    #expect(try store.loadPlanner() == exact)
    let backup = try store.backup(in: app.backupFolder)
    try store.queue.close()
    let reopened = try open()
    let live = try #require(reopened.planner)
    #expect(try reopened.io.store.loadPlanner() == exact)
    #expect(live.accepted == model.accepted)
    live.selectDay(6)
    live.draft.capacity = 90
    live.preview()
    let stale = try #require(live.pending)
    let staleCandidate = try #require(live.review(stale.id)?.snapshot)
    await reopened.restore(backup)
    let restored = try reopened.io.store.loadPlanner()
    #expect(restored.snapshot == exact.snapshot && restored.generation != exact.generation)
    #expect(!(await reopened.approvePlanner(stale.id)))
    #expect(throws: StudyError.self) {
      try reopened.io.store.approvePlanner(staleCandidate, replacing: exact, decision: stale.id)
    }
  }

  @Test func rollbackAndLostCommitAcknowledgement() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let store = app.io.store
    let model = try #require(app.planner)
    model.draft.capacity = 75
    try await approve(app)
    let before = try store.loadPlanner()
    model.draft.capacity = 80
    model.preview()
    let failed = try #require(model.pending)
    try await store.queue.write { db in
      try db.execute(sql: """
        CREATE TEMP TRIGGER interrupt_save AFTER UPDATE ON approved_planner
        BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END
        """)
    }
    #expect(!(await app.approvePlanner(failed.id)))
    #expect(app.errorMessage != nil && model.pending == nil && model.accepted == before.snapshot)
    #expect(try store.loadPlanner() == before)
    try store.queue.close()

    let second = try open()
    let current = try #require(second.planner)
    #expect(current.accepted == before.snapshot)
    current.draft.capacity = 80
    current.preview()
    let saved = try #require(current.pending)
    let success = await second.approvePlanner(saved.id) { throw StudyError("lost acknowledgement") }
    #expect(success && current.accepted.revision == 2 && current.pending == nil)
    #expect(!(await second.approvePlanner(saved.id)))
    try second.io.store.queue.close()
    let durable = try open().io.store.loadPlanner()
    #expect(durable.generation == saved.id && durable.snapshot == current.accepted)
  }

  @Test func restoreReplacesPlanAndInvalidatesEvenIdenticalHeads() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let store = app.io.store
    let model = try #require(app.planner)
    model.draft.capacity = 75
    try await approve(app)
    let original = try store.loadPlanner()
    let backup = try store.backup(in: app.backupFolder)
    model.draft.capacity = 90
    model.preview()
    let pending = try #require(model.pending)
    let candidate = try #require(model.review(pending.id)?.snapshot)
    await app.restore(backup)
    let restored = try store.loadPlanner()
    #expect(restored.snapshot == original.snapshot && restored.generation != original.generation)
    #expect(app.planner !== model && model.pending == nil)
    #expect(!(await app.approvePlanner(pending.id)))
    #expect(throws: StudyError.self) {
      try store.approvePlanner(candidate, replacing: original, decision: pending.id)
    }
    #expect(try store.loadPlanner() == restored)

    // A second, already-open consumer must reconcile instead of overwriting a restored revision.
    let stale = try open()
    let staleModel = try #require(stale.planner)
    staleModel.draft.capacity = 85
    staleModel.preview()
    let obsolete = try #require(staleModel.pending)
    let live = try #require(app.planner)
    live.draft.capacity = 95
    try await approve(app)
    await app.restore(backup)
    #expect(app.planner?.accepted == original.snapshot)
    #expect(!(await stale.approvePlanner(obsolete.id)))
    #expect(stale.errorMessage != nil && stale.planner !== staleModel)
    #expect(try store.loadPlanner().snapshot == original.snapshot)
  }

  @Test func competingApprovalAfterSafetyBackupAbortsReplacement() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let store = app.io.store
    let other = try StudyStore(at: store.url)
    let backup = try store.backup(in: app.backupFolder)
    let record = StudyRecord(day: "2026-12-10", activity: .anki, minutes: 8)
    try store.add(record)
    let model = try #require(app.planner)
    model.draft.capacity = 75
    model.preview()
    let id = try #require(model.pending?.id)
    let candidate = try #require(model.review(id)?.snapshot)
    let prior = try store.loadPlanner()
    #expect(throws: StudyError.self) {
      try store.restore(from: backup, safetyFolder: app.backupFolder, afterAdmission: {}) {
        _ = try other.approvePlanner(candidate, replacing: prior, decision: id)
      }
    }
    #expect(try store.loadPlanner().snapshot == candidate)
    #expect(try store.report(day: record.day).records == [record])
    #expect(try FileManager.default.contentsOfDirectory(atPath: app.backupFolder.path).count == 2)
  }

  @Test func lostAcknowledgementAndUnreadableResultRequireReopen() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let store = app.io.store
    let model = try #require(app.planner)
    model.draft.capacity = 75
    model.preview()
    let id = try #require(model.pending?.id)
    let approved = await app.approvePlanner(id) {
      store.queue.inDatabase { db in
        _ = sqlite3_set_authorizer(db.sqliteConnection, { _, action, _, _, _, _ in
          action == SQLITE_READ ? SQLITE_DENY : SQLITE_OK
        }, nil)
      }
      throw StudyError("lost acknowledgement")
    }
    #expect(!approved && app.planner == nil && app.errorMessage != nil)
    #expect(model.pending == nil && model.accepted.revision == 0)
    #expect(!(await app.approvePlanner(id)))
    try store.queue.close()
    let reopened = try open()
    #expect(reopened.planner?.accepted.revision == 1 && reopened.planner?.accepted.days.first?.capacity == 75)
    #expect(try reopened.io.store.loadPlanner().generation == id)
  }

  @Test func failedPlannerRefreshBlocksWritesUntilReadOnlyRetry() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let store = app.io.store
    let model = try #require(app.planner)
    model.draft.capacity = 75
    try await approve(app)
    let accepted = model.accepted
    let backup = try store.backup(in: app.backupFolder)
    model.draft.capacity = 95
    try await approve(app)
    model.draft.capacity = 80
    model.preview()
    let old = try #require(model.pending)
    store.queue.inDatabase { db in
      db.afterNextTransaction(onCommit: { committed in
        sqlite3_set_authorizer(committed.sqliteConnection, { _, action, name, _, _, _ in
          if action == SQLITE_READ, let name, strcmp(name, "approved_planner") == 0 { return SQLITE_DENY }
          return SQLITE_OK
        }, nil)
      })
    }
    await app.restore(backup)
    #expect(app.restoreRefreshRequired && !app.canChangeRecords && app.planner == nil)
    #expect(model.pending == nil)
    #expect(!(await app.approvePlanner(old.id)))
    let notice = app.notice
    #expect(notice?.contains("Backup restored") == true)
    _ = store.queue.inDatabase { sqlite3_set_authorizer($0.sqliteConnection, nil, nil) }
    await app.retryRestoreRefresh()
    #expect(app.canChangeRecords && app.notice == notice && app.planner?.accepted == accepted)
    #expect(try FileManager.default.contentsOfDirectory(atPath: app.backupFolder.path).count == 2)
    #expect(!(await app.approvePlanner(old.id)))
  }

  @Test func escapedTextAndRepeatedNamesInSeparateObjectsReopenExactly() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let model = try #require(app.planner)
    #expect(try app.io.store.loadPlanner().snapshot == nil)
    model.editMode = .addTask
    model.addDraft.name = #"Notes 🧬 } { "revision": "revision": \u005f0 \\"#
    try await approve(app)
    let original = model.accepted
    try app.io.store.queue.close()
    #expect(try open().planner?.accepted == original)
  }

  @Test(arguments: ["emptyFirst", "emptyLast", "duplicateBody", "escapedTag", "escapedRevision", "nested",
                    "disguised", "both", "extraTag", "missingTag", "missingBody", "extraBody", "split",
                    "missing", "digest", "formatVersion", "policyVersion", "tasks", "taskNames",
                    "plan", "conflicts", "nextTaskSequence", "migration", "table", "generation", "storageType",
                    "dateMissing", "dateNull", "dateLegacy", "dateLegacyNull", "dateInvalid", "dateDuplicate",
                    "dateGap", "dateOrder", "dateExtra", "dateRepeatedKey", "dateDuplicateDay", "dateUnsupported"])
  func malformedPlannerCannotBeLoadedBackedUpOrRestored(_ fault: String) async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let model = try #require(app.planner)
    if fault.hasPrefix("date") {
      model.startDateSelection = try #require(PlannerDate(year: 2028, month: 2, day: 27)).pickerDate
      model.previewDates()
      let dates = try #require(model.pending)
      #expect(await app.approvePlanner(dates.id))
    }
    if fault == "split" { model.draft.capacity = 95 } else { model.draft.rest = true }
    try await approve(app)
    let store = app.io.store
    let original = try store.loadPlanner()
    let bad = try store.backup(in: app.backupFolder)
    let copy = try DatabaseQueue(path: bad.path)
    try await copy.write { db in
      switch fault {
      case "missing": try db.execute(sql: "DELETE FROM approved_planner")
      case "generation": try db.execute(sql: "UPDATE approved_planner SET generation = zeroblob(16)")
      case "storageType":
        try db.execute(sql: """
          PRAGMA ignore_check_constraints=ON;
          UPDATE approved_planner SET payload=CAST(payload AS TEXT)
          """)
      case "digest": try db.execute(sql: "UPDATE approved_planner SET digest = zeroblob(32)")
      case "migration":
        try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?",
                       arguments: [StudyStore.plannerVersion])
      case "table": try db.execute(sql: "DROP TABLE approved_planner")
      default:
        // Give semantic defects a valid checksum so this exercises the decoder and validator.
        let data = try #require(try Data.fetchOne(db, sql: "SELECT payload FROM approved_planner"))
        var root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: [String: [String: Any]]])
        var value = try #require(root["approved"]?["_0"])
        switch fault {
        case "emptyFirst", "emptyLast", "duplicateBody", "escapedTag", "escapedRevision", "nested": break
        case "disguised", "both", "extraTag", "missingTag", "missingBody", "extraBody": break
        case "split":
          var plan = try #require(value["plan"] as? [String: Any])
          var items = try #require(plan["allocations"] as? [[String: Any]])
          let index = try #require(items.firstIndex { $0["task"] as? String == "Biology chapter" })
          try #require(items[index]["day"] as? Int == 0)
          try #require(items[index]["minutes"] as? Int == 35)
          var extra = items[index]
          items[index]["minutes"] = 25
          extra["minutes"] = 10
          items.append(extra)
          plan["allocations"] = items
          value["plan"] = plan
        case "formatVersion", "policyVersion": value[fault] = 2
        case "dateMissing": value.removeValue(forKey: "calendarDates")
        case "dateNull": value["calendarDates"] = NSNull()
        case "dateLegacy": value["formatVersion"] = 1
        case "dateLegacyNull":
          value["formatVersion"] = 1
          value["calendarDates"] = NSNull()
        case "dateInvalid", "dateDuplicate", "dateGap", "dateOrder", "dateExtra", "dateRepeatedKey":
          var dates = try #require(value["calendarDates"] as? [Int])
          switch fault {
          case "dateInvalid": dates[2] = 20280230
          case "dateDuplicate": dates[2] = dates[1]
          case "dateGap": dates[6] = 20280305
          case "dateOrder": dates.swapAt(0, 1)
          case "dateExtra": dates.append(20280305)
          default: break
          }
          value["calendarDates"] = dates
        case "dateDuplicateDay":
          var days = try #require(value["days"] as? [[String: Any]])
          days[6]["index"] = days[5]["index"]
          value["days"] = days
        case "dateUnsupported": value["formatVersion"] = 3
        case "tasks": value.removeValue(forKey: fault)
        case "taskNames": value[fault] = [String: String]()
        case "plan":
          var plan = try #require(value["plan"] as? [String: Any])
          plan["unplaced"] = []
          value["plan"] = plan
        case "conflicts": value[fault] = []
        default: value[fault] = 0
        }
        root["approved"]?["_0"] = value
        switch fault {
        case "disguised": root = ["uninitialized": ["_0": value]]
        case "both": root["uninitialized"] = [:]
        case "extraTag": root["unknown"] = [:]
        case "missingTag": root = [:]
        case "missingBody": root["approved"] = [:]
        case "extraBody": root["approved"]?["_1"] = value
        default: break
        }
        // Construct duplicate members as raw JSON so no dictionary can collapse them.
        let snapshot = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        let body = #"{"_0":\#(snapshot)}"#
        let json: String
        switch fault {
        case "emptyFirst": json = #"{"uninitialized":{},"uninitialized":\#(body)}"#
        case "emptyLast": json = #"{"uninitialized":\#(body),"uninitialized":{}}"#
        case "duplicateBody": json = #"{"approved":{"_0":\#(snapshot),"_0":\#(snapshot)}}"#
        case "escapedTag": json = #"{"approved":\#(body),"\u0061pproved" :\#(body)}"#
        case "escapedRevision":
          json = #"{"approved":\#(body)}"#.replacingOccurrences(
            of: #""revision":"#, with: #""revision":1,"revi\u0073ion":"#)
        case "nested":
          json = #"{"approved":\#(body)}"#.replacingOccurrences(
            of: #""priority":1"#, with: #""priority":1,"priority":1"#)
        case "dateRepeatedKey":
          json = #"{"approved":\#(body)}"#.replacingOccurrences(
            of: #""calendarDates":"#, with: #""calendarDates":null,"calendarDates":"#)
        default: json = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        }
        let damaged = Data(json.utf8)
        try db.execute(sql: "UPDATE approved_planner SET payload=?, digest=?",
                       arguments: [damaged, Data(SHA256.hash(data: damaged))])
      }
    }
    try copy.close()
    let evidence = try Data(contentsOf: bad)
    let record = StudyRecord(day: "2026-12-10", activity: .reading, minutes: 7)
    try store.add(record)
    model.selectDay(1)
    model.draft.capacity = 65
    model.preview()
    let pending = try #require(model.pending)
    await app.restore(bad)
    #expect(app.errorMessage != nil && app.restoreRevision == 0 && model.pending?.id == pending.id)
    #expect(try store.loadPlanner() == original)
    #expect(try store.report(day: record.day).records == [record])
    #expect(try FileManager.default.contentsOfDirectory(atPath: app.backupFolder.path).count == 1)
    if fault == "migration" || fault == "table" {
      #expect(throws: StudyError.self) { try StudyStore(at: bad) }
    } else {
      let invalid = try StudyStore(at: bad)
      let blocked = try AppState(store: invalid, samples: SyntheticPDFs(notebook: bad, workbook: bad),
                                 diagnostics: DiagnosticHistory())
      #expect(blocked.planner == nil && blocked.errorMessage != nil)
      #expect(throws: StudyError.self) { try invalid.loadPlanner() }
      // Even a caller expecting the misleading revision-zero state must not overwrite it.
      let empty = PlannerHead(generation: original.generation, snapshot: nil)
      let firstApproval = try #require(original.snapshot)
      #expect(throws: StudyError.self) {
        try invalid.approvePlanner(firstApproval, replacing: empty, decision: pending.id)
      }
      let reviewed = try #require(model.review(pending.id)?.snapshot)
      #expect(throws: StudyError.self) {
        try invalid.approvePlanner(reviewed, replacing: original, decision: pending.id)
      }
      #expect(throws: StudyError.self) { try invalid.checkForDiagnostics() }
      #expect(throws: StudyError.self) { try invalid.backup(in: folder) }
      try invalid.queue.close()
    }
    #expect(try Data(contentsOf: bad) == evidence)
  }

  @Test(arguments: [
    ("20280229", false, true),
    ("20280229", true, true),
    ("20280228.9999999999", false, false),
    ("20280229.0000000000000000000000000000000000000001", true, false),
    ("20280229.5", false, false),
    ("2.02802289999999999e7", false, false),
    ("20280229.0", false, false),
    ("2.0280229e7", false, false),
  ])
  func persistedDatesRequireIntegerTokens(_ token: String, escapedKey: Bool, valid: Bool) async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try open()
    let model = try #require(app.planner)
    model.startDateSelection = try #require(PlannerDate(year: 2028, month: 2, day: 27)).pickerDate
    model.previewDates()
    let decision = try #require(model.pending)
    try #require(await app.approvePlanner(decision.id))
    let store = app.io.store
    let expected = try store.loadPlanner()
    let backup = try store.backup(in: app.backupFolder)
    let copy = try DatabaseQueue(path: backup.path)
    try await copy.write { db in
      let payload = try #require(try Data.fetchOne(db, sql: "SELECT payload FROM approved_planner"))
      var json = String(decoding: payload, as: UTF8.self)
      let original = #""calendarDates":[20280227,20280228,20280229,20280301,20280302,20280303,20280304]"#
      let range = try #require(json.range(of: original))
      let key = escapedKey ? #""calend\u0061rDates""# : #""calendarDates""#
      // Insert the exact spelling with a valid checksum. A numeric round-trip
      // through Foundation could normalize the malformed value in the fixture.
      json.replaceSubrange(range, with:
        "\(key) : \n [20280227, 20280228, \(token), 20280301, 20280302, 20280303, 20280304]")
      let data = Data(json.utf8)
      try db.execute(sql: "UPDATE approved_planner SET payload=?, digest=?",
                     arguments: [data, Data(SHA256.hash(data: data))])
    }
    try copy.close()
    let bytes = try Data(contentsOf: backup)
    let imported = try StudyStore(at: backup)
    if valid {
      #expect(try imported.loadPlanner() == expected)
      let verified = try imported.backup(in: folder)
      #expect(try StudyStore(at: verified).loadPlanner() == expected)
    } else {
      #expect(throws: StudyError.self) { try imported.loadPlanner() }
      #expect(throws: StudyError.self) { try imported.backup(in: folder) }
    }
    try imported.queue.close()

    model.draft.capacity = 95
    try await approve(app)
    let current = try store.loadPlanner()
    try #require(current.snapshot != expected.snapshot)
    await app.restore(backup)
    let after = try store.loadPlanner()
    if valid {
      #expect(app.restoreRevision == 1)
      #expect(after.snapshot == expected.snapshot && after.generation != expected.generation)
    } else {
      #expect(app.restoreRevision == 0 && app.errorMessage != nil)
      #expect(after == current && app.planner?.accepted == current.snapshot)
    }
    #expect(try Data(contentsOf: backup) == bytes)
  }

  @Test func disposableFixtureRetainsReceiptAndRefusesCrossProfileBackups() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let build = folder.resolvingSymlinksInPath().appendingPathComponent("build")
    let fixture = build.appendingPathComponent("lens-fixture-planner")
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try Data("fixture\n".utf8).write(to: fixture.appendingPathComponent(".lens-disposable"))
    let receipt = fixture.appendingPathComponent(".lens-database")
    let original: Data
    let snapshot: PlannerSnapshot
    do {
      let lease = try DisposableWorkspace.acquire(path: fixture.path, build: build, pilot: false)
      let pdf = fixture.appendingPathComponent("sample.pdf")
      let app = try AppState(folder: fixture, samples: .init(notebook: pdf, workbook: pdf),
                             diagnostics: DiagnosticHistory(), workspace: lease)
      original = try Data(contentsOf: receipt)
      let model = try #require(app.planner)
      model.draft.capacity = 75
      try await approve(app)
      snapshot = model.accepted
      let saved = try app.io.store.backup(in: app.backupFolder)
      let legacy = try StudyStore(at: folder.appendingPathComponent("pilot.sqlite"), includePlanner: false)
      #expect(throws: StudyError.self) { try legacy.restore(from: saved, safetyFolder: folder) }
      #expect(throws: StudyError.self) { try legacy.loadPlanner() }
      for profile in [WorkspaceProfile.synthetic, .personal] {
        #expect(throws: StudyError.self) {
          try app.io.store.queue.read { try StudyStore.restoreSourceSchema($0, destination: profile) }
        }
      }
      await app.restore(saved)
      #expect(app.restoreRevision == 1 && app.planner?.accepted == snapshot)
      #expect(throws: StudyError.self) {
        try DisposableWorkspace.acquire(path: fixture.path, build: build, pilot: false)
      }
      withExtendedLifetime(lease) {}
    }
    let reopened = try DisposableWorkspace.acquire(path: fixture.path, build: build, pilot: false)
    #expect(try reopened.openStore().loadPlanner().snapshot == snapshot)
    #expect(try Data(contentsOf: receipt) == original)
  }

  @Test func migrationAndRestoreAtSyntheticHistoryThresholds() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("Practice.sqlite")
    let legacy = try StudyStore(at: url, workspaceIdentity: 987, initializeIdentity: true, includePlanner: false)
    let book = try legacy.registerPDF(
      fingerprint: String(repeating: "b", count: 64), path: "/synthetic/notebook.pdf", pageCount: 5,
      details: PDFDetails(title: "Synthetic", subject: nil, edition: nil, eligible: false))
    let start: Int64 = 1_735_689_600_000
    let firstDay = StudyRecord.dayKey(SessionSpan.date(start), zone: .gmt)
    try await legacy.queue.write { db in
      for index in 0..<2440 {
        let t = start + Int64(index / 4) * 86_400_000
        let day = StudyRecord.dayKey(SessionSpan.date(t), zone: .gmt)
        try StudyRecord(day: day, activity: .practice, provider: "Sample", attempt: .first,
                        correct: 1, attempted: 2).insert(db)
        if index < 1830 {
          let time = t + Int64(index % 4) * 120_000
          let session = StudySession(id: UUID(), context: .init(activity: .reading, resourceID: book.id),
                                     zone: .gmt, createdMS: time + 60_000, measured: false, completed: true)
          try session.insert(db)
          try SessionSlice(sessionID: session.id, startMS: time, endMS: time + 60_000, day: day).insert(db)
        }
      }
    }
    try legacy.queue.close()
    let clock = ContinuousClock()
    let started = clock.now
    let app = try open()
    let store = app.io.store
    let migrated = clock.now
    let migrations = try FileManager.default.contentsOfDirectory(
      at: folder.appendingPathComponent("Migration Backups"), includingPropertiesForKeys: nil)
    #expect(migrations.count == 1)
    let old = try #require(migrations.first)
    var config = Configuration()
    config.readonly = true
    let archive = try DatabaseQueue(path: old.path, configuration: config)
    let archivedSchema = try await archive.read { try StudyStore.snapshotSchema($0, workspaceProfile: nil) }
    #expect(archivedSchema.version == StudyStore.sessionProvenanceVersion)
    try archive.close()
    #expect(try store.loadPlanner().snapshot == nil)
    let model = try #require(app.planner)
    model.draft.capacity = 75
    try await approve(app)
    let snapshot = model.accepted
    try store.savePage(3, for: book.id)
    let beforeBackup = clock.now
    let saved = try store.backup(in: app.backupFolder)
    let backedUp = clock.now
    let safety = try store.restore(from: old, safetyFolder: app.backupFolder)
    let restoredLegacy = clock.now
    #expect(try store.loadPlanner().snapshot == nil)
    #expect(try store.registeredPDF(book.id)?.pageIndex == 0)
    let previous = try StudyStore(at: safety)
    #expect(try previous.loadPlanner().snapshot == snapshot)
    #expect(try previous.registeredPDF(book.id)?.pageIndex == 3)
    try previous.queue.close()
    let beforeRestore = clock.now
    try store.restore(from: saved, safetyFolder: app.backupFolder)
    let restored = clock.now
    print("Synthetic debug 2440 practice / 1830 sessions. Upgrade + open \(started.duration(to: migrated)), backup \(beforeBackup.duration(to: backedUp)), legacy restore \(backedUp.duration(to: restoredLegacy)), planner restore \(beforeRestore.duration(to: restored))")
    #expect(try store.loadPlanner().snapshot == snapshot)
    #expect(try store.registeredPDF(book.id)?.pageIndex == 3)
    let report = try store.report(day: firstDay)
    #expect(report.records.count == 4 && report.sessions.count == 4)
    let counts = try await store.queue.read { db in
      (try StudyRecord.fetchCount(db), try StudySession.fetchCount(db), try SessionSlice.fetchCount(db))
    }
    #expect(counts.0 == 2440 && counts.1 == 1830 && counts.2 == 1830)
    try StudyStore.verifyExistingIdentity(at: url, workspaceIdentity: 987)
  }
}
