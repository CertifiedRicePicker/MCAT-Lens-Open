import Foundation
import LensCore
import StudyStore
import Testing

@testable import MCATLens

@MainActor struct StudyPlannerTaskTests {
  private func assertConservationAndNoOrphans(tasks: [LensCore.Task], plan: Plan) {
    let taskIDs = Set(tasks.map(\.id))
    for allocation in plan.allocations {
      #expect(taskIDs.contains(allocation.task))
    }
    for remainder in plan.unplaced {
      #expect(taskIDs.contains(remainder.task))
    }
    for task in tasks {
      let allocated = plan.allocations.filter { $0.task == task.id }.reduce(0) { $0 + $1.minutes }
      let unplaced = plan.unplaced.first { $0.task == task.id }?.minutes ?? 0
      #expect(allocated + unplaced == task.minutes)
    }
  }

  // Case 1: Add lower-priority 20-minute task due Day 0 to initial sample; reject then approve.
  @Test func addTaskUnplacedRejectAndApprove() throws {
    let planner = try StudyPlanner.sample()
    let original = planner.accepted

    planner.editMode = .addTask
    planner.addDraft.name = "Extra flashcards"
    planner.addDraft.minutesText = "20"
    planner.addDraft.earliest = 0
    planner.addDraft.deadline = 0
    planner.addDraft.priority = 1
    planner.addDraft.splittable = true
    planner.preview()

    let first = try #require(planner.pending)
    guard case let .taskChange(addPreview) = first.kind,
          case let .add(addedTask, addedName) = addPreview.operation else {
      Issue.record("Expected add task preview")
      return
    }
    #expect(addedName == "Extra flashcards")
    #expect(addedTask.minutes == 20)
    #expect(first.proposed.allocations.first { $0.task == "Biology chapter" }?.minutes == 40)
    #expect(first.proposed.unplaced.first { $0.task == addedTask.id }?.minutes == 20)
    #expect(planner.accepted.tasks.count == 3)
    #expect(!planner.accepted.tasks.contains { $0.id == addedTask.id })

    planner.reject(first.id)
    #expect(planner.pending == nil)
    #expect(planner.accepted.revision == 0)
    #expect(planner.accepted.tasks.count == 3)
    #expect(planner.accepted.plan == original.plan)

    planner.addDraft.name = "Extra flashcards"
    planner.addDraft.minutesText = "20"
    planner.addDraft.earliest = 0
    planner.addDraft.deadline = 0
    planner.addDraft.priority = 1
    planner.preview()

    let second = try #require(planner.pending)
    #expect(!planner.approve(first.id))
    #expect(planner.approve(second.id))
    #expect(!planner.approve(second.id))
    #expect(planner.accepted.revision == 1)
    #expect(planner.accepted.tasks.count == 4)
    #expect(planner.accepted.displayName(for: addedTask.id) == "Extra flashcards")
    #expect(planner.accepted.commitments == original.commitments)
    assertConservationAndNoOrphans(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  // Case 2: Rename-only preserves stable ID and exact prior allocations (including non-greedy witness);
  // scheduling edits replan properly.
  @Test func renamePreservesNonGreedyWitnessAndScheduleEditReplans() throws {
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 40)]
    let atomic = LensCore.Task(id: "atomic", minutes: 60, earliest: 0, deadline: 1,
                               priority: 1, splittable: false)
    let flex = LensCore.Task(id: "flex", minutes: 40, earliest: 0, deadline: 1, priority: 2)
    let later = LensCore.Task(id: "flex", minutes: 40, earliest: 1, deadline: 1, priority: 2)
    let witness = try plan(days: days, tasks: [atomic, later])
    let planner = try StudyPlanner(accepted: .init(
      revision: 0, days: days, tasks: [atomic, flex], commitments: [], plan: witness, conflicts: []))

    #expect(planner.selectTask("flex"))
    planner.taskDraft.name = "Flexible drill"
    planner.preview()
    let renamePending = try #require(planner.pending)
    #expect(renamePending.proposed == witness)
    #expect(planner.approve(renamePending.id))
    #expect(planner.accepted.revision == 1)
    #expect(planner.accepted.plan == witness)
    #expect(planner.accepted.displayName(for: "flex") == "Flexible drill")
    #expect(planner.accepted.tasks.contains { $0.id == "flex" })

    // Now edit scheduling attributes (earliest/deadline/priority/splittable) separately.
    #expect(planner.selectTask("atomic"))
    planner.taskDraft.priority = 3
    planner.taskDraft.earliest = 1
    planner.taskDraft.deadline = 1
    planner.preview()
    let schedPending = try #require(planner.pending)
    #expect(schedPending.proposed.unplaced.first { $0.task == "atomic" }?.minutes == 60)
    #expect(planner.approve(schedPending.id))
    assertConservationAndNoOrphans(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  // Case 3: Remove task containing allocated and unplaced work; explicit cancellation, no completion.
  @Test func removeTaskWithAllocatedAndUnplacedWork() throws {
    let planner = try StudyPlanner.sample()
    planner.selectDay(0)
    planner.draft.capacity = 75
    planner.preview()
    let capPending = try #require(planner.pending)
    #expect(planner.approve(capPending.id))
    let originalCommitments = planner.accepted.commitments

    planner.editMode = .removeTask
    planner.removeTaskID = "Biology chapter"
    planner.preview()

    let removePending = try #require(planner.pending)
    guard case let .taskChange(change) = removePending.kind,
          case let .remove(removed, name, allocated, unplaced) = change.operation else {
      Issue.record("Expected remove task preview")
      return
    }
    #expect(removed.id == "Biology chapter")
    #expect(name == "Biology chapter")
    #expect(allocated == 15)
    #expect(unplaced == 25)
    #expect(removePending.reasons.contains { $0.localizedCaseInsensitiveContains("cancels") })
    #expect(removePending.commitments == originalCommitments.sorted { ($0.day, $0.id) < ($1.day, $1.id) })

    planner.reject(removePending.id)
    #expect(planner.pending == nil)
    #expect(planner.accepted.revision == 1)
    #expect(planner.accepted.tasks.contains { $0.id == "Biology chapter" })

    planner.preview()
    let confirmPending = try #require(planner.pending)
    #expect(planner.approve(confirmPending.id))
    #expect(planner.accepted.revision == 2)
    #expect(!planner.accepted.tasks.contains { $0.id == "Biology chapter" })
    #expect(planner.accepted.commitments == originalCommitments)
    assertConservationAndNoOrphans(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  // Case 4: Remove final flexible task, approve empty list, change availability, and add new task.
  @Test func removeAllTasksApproveEmptyListChangeAvailabilityAndAddNewTask() throws {
    let planner = try StudyPlanner.sample()
    for taskID in ["Biology chapter", "Timed section", "Physics drills"] {
      planner.editMode = .removeTask
      planner.removeTaskID = taskID
      planner.preview()
      let pending = try #require(planner.pending)
      #expect(planner.approve(pending.id))
    }

    #expect(planner.accepted.tasks.isEmpty)
    #expect(planner.accepted.plan.allocations.isEmpty)
    #expect(planner.accepted.plan.unplaced.isEmpty)
    #expect(planner.taskDraft.taskID.isEmpty)
    #expect(planner.removeTaskID.isEmpty)
    assertConservationAndNoOrphans(tasks: planner.accepted.tasks, plan: planner.accepted.plan)

    // Availability change on empty task list.
    planner.selectDay(0)
    planner.draft.capacity = 90
    planner.preview()
    let dayPending = try #require(planner.pending)
    #expect(planner.approve(dayPending.id))
    #expect(planner.accepted.days[0].capacity == 90)
    #expect(planner.accepted.tasks.isEmpty)

    // Add a new task after empty state; must receive a fresh non-reused ID.
    planner.editMode = .addTask
    planner.addDraft.name = "Organic review"
    planner.addDraft.minutesText = "30"
    planner.addDraft.earliest = 0
    planner.addDraft.deadline = 0
    planner.addDraft.priority = 2
    planner.preview()
    let addPending = try #require(planner.pending)
    #expect(planner.approve(addPending.id))
    #expect(planner.accepted.tasks.count == 1)
    let added = try #require(planner.accepted.tasks.first)
    #expect(!["Biology chapter", "Timed section", "Physics drills"].contains(added.id))
    #expect(planner.accepted.plan.allocations.first { $0.task == added.id }?.minutes == 30)
    assertConservationAndNoOrphans(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  // Case 5: Validation, identity collisions, and numerical 040 / unchanged no-op suppression.
  @Test func validationIdentityCollisionsAndNoOpSuppression() throws {
    let commitment = StudyCommitment(id: "task-1", day: 0, minutes: 20, kind: .review)
    let existing = LensCore.Task(id: "task-2", minutes: 30, earliest: 0, deadline: 0, priority: 1)
    let days = [Day(index: 0, capacity: 100, reserved: 20), Day(index: 1, capacity: 60)]
    let initial = try plan(days: days, tasks: [existing])
    let planner = try StudyPlanner(accepted: .init(
      revision: 0, days: days, tasks: [existing], commitments: [commitment], plan: initial, conflicts: []))

    // Numerical 040 / 030 no-op suppression.
    #expect(planner.selectTask("task-2"))
    planner.taskDraft.minutesText = "030"
    #expect(!planner.canSubmitEstimateInput)
    #expect(!planner.hasChange)
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage == nil && planner.accepted.revision == 0)

    // Invalid names, estimates, windows, priorities, unknown IDs.
    planner.editMode = .addTask
    planner.addDraft.name = "   "
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil)

    planner.addDraft.name = "task-2" // duplicate display name
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil)

    planner.addDraft.name = "Fresh task"
    for badMinutes in ["0", "-5", "1441", "abc", "12.5", ""] {
      planner.addDraft.minutesText = badMinutes
      planner.preview()
      #expect(planner.pending == nil && planner.errorMessage != nil)
    }

    planner.addDraft.minutesText = "25"
    planner.addDraft.earliest = 1
    planner.addDraft.deadline = 0
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil)

    planner.addDraft.earliest = -1
    planner.addDraft.deadline = 1
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil)

    planner.addDraft.earliest = 0
    planner.addDraft.deadline = 1
    planner.addDraft.priority = 4
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil)

    planner.addDraft.priority = 2
    planner.preview()
    let validAdd = try #require(planner.pending)
    #expect(planner.approve(validAdd.id))
    let added = try #require(planner.accepted.tasks.last)
    // Must skip "task-1" (commitment) and "task-2" (existing task).
    #expect(added.id == "task-3")

    // Remove and ensure deleted ID is never reused.
    planner.editMode = .removeTask
    planner.removeTaskID = "task-3"
    planner.preview()
    let remPending = try #require(planner.pending)
    #expect(planner.approve(remPending.id))

    planner.editMode = .addTask
    planner.addDraft.name = "Another task"
    planner.addDraft.minutesText = "15"
    planner.preview()
    let secondAdd = try #require(planner.pending)
    #expect(planner.approve(secondAdd.id))
    #expect(planner.accepted.tasks.last?.id != "task-3")

    // Unknown ID on remove.
    planner.editMode = .removeTask
    planner.removeTaskID = "nonexistent"
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil)
  }

  // Case 6, 7, 8: Mode switch draft reset, conflicts preservation, atomic tasks, and AppState lifetime.
  @Test func modeSwitchDraftIsolationConflictsAtomicAndAppStateLifetime() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = folder.appendingPathComponent("sample.pdf")
    let samples = SyntheticPDFs(notebook: sample, workbook: sample)
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
    let planner = try #require(app.planner)

    // Unapproved draft in availability does not reappear after switching away and back.
    planner.selectDay(0)
    planner.draft.capacity = 40
    planner.draft.rest = true
    planner.editMode = .addTask
    planner.editMode = .availability
    #expect(planner.draft.capacity == 100)
    #expect(!planner.draft.rest)

    // Create protected-work conflict, then add an atomic task that cannot split across days.
    planner.draft.capacity = 40
    planner.draft.rest = true
    planner.preview()
    let restPending = try #require(planner.pending)
    #expect(await app.approvePlanner(restPending.id))
    let expectedConflicts = planner.accepted.conflicts
    #expect(expectedConflicts.count == 2)

    planner.editMode = .addTask
    planner.addDraft.name = "Atomic block"
    planner.addDraft.minutesText = "70"
    planner.addDraft.earliest = 1
    planner.addDraft.deadline = 2
    planner.addDraft.priority = 3
    planner.addDraft.splittable = false
    planner.preview()
    let atomicPending = try #require(planner.pending)
    #expect(await app.approvePlanner(atomicPending.id))
    let atomicTask = try #require(planner.accepted.tasks.last)
    #expect(!planner.accepted.plan.allocations.contains { $0.task == atomicTask.id })
    #expect(planner.accepted.plan.unplaced.first { $0.task == atomicTask.id }?.minutes == 70)
    #expect(planner.accepted.conflicts == expectedConflicts)
    assertConservationAndNoOrphans(tasks: planner.accepted.tasks, plan: planner.accepted.plan)

    // Navigation lifetime & synthetic isolation.
    for screen in app.screens { app.screen = screen }
    app.screen = .planner
    #expect(app.planner === planner)
    #expect(app.planner?.accepted.tasks.contains { $0.id == atomicTask.id } == true)
  }

  @Test func pendingAddEditRemoveInvalidationAndStaleApprovalRefusal() throws {
    let planner = try StudyPlanner.sample()
    let baseline = planner.accepted

    // 1. Pending add invalidated by input change and mode switch.
    planner.editMode = .addTask
    planner.addDraft.name = "Biochem drill"
    planner.addDraft.minutesText = "20"
    planner.addDraft.earliest = 1
    planner.addDraft.deadline = 2
    planner.preview()
    let addByInput = try #require(planner.pending)
    planner.addDraft.minutesText = "25"
    #expect(planner.pending == nil)
    #expect(!planner.approve(addByInput.id))

    planner.preview()
    let addByMode = try #require(planner.pending)
    planner.editMode = .availability
    #expect(planner.pending == nil)
    #expect(!planner.approve(addByMode.id))

    // 2. Pending edit invalidated by input change and mode switch.
    #expect(planner.selectTask("Biology chapter"))
    planner.taskDraft.name = "Bio review"
    planner.taskDraft.priority = 2
    planner.preview()
    let editByInput = try #require(planner.pending)
    planner.taskDraft.deadline = 1
    #expect(planner.pending == nil)
    #expect(!planner.approve(editByInput.id))

    planner.preview()
    let editByMode = try #require(planner.pending)
    planner.editMode = .removeTask
    #expect(planner.pending == nil)
    #expect(!planner.approve(editByMode.id))

    // 3. Pending remove invalidated by selection change and mode switch.
    planner.removeTaskID = "Biology chapter"
    planner.preview()
    let removeByInput = try #require(planner.pending)
    planner.removeTaskID = "Physics drills"
    #expect(planner.pending == nil)
    #expect(!planner.approve(removeByInput.id))

    planner.preview()
    let removeByMode = try #require(planner.pending)
    planner.editMode = .addTask
    #expect(planner.pending == nil)
    #expect(!planner.approve(removeByMode.id))

    #expect(planner.accepted.revision == 0)
    #expect(planner.accepted.tasks.map(\.id) == baseline.tasks.map(\.id))
    #expect(planner.accepted.tasks.map(\.minutes) == baseline.tasks.map(\.minutes))
    #expect(planner.accepted.taskNames == baseline.taskNames)
    #expect(planner.accepted.plan == baseline.plan)
  }

  @Test func taskChangesAndAvailabilityInteractionsInBothOrders() throws {
    // Add task + availability change in both orders.
    let addFirst = try StudyPlanner.sample()
    addFirst.editMode = .addTask
    addFirst.addDraft.name = "CARS passage"
    addFirst.addDraft.minutesText = "20"
    addFirst.addDraft.earliest = 0
    addFirst.addDraft.deadline = 0
    addFirst.addDraft.priority = 1
    addFirst.preview()
    let addPending1 = try #require(addFirst.pending)
    #expect(addFirst.approve(addPending1.id))

    addFirst.selectDay(0)
    addFirst.draft.capacity = 75
    addFirst.preview()
    let capPending1 = try #require(addFirst.pending)
    #expect(addFirst.approve(capPending1.id))

    let availFirst = try StudyPlanner.sample()
    availFirst.selectDay(0)
    availFirst.draft.capacity = 75
    availFirst.preview()
    let capPending2 = try #require(availFirst.pending)
    #expect(availFirst.approve(capPending2.id))

    availFirst.editMode = .addTask
    availFirst.addDraft.name = "CARS passage"
    availFirst.addDraft.minutesText = "20"
    availFirst.addDraft.earliest = 0
    availFirst.addDraft.deadline = 0
    availFirst.addDraft.priority = 1
    availFirst.preview()
    let addPending2 = try #require(availFirst.pending)
    #expect(availFirst.approve(addPending2.id))

    #expect(addFirst.accepted.plan == availFirst.accepted.plan)
    #expect(addFirst.accepted.tasks.map(\.id) == availFirst.accepted.tasks.map(\.id))
    #expect(addFirst.accepted.tasks.map(\.minutes) == availFirst.accepted.tasks.map(\.minutes))
    #expect(addFirst.accepted.taskNames == availFirst.accepted.taskNames)
    #expect(addFirst.accepted.commitments == availFirst.accepted.commitments)
    assertConservationAndNoOrphans(tasks: addFirst.accepted.tasks, plan: addFirst.accepted.plan)

    // Remove task + availability change in both orders.
    let removeFirst = try StudyPlanner.sample()
    removeFirst.editMode = .removeTask
    removeFirst.removeTaskID = "Biology chapter"
    removeFirst.preview()
    let rem1 = try #require(removeFirst.pending)
    #expect(removeFirst.approve(rem1.id))

    removeFirst.selectDay(0)
    removeFirst.draft.capacity = 75
    removeFirst.preview()
    let remCap1 = try #require(removeFirst.pending)
    #expect(removeFirst.approve(remCap1.id))

    let capThenRemove = try StudyPlanner.sample()
    capThenRemove.selectDay(0)
    capThenRemove.draft.capacity = 75
    capThenRemove.preview()
    let remCap2 = try #require(capThenRemove.pending)
    #expect(capThenRemove.approve(remCap2.id))

    capThenRemove.editMode = .removeTask
    capThenRemove.removeTaskID = "Biology chapter"
    capThenRemove.preview()
    let rem2 = try #require(capThenRemove.pending)
    #expect(capThenRemove.approve(rem2.id))

    #expect(removeFirst.accepted.plan == capThenRemove.accepted.plan)
    #expect(removeFirst.accepted.tasks.map(\.id) == capThenRemove.accepted.tasks.map(\.id))
    #expect(removeFirst.accepted.commitments == capThenRemove.accepted.commitments)
    assertConservationAndNoOrphans(tasks: removeFirst.accepted.tasks, plan: removeFirst.accepted.plan)
  }
}
