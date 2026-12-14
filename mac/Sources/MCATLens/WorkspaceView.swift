import StudyStore
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
  @Bindable var app: AppState
  @ViewState private var removing: StudyRecord?
  @ViewState private var restoreURL: URL?
  private let accent = Color(red: 0.09, green: 0.43, blue: 0.38)

  var body: some View {
    NavigationSplitView {
      List(selection: $app.screen) {
        ForEach(app.screens) { page in
          Label(page.rawValue, systemImage: page.symbol).tag(page)
        }
      }.listStyle(.sidebar)
        .safeAreaInset(edge: .top, alignment: .leading) {
          VStack(alignment: .leading, spacing: 4) {
            Text("MCAT Lens").font(.title2.bold())
            Text(app.isPersonal ? "Personal study workspace" :
              (app.isPilot ? "Disposable personal-mode pilot" : "Synthetic workspace"))
              .font(.callout).foregroundStyle(.secondary)
          }.padding(.horizontal, 18).padding(.vertical, 16)
        }
        .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 220)
    } detail: {
      if app.restoreRefreshRequired {
        VStack(alignment: .leading, spacing: 12) {
          Text("Backup restored").font(.title2.bold())
          if let notice = app.notice { Text(notice).textSelection(.enabled) }
          if app.busy {
            ProgressView("Loading restored records…")
          } else {
            Text("Restored records are unavailable. Retry to reload them.")
            Button("Retry loading records") { Task { await app.retryRestoreRefresh() } }
          }
        }.padding(28)
      } else {
        workspaceDetail
      }
    }.tint(accent)
      .sheet(item: $app.editor) { RecordEditor(app: app, item: $0) }
      .sheet(item: $app.sessionEditor) { SessionEditor(app: app, item: $0) }
      .alert(
        "Couldn’t complete the action",
        isPresented: Binding(
          get: { app.errorMessage != nil }, set: { if !$0 { app.errorMessage = nil } })
      ) {
        Button("OK") { app.errorMessage = nil }
      } message: {
        Text(app.errorMessage ?? "")
      }
      .alert(
        "Delete this record?",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { record in
        Button("Delete", role: .destructive) { Task { await app.delete(record) } }
        Button("Cancel", role: .cancel) {}
      } message: { record in
        Text(
          "The \(record.activity.rawValue.lowercased()) entry for \(record.day) will be removed from your daily totals."
        )
      }
      .alert(
        "Restore this backup?",
        isPresented: Binding(get: { restoreURL != nil }, set: { if !$0 { restoreURL = nil } }),
        presenting: restoreURL
      ) { url in
        Button("Restore") { Task { await app.restore(url) } }
        Button("Cancel", role: .cancel) {}
      } message: { url in
        Text(
          "Replace the \(app.isPersonal ? "study" : "synthetic") records, sessions, PDF library and saved positions with \(url.lastPathComponent)? "
          + (app.io.store.hasPlanner ? "This also replaces the sample plan. Older backups without a plan reset it to the initial sample. " : "")
          + "Your current data will be backed up first."
        )
      }
      .disabled(app.busy)
      .onChange(of: app.restoreRevision) {
        removing = nil
        restoreURL = nil
      }
      .task(id: "\(app.screen)-\(StudyRecord.dayKey(app.date))") {
        if app.screen == .today || app.screen == .history { await app.refresh() }
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
        if app.screen == .today { Task { await app.refresh() } }
      }
  }

  @ViewBuilder private var workspaceDetail: some View {
    switch app.screen {
    case .today, .history: dayView
    case .reader:
      VStack(spacing: 0) {
        SessionControls(app: app).padding(.horizontal, 14).padding(.vertical, 8)
        Divider()
        ReaderPane(app: app)
      }
    case .backups: backupsView
    case .planner:
      if let planner = app.planner {
        PlannerPane(planner: planner) { id in Task { await app.approvePlanner(id) } }
      }
    }
  }

  private var dayView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack(alignment: .center) {
          VStack(alignment: .leading, spacing: 5) {
            Text(app.screen.rawValue).font(.largeTitle.bold())
            if app.screen == .today {
              Text(app.date.formatted(date: .complete, time: .omitted)).foregroundStyle(.secondary)
            } else {
              DatePicker("Study date", selection: $app.historyDate, displayedComponents: .date)
            }
          }
          Spacer()
          Button {
            app.editor = EditorItem()
          } label: {
            Label("Log practice results", systemImage: "plus")
          }
          .buttonStyle(.borderedProminent).controlSize(.large)
        }
        if let report = app.report {
          GroupBox {
            VStack(alignment: .leading, spacing: 12) {
              Text("Practice accuracy").font(.headline)
              if report.practice.isEmpty {
                Text("No practice logged for this day.").foregroundStyle(.secondary)
              }
              ForEach(report.practice) { total in
                HStack {
                  VStack(alignment: .leading) {
                    Text(total.scope.provider).fontWeight(.medium)
                    Text(
                      [
                        total.scope.subject ?? "Subject unspecified",
                        total.scope.attempt.rawValue + " attempt",
                      ].joined(separator: " · ")
                    )
                    .font(.callout).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Text("\(total.counts.correct)/\(total.counts.total)").monospacedDigit()
                    .foregroundStyle(.secondary)
                  if let rate = total.counts.rate {
                    Text(rate.formatted(.percent.precision(.fractionLength(0...1))))
                      .font(.title2.weight(.semibold)).monospacedDigit()
                  }
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
          }
          .onAppear {
            if app.screen == .today && app.reportDay == StudyRecord.dayKey(app.date) {
              StartupReadiness.todayShown()
            }
          }
          if app.screen == .today {
            SessionControls(app: app)
          } else if app.sessionTimer.draft == nil {
            Button("Log completed session…") { Task { await app.presentSession(.manual) } }
          }
          SessionDayView(app: app, sessions: report.sessions)
          if !report.minutes.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
              Text("Earlier duration entries").font(.headline)
              Text("Shown separately because their time of day and overlap are unknown.")
                .font(.caption).foregroundStyle(.secondary)
              ForEach([Activity.reading, .anki, .cars], id: \.self) { activity in
                if let minutes = report.minutes[activity] {
                  Text("\(activity.rawValue) · \(minutes) min")
                }
              }
            }
          }
          Divider()
          VStack(alignment: .leading, spacing: 12) {
            Text("Records").font(.title3.bold())
            if report.records.isEmpty {
              Text("Log a practice result to record counts.").foregroundStyle(.secondary)
            }
            ForEach(report.records) { record in
              HStack(spacing: 12) {
                Image(systemName: record.activity == .practice ? "checklist" : "clock")
                  .foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                  Text(record.provider ?? record.activity.rawValue).fontWeight(.medium)
                  if let attempt = record.attempt {
                    Text(
                      [record.subject ?? "Subject unspecified", attempt.rawValue].joined(
                        separator: " · ")
                    ).font(.callout).foregroundStyle(.secondary)
                  }
                }
                Spacer()
                Text(
                  record.minutes.map { "\($0) min" }
                    ?? "\(record.correct ?? 0)/\(record.attempted ?? 0)"
                ).monospacedDigit()
                Menu {
                  Button("Edit record…") { app.editor = EditorItem(original: record) }
                  Button("Delete record…", role: .destructive) { removing = record }
                } label: {
                  Image(systemName: "ellipsis.circle").accessibilityLabel("Record actions")
                }
                .menuStyle(.borderlessButton).fixedSize()
              }
              Divider()
            }
          }
        } else {
          Text("Loading records…").foregroundStyle(.secondary)
        }
      }.padding(28).frame(maxWidth: 840, alignment: .leading).frame(
        maxWidth: .infinity, alignment: .leading)
    }
  }

  private var backupsView: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Backups").font(.largeTitle.bold())
      Text(
        "Save a verified copy of your \(app.isPersonal ? "study" : "synthetic") records, sessions, PDF library and saved positions."
      )
      .foregroundStyle(
        .secondary)
      HStack {
        Button("Create backup") { Task { await app.backup() } }.buttonStyle(.borderedProminent)
        Button("Restore from backup…") {
          let panel = NSOpenPanel()
          panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
          panel.directoryURL = app.backupFolder
          if panel.runModal() == .OK { restoreURL = panel.url }
        }
        Button("Show backups in Finder") {
          do {
            try app.io.store.prepareBackupFolder(app.backupFolder)
            NSWorkspace.shared.open(app.backupFolder)
          } catch {
            app.diagnostics.record(.backupFolder)
            app.errorMessage = error.localizedDescription
          }
        }
      }
      if let notice = app.notice { Text(notice).textSelection(.enabled) }
      Text(app.backupFolder.path(percentEncoded: false)).font(.caption).foregroundStyle(.secondary)
        .textSelection(.enabled)
      Spacer()
    }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
  }
}
