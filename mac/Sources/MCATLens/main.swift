// Open Preview supports only its isolated synthetic development launcher.
#if RA04_PERSONAL || RA04_PERSONAL_ACTIVATED || RA04_QA_SEED || RA04_PILOT || PHASE1_ACCEPTANCE
  #error("Open Preview does not support legacy or personal activation flags.")
#endif
#if RA04_QA_SEED
  #error("The QA seeder opener must not be compiled into the application.")
#endif
#if RA04_PILOT && !PHASE1_ACCEPTANCE
  #error("The personal-mode pilot requires the disposable acceptance launcher.")
#endif
#if RA04_PERSONAL && PHASE1_ACCEPTANCE
  #error("Personal and disposable launcher modes are mutually exclusive.")
#endif
#if RA04_PERSONAL_ACTIVATED && !RA04_PERSONAL
  #error("Activation requires the dedicated personal launcher.")
#endif

import AppKit
import StudyStore
import SwiftUI

enum LauncherMode: String, CaseIterable {
  case development, fixture, pilot
  case personalReview = "personal-review-disabled"
  case personalActive = "personal-active"

  // The packager extracts exactly one of these compile-selected literals from Mach-O.
    #if RA04_PERSONAL_ACTIVATED
    static let compiledMarker = "MCATLENS_EXECUTABLE_MODE_V1=personal-active"
    #elseif RA04_PERSONAL
    static let compiledMarker = "MCATLENS_EXECUTABLE_MODE_V1=personal-review-disabled"
    #elseif RA04_PILOT
    static let compiledMarker = "MCATLENS_EXECUTABLE_MODE_V1=pilot"
    #elseif PHASE1_ACCEPTANCE
    static let compiledMarker = "MCATLENS_EXECUTABLE_MODE_V1=fixture"
    #else
    static let compiledMarker = "MCATLENS_EXECUTABLE_MODE_V1=development"
    #endif

  var bundleIdentifier: String {
    switch self {
    case .development: "local.mcatlens.open.preview"
    case .fixture: "local.mcatlens.ra04-fixture-acceptance"
    case .pilot: "local.mcatlens.personal.pilot"
    case .personalReview: "local.mcatlens.personal.review"
    case .personalActive: "local.mcatlens.personal"
    }
  }

  func permitsLaunch(bundleIdentifier: String?, declaredMode: String?) -> Bool {
    self != .personalReview && bundleIdentifier == self.bundleIdentifier && declaredMode == rawValue
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  var window: NSWindow?
  var model: AppState?
  let diagnostics = DiagnosticHistory()
  private(set) var startupFacts = DiagnosticFacts()
  private var previewPending = false
  private var sleepObserver: NSObjectProtocol?
  private var workspace: DisposableWorkspace?

  func acquireWorkspace() throws {
    workspace = try DisposableWorkspace.acquire(
      path: ProcessInfo.processInfo.environment["LENS_OPEN_PREVIEW_ROOT"],
      build: Bundle.main.bundleURL.deletingLastPathComponent(), pilot: false, openPreview: true)
  }

  func loadWorkspace(folder: URL, samples: SyntheticPDFs?, pilot: Bool = false) -> AppState? {
    guard let samples else {
      diagnostics.record(.launchResource)
      return nil
    }
    do {
      #if PHASE1_ACCEPTANCE
        return try AppState(
          folder: folder, samples: samples, diagnostics: diagnostics, pilot: pilot, workspace: workspace,
          sessionSample: AcceptanceSessionClock.shared.sample)
      #else
        guard let workspace else { return nil }
        return try AppState(
          folder: folder, samples: samples, diagnostics: diagnostics, pilot: pilot,
          workspace: workspace)
      #endif
    } catch {
      startupFacts.database = .unavailable
      diagnostics.record(.launchStore)
      return nil
    }
  }

  private func showStartupFailure() {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "MCAT Lens could not open"
    #if RA04_PERSONAL
      alert.informativeText =
        "Quit any other copy of MCAT Lens and try again. If it still cannot open, keep the study folder and its backups intact and view the diagnostic report."
    #else
      alert.informativeText =
        "View a diagnostic report or follow the troubleshooting guide in the project folder."
    #endif
    alert.addButton(withTitle: "Quit")
    alert.addButton(withTitle: "View Diagnostic Report")
    if alert.runModal() == .alertSecondButtonReturn {
      diagnostics.preview(diagnostics.report(startupFacts))
    }
    NSApp.terminate(nil)
  }

  private func initialState() throws -> AppState? {
    #if RA04_PERSONAL_ACTIVATED
      return try AppState(
        store: StudyStore.openPersonalWorkspace(), samples: nil, diagnostics: diagnostics)
    #elseif RA04_PERSONAL
      // The review bundle exits before AppKit. Do not give it a fallback workspace.
      return nil
    #else
      #if RA04_PILOT
        let pilot = true
      #else
        let pilot = false
      #endif
      #if PHASE1_ACCEPTANCE
        guard let folder = workspace?.folder else { exit(2) }
      #else
        guard let folder = workspace?.folder else { exit(2) }
      #endif
      let samples: SyntheticPDFs? =
        if let notebook = Bundle.main.url(forResource: "Practice notebook", withExtension: "pdf"),
          let workbook = Bundle.main.url(forResource: "Practice workbook", withExtension: "pdf")
        { SyntheticPDFs(notebook: notebook, workbook: workbook) } else { nil }
      return loadWorkspace(folder: folder, samples: samples, pilot: pilot)
    #endif
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      guard let state = try initialState() else {
        workspace = nil
        showStartupFailure()
        return
      }
      model = state
      sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { _ = self?.model?.pauseForBoundary() }
      }
      let menu = NSMenu()
      let appMenu = NSMenu()
      appMenu.addItem(
        withTitle: "Quit MCAT Lens", action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q")
      let file = NSMenu(title: "File")
      let log = file.addItem(
        withTitle: "Quick Log…", action: #selector(quickLog), keyEquivalent: "n")
      log.target = self
      file.addItem(
        withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
      let edit = NSMenu(title: "Edit")
      for (name, action, key) in [
        ("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
        ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
      ] {
        edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
      }
      let help = NSMenu(title: "Help")
      let report = help.addItem(
        withTitle: "View Diagnostic Report…", action: #selector(viewDiagnosticReport),
        keyEquivalent: "")
      report.target = self
      for submenu in [appMenu, file, edit, help] {
        let item = NSMenuItem()
        item.submenu = submenu
        menu.addItem(item)
      }
      NSApp.mainMenu = menu
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 940, height: 650),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
        defer: false)
      #if RA04_PERSONAL
        window.title = "MCAT Lens"
      #elseif RA04_PILOT
        window.title = "MCAT Lens · Disposable Personal-Mode Pilot"
      #else
        window.title = "MCAT Lens Open Preview · Synthetic only"
      #endif
      window.delegate = self
      window.minSize = NSSize(width: 750, height: 500)
      window.isReleasedWhenClosed = false
      window.contentViewController = NSHostingController(rootView: WorkspaceView(app: state))
      window.setContentSize(NSSize(width: 940, height: 650))
      window.center()
      self.window = window
      window.makeKeyAndOrderFront(nil)
      StartupReadiness.windowShown(window)
      NSApp.activate(ignoringOtherApps: true)
      #if PHASE1_ACCEPTANCE
        guard let folder = workspace?.folder else { exit(2) }
        #if RA04_PILOT
          if ProcessInfo.processInfo.environment["LENS_FIXTURE_STEP"] != "manual" {
            runPilotAcceptance(state, window: window, folder: folder)
          }
        #else
          runAcceptance(state, window: window, folder: folder)
        #endif
      #endif
    } catch {
      startupFacts.database = .unavailable
      diagnostics.record(.launchStore)
      showStartupFailure()
    }
  }

  @objc func viewDiagnosticReport() {
    guard let model, !previewPending, !model.busy else { return }
    previewPending = true
    Task {
      defer { previewPending = false }
      let facts = await model.diagnosticFacts()
      diagnostics.preview(diagnostics.report(facts))
    }
  }
  @objc func quickLog() {
    guard let model, model.canChangeRecords, model.editor == nil else { return }
    model.editor = EditorItem()
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if let model, model.screen == .today { Task { await model.refresh() } }
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let model else { return true }
    return !model.busy && model.pauseForBoundary() && model.flushPositions()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let model else { return .terminateNow }
    if model.busy {
      model.afterWrite = {
        sender.reply(
          toApplicationShouldTerminate: model.pauseForBoundary() && model.flushPositions())
      }
      return .terminateLater
    }
    return model.pauseForBoundary() && model.flushPositions() ? .terminateNow : .terminateCancel
  }
}
StartupReadiness.begin()
let markerPrefix = "MCATLENS_EXECUTABLE_MODE_V1="
guard LauncherMode.compiledMarker.hasPrefix(markerPrefix),
  let mode = LauncherMode(rawValue: String(LauncherMode.compiledMarker.dropFirst(markerPrefix.count))),
  mode.permitsLaunch(
    bundleIdentifier: Bundle.main.bundleIdentifier,
    declaredMode: Bundle.main.object(forInfoDictionaryKey: "LensWorkspaceMode") as? String)
else {
  FileHandle.standardError.write(Data("MCAT Lens launcher is disabled or its bundle identity is invalid.\n".utf8))
  exit(2)
}
let delegate = AppDelegate()
do {
  try delegate.acquireWorkspace()
} catch {
  FileHandle.standardError.write(Data(("Preview workspace rejected before startup. " + error.localizedDescription + "\n").utf8))
  exit(2)
}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
