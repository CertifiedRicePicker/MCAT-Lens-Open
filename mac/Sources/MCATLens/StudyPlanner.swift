import Foundation
import LensCore
import Observation
import StudyStore

@MainActor @Observable
final class StudyPlanner {
  typealias Snapshot = PlannerSnapshot

  enum EditMode: String, CaseIterable, Equatable {
    case availability = "Day availability"
    case estimate = "Edit task"
    case addTask = "Add task"
    case removeTask = "Remove task"
  }

  struct Draft: Equatable {
    let day: Int
    var capacity: Int
    var rest: Bool

    init(_ day: Day) {
      self.day = day.index
      capacity = day.capacity
      rest = day.rest
    }
  }

  struct TaskDraft: Equatable {
    var taskID: String
    var name: String
    var minutesText: String
    var earliest: Int
    var deadline: Int
    var priority: Int
    var splittable: Bool

    init(_ task: LensCore.Task, name: String? = nil) {
      taskID = task.id
      self.name = name ?? task.id
      minutesText = String(task.minutes)
      earliest = task.earliest
      deadline = task.deadline
      priority = task.priority
      splittable = task.splittable
    }

    init(
      taskID: String,
      name: String = "",
      minutesText: String,
      earliest: Int = 0,
      deadline: Int = 0,
      priority: Int = 1,
      splittable: Bool = true
    ) {
      self.taskID = taskID
      self.name = name
      self.minutesText = minutesText
      self.earliest = earliest
      self.deadline = deadline
      self.priority = priority
      self.splittable = splittable
    }
  }

  struct NewTaskDraft: Equatable {
    var name: String
    var minutesText: String
    var earliest: Int
    var deadline: Int
    var priority: Int
    var splittable: Bool

    init(days: [Day]) {
      let firstDay = days.map(\.index).min() ?? 0
      name = ""
      minutesText = "30"
      earliest = firstDay
      deadline = firstDay
      priority = 1
      splittable = true
    }
  }

  struct EstimatePreview: Equatable {
    let taskID: String
    let originalMinutes: Int
    let proposedMinutes: Int
    let original: Plan
    let proposed: Plan
    let commitments: [StudyCommitment]
    let conflicts: [StudyDayPreview.Conflict]
    let inputWindow: ClosedRange<Int>
    let reasons: [String]
    let limitations = [
      "The allocator uses daily totals and the supplied day indices and task windows.",
      "Greedy placement can leave work unplaced even when another ordering would fit.",
    ]
    let policyVersion = 1
  }

  struct TaskChangePreview {
    enum Operation {
      case edit(
        original: LensCore.Task,
        originalName: String,
        proposed: LensCore.Task,
        proposedName: String
      )
      case add(task: LensCore.Task, name: String)
      case remove(
        task: LensCore.Task,
        name: String,
        allocatedMinutes: Int,
        unplacedMinutes: Int
      )
    }

    let operation: Operation
    let proposedTasks: [LensCore.Task]
    let proposedTaskNames: [String: String]
    let original: Plan
    let proposed: Plan
    let commitments: [StudyCommitment]
    let conflicts: [StudyDayPreview.Conflict]
    let inputWindow: ClosedRange<Int>
    let reasons: [String]
    let limitations = [
      "The allocator uses daily totals and the supplied day indices and task windows.",
      "Greedy placement can leave work unplaced even when another ordering would fit.",
    ]
    let policyVersion = 1
  }

  struct Pending {
    enum Kind {
      case availability(StudyDayPreview)
      case estimate(EstimatePreview)
      case taskChange(TaskChangePreview)
      case dateWindow(Snapshot)
    }

    let id = UUID()
    let revision: Int
    let kind: Kind

    var original: Plan {
      switch kind {
      case .availability(let preview): return preview.original
      case .estimate(let preview): return preview.original
      case .taskChange(let preview): return preview.original
      case .dateWindow(let snapshot): return snapshot.plan
      }
    }

    var proposed: Plan {
      switch kind {
      case .availability(let preview): return preview.proposed
      case .estimate(let preview): return preview.proposed
      case .taskChange(let preview): return preview.proposed
      case .dateWindow(let snapshot): return snapshot.plan
      }
    }

    var commitments: [StudyCommitment] {
      switch kind {
      case .availability(let preview): return preview.commitments
      case .estimate(let preview): return preview.commitments
      case .taskChange(let preview): return preview.commitments
      case .dateWindow(let snapshot): return snapshot.commitments
      }
    }

    var conflicts: [StudyDayPreview.Conflict] {
      switch kind {
      case .availability(let preview): return preview.conflicts
      case .estimate(let preview): return preview.conflicts
      case .taskChange(let preview): return preview.conflicts
      case .dateWindow(let snapshot): return snapshot.conflicts
      }
    }

    var inputWindow: ClosedRange<Int> {
      switch kind {
      case .availability(let preview): return preview.inputWindow
      case .estimate(let preview): return preview.inputWindow
      case .taskChange(let preview): return preview.inputWindow
      case .dateWindow(let snapshot):
        let indices = snapshot.orderedDays.map(\.index)
        return indices[0]...indices[PlannerDate.weekLength - 1]
      }
    }

    var reasons: [String] {
      switch kind {
      case .availability(let preview): return preview.reasons
      case .estimate(let preview): return preview.reasons
      case .taskChange(let preview): return preview.reasons
      case .dateWindow:
        return ["Assigns the selected dates while preserving tasks, protected commitments, and accepted allocations."]
      }
    }

    var limitations: [String] {
      switch kind {
      case .availability(let preview): return preview.limitations
      case .estimate(let preview): return preview.limitations
      case .taskChange(let preview): return preview.limitations
      case .dateWindow: return []
      }
    }

    var policyVersion: Int {
      switch kind {
      case .availability(let preview): return preview.policyVersion
      case .estimate(let preview): return preview.policyVersion
      case .taskChange(let preview): return preview.policyVersion
      case .dateWindow(let snapshot): return snapshot.policyVersion
      }
    }
  }

  static let validEstimateRange = 1...1440
  static let validPriorityRange = 1...3

  private(set) var accepted: Snapshot
  private(set) var pending: Pending?
  private(set) var errorMessage: String?
  private(set) var head: PlannerHead?

  var startDateSelection = PlannerDate(dayContaining: .now, in: .current)?.pickerDate
    ?? PlannerDate.pickerStartRange.lowerBound {
    didSet {
      if startDateSelection != oldValue {
        if case .dateWindow = pending?.kind { invalidatePreview() }
        errorMessage = nil
      }
    }
  }

  func previewDates() {
    guard pending == nil, accepted.calendarDates == nil else { return }
    do {
      guard let start = PlannerDate(dayContaining: startDateSelection, in: PlannerDate.calendar.timeZone)
      else { throw PlanError.invalidInput }
      let dated = try accepted.assigningDates(starting: start)
      pending = Pending(revision: accepted.revision, kind: .dateWindow(dated))
      errorMessage = nil
    } catch {
      errorMessage = "These dates could not be assigned to this plan. The undated plan is still available."
    }
  }

  struct DailyLoad: Equatable {
    let planned: Int
    let remaining: Int

    init(day: Day, plan: Plan) {
      planned = day.reserved + plan.allocations.filter { $0.day == day.index }.reduce(0) { $0 + $1.minutes }
      remaining = day.rest ? 0 : max(0, day.capacity - planned)
    }
  }

  static func loaded(_ head: PlannerHead) throws -> StudyPlanner {
    let model = try head.snapshot.map { try StudyPlanner(accepted: $0) } ?? sample()
    model.head = head
    return model
  }

  func invalidatePreview() { pending = nil }

  var editMode: EditMode = .availability {
    didSet {
      if editMode != oldValue {
        pending = nil
        errorMessage = nil
        resetDraft(for: oldValue)
        syncDraft(for: editMode)
      }
    }
  }
  var draft: Draft {
    didSet {
      if draft != oldValue {
        pending = nil
        errorMessage = nil
      }
    }
  }
  var taskDraft: TaskDraft {
    didSet {
      if taskDraft != oldValue {
        pending = nil
        errorMessage = nil
      }
    }
  }
  var addDraft: NewTaskDraft {
    didSet {
      if addDraft != oldValue {
        pending = nil
        errorMessage = nil
      }
    }
  }
  var removeTaskID: String {
    didSet {
      if removeTaskID != oldValue {
        pending = nil
        errorMessage = nil
      }
    }
  }

  init(accepted: Snapshot) throws {
    guard let first = accepted.days.first else { throw PlanError.invalidInput }
    self.accepted = accepted
    draft = Draft(first)
    taskDraft = accepted.tasks.first.map {
      TaskDraft($0, name: accepted.displayName(for: $0.id))
    } ?? TaskDraft(taskID: "", minutesText: "")
    addDraft = NewTaskDraft(days: accepted.days)
    removeTaskID = accepted.tasks.first?.id ?? ""
  }

  private func resetDraft(for mode: EditMode) {
    switch mode {
    case .availability:
      if let day = accepted.days.first(where: { $0.index == draft.day }) ?? accepted.days.first {
        draft = Draft(day)
      }
    case .estimate:
      if let task = accepted.tasks.first(where: { $0.id == taskDraft.taskID }) ?? accepted.tasks.first {
        taskDraft = TaskDraft(task, name: accepted.displayName(for: task.id))
      } else {
        taskDraft = TaskDraft(taskID: "", minutesText: "")
      }
    case .addTask:
      addDraft = NewTaskDraft(days: accepted.days)
    case .removeTask:
      removeTaskID = accepted.tasks.first(where: { $0.id == removeTaskID })?.id
        ?? accepted.tasks.first?.id ?? ""
    }
  }

  private func syncDraft(for mode: EditMode) {
    switch mode {
    case .availability:
      if !accepted.days.contains(where: { $0.index == draft.day }), let first = accepted.days.first {
        draft = Draft(first)
      }
    case .estimate:
      if !accepted.tasks.contains(where: { $0.id == taskDraft.taskID }) {
        if let first = accepted.tasks.first {
          taskDraft = TaskDraft(first, name: accepted.displayName(for: first.id))
        } else {
          taskDraft = TaskDraft(taskID: "", minutesText: "")
        }
      }
    case .addTask:
      let validDays = Set(accepted.days.map(\.index))
      if !validDays.contains(addDraft.earliest) || !validDays.contains(addDraft.deadline) {
        addDraft = NewTaskDraft(days: accepted.days)
      }
    case .removeTask:
      if !accepted.tasks.contains(where: { $0.id == removeTaskID }) {
        removeTaskID = accepted.tasks.first?.id ?? ""
      }
    }
  }

  func selectDay(_ index: Int) {
    if let day = accepted.days.first(where: { $0.index == index }) {
      editMode = .availability
      draft = Draft(day)
    }
  }

  @discardableResult
  func selectTask(_ id: String) -> Bool {
    guard let task = accepted.tasks.first(where: { $0.id == id }) else {
      errorMessage = "Select an existing study task."
      return false
    }
    editMode = .estimate
    taskDraft = TaskDraft(task, name: accepted.displayName(for: task.id))
    return true
  }

  var hasChange: Bool {
    switch editMode {
    case .availability:
      return accepted.days.contains { $0.index == draft.day && Draft($0) != draft }
    case .estimate:
      guard let task = accepted.tasks.first(where: { $0.id == taskDraft.taskID }),
            let minutes = parsedMinutes(taskDraft.minutesText) else { return false }
      let trimmedName = taskDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let currentName = accepted.displayName(for: task.id)
      return trimmedName != currentName
        || minutes != task.minutes
        || taskDraft.earliest != task.earliest
        || taskDraft.deadline != task.deadline
        || taskDraft.priority != task.priority
        || taskDraft.splittable != task.splittable
    case .addTask:
      return !accepted.days.isEmpty
    case .removeTask:
      return accepted.tasks.contains { $0.id == removeTaskID }
    }
  }

  var canSubmitEstimateInput: Bool {
    guard let task = accepted.tasks.first(where: { $0.id == taskDraft.taskID }) else { return false }
    let trimmedName = taskDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let currentName = accepted.displayName(for: task.id)
    if trimmedName != currentName
      || taskDraft.earliest != task.earliest
      || taskDraft.deadline != task.deadline
      || taskDraft.priority != task.priority
      || taskDraft.splittable != task.splittable {
      return true
    }
    guard let minutes = parsedMinutes(taskDraft.minutesText) else { return true }
    return minutes != task.minutes
  }

  var canSubmitAddTask: Bool {
    !accepted.days.isEmpty
  }

  var canSubmitRemoveTask: Bool {
    accepted.tasks.contains { $0.id == removeTaskID }
  }

  private func parsedMinutes(_ text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value = Int(trimmed), Self.validEstimateRange.contains(value) else { return nil }
    return value
  }

  private func validateTaskFields(
    name: String,
    minutesText: String,
    earliest: Int,
    deadline: Int,
    priority: Int,
    excludingTaskID: String?
  ) -> (name: String, minutes: Int)? {
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      errorMessage = "Enter a task name."
      return nil
    }
    if accepted.tasks.contains(where: {
      $0.id != excludingTaskID && accepted.displayName(for: $0.id) == trimmedName
    }) {
      errorMessage = "A task named \"\(trimmedName)\" already exists."
      return nil
    }
    guard let minutes = parsedMinutes(minutesText) else {
      errorMessage = "Enter a whole-number estimate between 1 and 1440 minutes."
      return nil
    }
    let validDays = Set(accepted.days.map(\.index))
    guard validDays.contains(earliest), validDays.contains(deadline) else {
      errorMessage = "Choose earliest and due days within the planning window."
      return nil
    }
    guard earliest <= deadline else {
      errorMessage = "Due day must be on or after the earliest day."
      return nil
    }
    guard Self.validPriorityRange.contains(priority) else {
      errorMessage = "Choose a priority between 1 and 3."
      return nil
    }
    return (trimmedName, minutes)
  }

  private func nextUniqueTaskID() -> String {
    "task-\(accepted.nextTaskSequence)"
  }

  private func planningWindow() -> ClosedRange<Int> {
    let indices = accepted.days.map(\.index)
    return (indices.min() ?? 0)...(indices.max() ?? 0)
  }

  private func sortedCommitments() -> [StudyCommitment] {
    accepted.commitments.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
  }

  func preview() {
    guard pending == nil else { return }
    switch editMode {
    case .availability:
      previewAvailability()
    case .estimate:
      previewTaskEdit()
    case .addTask:
      previewAddTask()
    case .removeTask:
      previewRemoveTask()
    }
  }

  private func previewAvailability() {
    // Even a valid accepted placement can lose an atomic task on a greedy replay.
    guard accepted.days.contains(where: { $0.index == draft.day && Draft($0) != draft }) else { return }
    let change = StudyDayChange(day: draft.day, capacity: draft.capacity, rest: draft.rest)
    do {
      let result = try previewStudyDayChange(
        days: accepted.days, tasks: accepted.tasks, accepted: accepted.plan,
        commitments: accepted.commitments, change: change)
      pending = Pending(revision: accepted.revision, kind: .availability(result))
    } catch {
      errorMessage = "Unable to preview these settings. The accepted plan is unchanged."
    }
  }

  private func previewTaskEdit() {
    guard let task = accepted.tasks.first(where: { $0.id == taskDraft.taskID }) else {
      errorMessage = "Select an existing study task."
      return
    }
    guard let valid = validateTaskFields(
      name: taskDraft.name,
      minutesText: taskDraft.minutesText,
      earliest: taskDraft.earliest,
      deadline: taskDraft.deadline,
      priority: taskDraft.priority,
      excludingTaskID: task.id
    ) else {
      return
    }

    let currentName = accepted.displayName(for: task.id)
    let nameChanged = valid.name != currentName
    let onlyMinutesChanged = valid.minutes != task.minutes
      && !nameChanged
      && taskDraft.earliest == task.earliest
      && taskDraft.deadline == task.deadline
      && taskDraft.priority == task.priority
      && taskDraft.splittable == task.splittable
    let scheduleChanged = valid.minutes != task.minutes
      || taskDraft.earliest != task.earliest
      || taskDraft.deadline != task.deadline
      || taskDraft.priority != task.priority
      || taskDraft.splittable != task.splittable

    guard nameChanged || scheduleChanged else { return }

    let window = planningWindow()

    // Rename-only edits preserve the exact existing plan without rerunning the greedy allocator.
    if nameChanged && !scheduleChanged {
      var proposedNames = accepted.taskNames
      proposedNames[task.id] = valid.name
      let result = TaskChangePreview(
        operation: .edit(original: task, originalName: currentName, proposed: task, proposedName: valid.name),
        proposedTasks: accepted.tasks,
        proposedTaskNames: proposedNames,
        original: accepted.plan,
        proposed: accepted.plan,
        commitments: sortedCommitments(),
        conflicts: accepted.conflicts,
        inputWindow: window,
        reasons: [
          "Renamed task \"\(currentName)\" to \"\(valid.name)\" while keeping its schedule, allocations, and protected commitments unchanged."
        ]
      )
      pending = Pending(revision: accepted.revision, kind: .taskChange(result))
      return
    }

    let proposedTask = LensCore.Task(
      id: task.id,
      minutes: valid.minutes,
      earliest: taskDraft.earliest,
      deadline: taskDraft.deadline,
      priority: taskDraft.priority,
      splittable: taskDraft.splittable
    )
    let updatedTasks = accepted.tasks.map { $0.id == task.id ? proposedTask : $0 }

    do {
      let proposed = try plan(days: accepted.days, tasks: updatedTasks)
      if onlyMinutesChanged {
        let reasons = [
          "Confirmed task \(currentName): estimate \(task.minutes) → \(valid.minutes) minutes.",
          "Replanned flexible work across days \(window.lowerBound)–\(window.upperBound) while keeping day availability, full rest settings, and protected commitments unchanged."
        ]
        let result = EstimatePreview(
          taskID: task.id,
          originalMinutes: task.minutes,
          proposedMinutes: valid.minutes,
          original: accepted.plan,
          proposed: proposed,
          commitments: sortedCommitments(),
          conflicts: accepted.conflicts,
          inputWindow: window,
          reasons: reasons
        )
        pending = Pending(revision: accepted.revision, kind: .estimate(result))
      } else {
        var proposedNames = accepted.taskNames
        proposedNames[task.id] = valid.name
        let result = TaskChangePreview(
          operation: .edit(
            original: task,
            originalName: currentName,
            proposed: proposedTask,
            proposedName: valid.name
          ),
          proposedTasks: updatedTasks,
          proposedTaskNames: proposedNames,
          original: accepted.plan,
          proposed: proposed,
          commitments: sortedCommitments(),
          conflicts: accepted.conflicts,
          inputWindow: window,
          reasons: [
            "Updated task \"\(valid.name)\": \(proposedTask.minutes) min, days \(proposedTask.earliest)–\(proposedTask.deadline), priority \(proposedTask.priority), \(proposedTask.splittable ? "flexible" : "one block").",
            "Replanned flexible work across days \(window.lowerBound)–\(window.upperBound) while keeping day availability, full rest settings, and protected commitments unchanged."
          ]
        )
        pending = Pending(revision: accepted.revision, kind: .taskChange(result))
      }
    } catch {
      errorMessage = "Unable to preview this task edit. The accepted plan is unchanged."
    }
  }

  private func previewAddTask() {
    guard let valid = validateTaskFields(
      name: addDraft.name,
      minutesText: addDraft.minutesText,
      earliest: addDraft.earliest,
      deadline: addDraft.deadline,
      priority: addDraft.priority,
      excludingTaskID: nil
    ) else {
      return
    }

    let newID = nextUniqueTaskID()
    let newTask = LensCore.Task(
      id: newID,
      minutes: valid.minutes,
      earliest: addDraft.earliest,
      deadline: addDraft.deadline,
      priority: addDraft.priority,
      splittable: addDraft.splittable
    )
    let updatedTasks = accepted.tasks + [newTask]
    var updatedNames = accepted.taskNames
    updatedNames[newID] = valid.name

    do {
      let proposed = try plan(days: accepted.days, tasks: updatedTasks)
      let window = planningWindow()
      let result = TaskChangePreview(
        operation: .add(task: newTask, name: valid.name),
        proposedTasks: updatedTasks,
        proposedTaskNames: updatedNames,
        original: accepted.plan,
        proposed: proposed,
        commitments: sortedCommitments(),
        conflicts: accepted.conflicts,
        inputWindow: window,
        reasons: [
          "Added task \"\(valid.name)\" (\(newTask.minutes) min, days \(newTask.earliest)–\(newTask.deadline), priority \(newTask.priority), \(newTask.splittable ? "flexible" : "one block")).",
          "Replanned flexible work across days \(window.lowerBound)–\(window.upperBound) while keeping day availability, full rest settings, and protected commitments unchanged."
        ]
      )
      pending = Pending(revision: accepted.revision, kind: .taskChange(result))
    } catch {
      errorMessage = "Unable to preview adding this task. The accepted plan is unchanged."
    }
  }

  private func previewRemoveTask() {
    guard let task = accepted.tasks.first(where: { $0.id == removeTaskID }) else {
      errorMessage = "Select an existing study task."
      return
    }
    let name = accepted.displayName(for: task.id)
    let allocated = accepted.plan.allocations.filter { $0.task == task.id }.reduce(0) { $0 + $1.minutes }
    let unplaced = accepted.plan.unplaced.first { $0.task == task.id }?.minutes ?? 0
    let updatedTasks = accepted.tasks.filter { $0.id != task.id }
    var updatedNames = accepted.taskNames
    updatedNames.removeValue(forKey: task.id)

    do {
      let proposed = try plan(days: accepted.days, tasks: updatedTasks)
      let window = planningWindow()
      let result = TaskChangePreview(
        operation: .remove(
          task: task,
          name: name,
          allocatedMinutes: allocated,
          unplacedMinutes: unplaced
        ),
        proposedTasks: updatedTasks,
        proposedTaskNames: updatedNames,
        original: accepted.plan,
        proposed: proposed,
        commitments: sortedCommitments(),
        conflicts: accepted.conflicts,
        inputWindow: window,
        reasons: [
          "Removed task \"\(name)\" (\(task.minutes) min total: \(allocated) min allocated, \(unplaced) min unplaced).",
          "Removal cancels remaining flexible work without recording study completion.",
          "Replanned remaining flexible work across days \(window.lowerBound)–\(window.upperBound) while keeping day availability, full rest settings, and protected commitments unchanged."
        ]
      )
      pending = Pending(revision: accepted.revision, kind: .taskChange(result))
    } catch {
      errorMessage = "Unable to preview removing this task. The accepted plan is unchanged."
    }
  }

  // Standalone examples have no store. A workspace planner can only advance
  // through AppState after the store returns the reviewed snapshot.
  @discardableResult
  func approve(_ id: UUID) -> Bool {
    guard head == nil, let review = review(id) else { return false }
    publish(review, saved: nil)
    return true
  }

  struct Review {
    let decision: Pending
    let snapshot: Snapshot
  }

  func review(_ id: UUID) -> Review? {
    guard let pending, pending.id == id, pending.revision == accepted.revision else { return nil }
    var days = accepted.days
    var tasks = accepted.tasks
    var names = accepted.taskNames
    var sequence = accepted.nextTaskSequence
    switch pending.kind {
    case .dateWindow(let snapshot):
      return Review(decision: pending, snapshot: snapshot)
    case .availability(let result):
      let change = result.change
      days = days.map { day in
        day.index == change.day
          ? Day(index: day.index, capacity: change.capacity, reserved: day.reserved,
                rest: change.rest ?? day.rest)
          : day
      }
    case .estimate(let result):
      tasks = tasks.map { item in
        item.id == result.taskID
          ? LensCore.Task(id: item.id, minutes: result.proposedMinutes, earliest: item.earliest,
                          deadline: item.deadline, priority: item.priority, splittable: item.splittable)
          : item
      }
    case .taskChange(let result):
      tasks = result.proposedTasks
      names = result.proposedTaskNames
      if case .add = result.operation { sequence += 1 }
    }
    return Review(decision: pending, snapshot: Snapshot(
      revision: accepted.revision + 1, days: days, tasks: tasks, taskNames: names,
      commitments: accepted.commitments, plan: pending.proposed, conflicts: pending.conflicts,
      nextTaskSequence: sequence, policyVersion: pending.policyVersion, calendarDates: accepted.calendarDates))
  }

  func publish(_ review: Review, saved: PlannerHead?) {
    guard head == nil || (saved?.generation == review.decision.id && saved?.snapshot == review.snapshot)
    else { return }
    head = saved
    accepted = review.snapshot
    switch review.decision.kind {
    case .dateWindow:
      break
    case .availability:
      resetDraft(for: .availability)
    case .estimate(let result):
      if let updated = accepted.tasks.first(where: { $0.id == result.taskID }) {
        taskDraft = TaskDraft(updated, name: accepted.displayName(for: updated.id))
      }
    case .taskChange(let result):
      switch result.operation {
      case .edit(_, _, let proposed, _):
        taskDraft = TaskDraft(proposed, name: accepted.displayName(for: proposed.id))
      case .add(let added, _):
        addDraft = NewTaskDraft(days: accepted.days)
        if taskDraft.taskID.isEmpty {
          taskDraft = TaskDraft(added, name: accepted.displayName(for: added.id))
        }
        if removeTaskID.isEmpty {
          removeTaskID = added.id
        }
      case .remove(let removed, _, _, _):
        if taskDraft.taskID == removed.id {
          taskDraft = accepted.tasks.first.map {
            TaskDraft($0, name: accepted.displayName(for: $0.id))
          } ?? TaskDraft(taskID: "", minutesText: "")
        }
        removeTaskID = accepted.tasks.first?.id ?? ""
      }
    }
    self.pending = nil
  }

  func reject(_ id: UUID) {
    guard let pending, pending.id == id else { return }
    self.pending = nil
    switch pending.kind {
    case .dateWindow:
      break
    case .availability:
      selectDay(draft.day)
    case .estimate:
      selectTask(taskDraft.taskID)
    case .taskChange(let change):
      switch change.operation {
      case .edit:
        selectTask(taskDraft.taskID)
      case .add:
        addDraft = NewTaskDraft(days: accepted.days)
      case .remove:
        removeTaskID = accepted.tasks.first(where: { $0.id == removeTaskID })?.id
          ?? accepted.tasks.first?.id ?? ""
      }
    }
  }

  static func sample() throws -> StudyPlanner {
    let fixed = [
      StudyCommitment(id: "Completed notes", day: 0, minutes: 10, kind: .completed),
      StudyCommitment(id: "Locked review", day: 0, minutes: 10, kind: .locked),
      StudyCommitment(id: "Anki reviews", day: 0, minutes: 15, kind: .review),
      StudyCommitment(id: "CARS", day: 0, minutes: 15, kind: .cars),
      StudyCommitment(id: "Practice", day: 0, minutes: 10, kind: .practice),
    ]
    let days = [
      Day(index: 0, capacity: 100, reserved: fixed.reduce(0) { $0 + $1.minutes }),
      Day(index: 1, capacity: 60), Day(index: 2, capacity: 40),
    ]
    let tasks = [
      LensCore.Task(id: "Biology chapter", minutes: 40, earliest: 0, deadline: 0, priority: 1),
      LensCore.Task(id: "Timed section", minutes: 60, earliest: 1, deadline: 2,
                    priority: 2, splittable: false),
      LensCore.Task(id: "Physics drills", minutes: 40, earliest: 1, deadline: 2, priority: 1),
    ]
    let initial = try plan(days: days, tasks: tasks)
    return try StudyPlanner(accepted: Snapshot(
      revision: 0, days: days, tasks: tasks, commitments: fixed, plan: initial, conflicts: []))
  }
}
