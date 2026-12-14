import AppKit
import StudyStore

@MainActor enum StartupReadiness {
  private static var started: UInt64?
  private static weak var window: NSWindow?
  private static var todayRendered = false

  static func begin() { started = StartupTiming.begin() }

  static func windowShown(_ window: NSWindow) {
    guard started != nil else { return }
    self.window = window
    emitIfReady()
  }

  static func todayShown() {
    guard started != nil else { return }
    todayRendered = true
    emitIfReady()
  }

  private static func emitIfReady() {
    guard let started, todayRendered, window?.isVisible == true else { return }
    self.started = nil
    StartupTiming.finish("today.visible-loaded", since: started)
  }
}
