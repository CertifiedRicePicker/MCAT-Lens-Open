import StudyStore
import SwiftUI

struct SessionEditorItem: Identifiable, Sendable {
  enum Mode: Sendable {
    case start
    case manual
    case edit(SessionDetail)
  }
  let id = UUID()
  let mode: Mode
}

struct SessionEditor: View {
  let app: AppState
  let item: SessionEditorItem
  let zone: TimeZone
  @ViewState private var activity: SessionActivity
  @ViewState private var resourceID: UUID?
  @ViewState private var subject: String
  @ViewState private var chapter: String
  @ViewState private var start: Date
  @ViewState private var minutes = ""
  @ViewState private var replaceTime = false
  @ViewState private var error: String?
  @ViewState private var saving = false

  init(app: AppState, item: SessionEditorItem) {
    self.app = app
    self.item = item
    let original: SessionDetail?
    if case .edit(let detail) = item.mode { original = detail } else { original = nil }
    zone = original.flatMap { TimeZone(identifier: $0.session.zone) } ?? .current
    let selected =
      app.screen == .reader
      ? app.library.first { $0.id == app.selectedPDF && $0.eligible } : nil
    _activity = ViewState(
      initialValue: original?.session.activity ?? (selected == nil ? .practice : .reading))
    _resourceID = ViewState(
      initialValue: original == nil ? selected?.id : original?.session.resourceID)
    _subject = ViewState(
      initialValue: original == nil ? selected?.subject ?? "" : original?.session.subject ?? "")
    let currentChapter = selected.flatMap { _ in
      app.reader.flatMap { $0.chapter(at: $0.page, manual: app.manualChapters) }
    }
    _chapter = ViewState(
      initialValue: original == nil ? currentChapter ?? "" : original?.session.chapter ?? "")
    let initialDate: Date
    if let first = original?.slices.first {
      initialDate = SessionSpan.date(first.startMS)
    } else if app.screen == .history {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = zone
      initialDate = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: app.date) ?? app.date
    } else {
      initialDate = .now.addingTimeInterval(-1_800)
    }
    _start = ViewState(initialValue: initialDate)
  }

  private var displayedStart: Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.dateInterval(of: .minute, for: start)?.start ?? start
  }

  private var title: String {
    switch item.mode {
    case .start: "Start a study session"
    case .manual: "Log a completed session"
    case .edit: "Correct a study session"
    }
  }

  private var timeFields: Bool {
    switch item.mode {
    case .start: false
    case .manual: true
    case .edit: replaceTime
    }
  }

  private var allowedResources: [RegisteredPDF] {
    let retained: UUID?
    if case .edit(let detail) = item.mode {
      retained = detail.session.resourceID
    } else {
      retained = nil
    }
    return app.library.filter { $0.eligible || $0.id == retained }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(title)
        .font(.title2.bold())
        .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
          GridRow {
            Text("Activity").gridColumnAlignment(.trailing)
            Picker("Activity", selection: $activity) {
              ForEach(SessionActivity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
          }
          if activity == .reading {
            GridRow {
              Text("PDF")
              Picker("PDF", selection: $resourceID) {
                Text("Unspecified").tag(UUID?.none)
                ForEach(allowedResources) { book in Text(book.title).tag(Optional(book.id)) }
              }
              .labelsHidden()
            }
          }
          GridRow {
            Text("Subject (optional)")
            TextField("Subject (optional)", text: $subject)
          }
          GridRow {
            Text("Chapter or topic (optional)")
            TextField("Chapter or topic (optional)", text: $chapter)
          }
          if case .edit(let detail) = item.mode {
            GridRow {
              Text("Recorded active time").foregroundStyle(.secondary)
              Text(durationLabel(detail.activeMS)).foregroundStyle(.secondary)
            }
            Toggle("Replace time with one continuous manual interval", isOn: $replaceTime)
              .fixedSize(horizontal: false, vertical: true)
          }
          if timeFields {
            GridRow {
              Text("Started")
              DatePicker("Started", selection: $start, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
            }
            Text("Time zone: \(zone.identifier) (\(zone.abbreviation(for: start) ?? "local"))")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            GridRow {
              Text("Active minutes")
              TextField("Active minutes", text: $minutes)
            }
            Text("This records one continuous interval starting at the displayed minute.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 4)
      }
      if let error {
        Text(error)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button("Cancel") { app.sessionEditor = nil }.keyboardShortcut(.cancelAction)
        Button(item.isStart ? "Start" : "Save") {
          saving = true
          let context = SessionContext(
            activity: activity,
            resourceID: activity == .reading ? resourceID : nil, subject: subject, chapter: chapter)
          Task {
            do {
              try await app.saveSession(
                item, context: context, start: displayedStart,
                minutes: Int(minutes), replaceTime: timeFields, zone: zone)
            } catch { self.error = error.localizedDescription }
            saving = false
          }
        }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(24).frame(width: 500).disabled(saving).interactiveDismissDisabled(saving)
    .environment(\.timeZone, zone)
  }
}

extension SessionEditorItem {
  fileprivate var isStart: Bool {
    if case .start = mode { return true }
    return false
  }
}

struct SessionControls: View {
  let app: AppState
  @ViewState private var discard = false
  @ViewState private var excludeConflict = false

  var body: some View {
    let timer = app.sessionTimer
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        if let draft = timer.draft {
          VStack(alignment: .leading) {
            Text(
              draft.session.activity.rawValue
                + (timer.running
                  ? " · Running" : (timer.savePending ? " · Save pending" : " · Paused"))
            )
            .fontWeight(.medium)
            Text("\(durationLabel(draft.activeMS)) saved so far")
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          if timer.conflictingMS != nil {
            Button("Exclude overlapping time…") { excludeConflict = true }
          } else {
            Button(timer.savePending ? "Retry save" : (timer.running ? "Pause" : "Resume")) {
              apply {
                if timer.running || timer.savePending {
                  try timer.pause()
                } else {
                  try timer.resume()
                }
              }
            }
            Button("Stop & Save") { apply { try timer.stop() } }
          }
          Button("Discard…", role: .destructive) { discard = true }
        } else {
          Button("Start session…") { Task { await app.presentSession(.start) } }
          if app.screen != .reader {
            Button("Log completed session…") { Task { await app.presentSession(.manual) } }
          }
        }
      }
      if timer.recovered {
        if timer.recoveredInterrupted {
          Text("Interrupted session recovered. Only saved active time is available.")
            .font(.caption).foregroundStyle(.secondary)
        } else if timer.draft?.session.legacyBoundaryUnknown == true {
          Text("Earlier running state is unknown. Only saved active time is available.")
            .font(.caption).foregroundStyle(.secondary)
        } else {
          Text("Paused session restored. Saved active time is available.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if let warning = timer.warning {
        Text(warning).font(.caption).foregroundStyle(.secondary)
      }
    }
    .alert("Discard this unfinished session?", isPresented: $discard) {
      Button("Discard", role: .destructive) { apply { try timer.discard() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Its saved time and any pending unsaved interval will be removed without adding a completed session."
      )
    }
    .alert("Exclude this overlapping interval?", isPresented: $excludeConflict) {
      Button("Exclude interval", role: .destructive) {
        apply { try timer.discardConflictingSpan() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      if let measured = timer.conflictingMS {
        Text(
          "This excludes \(durationLabel(measured)) of measured time. Earlier saved time and other sessions are kept."
        )
      }
    }
  }

  private func apply(_ action: () throws -> Void) {
    guard app.canChangeRecords else { return }
    do {
      try action()
      Task { await app.refresh() }
    } catch { app.sessionFailure(error) }
  }
}

struct SessionDayView: View {
  let app: AppState
  let sessions: [SessionDayEntry]
  @ViewState private var removal: SessionDayEntry?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Completed study time").font(.title3.bold())
      if sessions.isEmpty {
        Text("No completed sessions on this day.").foregroundStyle(.secondary)
      } else {
        Text(durationLabel(sessions.reduce(0) { $0 + $1.activeMS })).font(.headline)
        ForEach(sessions) { entry in
          let session = entry.session
          HStack {
            VStack(alignment: .leading) {
              Text(session.activity.rawValue + (entry.resourceTitle.map { " · " + $0 } ?? ""))
                .fontWeight(.medium)
              let source =
                session.correctedTime
                ? "Manually corrected" : (session.measured ? "Timer" : "Manual")
              let context = [
                session.subject, session.chapter, source,
                session.interrupted ? "Interrupted" : nil,
                session.legacyBoundaryUnknown == true ? "Earlier running state unknown" : nil,
              ].compactMap { $0 }
              Text(context.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(durationLabel(entry.activeMS)).monospacedDigit()
            Menu {
              Button("Correct session…") { Task { await app.presentEditSession(entry.id) } }
              Button("Delete session…", role: .destructive) { removal = entry }
            } label: {
              Image(systemName: "ellipsis.circle").accessibilityLabel("Session actions")
            }.menuStyle(.borderlessButton).fixedSize()
          }
        }
      }
    }
    .alert(
      "Delete this completed session?",
      isPresented: Binding(
        get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
    ) { entry in
      Button("Delete", role: .destructive) { Task { await app.removeCompletedSession(entry) } }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This removes the time from all affected days.")
    }
  }
}
