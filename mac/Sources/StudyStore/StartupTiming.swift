import Dispatch
import Foundation

/// Opt-in elapsed startup timings. Events carry fixed labels and no store data.
public enum StartupTiming {
  private static let enabled = ProcessInfo.processInfo.environment["MCATLENS_STARTUP_TIMING"] == "1"

  public static func begin() -> UInt64? {
    enabled ? DispatchTime.now().uptimeNanoseconds : nil
  }

  public static func finish(_ event: String, since start: UInt64?) {
    guard let start else { return }
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    FileHandle.standardError.write(Data("MCATLENS_TIMING \(event) \(elapsed)\n".utf8))
  }

  static func measure<T>(_ event: String, _ work: () throws -> T) rethrows -> T {
    let start = begin()
    defer { finish(event, since: start) }
    return try work()
  }
}
