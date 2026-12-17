import Foundation
import os

/// How a `TimedProcess` run ended, with what the process wrote to standard error.
public enum TimedProcessResult: Equatable, Sendable {
  /// It exited, or was stopped by a signal (`status` is then the signal number).
  case finished(status: Int32, byExit: Bool, standardError: String)
  /// It was still running after the time limit and was terminated.
  case timedOut(standardError: String)
  /// It could not be started.
  case notStarted(reason: String)
}

/// Runs a program with standard output discarded, collecting standard error as it comes (so a process that writes
/// more than a pipe holds is never blocked on it), and terminating it when it runs past a time limit.
public final class TimedProcess: @unchecked Sendable {
  private let process = Process()
  private let errors = Pipe()
  /// Standard error so far, and whether the result has been handed over; used under `lock` only.
  private struct State {
    var standardError = Data()
    var isDone = false
  }
  private let state = OSAllocatedUnfairLock(initialState: State())

  private init() {}

  /// Runs `executable` with `arguments` and calls `completion` once, on a background queue, when it ends or after
  /// `timeout` seconds, whichever comes first.
  public static func run(
    executable: URL, arguments: [String], timeout: Double,
    completion: @escaping @Sendable (TimedProcessResult) -> Void
  ) {
    TimedProcess().start(executable: executable, arguments: arguments, timeout: timeout, completion: completion)
  }

  private func start(
    executable: URL, arguments: [String], timeout: Double, completion: @escaping @Sendable (TimedProcessResult) -> Void
  ) {
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    errors.fileHandleForReading.readabilityHandler = { [self] handle in
      let data = handle.availableData
      state.withLock { $0.standardError.append(data) }
    }
    process.terminationHandler = { [self] finished in
      errors.fileHandleForReading.readabilityHandler = nil
      let rest = errors.fileHandleForReading.readDataToEndOfFile()
      let result = state.withLock { state -> TimedProcessResult? in
        state.standardError.append(rest)
        guard !state.isDone else { return nil }
        state.isDone = true
        return .finished(
          status: finished.terminationStatus, byExit: finished.terminationReason == .exit,
          standardError: Self.text(state.standardError))
      }
      if let result { completion(result) }
    }
    do {
      try process.run()
    } catch {
      errors.fileHandleForReading.readabilityHandler = nil
      state.withLock { $0.isDone = true }
      completion(.notStarted(reason: error.localizedDescription))
      return
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
      let result = state.withLock { state -> TimedProcessResult? in
        guard !state.isDone else { return nil }
        state.isDone = true
        return .timedOut(standardError: Self.text(state.standardError))
      }
      guard let result else { return }
      process.terminate()
      completion(result)
    }
  }

  private static func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// Appends `line` and a newline to the log at `url`, creating it when missing. A log over `maximumBytes` is first
/// moved to `<name>.1`, replacing the one before: the viewer's policy for `viewer.log`, which the handler shares, so
/// neither drops the other's lines. Failures are ignored: there is nowhere else to report them.
public func appendLogLine(_ line: String, to url: URL, maximumBytes: Int = 1_000_000) {
  let manager = FileManager.default
  if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maximumBytes {
    let old = url.appendingPathExtension("1")
    try? manager.removeItem(at: old)
    try? manager.moveItem(at: url, to: old)
  }
  if !manager.fileExists(atPath: url.path) { manager.createFile(atPath: url.path, contents: nil) }
  guard let handle = try? FileHandle(forWritingTo: url) else { return }
  defer { try? handle.close() }
  _ = try? handle.seekToEnd()
  try? handle.write(contentsOf: Data((line + "\n").utf8))
}
