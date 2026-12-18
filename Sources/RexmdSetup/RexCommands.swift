import Foundation
import os

/// The `rex` commands setup, uninstall and doctor run, as a seam for tests.
public protocol RexCommands: Sendable {
  /// `rex config reload`: makes the running Rex read init.lua again. Returns whether it succeeded.
  func reloadConfig(rexPath: String) -> Bool
  /// `rex keymap`: the keys init.lua binds as the running Rex resolves them; nil when it could not be run.
  func keymap(rexPath: String) -> String?
}

/// Runs the real `rex`, waiting at most `timeout` seconds for each command.
public struct SystemRexCommands: RexCommands {
  let timeout: Double

  public init(timeout: Double = 10) {
    self.timeout = timeout
  }

  public func reloadConfig(rexPath: String) -> Bool {
    runProcess(rexPath, ["config", "reload"], timeout: timeout).status == 0
  }

  public func keymap(rexPath: String) -> String? {
    let (status, output) = runProcess(rexPath, ["keymap"], timeout: timeout)
    return status == nil ? nil : output
  }
}

/// Runs the program at `path` (`rex`, `osascript`) with `arguments`, waiting at most `timeout` seconds; its exit status
/// (nil when it could not start or ran past the timeout) and output.
func runProcess(_ path: String, _ arguments: [String], timeout: Double) -> (status: Int32?, output: String) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = arguments
  let output = Pipe()
  process.standardOutput = output
  process.standardError = FileHandle.nullDevice
  do { try process.run() } catch { return (nil, "") }
  // Read on another thread while it runs, so a large output never blocks it on a full pipe and a hung `rex` cannot
  // hold this thread past the timeout.
  let collected = OSAllocatedUnfairLock(initialState: Data())
  let done = DispatchSemaphore(value: 0)
  let reader = output.fileHandleForReading
  DispatchQueue.global(qos: .userInitiated).async {
    let data = reader.readDataToEndOfFile()
    collected.withLock { $0 = data }
    done.signal()
  }
  guard done.wait(timeout: .now() + timeout) == .success else {
    process.terminate()
    // Reaped off this thread, so a `rex` slow to stop cannot hold it; the reader ends with the process's output.
    DispatchQueue.global(qos: .utility).async { process.waitUntilExit() }
    return (nil, "")
  }
  process.waitUntilExit()
  return (process.terminationStatus, String(decoding: collected.withLock { $0 }, as: UTF8.self))
}

extension RexKeyBlock {
  /// The keys the block binds that doctor checks the running Rex has: Cmd-A to rexmd's Select All, and Cmd-F to its Find,
  /// which a later block of another program (md-viewer's Cmd-F) can take back.
  static let checkedBindings = [("cmd+a", "rexmd_select_all"), ("cmd+f", "rexmd_find")]

  /// The checked keys that `keymap` (the output of `rex keymap`) does not bind to rexmd's actions, as `cmd+f`.
  static func keymapMissingBindings(_ keymap: String) -> [String] {
    let bound = keymap.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
    return checkedBindings.filter { key, action in
      !bound.contains { $0.count >= 2 && $0[0] == key && $0[1] == action }
    }.map(\.0)
  }

  /// Whether `file` holds the current block, as setup writes it, and no other rexmd block: an older block, an edited
  /// one, or a second one is out of date.
  static func state(of file: URL) -> State {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .missing }
    return state(of: text)
  }

  static func isInstalled(in file: URL) -> Bool { state(of: file) == .current }
}
