import Foundation

/// The arguments for the `rex` command that opens `file` in a rexmd pane to the right of the focused pane. The path is
/// one argument, whatever it contains, and the viewer starts directly, without a shell.
public func openArguments(file: URL, rexmdPath: String) -> [String] {
  ["run", "--split", "right", "--label", "rexmd", "--shell", "none", "--", rexmdPath, "view", file.path]
}

/// The first executable called `name` in the colon-separated `searchPath`, or nil. Empty entries are skipped rather
/// than read as the current directory.
public func findExecutable(named name: String, searchPath: String?) -> String? {
  guard let searchPath else { return nil }
  for directory in searchPath.split(separator: ":", omittingEmptySubsequences: true) {
    let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue,
      FileManager.default.isExecutableFile(atPath: candidate)
    {
      return candidate
    }
  }
  return nil
}

/// `rexmd open FILE`: asks Rex for a split to the right of the focused pane, running `rexmd view FILE`. From a Rex
/// pane that is the focused pane of the pane's session. Elsewhere (the handler app, a terminal outside Rex) it is the
/// focused pane of the session Rex.app last focused.
public enum OpenCommand {
  /// Rex.app's preferences domain and the key where it keeps the session it last focused, as JSON
  /// `{"sessionID": "session:…"}`. Read only, and only when not run from a Rex pane.
  static let rexAppDefaultsDomain = "com.superlogical.rex"
  static let lastFocusedSessionKey = "Workspace.lastFocusedSession"

  /// The session id in Rex.app's last-focused-session record, or nil when it is not in the expected form.
  public static func sessionID(fromLastFocused data: Data) -> String? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return (object["sessionID"] as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The session Rex.app last focused, from its preferences.
  public static func rexAppLastFocusedSession() -> String? {
    switch UserDefaults(suiteName: rexAppDefaultsDomain)?.object(forKey: lastFocusedSessionKey) {
    case let data as Data: sessionID(fromLastFocused: data)
    case let text as String: sessionID(fromLastFocused: Data(text.utf8))
    default: nil
    }
  }

  /// The environment `rex` runs with. Outside a Rex pane (neither `REX_BLOCK` nor `REX_SESSION` set) `rex run` has no
  /// session to act on and refuses when there are several, so `REX_SESSION` names the one Rex.app last focused, when
  /// known.
  public static func rexEnvironment(_ environment: [String: String], lastFocusedSession: () -> String?) -> [String:
    String]
  {
    guard environment["REX_BLOCK"] == nil, environment["REX_SESSION"] == nil, let session = lastFocusedSession()
    else { return environment }
    var result = environment
    result["REX_SESSION"] = session
    return result
  }

  /// The absolute, standardized path of `argument`, relative paths taken from `currentDirectory`. Throws when there
  /// is no such file or it is a directory.
  public static func resolveFile(_ argument: String, currentDirectory: String) throws -> URL {
    let base = URL(fileURLWithPath: currentDirectory, isDirectory: true)
    let file = URL(fileURLWithPath: argument, relativeTo: base).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
      throw SetupError("no such file: \(file.path)")
    }
    guard !isDirectory.boolValue else { throw SetupError("\(file.path) is a directory, not a Markdown file") }
    return URL(fileURLWithPath: file.path)
  }

  /// The `rex` to run: the one recorded at setup while it is still there (the handler app has no shell `PATH`), else
  /// the first on `searchPath`.
  public static func rexPath(config: Config?, searchPath: String?) -> String? {
    if let recorded = config?.rexPath, FileManager.default.isExecutableFile(atPath: recorded) { return recorded }
    return findExecutable(named: "rex", searchPath: searchPath)
  }

  /// Runs the command and returns the exit status: 0 when Rex opened the pane, 1 when the file or `rex` is missing,
  /// else `rex`'s own status. Errors go to `report` (standard error by default); `rex`'s own errors pass through.
  public static func run(
    fileArgument: String, currentDirectory: String, paths: SupportPaths, rexmdPath: String,
    environment: [String: String], lastFocusedSession: () -> String? = rexAppLastFocusedSession,
    report: (String) -> Void = printError
  ) -> Int32 {
    let file: URL
    do {
      file = try resolveFile(fileArgument, currentDirectory: currentDirectory)
    } catch {
      report("\(error)")
      return 1
    }
    let config = try? Config.load(from: paths.configFile)
    guard let rex = rexPath(config: config, searchPath: environment["PATH"]) else {
      report("rex not found: run this from a Rex pane, put rex on PATH, or run \"rexmd setup\" from a Rex pane")
      return 1
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: rex)
    process.arguments = openArguments(file: file, rexmdPath: rexmdPath)
    process.environment = rexEnvironment(environment, lastFocusedSession: lastFocusedSession)
    process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
    // rex prints the new pane's id, which means nothing to the user.
    process.standardOutput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      report("cannot run \(rex): \(error.localizedDescription)")
      return 1
    }
    process.waitUntilExit()
    guard process.terminationReason == .exit else {
      report("rex was stopped by signal \(process.terminationStatus)")
      return 1
    }
    if process.terminationStatus != 0 {
      report("rex could not open the pane (exit status \(process.terminationStatus))")
    }
    return process.terminationStatus
  }

  /// Writes `rexmd: message` to standard error.
  public static func printError(_ message: String) {
    FileHandle.standardError.write(Data("rexmd: \(message)\n".utf8))
  }
}
