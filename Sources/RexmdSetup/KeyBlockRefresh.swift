import Darwin
import Foundation

/// Writing Rex's init.lua without losing it: the old bytes go to one rolling backup beside it
/// (`init.lua.rexmd-backup`), and the new bytes replace the file in one rename, so Rex never reads half a file. A
/// symlinked init.lua (a dotfiles repository, say) is written through: the file it points to changes, the link stays.
enum ConfigFileWrite {
  /// The backup of `file`, beside the path as named (beside the link, for a symlink).
  static func backupFile(for file: URL) -> URL {
    file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".rexmd-backup")
  }

  /// The file `file` names: itself, or the end of its chain of symlinks.
  static func target(of file: URL) -> URL {
    var current = file
    for _ in 0..<32 {
      guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else {
        return current
      }
      current =
        destination.hasPrefix("/")
        ? URL(fileURLWithPath: destination)
        : current.deletingLastPathComponent().appendingPathComponent(destination).standardizedFileURL
    }
    return current
  }

  /// The bytes of `file` (through symlinks); nil when there is no file. Anything else that cannot be read throws.
  static func read(_ file: URL) throws -> Data? {
    let target = target(of: file)
    guard FileManager.default.fileExists(atPath: target.path) else { return nil }
    return try Data(contentsOf: target)
  }

  /// Replaces what `file` holds, `old` (nil for no file), with `new`: throws, changing nothing, when the file no longer
  /// holds `old`. With `backup`, `old` is first written to `backupFile(for:)`. The file keeps its permissions.
  static func replace(_ file: URL, expecting old: Data?, with new: Data, backup: Bool = true) throws {
    let manager = FileManager.default
    let target = target(of: file)
    guard try read(file) == old else {
      throw SetupError("\(file.path) changed while rexmd was writing it; it is left as it is")
    }
    try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    if backup, let old { try old.write(to: backupFile(for: file), options: .atomic) }
    let permissions = (try? manager.attributesOfItem(atPath: target.path))?[.posixPermissions] as? Int
    let temporary = target.deletingLastPathComponent()
      .appendingPathComponent(".\(target.lastPathComponent).rexmd-\(UUID().uuidString)")
    try new.write(to: temporary, options: .withoutOverwriting)
    do {
      if let permissions { try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path) }
      guard rename(temporary.path, target.path) == 0 else {
        throw SetupError("cannot replace \(target.path): \(String(cString: strerror(errno)))")
      }
    } catch {
      try? manager.removeItem(at: temporary)
      throw error
    }
  }
}

/// What the latest refresh decided, `key-block.json` in the support directory: for which stamp (this rexmd's), what
/// came of it, and when (seconds since 1970). A viewer acts once per stamp, so many panes starting together, or one
/// opened again and again, neither race nor repeat the note.
public struct KeyBlockRecord: Codable, Equatable, Sendable {
  public var stamp: String
  public var outcome: KeyBlockRefresher.Outcome
  public var at: Double

  static func file(in directory: URL) -> URL { directory.appendingPathComponent("key-block.json") }

  /// The record in `directory`; nil when there is none or it cannot be read.
  public static func load(from directory: URL) -> KeyBlockRecord? {
    guard let data = try? Data(contentsOf: file(in: directory)) else { return nil }
    return try? JSONDecoder().decode(KeyBlockRecord.self, from: data)
  }

  func save(to directory: URL) -> Bool {
    guard let data = try? JSONEncoder().encode(self) else { return false }
    return (try? data.write(to: Self.file(in: directory), options: .atomic)) != nil
  }
}

/// Brings an earlier rexmd's key block in init.lua up to date at a viewer's start, when only its actions changed
/// (`RexKeyBlock.update`), so an upgrade needs no `rexmd setup` for them. Under an exclusive lock in the support
/// directory, once per stamp: it replaces the block alone (`RexKeyBlock.refreshed`) with a backup
/// (`ConfigFileWrite`), reloads Rex's config, and checks that Rex has the block's sidebar swipe actions; when any step
/// fails it puts the old file back and reloads again. A block whose keys changed, or more than one block, is left for
/// `rexmd setup`, and so is any failure: the viewer then shows `note`. A config with no rexmd block is never touched.
/// Blocking, for a background queue; everything it does goes to `log`.
public struct KeyBlockRefresher: Sendable {
  public enum Outcome: String, Codable, Sendable, CaseIterable {
    /// No block, the current one, a newer rexmd's, or Rex not running: nothing to do.
    case nothing
    /// Another viewer holds the lock and does it.
    case busy
    /// This stamp was handled before, by this pane or another.
    case handledBefore
    /// The block was replaced and Rex has its actions.
    case refreshed
    /// The block's keys changed, or there are several blocks: left for `rexmd setup`.
    case needsSetup
    /// The refresh was tried and undone.
    case failed

    /// Whether the viewer shows `note` for it.
    public var showsNote: Bool { self == .needsSetup || self == .failed }
  }

  /// What the viewer's bar says when the block is left for `rexmd setup`.
  public static let note = "Run rexmd setup to update Rex keys"
  /// How many times `rex actions` is asked for the swipe actions after a reload, `actionPauseSeconds` apart.
  static let actionChecks = 3
  static let actionPauseSeconds = 0.2

  let configFile: URL
  let supportDirectory: URL
  let isRexRunning: @Sendable () -> Bool
  /// `rex config reload`; whether it succeeded.
  let reload: @Sendable () -> Bool
  /// Whether `rex actions` lists both of the block's sidebar swipe actions.
  let hasSwipeActions: @Sendable () -> Bool
  let pause: @Sendable (Double) -> Void
  let now: @Sendable () -> Double
  let log: @Sendable (String) -> Void

  public init(
    configFile: URL, supportDirectory: URL, isRexRunning: @escaping @Sendable () -> Bool,
    reload: @escaping @Sendable () -> Bool, hasSwipeActions: @escaping @Sendable () -> Bool,
    pause: @escaping @Sendable (Double) -> Void = { Thread.sleep(forTimeInterval: $0) },
    now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
    log: @escaping @Sendable (String) -> Void
  ) {
    self.configFile = configFile
    self.supportDirectory = supportDirectory
    self.isRexRunning = isRexRunning
    self.reload = reload
    self.hasSwipeActions = hasSwipeActions
    self.pause = pause
    self.now = now
    self.log = log
  }

  var lockFile: URL { supportDirectory.appendingPathComponent("key-block.lock") }

  /// Refreshes the block when it may, once per stamp. Returns what came of it.
  public func run() -> Outcome {
    // A quick look first, so a config with nothing to do costs one read and no lock.
    guard needsAction(), isRexRunning() else { return .nothing }
    try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
    let lock = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard lock >= 0 else { return .busy }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return .busy }
    defer { flock(lock, LOCK_UN) }

    let stamp = RexKeyBlock.stamp.text
    if KeyBlockRecord.load(from: supportDirectory)?.stamp == stamp { return .handledBefore }
    // Read again under the lock: another viewer may have refreshed it meanwhile.
    guard let old = try? ConfigFileWrite.read(configFile) else { return .nothing }
    let outcome: Outcome
    switch RexKeyBlock.update(for: String(decoding: old, as: UTF8.self)) {
    case .missing, .current, .newer:
      return .nothing
    case .needsSetup(let reason):
      log(
        "rexmd's block in \(configFile.path) "
          + (reason == .several ? "is there more than once" : "binds other keys than this rexmd's")
          + "; left for \"rexmd setup\"")
      outcome = .needsSetup
    case .refresh:
      outcome = refresh(old)
    }
    if !KeyBlockRecord(stamp: stamp, outcome: outcome, at: now()).save(to: supportDirectory) {
      log("could not record the refresh in \(KeyBlockRecord.file(in: supportDirectory).path)")
    }
    return outcome
  }

  /// Whether init.lua holds a block a viewer acts on.
  private func needsAction() -> Bool {
    guard let data = try? ConfigFileWrite.read(configFile) else { return false }
    switch RexKeyBlock.update(for: String(decoding: data, as: UTF8.self)) {
    case .missing, .current, .newer: return false
    case .refresh, .needsSetup: return true
    }
  }

  private func refresh(_ old: Data) -> Outcome {
    let path = configFile.path
    guard let new = RexKeyBlock.refreshed(old) else {
      log("\(path) is not UTF-8 text; rexmd's block is left for \"rexmd setup\"")
      return .failed
    }
    do {
      try ConfigFileWrite.replace(configFile, expecting: old, with: new)
    } catch {
      log("could not refresh rexmd's block in \(path): \(error); left for \"rexmd setup\"")
      return .failed
    }
    let backup = ConfigFileWrite.backupFile(for: configFile).path
    log("refreshed rexmd's block in \(path) to \(RexKeyBlock.stamp.text) (its keys are unchanged); backup in \(backup)")
    let problem: String
    if !reload() {
      problem = "\"rex config reload\" failed"
    } else if !swipeActionsArrive() {
      problem = "Rex does not list rexmd's sidebar swipe actions after reloading"
    } else {
      log("Rex reloaded its config and has rexmd's sidebar swipe actions")
      return .refreshed
    }
    do {
      try ConfigFileWrite.replace(configFile, expecting: new, with: old, backup: false)
      log("\(problem); restored the earlier \(path) and left the block for \"rexmd setup\"")
    } catch {
      log("\(problem), and the earlier \(path) could not be put back (\(error)): it is in \(backup)")
    }
    if !reload() { log("\"rex config reload\" failed after the restore") }
    return .failed
  }

  /// Whether `rex actions` lists the swipe actions, asked a few times: a reload may take a moment to show.
  private func swipeActionsArrive() -> Bool {
    for attempt in 0..<Self.actionChecks {
      if attempt > 0 { pause(Self.actionPauseSeconds) }
      if hasSwipeActions() { return true }
    }
    return false
  }
}

extension KeyBlockRefresher {
  /// The refresher for this user: Rex's init.lua as Rex finds it (`RexKeyBlock.configFile`), the support directory, and
  /// the `rex` setup recorded (else the first on `PATH`), each command given a few seconds.
  public static func system(
    paths: SupportPaths = .current, environment: [String: String], log: @escaping @Sendable (String) -> Void
  ) -> KeyBlockRefresher {
    let rex: @Sendable () -> String? = { systemRexPath(paths: paths, environment: environment) }
    return KeyBlockRefresher(
      configFile: RexKeyBlock.configFile(home: paths.home, environment: environment),
      supportDirectory: paths.directory, isRexRunning: rexIsRunning,
      reload: {
        guard let path = rex() else { return false }
        return runProcess(path, ["config", "reload"], timeout: 5).status == 0
      },
      hasSwipeActions: {
        guard let path = rex() else { return false }
        let (status, output) = runProcess(path, ["actions", "--json"], timeout: 2)
        return status == 0 && swipeSwitchRoute(serverActions: Data(output.utf8)) == .appleScript
      },
      log: log)
  }
}
