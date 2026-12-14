import LensCore
import StudyStore
import SwiftUI

struct PlannerPane: View {
  @Bindable var planner: StudyPlanner
  let approve: (UUID) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Sample planner").font(.largeTitle.bold())
        Text("Synthetic days and tasks only. Approved changes are saved locally and never enter study records.")
          .foregroundStyle(.secondary)
        if planner.accepted.calendarDates == nil { dateSetup }
        if let head = planner.head, head.snapshot == nil {
          GroupBox("Sample availability") { dailyWorkload(planner.accepted) }
        } else {
          availability
        }
        if let error = planner.errorMessage { Text(error).foregroundStyle(.red) }
        allocations
        conflicts(planner.accepted.conflicts, title: "Accepted plan")
        if let pending = planner.pending, let review = planner.review(pending.id) {
          let proposed = review.snapshot
          pendingSummary(pending)
          GroupBox("Proposed daily workload") {
            dailyWorkload(proposed, showingDateAssignment: isDatePreview)
          }
          conflicts(pending.conflicts, title: "Proposed plan", snapshot: proposed)
          Text("Preview · \(dayWindow(pending.inputWindow.lowerBound, pending.inputWindow.upperBound, snapshot: proposed)) · Policy v\(pending.policyVersion)")
            .font(.headline)
          Text((pending.reasons + pending.limitations).joined(separator: "\n"))
            .font(.callout).fixedSize(horizontal: false, vertical: true)
          HStack {
            Button("Reject") { planner.reject(pending.id) }
            Button(approvalButtonTitle(for: pending)) { approve(pending.id) }
              .buttonStyle(.borderedProminent)
          }
        }
      }
      .padding(24).frame(maxWidth: 840, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var dateSetup: some View {
    GroupBox("Seven-day plan") {
      VStack(alignment: .leading, spacing: 8) {
        DatePicker("Starting date", selection: $planner.startDateSelection,
                   in: PlannerDate.pickerStartRange, displayedComponents: .date)
          .environment(\.calendar, PlannerDate.calendar)
          .environment(\.timeZone, PlannerDate.calendar.timeZone)
        Text("The selected date becomes the first day of this plan. Any added days start with zero availability.")
          .font(.caption).foregroundStyle(.secondary)
        Button("Preview date assignment") { planner.previewDates() }
          .disabled(planner.pending != nil)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var isDatePreview: Bool {
    if case .dateWindow = planner.pending?.kind { return true }
    return false
  }

  private func dayLabel(_ index: Int, snapshot: PlannerSnapshot? = nil) -> String {
    (snapshot ?? planner.accepted).date(for: index)?.description ?? "Day \(index)"
  }

  private func dayWindow(_ earliest: Int, _ due: Int, snapshot: PlannerSnapshot? = nil) -> String {
    earliest == due ? dayLabel(earliest, snapshot: snapshot)
      : "\(dayLabel(earliest, snapshot: snapshot)) – \(dayLabel(due, snapshot: snapshot))"
  }

  private func dailyWorkload(_ snapshot: PlannerSnapshot, showingDateAssignment: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(snapshot.orderedDays, id: \.index) { day in
        let load = StudyPlanner.DailyLoad(day: day, plan: snapshot.plan)
        let assignment = showingDateAssignment && planner.accepted.days.contains { $0.index == day.index }
          ? "Day \(day.index) → " : ""
        Text("\(assignment)\(dayLabel(day.index, snapshot: snapshot)) · \(load.planned) min planned · \(load.remaining) min remaining · \(day.capacity) min available\(day.rest ? " · Full rest" : "")")
        if day.reserved > 0 {
          Text(snapshot.commitments.filter { $0.day == day.index }
            .map { "\($0.id) \($0.minutes) min" }.joined(separator: " · "))
            .font(.callout).foregroundStyle(.secondary)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private var availability: some View {
    GroupBox("Accepted availability · Revision \(planner.accepted.revision)") {
      VStack(alignment: .leading, spacing: 10) {
        dailyWorkload(planner.accepted)
        Divider()
        Picker("Edit mode", selection: $planner.editMode) {
          ForEach(StudyPlanner.EditMode.allCases, id: \.self) { mode in
            Text(mode.rawValue).tag(mode)
          }
        }.pickerStyle(.segmented).fixedSize()
        switch planner.editMode {
        case .availability:
          Picker("Change availability", selection: Binding(
            get: { planner.draft.day }, set: { planner.selectDay($0) })
          ) {
            ForEach(planner.accepted.orderedDays, id: \.index) { day in
              Text(dayLabel(day.index)).tag(day.index)
            }
          }.fixedSize()
          HStack(spacing: 18) {
            Stepper("Total \(planner.draft.capacity) min", value: $planner.draft.capacity,
                    in: 0...1440, step: 5).fixedSize()
            Toggle("Full rest", isOn: $planner.draft.rest)
          }
          Text("Availability edits keep earlier days fixed and replan flexible work from the selected day forward.")
            .font(.caption).foregroundStyle(.secondary)
          if planner.pending == nil {
            Button("Preview change") { planner.preview() }.disabled(!planner.hasChange)
          } else {
            Text("Editing the settings or switching modes will discard this preview.")
              .foregroundStyle(.secondary)
          }
        case .estimate:
          if planner.accepted.tasks.isEmpty {
            Text("No flexible study tasks to edit.").foregroundStyle(.secondary)
          } else {
            Picker("Task", selection: Binding(
              get: { planner.taskDraft.taskID }, set: { _ = planner.selectTask($0) })
            ) {
              ForEach(planner.accepted.tasks, id: \.id) { task in
                Text("\(planner.accepted.displayName(for: task.id)) (\(task.minutes) min)").tag(task.id)
              }
            }.fixedSize()
            taskFieldsEditor(
              name: $planner.taskDraft.name,
              minutesText: $planner.taskDraft.minutesText,
              earliest: $planner.taskDraft.earliest,
              deadline: $planner.taskDraft.deadline,
              priority: $planner.taskDraft.priority,
              splittable: $planner.taskDraft.splittable,
              fallbackMinutes: planner.accepted.tasks.first { $0.id == planner.taskDraft.taskID }?.minutes ?? 1
            )
            Text("Name-only edits keep the current schedule. Scheduling edits replan all flexible work across the full window while keeping day availability, rest settings, and protected commitments unchanged.")
              .font(.caption).foregroundStyle(.secondary)
            if planner.pending == nil {
              Button("Preview task edit") { planner.preview() }
                .disabled(!planner.canSubmitEstimateInput)
            } else {
              Text("Editing the task or switching modes will discard this preview.")
                .foregroundStyle(.secondary)
            }
          }
        case .addTask:
          taskFieldsEditor(
            name: $planner.addDraft.name,
            minutesText: $planner.addDraft.minutesText,
            earliest: $planner.addDraft.earliest,
            deadline: $planner.addDraft.deadline,
            priority: $planner.addDraft.priority,
            splittable: $planner.addDraft.splittable,
            fallbackMinutes: 30
          )
          Text("Adding a task replans all flexible work across the full window while keeping day availability, rest settings, and protected commitments unchanged.")
            .font(.caption).foregroundStyle(.secondary)
          if planner.pending == nil {
            Button("Preview new task") { planner.preview() }
              .disabled(!planner.canSubmitAddTask)
          } else {
            Text("Editing the new task or switching modes will discard this preview.")
              .foregroundStyle(.secondary)
          }
        case .removeTask:
          if planner.accepted.tasks.isEmpty {
            Text("No flexible study tasks to remove.").foregroundStyle(.secondary)
          } else {
            Picker("Task to remove", selection: $planner.removeTaskID) {
              ForEach(planner.accepted.tasks, id: \.id) { task in
                Text("\(planner.accepted.displayName(for: task.id)) (\(task.minutes) min)").tag(task.id)
              }
            }.fixedSize()
            Text("Removing a task cancels its remaining flexible work without recording study completion.")
              .font(.caption).foregroundStyle(.secondary)
            if planner.pending == nil {
              Button("Preview removal") { planner.preview() }
                .disabled(!planner.canSubmitRemoveTask)
            } else {
              Text("Changing the selection or switching modes will discard this preview.")
                .foregroundStyle(.secondary)
            }
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
    }
  }

  @ViewBuilder
  private func taskFieldsEditor(
    name: Binding<String>,
    minutesText: Binding<String>,
    earliest: Binding<Int>,
    deadline: Binding<Int>,
    priority: Binding<Int>,
    splittable: Binding<Bool>,
    fallbackMinutes: Int
  ) -> some View {
    HStack(spacing: 12) {
      Text("Name")
      TextField("Task name", text: name)
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: 260)
    }
    HStack(spacing: 12) {
      TextField("Minutes", text: minutesText)
        .textFieldStyle(.roundedBorder)
        .monospacedDigit()
        .frame(width: 72)
      Stepper(
        "",
        value: Binding(
          get: {
            let raw = Int(minutesText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines))
            return min(1440, max(1, raw ?? fallbackMinutes))
          },
          set: { minutesText.wrappedValue = String($0) }
        ),
        in: StudyPlanner.validEstimateRange,
        step: 5
      ).labelsHidden()
      Text("min (1–1440)").foregroundStyle(.secondary)
    }
    HStack(spacing: 16) {
      Picker("Earliest", selection: earliest) {
        ForEach(planner.accepted.orderedDays, id: \.index) { day in
          Text(dayLabel(day.index)).tag(day.index)
        }
      }.fixedSize()
      Picker("Due", selection: deadline) {
        ForEach(planner.accepted.orderedDays, id: \.index) { day in
          Text(dayLabel(day.index)).tag(day.index)
        }
      }.fixedSize()
      Picker("Priority", selection: priority) {
        ForEach(StudyPlanner.validPriorityRange, id: \.self) { level in
          Text("P\(level)").tag(level)
        }
      }.fixedSize()
    }
    Toggle("Allow splitting across days", isOn: splittable)
  }

  private func approvalButtonTitle(for pending: StudyPlanner.Pending) -> String {
    if case .dateWindow = pending.kind { return "Approve dates" }
    if case let .taskChange(change) = pending.kind, case .remove = change.operation {
      return "Confirm removal"
    }
    return "Approve change"
  }

  private func taskEditComparisonText(original: LensCore.Task, proposed: LensCore.Task) -> String {
    let minutesPart = original.minutes == proposed.minutes
      ? "\(proposed.minutes) min"
      : "\(original.minutes)→\(proposed.minutes) min"
    let splitPart: String? = if original.splittable != proposed.splittable {
      "\(original.splittable ? "flexible" : "one block")→\(proposed.splittable ? "flexible" : "one block")"
    } else if !proposed.splittable {
      "in one block"
    } else {
      nil
    }
    let windowPart = (original.earliest, original.deadline) == (proposed.earliest, proposed.deadline)
      ? dayWindow(proposed.earliest, proposed.deadline)
      : "\(dayWindow(original.earliest, original.deadline)) → \(dayWindow(proposed.earliest, proposed.deadline))"
    let priorityPart = original.priority == proposed.priority
      ? "P\(proposed.priority)"
      : "P\(original.priority)→P\(proposed.priority)"
    return ([minutesPart, splitPart, windowPart, priorityPart].compactMap { $0 }).joined(separator: " · ")
  }

  @ViewBuilder
  private func pendingSummary(_ pending: StudyPlanner.Pending) -> some View {
    switch pending.kind {
    case .availability, .dateWindow:
      EmptyView()
    case .estimate(let estimate):
      let name = planner.accepted.displayName(for: estimate.taskID)
      Text("Estimate change · \(name): \(estimate.originalMinutes) min → \(estimate.proposedMinutes) min")
        .font(.headline)
    case .taskChange(let change):
      switch change.operation {
      case let .edit(original, originalName, proposed, proposedName):
        Text("Task edit · \(originalName)\(originalName == proposedName ? "" : " → \(proposedName)") · \(taskEditComparisonText(original: original, proposed: proposed))")
          .font(.headline)
      case let .add(task, name):
        Text("Add task · \(name) · \(task.minutes) min · \(dayWindow(task.earliest, task.deadline)) · P\(task.priority)\(task.splittable ? "" : " in one block")")
          .font(.headline)
      case let .remove(task, name, allocated, unplaced):
        Text("Remove task · \(name) (\(task.minutes) min: \(allocated) min allocated, \(unplaced) min unplaced cancelled)")
          .font(.headline)
      }
    }
  }

  @ViewBuilder
  private var allocations: some View {
    if planner.accepted.tasks.isEmpty && pendingAddedTask == nil {
      Text("No flexible study tasks in this plan.")
        .foregroundStyle(.secondary)
    } else {
      Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
        GridRow {
          Text("Task")
          Text("Accepted")
          if planner.pending != nil && !isDatePreview { Text("Proposed") }
        }.font(.headline)
        ForEach(planner.accepted.tasks, id: \.id) { task in
          GridRow {
            taskLabelCell(task)
            placement(task.id, in: planner.accepted.plan)
            if let pending = planner.pending, !isDatePreview {
              if case let .taskChange(change) = pending.kind,
                 case let .remove(removed, _, _, _) = change.operation,
                 removed.id == task.id {
                Text("Removed (cancelled)").foregroundStyle(.red)
              } else {
                placement(task.id, in: pending.proposed)
              }
            }
          }
        }
        if let pending = planner.pending, let added = pendingAddedTask {
          GridRow {
            VStack(alignment: .leading) {
              Text("New: \(added.name)").fontWeight(.medium)
              Text("\(added.task.minutes) min\(added.task.splittable ? "" : " in one block") · \(dayWindow(added.task.earliest, added.task.deadline)) · P\(added.task.priority)")
                .font(.caption).foregroundStyle(.secondary)
            }
            Text("—").foregroundStyle(.secondary)
            placement(added.task.id, in: pending.proposed)
          }
        }
      }.monospacedDigit()
    }
  }

  private var pendingAddedTask: (task: LensCore.Task, name: String)? {
    guard let pending = planner.pending,
          case let .taskChange(change) = pending.kind,
          case let .add(task, name) = change.operation else { return nil }
    return (task, name)
  }

  private func taskLabelCell(_ task: LensCore.Task) -> some View {
    let acceptedName = planner.accepted.displayName(for: task.id)
    return VStack(alignment: .leading) {
      if let pending = planner.pending,
         case let .taskChange(change) = pending.kind,
         case let .edit(original, originalName, proposed, proposedName) = change.operation,
         proposed.id == task.id {
        Text(originalName == proposedName ? originalName : "\(originalName) → \(proposedName)")
          .fontWeight(.medium)
        Text(taskEditComparisonText(original: original, proposed: proposed))
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Text(acceptedName).fontWeight(.medium)
        if let pending = planner.pending,
           case let .estimate(estimate) = pending.kind,
           estimate.taskID == task.id {
          Text("\(estimate.originalMinutes) → \(estimate.proposedMinutes) min\(task.splittable ? "" : " in one block") · \(dayWindow(task.earliest, task.deadline)) · P\(task.priority)")
            .font(.caption).foregroundStyle(.secondary)
        } else {
          Text("\(task.minutes) min\(task.splittable ? "" : " in one block") · \(dayWindow(task.earliest, task.deadline)) · P\(task.priority)")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func placement(_ task: String, in plan: Plan) -> some View {
    VStack(alignment: .leading) {
      ForEach(plan.allocations.filter { $0.task == task }, id: \.day) { item in
        Text("\(dayLabel(item.day)) · \(item.minutes) min")
      }
      if let remaining = plan.unplaced.first(where: { $0.task == task }) {
        Text("\(remaining.minutes) min unplaced").fontWeight(.semibold).foregroundStyle(.orange)
      }
    }
  }

  @ViewBuilder private func conflicts(
    _ items: [StudyDayPreview.Conflict], title: String, snapshot: PlannerSnapshot? = nil
  ) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Label("\(title) · Protected work conflicts", systemImage: "exclamationmark.triangle")
          .font(.headline)
        ForEach(items.indices, id: \.self) { index in
          switch items[index] {
          case let .protectedWorkOnRestDay(day, minutes):
            Text("\(dayLabel(day, snapshot: snapshot)) · \(minutes) protected minutes remain on a full rest day.")
          case let .protectedWorkOverCapacity(day, excess):
            Text("\(dayLabel(day, snapshot: snapshot)) · Protected work exceeds capacity by \(excess) min.")
          }
        }
      }
    }
  }
}
