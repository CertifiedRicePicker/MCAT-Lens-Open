import Foundation
import Observation
import StudyStore

struct SessionClockReading {
  let wallMS: Int64
  let awakeMS: Int64
  let continuousMS: Int64

  // The projected end uses elapsed awake time. A jump or sleep gap makes this
  // entire uncommitted span ambiguous. Previous durable spans still count.
  func span(until end: Self) -> (SessionSpan?, interrupted: Bool) {
    let awake = end.awakeMS - awakeMS
    let continuous = end.continuousMS - continuousMS
    let wall = end.wallMS - wallMS
    guard (0...86_400_000).contains(awake), wall >= 0, continuous >= awake - 2,
      abs(wall - awake) <= 2_000, continuous - awake <= 2_000
    else { return (nil, true) }
    guard awake > 0 else { return (nil, false) }
    return (SessionSpan(startMS: wallMS, endMS: wallMS + awake), false)
  }
}

@MainActor private final class SessionClock {
  private let awake = SuspendingClock.now
  private let continuous = ContinuousClock.now

  func sample() throws -> SessionClockReading {
    SessionClockReading(
      wallMS: try SessionSpan.milliseconds(.now),
      awakeMS: Self.milliseconds(awake.duration(to: .now)),
      continuousMS: Self.milliseconds(continuous.duration(to: .now)))
  }

  private static func milliseconds(_ duration: Duration) -> Int64 {
    let parts = duration.components
    return parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
  }
}

@MainActor @Observable
final class ManualSessions {
  private let io: StoreIO
  private let sample: () throws -> SessionClockReading
  private struct Pending {
    let span: SessionSpan?
    let interrupted: Bool
    let complete: Bool
    let endReading: SessionClockReading?
    var excludedMS: Int64 = 0
  }

  private var anchor: SessionClockReading?
  private var projectedStart: Int64?
  private var lastBoundary: (observed: SessionClockReading, projectedEnd: Int64)?
  private var pending: Pending?
  private(set) var draft: SessionDetail?
  private(set) var recovered = false
  private(set) var recoveredInterrupted = false
  private(set) var warning: String?
  private(set) var conflictingMS: Int64?

  init(io: StoreIO, sample: (() throws -> SessionClockReading)? = nil) throws {
    self.io = io
    self.sample = sample ?? SessionClock().sample
    try reload()
  }

  var running: Bool { anchor != nil }
  var savePending: Bool { pending != nil }

  func reload() throws {
    replaceLoadedDraft(try io.finish { try $0.unfinishedSession() })
  }

  func replaceLoadedDraft(_ value: SessionDetail?) {
    draft = value
    clearTransientState()
    recovered = draft != nil
    recoveredInterrupted = draft?.session.spanOpen == true
    warning = nil
  }

  func start(id: UUID, context: SessionContext, zone: TimeZone = .current) throws {
    guard draft == nil else { throw StudyError("Finish or discard the open session first.") }
    let now = try sample()
    draft = try io.finish {
      try $0.beginSession(id: id, context: context, at: now.wallMS, zone: zone)
    }
    anchor = now
    warning = nil
  }

  func resume() throws {
    guard let original = draft, anchor == nil else { return }
    if conflictingMS != nil { throw SessionIntervalConflict() }
    guard pending == nil else { throw StudyError("Retry or discard the unsaved checkpoint first.") }
    let now = try sample()
    draft = try io.finish { try $0.resumeSession(original) }
    // Near an adjacent boundary, continue the same wall projection so tolerated
    // drift cannot overlap the prior span. Leave independently placed time alone.
    if let boundary = lastBoundary {
      let gap = now.awakeMS - boundary.observed.awakeMS
      let sleepGap = now.continuousMS - boundary.observed.continuousMS - gap
      let expected = boundary.projectedEnd + gap
      if (0...2_000).contains(gap), (-2...2_000).contains(sleepGap),
        abs(now.wallMS - expected) <= 2_000
      {
        projectedStart = expected
      }
    }
    anchor = now
  }

  func pause() throws {
    if pending != nil {
      try persistPending()
      return
    }
    guard anchor != nil else { return }
    try transition(complete: false)
  }

  func stop() throws {
    if pending != nil { try persistPending() }
    try transition(complete: true)
  }

  func discard() throws {
    guard let draft else { return }
    try io.finish { try $0.deleteSession(draft) }
    self.draft = nil
    clearTransientState()
    warning = nil
  }

  func discardConflictingSpan() throws {
    guard let draft, let pending, let measured = conflictingMS else { return }
    self.pending = Pending(
      span: nil, interrupted: pending.interrupted,
      complete: pending.complete && draft.activeMS > 0,
      endReading: nil, excludedMS: measured)
    conflictingMS = nil
    try persistPending()
  }

  private func transition(complete: Bool) throws {
    guard let draft else { return }
    if let start = anchor {
      let end = try? sample()
      let measured = end.map { start.span(until: $0) } ?? (nil, true)
      let span = measured.0.map { span in
        let start = projectedStart ?? span.startMS
        return SessionSpan(startMS: start, endMS: start + (span.endMS - span.startMS))
      }
      pending = Pending(span: span, interrupted: measured.1, complete: complete, endReading: end)
      anchor = nil
      projectedStart = nil
    } else {
      // A draft from a previous process can have an open, unmeasured span.
      pending = Pending(
        span: nil, interrupted: draft.session.spanOpen == true,
        complete: complete, endReading: nil)
    }
    if complete, pending?.span == nil, draft.activeMS == 0 {
      if draft.session.spanOpen == true {
        pending = Pending(
          span: nil, interrupted: pending?.interrupted == true,
          complete: false, endReading: nil)
        try persistPending()
      } else {
        pending = nil
      }
      throw StudyError("There is no verified time to save. Resume or discard this session.")
    }
    try persistPending()
  }

  private func persistPending() throws {
    guard let draft, let pending else { return }
    guard conflictingMS == nil else { throw SessionIntervalConflict() }
    do {
      let result = try io.finish {
        try $0.checkpoint(
          draft, span: pending.span, interrupted: pending.interrupted,
          complete: pending.complete)
      }
      self.pending = nil
      self.draft = pending.complete ? nil : result
      if let span = pending.span, let end = pending.endReading {
        lastBoundary = (end, span.endMS)
      } else {
        lastBoundary = nil
      }
      if pending.excludedMS > 0 {
        warning =
          "Excluded \(durationLabel(pending.excludedMS)) of conflicting measured time. Previously saved time was kept."
      } else {
        warning =
          pending.interrupted
          ? "An unverified interval was excluded. Saved active time is kept." : nil
      }
      if pending.complete { clearTransientState() }
    } catch let error as SessionIntervalConflict {
      if let span = pending.span {
        conflictingMS = span.endMS - span.startMS
      }
      warning = "This measured interval overlaps saved time. Resolve the overlap to continue."
      throw error
    } catch {
      warning = "The checkpoint is unsaved. Retry the same time or explicitly discard this session."
      throw error
    }
  }

  private func clearTransientState() {
    anchor = nil
    projectedStart = nil
    lastBoundary = nil
    pending = nil
    conflictingMS = nil
    recovered = false
    recoveredInterrupted = false
  }
}

func durationLabel(_ milliseconds: Int64) -> String {
  if milliseconds > 0 && milliseconds < 1_000 { return "Less than 1 sec" }
  let seconds = milliseconds / 1_000
  let hours = seconds / 3_600
  let minutes = seconds / 60 % 60
  let remainder = seconds % 60
  let parts = [(hours, "hr"), (minutes, "min"), (remainder, "sec")].compactMap {
    value, unit in value == 0 ? nil : "\(value) \(unit)"
  }
  return parts.isEmpty ? "0 sec" : parts.joined(separator: " ")
}
