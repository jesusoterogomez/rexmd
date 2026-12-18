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

  /// Runs `executable` with `arguments`, in `directory` (this process's working folder when nil), and calls
  /// `completion` once, on a background queue, when it ends or after `timeout` seconds, whichever comes first.
  public static func run(
    executable: URL, arguments: [String], directory: URL? = nil, timeout: Double,
    completion: @escaping @Sendable (TimedProcessResult) -> Void
  ) {
    TimedProcess().start(
      executable: executable, arguments: arguments, directory: directory, timeout: timeout, completion: completion)
  }

  private func start(
    executable: URL, arguments: [String], directory: URL?, timeout: Double,
    completion: @escaping @Sendable (TimedProcessResult) -> Void
  ) {
    process.executableURL = executable
    process.arguments = arguments
    if let directory { process.currentDirectoryURL = directory }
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

/// Appends `line` and a newline to the log at `url`, creating it when missing, readable by its owner only. A log over
/// `maximumBytes` is first moved to `<name>.1`, replacing the one before: the viewer's policy for `viewer.log`, which
/// the handler shares, so neither drops the other's lines. What is logged often comes from a document (a link's
/// destination, a file's name), so the line is written escaped (`logEscaped`): it stays one line and hides nothing.
/// Failures are ignored: there is nowhere else to report them.
public func appendLogLine(_ line: String, to url: URL, maximumBytes: Int = 1_000_000) {
  let manager = FileManager.default
  let attributes = try? manager.attributesOfItem(atPath: url.path)
  if let size = attributes?[.size] as? Int, size > maximumBytes {
    let old = url.appendingPathExtension("1")
    try? manager.removeItem(at: old)
    try? manager.moveItem(at: url, to: old)
  } else if let permissions = attributes?[.posixPermissions] as? Int, permissions & 0o077 != 0 {
    // A log made before logs were private.
    try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
  if !manager.fileExists(atPath: url.path) {
    manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
  }
  guard let handle = try? FileHandle(forWritingTo: url) else { return }
  defer { try? handle.close() }
  _ = try? handle.seekToEnd()
  try? handle.write(contentsOf: Data((logEscaped(line) + "\n").utf8))
}

/// Whether `scalar` is a control character or an invisible format character: a bidi override, embedding, isolate or
/// mark, a zero-width space, a soft hyphen, a byte order mark, a line or paragraph separator. Any of them can make text
/// read as other text, or one line as two. The zero-width joiner is not one: emoji are built with it.
public func isInvisibleControl(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar.properties.generalCategory {
  case .control, .lineSeparator, .paragraphSeparator: true
  case .format: scalar != "\u{200D}"
  default: false
  }
}

/// `text` with `\n`, `\r` and `\t` written as such and every other `isInvisibleControl` character as `\u{XXXX}`.
public func logEscaped(_ text: String) -> String {
  guard text.unicodeScalars.contains(where: isInvisibleControl) else { return text }
  var escaped = ""
  for scalar in text.unicodeScalars {
    switch scalar {
    case "\n": escaped += "\\n"
    case "\r": escaped += "\\r"
    case "\t": escaped += "\\t"
    case _ where isInvisibleControl(scalar): escaped += "\\u{" + String(format: "%02X", scalar.value) + "}"
    default: escaped.unicodeScalars.append(scalar)
    }
  }
  return escaped
}
