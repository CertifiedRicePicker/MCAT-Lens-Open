import StudyStore
import SwiftUI

// Select the SDK property wrapper explicitly. The CLT omits the newer State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

struct RecordEditor: View {
  let app: AppState
  let item: EditorItem
  @ViewState private var recordID: UUID
  @ViewState private var date: Date
  @ViewState private var activity: Activity
  @ViewState private var provider: String
  @ViewState private var subject: String
  @ViewState private var attempt: Attempt
  @ViewState private var correct: String
  @ViewState private var attempted: String
  @ViewState private var minutes: String
  @ViewState private var message = ""
  @ViewState private var saving = false

  init(app: AppState, item: EditorItem) {
    self.app = app
    self.item = item
    let original = item.original
    _recordID = State(initialValue: original?.id ?? UUID())
    _date = State(initialValue: original.flatMap { StudyRecord.date(for: $0.day) } ?? app.date)
    _activity = State(initialValue: original?.activity ?? .practice)
    _provider = State(initialValue: original?.provider ?? "Sample A")
    _subject = State(initialValue: original?.subject ?? "")
    _attempt = State(initialValue: original?.attempt ?? .unknown)
    _correct = State(initialValue: original?.correct.map(String.init) ?? "")
    _attempted = State(initialValue: original?.attempted.map(String.init) ?? "")
    _minutes = State(initialValue: original?.minutes.map(String.init) ?? "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(item.original == nil ? "Quick Log" : "Edit record").font(.largeTitle.bold())
      Form {
        DatePicker("Study date", selection: $date, displayedComponents: .date)
        Picker("Activity", selection: $activity) {
          ForEach(
            item.original?.activity == nil || item.original?.activity == .practice
              ? [.practice] : Activity.allCases.filter { $0 != .practice }, id: \.self
          ) { Text($0.rawValue).tag($0) }
        }
        if activity == .practice {
          TextField("Provider", text: $provider)
          TextField("Subject (optional)", text: $subject)
          Picker("Attempt type", selection: $attempt) {
            ForEach(Attempt.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          TextField("Correct", text: $correct)
          TextField("Attempted", text: $attempted)
        } else {
          TextField("Minutes", text: $minutes)
        }
      }.textFieldStyle(.roundedBorder)
      if !message.isEmpty {
        Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button("Cancel") { app.editor = nil }.keyboardShortcut(.cancelAction)
        Button(item.original == nil ? "Save record" : "Save correction") {
          guard !saving else { return }
          saving = true
          let cleanSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
          let practice = activity == .practice
          let value = StudyRecord(
            id: recordID, day: StudyRecord.dayKey(date), activity: activity,
            provider: practice ? provider.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            subject: practice && !cleanSubject.isEmpty ? cleanSubject : nil,
            attempt: practice ? attempt : nil,
            correct: practice ? Int(correct) : nil, attempted: practice ? Int(attempted) : nil,
            minutes: practice ? nil : Int(minutes))
          Task {
            do { try await app.save(value, original: item.original) } catch {
              message = error.localizedDescription
            }
            saving = false
          }
        }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
      }
    }.padding(26).frame(width: 450).disabled(saving).interactiveDismissDisabled(saving)
  }
}
