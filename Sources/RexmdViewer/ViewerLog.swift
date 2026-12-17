import Foundation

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

  static func write(_ message: String, to url: URL) {
    let manager = FileManager.default
    try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maximumBytes {
      let old = url.appendingPathExtension("1")
      try? manager.removeItem(at: old)
      try? manager.moveItem(at: url, to: old)
    }
    let time = ISO8601DateFormatter().string(from: Date())
    let line = Data("\(time) [\(ProcessInfo.processInfo.processIdentifier)] \(message)\n".utf8)
    if !manager.fileExists(atPath: url.path) {
      manager.createFile(atPath: url.path, contents: nil)
    }
    guard let handle = try? FileHandle(forWritingTo: url) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: line)
  }
}
