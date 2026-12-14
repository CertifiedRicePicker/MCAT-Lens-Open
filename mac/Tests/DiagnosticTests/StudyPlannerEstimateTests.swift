import Foundation
import LensCore
import StudyStore
import Testing

@testable import MCATLens

@MainActor struct StudyPlannerEstimateTests {
  private func assertConservation(tasks: [LensCore.Task], plan: Plan) {
    for task in tasks {
      let allocated = plan.allocations.filter { $0.task == task.id }.reduce(0) { $0 + $1.minutes }
      let unplaced = plan.unplaced.first { $0.task == task.id }?.minutes ?? 0
      #expect(allocated + unplaced == task.minutes)
    }
  }

  @Test func increaseEstimateRejectAndApprove() throws {
    let planner = try StudyPlanner.sample()
    let original = planner.accepted
    #expect(planner.selectTask("Biology chapter"))
    planner.taskDraft.minutesText = "60"
    planner.preview()

    let pending = try #require(planner.pending)
    guard case let .estimate(estimate) = pending.kind else {
      Issue.record("Expected estimate preview")
      return
    }
    #expect(estimate.taskID == "Biology chapter")
    #expect(estimate.originalMinutes == 40)
    #expect(estimate.proposedMinutes == 60)
    #expect(pending.original == original.plan)
    #expect(pending.proposed.allocations.first { $0.task == "Biology chapter" }?.minutes == 40)
    #expect(pending.proposed.unplaced.first { $0.task == "Biology chapter" }?.minutes == 20)
    #expect(pending.commitments == original.commitments.sorted { ($0.day, $0.id) < ($1.day, $1.id) })
    #expect(planner.accepted.revision == 0)
    #expect(planner.accepted.tasks.first { $0.id == "Biology chapter" }?.minutes == 40)
    #expect(planner.accepted.plan == original.plan)

    planner.reject(pending.id)
    #expect(planner.pending == nil)
    #expect(planner.taskDraft.minutesText == "40")
    #expect(planner.accepted.revision == 0)
    #expect(planner.accepted.tasks.first { $0.id == "Biology chapter" }?.minutes == 40)
    #expect(planner.accepted.plan == original.plan)

    planner.taskDraft.minutesText = "60"
    planner.preview()
    let recreated = try #require(planner.pending)
    #expect(!planner.approve(pending.id))
    #expect(planner.approve(recreated.id))
    #expect(!planner.approve(recreated.id))
    #expect(planner.accepted.revision == 1)
    #expect(planner.accepted.tasks.first { $0.id == "Biology chapter" }?.minutes == 60)
    #expect(planner.accepted.plan == recreated.proposed)
    #expect(planner.accepted.commitments == original.commitments)
    assertConservation(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  @Test func decreaseEstimateRejectAndApprove() throws {
    let planner = try StudyPlanner.sample()
    let original = planner.accepted
    #expect(planner.selectTask("Biology chapter"))
    planner.taskDraft.minutesText = "25"
    planner.preview()

    let first = try #require(planner.pending)
    #expect(first.proposed.allocations.first { $0.task == "Biology chapter" }?.minutes == 25)
    #expect(!first.proposed.unplaced.contains { $0.task == "Biology chapter" })
    #expect(first.commitments == original.commitments.sorted { ($0.day, $0.id) < ($1.day, $1.id) })

    planner.reject(first.id)
    #expect(planner.pending == nil)
    #expect(planner.taskDraft.minutesText == "40")
    #expect(planner.accepted.revision == 0)

    planner.taskDraft.minutesText = "25"
    planner.preview()
    let second = try #require(planner.pending)
    #expect(planner.approve(second.id))
    #expect(planner.accepted.revision == 1)
    #expect(planner.accepted.tasks.first { $0.id == "Biology chapter" }?.minutes == 25)
    #expect(planner.accepted.plan.allocations.first { $0.task == "Biology chapter" }?.minutes == 25)
    #expect(!planner.accepted.plan.unplaced.contains { $0.task == "Biology chapter" })
    #expect(planner.accepted.commitments == original.commitments)
    assertConservation(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  @Test func interactionWithAvailabilityChangesInBothOrders() throws {
    // Order 1: estimate 60 -> approve, then Day 0 capacity 75 -> approve.
    let firstOrder = try StudyPlanner.sample()
    #expect(firstOrder.selectTask("Biology chapter"))
    firstOrder.taskDraft.minutesText = "60"
    firstOrder.preview()
    let est1 = try #require(firstOrder.pending)
    #expect(firstOrder.approve(est1.id))

    firstOrder.selectDay(0)
    firstOrder.draft.capacity = 75
    firstOrder.preview()
    let day1 = try #require(firstOrder.pending)
    #expect(firstOrder.approve(day1.id))

    #expect(firstOrder.accepted.days[0].reserved == 60)
    #expect(firstOrder.accepted.plan.allocations.first { $0.task == "Biology chapter" }?.minutes == 15)
    #expect(firstOrder.accepted.plan.unplaced.first { $0.task == "Biology chapter" }?.minutes == 45)
    assertConservation(tasks: firstOrder.accepted.tasks, plan: firstOrder.accepted.plan)

    // Order 2: Day 0 capacity 75 -> approve, then estimate 60 -> approve.
    let secondOrder = try StudyPlanner.sample()
    secondOrder.selectDay(0)
    secondOrder.draft.capacity = 75
    secondOrder.preview()
    let day2 = try #require(secondOrder.pending)
    #expect(secondOrder.approve(day2.id))

    #expect(secondOrder.selectTask("Biology chapter"))
    secondOrder.taskDraft.minutesText = "60"
    secondOrder.preview()
    let est2 = try #require(secondOrder.pending)
    #expect(secondOrder.approve(est2.id))

    #expect(secondOrder.accepted.days[0].reserved == 60)
    #expect(secondOrder.accepted.plan.allocations.first { $0.task == "Biology chapter" }?.minutes == 15)
    #expect(secondOrder.accepted.plan.unplaced.first { $0.task == "Biology chapter" }?.minutes == 45)
    #expect(secondOrder.accepted.plan == firstOrder.accepted.plan)
    assertConservation(tasks: secondOrder.accepted.tasks, plan: secondOrder.accepted.plan)
  }

  @Test func atomicWorkCannotSplitAcrossDaysWhenEstimateExceedsEachDay() throws {
    let planner = try StudyPlanner.sample()
    #expect(planner.selectTask("Timed section"))
    planner.taskDraft.minutesText = "65"
    planner.preview()

    let pending = try #require(planner.pending)
    #expect(!pending.proposed.allocations.contains { $0.task == "Timed section" })
    #expect(pending.proposed.unplaced.first { $0.task == "Timed section" }?.minutes == 65)
    #expect(planner.approve(pending.id))
    assertConservation(tasks: planner.accepted.tasks, plan: planner.accepted.plan)
  }

  @Test func noopAndInvalidEstimateInputsAreRefused() throws {
    let planner = try StudyPlanner.sample()
    #expect(planner.selectTask("Biology chapter"))
    planner.taskDraft.minutesText = " 40 "
    planner.preview()
    #expect(!planner.hasChange)
    #expect(planner.pending == nil && planner.errorMessage == nil && planner.accepted.revision == 0)

    for invalid in ["0", "-10", "1441", "abc", "", "40.5"] {
      planner.taskDraft.minutesText = invalid
      planner.preview()
      #expect(planner.pending == nil)
      #expect(planner.errorMessage != nil)
      #expect(planner.accepted.revision == 0)
    }

    #expect(!planner.selectTask("Nonexistent task"))
    #expect(planner.errorMessage != nil && planner.accepted.revision == 0)
    planner.taskDraft.taskID = "Nonexistent task"
    planner.taskDraft.minutesText = "30"
    planner.preview()
    #expect(planner.pending == nil && planner.errorMessage != nil && planner.accepted.revision == 0)

    // Non-greedy witness is not rearranged by a no-op estimate edit.
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 40)]
    let atomic = LensCore.Task(id: "atomic", minutes: 60, earliest: 0, deadline: 1,
                               priority: 1, splittable: false)
    let flex = LensCore.Task(id: "flex", minutes: 40, earliest: 0, deadline: 1, priority: 2)
    let later = LensCore.Task(id: "flex", minutes: 40, earliest: 1, deadline: 1, priority: 2)
    let witness = try plan(days: days, tasks: [atomic, later])
    let nonGreedy = try StudyPlanner(accepted: .init(
      revision: 0, days: days, tasks: [atomic, flex], commitments: [], plan: witness, conflicts: []))
    #expect(nonGreedy.selectTask("atomic"))
    nonGreedy.taskDraft.minutesText = "55"
    nonGreedy.taskDraft.minutesText = "60"
    nonGreedy.preview()
    #expect(!nonGreedy.hasChange && nonGreedy.pending == nil)
    #expect(nonGreedy.accepted.plan == witness && nonGreedy.accepted.revision == 0)
  }

  @Test func decisionSafeguardsModeSwitchConflictsAndNavigation() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = folder.appendingPathComponent("sample.pdf")
    let samples = SyntheticPDFs(notebook: sample, workbook: sample)
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
    let planner = try #require(app.planner)

    // Create a protected-work conflict via availability edit, then verify it survives estimate edits.
    planner.selectDay(0)
    planner.draft.rest = true
    planner.draft.capacity = 40
    planner.preview()
    let restPending = try #require(planner.pending)
    #expect(await app.approvePlanner(restPending.id))
    let expectedConflicts: [StudyDayPreview.Conflict] = [
      .protectedWorkOnRestDay(day: 0, minutes: 60),
      .protectedWorkOverCapacity(day: 0, excessMinutes: 20),
    ]
    #expect(planner.accepted.conflicts == expectedConflicts)

    // Switching modes invalidates obsolete preview and prevents stale approval.
    #expect(planner.selectTask("Biology chapter"))
    planner.taskDraft.minutesText = "50"
    planner.preview()
    let estPending = try #require(planner.pending)
    planner.editMode = .availability
    #expect(planner.pending == nil)
    #expect(!(await app.approvePlanner(estPending.id)))

    // Editing inputs invalidates obsolete preview.
    #expect(planner.selectTask("Biology chapter"))
    planner.taskDraft.minutesText = "50"
    planner.preview()
    let stalePending = try #require(planner.pending)
    planner.taskDraft.minutesText = "55"
    #expect(planner.pending == nil)
    #expect(!(await app.approvePlanner(stalePending.id)))

    planner.preview()
    let validPending = try #require(planner.pending)
    #expect(await app.approvePlanner(validPending.id))
    #expect(planner.accepted.conflicts == expectedConflicts)
    #expect(planner.accepted.tasks.first { $0.id == "Biology chapter" }?.minutes == 55)

    for screen in app.screens { app.screen = screen }
    app.screen = .planner
    #expect(app.planner === planner)
    #expect(app.planner?.accepted.tasks.first { $0.id == "Biology chapter" }?.minutes == 55)
    #expect(app.planner?.accepted.conflicts == expectedConflicts)
  }
}
