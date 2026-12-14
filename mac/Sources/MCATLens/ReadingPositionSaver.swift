import Foundation
import StudyStore

@MainActor final class ReadingPositionSaver {
  private struct Pending: Equatable {
    let pageIndex: Int
    let revision = UUID()
  }

  private let io: StoreIO
  private let report: (Error) -> Void
  private var pending: [UUID: Pending] = [:]
  private var delay: Task<Void, Never>?

  init(io: StoreIO, report: @escaping (Error) -> Void) {
    self.io = io
    self.report = report
  }

  func schedule(_ pageIndex: Int, for id: UUID) {
    pending[id] = Pending(pageIndex: pageIndex)
    delay?.cancel()
    delay = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      await self?.writePending()
    }
  }

  private func writePending() async {
    for (id, update) in pending {
      // Cancellation can only prevent submission, never assume a submitted write was cancelled.
      guard pending[id] == update, !Task.isCancelled else { return }
      do {
        _ = try await io.perform { try $0.savePage(update.pageIndex, for: id) }
        if pending[id] == update { pending[id] = nil }
      } catch {
        if pending[id] == update { report(error) }
      }
    }
  }

  // Wait behind any issued write, then apply the newest pending value. A failed
  // write stays pending and must be reported before switching, restoring or quitting.
  func flush() throws {
    delay?.cancel()
    delay = nil
    for (id, update) in pending {
      try io.finish { try $0.savePage(update.pageIndex, for: id) }
      pending[id] = nil
    }
    io.flush()
  }
}
