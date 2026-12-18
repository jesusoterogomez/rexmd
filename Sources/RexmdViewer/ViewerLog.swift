import Foundation
import RexmdSetup

/// The viewer's error log, `~/Library/Application Support/rexmd/viewer.log`. Nothing the viewer logs ever reaches the
/// screen. Each line starts with an ISO 8601 time and the process id. A log over 1 MB is moved to `viewer.log.1`
/// (replacing the one before) when the next line is written.
public enum ViewerLog {
  static let maximumBytes = 1_000_000

  public static var url: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/rexmd/viewer.log")
  }

  /// Appends `message` as one line. Failures are ignored: there is nowhere else to report them.
  public static func write(_ message: String) {
    write(message, to: url)
  }

  /// Appends `message` as one line to the log at `url` (`appendLogLine`: escaped, readable by its owner only).
  static func write(_ message: String, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let time = ISO8601DateFormatter().string(from: Date())
    appendLogLine("\(time) [\(ProcessInfo.processInfo.processIdentifier)] \(message)", to: url, maximumBytes: maximumBytes)
  }
}
