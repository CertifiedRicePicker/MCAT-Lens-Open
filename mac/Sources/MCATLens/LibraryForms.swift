import StudyStore
import SwiftUI

struct PDFEditor: Identifiable {
  let id = UUID()
  var book: RegisteredPDF?
  var url: URL?
}

struct PDFDetailsForm: View {
  let save: (PDFDetails) async throws -> Void
  let editing: Bool
  @Environment(\.dismiss) private var dismiss
  @ViewState private var title: String
  @ViewState private var subject: String
  @ViewState private var edition: String
  @ViewState private var eligible: Bool
  @ViewState private var error: String?
  @ViewState private var saving = false

  init(editor: PDFEditor, save: @escaping (PDFDetails) async throws -> Void) {
    self.save = save
    editing = editor.book != nil
    _title = ViewState(
      initialValue: editor.book?.title ?? editor.url?.deletingPathExtension().lastPathComponent
        ?? "")
    _subject = ViewState(initialValue: editor.book?.subject ?? "")
    _edition = ViewState(initialValue: editor.book?.edition ?? "")
    _eligible = ViewState(initialValue: editor.book?.eligible ?? false)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(editing ? "Edit PDF details" : "Register PDF").font(.headline)
      Form {
        TextField("Title", text: $title)
        TextField("Subject (optional)", text: $subject)
        TextField("Edition (optional)", text: $edition)
        Toggle("Eligible for future study tracking", isOn: $eligible)
      }
      if let error { Text(error).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(editing ? "Save" : "Register") {
          saving = true
          let details = PDFDetails(
            title: title, subject: subject, edition: edition, eligible: eligible)
          Task {
            do {
              try await save(details)
              dismiss()
            } catch { self.error = error.localizedDescription }
            saving = false
          }
        }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 400).disabled(saving).interactiveDismissDisabled(saving)
  }
}

struct ChapterEditor: Identifiable {
  let id = UUID()
  let book: RegisteredPDF
  let page: Int
  let chapters: [ChapterRange]

  var existing: ChapterRange? {
    chapters.first { ($0.firstIndex...$0.lastIndex).contains(page) }
  }
}

struct ChapterForm: View {
  let editor: ChapterEditor
  let app: AppState
  @Environment(\.dismiss) private var dismiss
  @ViewState private var title: String
  @ViewState private var first: String
  @ViewState private var last: String
  @ViewState private var error: String?
  @ViewState private var saving = false

  init(editor: ChapterEditor, app: AppState) {
    self.editor = editor
    self.app = app
    _title = ViewState(initialValue: editor.existing?.title ?? "")
    _first = ViewState(initialValue: String((editor.existing?.firstIndex ?? editor.page) + 1))
    _last = ViewState(initialValue: String((editor.existing?.lastIndex ?? editor.page) + 1))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Assign chapter").font(.headline)
      Text(
        "Use PDF page numbers from 1 to \(editor.book.pageCount). A manual chapter takes precedence over the outline."
      )
      .foregroundStyle(.secondary)
      Form {
        TextField("Chapter", text: $title)
        TextField("First PDF page", text: $first)
          .disabled(editor.existing != nil)
        TextField("Last PDF page", text: $last)
          .disabled(editor.existing != nil)
      }
      if !editor.chapters.isEmpty {
        Text(
          editor.chapters.map { "\($0.firstIndex + 1)–\($0.lastIndex + 1)  \($0.title)" }.joined(
            separator: "\n")
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      if let error { Text(error).foregroundStyle(.red) }
      HStack {
        if let existing = editor.existing {
          Button("Remove manual range", role: .destructive) {
            perform { try await app.removeChapter(existing) }
          }
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          guard let start = Int(first), let end = Int(last),
            (1...editor.book.pageCount).contains(start),
            (start...editor.book.pageCount).contains(end)
          else {
            error = "Enter a valid first and last PDF page."
            return
          }
          let chapter = ChapterRange(
            resourceID: editor.book.id, firstIndex: start - 1, lastIndex: end - 1, title: title)
          perform { try await app.saveChapter(chapter) }
        }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 430).disabled(saving).interactiveDismissDisabled(saving)
  }

  private func perform(_ action: @escaping () async throws -> Void) {
    saving = true
    Task {
      do {
        try await action()
        dismiss()
      } catch { self.error = error.localizedDescription }
      saving = false
    }
  }
}
