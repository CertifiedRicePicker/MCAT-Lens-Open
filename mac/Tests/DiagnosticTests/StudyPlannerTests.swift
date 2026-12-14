import Foundation
import LensCore
import StudyStore
import Testing

@testable import MCATLens

@MainActor struct StudyPlannerTests {
  @Test func reductionRejectApproveAndRecoverUnplacedWork() throws {
    let planner = try StudyPlanner.sample()
    let original = planner.accepted
    #expect(original.days[0].capacity == 100)
    #expect(original.days[0].reserved == 60)
    #expect(original.commitments.reduce(0) { $0 + $1.minutes } == 60)
    #expect(Set(original.commitments.map(\.id)).count == 5)
    #expect(original.plan.allocations.first?.minutes == 40)
    planner.draft.capacity = 75
    planner.preview()
    let first = try #require(planner.pending)
    #expect(first.original == original.plan)
    #expect(first.commitments == original.commitments.sorted { $0.id < $1.id })
    let placed = try #require(first.proposed.allocations.first)
    #expect(placed.day == 0 && placed.task == "Biology chapter" && placed.minutes == 15)
    let remainder = try #require(first.proposed.unplaced.first)
    #expect(remainder.task == placed.task && remainder.minutes == 25)
    #expect(planner.accepted.plan == original.plan && planner.accepted.days[0].capacity == 100)
    planner.reject(first.id)
    #expect(planner.pending == nil && planner.draft.capacity == 100)
    #expect(planner.accepted.revision == 0 && planner.accepted.plan == original.plan)
    #expect(planner.accepted.days[0].capacity == 100 && !planner.accepted.days[0].rest)

    planner.draft.capacity = 75
    planner.preview()
    let second = try #require(planner.pending)
    #expect(!planner.approve(first.id))
    #expect(planner.approve(second.id))
    #expect(!planner.approve(second.id))
    #expect(planner.accepted.revision == 1 && planner.accepted.days[0].capacity == 75)
    #expect(planner.accepted.plan == first.proposed)
    #expect(planner.accepted.commitments == original.commitments)
    #expect(planner.accepted.days[0].reserved == 60 && !planner.hasChange)

    planner.draft.capacity = 100
    planner.preview()
    let third = try #require(planner.pending)
    #expect(third.original == second.proposed)
    #expect(third.proposed == original.plan)
    #expect(!planner.approve(second.id))
    #expect(planner.approve(third.id))
    #expect(planner.accepted.revision == 2 && planner.accepted.plan.unplaced.isEmpty)
    #expect(planner.accepted.days[0].capacity == 100)
  }

  @Test func editsInvalidateEvenWhenReturningToIdenticalInputs() throws {
    let planner = try StudyPlanner.sample()
    planner.draft.capacity = 75
    planner.preview()
    let old = try #require(planner.pending)
    planner.draft.rest = true
    #expect(planner.pending == nil)
    planner.draft.rest = false
    planner.preview()
    let current = try #require(planner.pending)
    #expect(!planner.approve(old.id))
    planner.reject(old.id)
    #expect(planner.pending?.id == current.id)
    planner.draft.capacity = 80
    #expect(!planner.approve(current.id))
    planner.preview()
    planner.selectDay(1)
    #expect(planner.pending == nil && planner.draft.capacity == 60)
    #expect(planner.accepted.revision == 0)
  }

  @Test func unchangedAvailabilityPreservesLegalNonGreedyPlacement() throws {
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 40)]
    let atomic = LensCore.Task(id: "atomic", minutes: 60, earliest: 0, deadline: 1,
                              priority: 1, splittable: false)
    let flex = LensCore.Task(id: "flex", minutes: 40, earliest: 0, deadline: 1, priority: 2)
    // Construct the legal witness via the public allocator with day 0 left for the block.
    let later = LensCore.Task(id: "flex", minutes: 40, earliest: 1, deadline: 1, priority: 2)
    let witness = try plan(days: days, tasks: [atomic, later])
    let planner = try StudyPlanner(accepted: .init(
      revision: 0, days: days, tasks: [atomic, flex], commitments: [], plan: witness, conflicts: []))
    #expect(witness.allocations.first { $0.task == "atomic" }?.day == 0)
    #expect(witness.allocations.first { $0.task == "flex" }?.day == 1)
    #expect(witness.unplaced.isEmpty)
    planner.draft.capacity = 55
    planner.draft.capacity = 60
    planner.preview()
    #expect(!planner.hasChange && planner.pending == nil)
    #expect(planner.accepted.plan == witness && planner.accepted.revision == 0)
    planner.draft.capacity = 65
    planner.preview()
    #expect(planner.pending?.original == witness)
  }

  @Test func restAndExcessSurviveALaterChangeAndAtomicWorkStaysWhole() throws {
    let planner = try StudyPlanner.sample()
    let fixed = planner.accepted.commitments
    planner.draft.rest = true
    planner.preview()
    let rest = try #require(planner.pending)
    #expect(rest.proposed.allocations.allSatisfy { $0.day != 0 })
    #expect(rest.conflicts == [.protectedWorkOnRestDay(day: 0, minutes: 60)])
    planner.reject(rest.id)
    #expect(!planner.draft.rest && !planner.accepted.days[0].rest)
    planner.draft.rest = true
    planner.draft.capacity = 40
    planner.preview()
    let first = try #require(planner.pending)
    #expect(planner.approve(first.id))
    #expect(planner.accepted.days[0].rest && planner.accepted.days[0].capacity == 40)
    planner.preview()
    #expect(planner.pending == nil)
    planner.selectDay(1)
    planner.draft.capacity = 55
    planner.preview()
    let later = try #require(planner.pending)
    #expect(later.conflicts == [
      .protectedWorkOnRestDay(day: 0, minutes: 60),
      .protectedWorkOverCapacity(day: 0, excessMinutes: 20),
    ])
    #expect(!later.proposed.allocations.contains { $0.task == "Timed section" })
    #expect(later.proposed.unplaced.first { $0.task == "Timed section" }?.minutes == 60)
    #expect(later.proposed.unplaced.first { $0.task == "Biology chapter" }?.minutes == 40)
    #expect(planner.approve(later.id))
    #expect(planner.accepted.conflicts == later.conflicts)
    #expect(planner.accepted.commitments == fixed)
    planner.selectDay(0)
    #expect(planner.draft.rest && planner.draft.capacity == 40)
  }

  @Test func workspaceOwnsOnePlannerOnlyForSyntheticNavigation() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = folder.appendingPathComponent("sample.pdf")
    let samples = SyntheticPDFs(notebook: sample, workbook: sample)
    let app = try AppState(folder: folder, samples: samples, diagnostics: DiagnosticHistory())
    #expect(app.screens.contains(.planner))
    app.screen = .planner
    let planner = try #require(app.planner)
    planner.draft.capacity = 75
    planner.preview()
    let pending = try #require(planner.pending)
    #expect(!planner.approve(pending.id))
    #expect(await app.approvePlanner(pending.id))
    for screen in app.screens { app.screen = screen }
    app.screen = .planner
    #expect(app.planner === planner)
    #expect(app.planner?.accepted.days[0].capacity == 75)
    #expect(app.planner?.accepted.plan == pending.proposed)

    let pilot = try AppState(store: app.io.store, samples: samples,
                             diagnostics: DiagnosticHistory(), pilotFolder: folder)
    let noSamples = try AppState(store: app.io.store, samples: nil, diagnostics: DiagnosticHistory())
    for other in [pilot, noSamples] {
      #expect(other.planner == nil)
      #expect(other.screens == [.today, .reader, .history, .backups])
    }
  }
}
