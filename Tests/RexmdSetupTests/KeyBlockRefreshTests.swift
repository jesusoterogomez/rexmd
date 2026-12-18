import Darwin
import Foundation
@testable import RexmdSetup
import Testing

/// A scratch folder holding an init.lua and a support directory; never the real ones.
private struct Scratch {
  let root: URL
  var config: URL { root.appendingPathComponent("rex/init.lua") }
  var support: URL { root.appendingPathComponent("support") }
  var backup: URL { root.appendingPathComponent("rex/init.lua.rexmd-backup") }

  init(config contents: String?) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-refresh-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("rex"), withIntermediateDirectories: true)
    if let contents { try Data(contents.utf8).write(to: config) }
  }

  func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
  func remove() { try? FileManager.default.removeItem(at: root) }
}

/// Stands in for `rex config reload` and `rex actions`, counting the calls.
private final class FakeRexSide: @unchecked Sendable {
  var reloads = 0
  var reloadSucceeds = true
  var actionsChecks = 0
  var hasActions = true
  var lines: [String] = []
}

private func refresher(_ scratch: Scratch, _ rex: FakeRexSide, rexRunning: Bool = true) -> KeyBlockRefresher {
  KeyBlockRefresher(
    configFile: scratch.config, supportDirectory: scratch.support, isRexRunning: { rexRunning },
    reload: {
      rex.reloads += 1
      return rex.reloadSucceeds
    },
    hasSwipeActions: {
      rex.actionsChecks += 1
      return rex.hasActions
    },
    pause: { _ in }, log: { rex.lines.append($0) })
}

private let userBefore = "rex.bind(\"cmd+n\", \"new_session_here\")\n\n"
private let userAfter = "\nrex.bind(\"cmd+t\", \"tab_new\")\n"
private var upgradedConfig: String { userBefore + KeyBlockUpdateTests.unstampedCurrentBody + userAfter }

@Suite struct ConfigFileWriteTests {
  @Test func aSymlinkedConfigIsWrittenThroughAndKept() throws {
    let scratch = try Scratch(config: nil)
    defer { scratch.remove() }
    let dotfiles = scratch.root.appendingPathComponent("dotfiles/init.lua")
    try FileManager.default.createDirectory(at: dotfiles.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old\n".utf8).write(to: dotfiles)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dotfiles.path)
    try FileManager.default.createSymbolicLink(atPath: scratch.config.path, withDestinationPath: "../dotfiles/init.lua")

    try ConfigFileWrite.replace(scratch.config, expecting: Data("old\n".utf8), with: Data("new\n".utf8))

    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: scratch.config.path) == "../dotfiles/init.lua")
    #expect(try scratch.read(dotfiles) == "new\n")
    #expect(try scratch.read(scratch.backup) == "old\n")
    let permissions = try FileManager.default.attributesOfItem(atPath: dotfiles.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
  }

  /// A file changed since it was read is not written over.
  @Test func aFileChangedSinceItWasReadIsLeftAlone() throws {
    let scratch = try Scratch(config: "edited meanwhile\n")
    defer { scratch.remove() }
    #expect(throws: (any Error).self) {
      try ConfigFileWrite.replace(scratch.config, expecting: Data("old\n".utf8), with: Data("new\n".utf8))
    }
    #expect(try scratch.read(scratch.config) == "edited meanwhile\n")
    #expect(!FileManager.default.fileExists(atPath: scratch.backup.path))
  }

  @Test func aMissingConfigIsCreatedWithNoBackup() throws {
    let scratch = try Scratch(config: nil)
    defer { scratch.remove() }
    try ConfigFileWrite.replace(scratch.config, expecting: nil, with: Data("new\n".utf8))
    #expect(try scratch.read(scratch.config) == "new\n")
    #expect(!FileManager.default.fileExists(atPath: scratch.backup.path))
  }

  /// Setup and uninstall write the block the same way: through a symlink, with a backup.
  @Test func setupKeepsASymlinkedConfigAndABackup() throws {
    let scratch = try Scratch(config: nil)
    defer { scratch.remove() }
    let target = scratch.root.appendingPathComponent("dotfiles/init.lua")
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let user = "rex.bind(\"cmd+n\", \"new_session_here\")\n"
    try Data(user.utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: scratch.config, withDestinationURL: target)

    #expect(try RexKeyBlock.install(in: scratch.config))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: scratch.config.path) == target.path)
    #expect(try scratch.read(target) == user + "\n" + RexKeyBlock.block)
    #expect(try scratch.read(scratch.backup) == user)

    #expect(try RexKeyBlock.uninstall(from: scratch.config))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: scratch.config.path) == target.path)
    #expect(try scratch.read(target) == user)
    #expect(try scratch.read(scratch.backup) == user + "\n" + RexKeyBlock.block)
  }
}

@Suite struct KeyBlockRefreshTests {
  @Test func anUpgradedBlockWithTheSameKeysIsRefreshedAndRexReloaded() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    let rex = FakeRexSide()

    let outcome = refresher(scratch, rex).run()

    #expect(outcome == .refreshed && !outcome.showsNote)
    #expect(try scratch.read(scratch.config) == userBefore + RexKeyBlock.block + userAfter)
    #expect(try scratch.read(scratch.backup) == upgradedConfig)
    #expect(rex.reloads == 1 && rex.actionsChecks == 1)
    #expect(rex.lines.contains { $0.contains("refreshed") && $0.contains(scratch.config.path) })
    #expect(KeyBlockRecord.load(from: scratch.support)?.stamp == RexKeyBlock.stamp.text)
  }

  /// Once per rexmd version: a later start does nothing, even when the block went back to the old one.
  @Test func eachVersionTriesOnce() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    let rex = FakeRexSide()
    #expect(refresher(scratch, rex).run() == .refreshed)
    try Data(upgradedConfig.utf8).write(to: scratch.config)
    #expect(refresher(scratch, rex).run() == .handledBefore)
    #expect(try scratch.read(scratch.config) == upgradedConfig)
    #expect(rex.reloads == 1)
  }

  @Test func otherKeysAreLeftForSetupWithANote() throws {
    let config = upgradedConfig.replacingOccurrences(of: "rex.bind(\"cmd+f\", \"rexmd_find\")\n", with: "")
    let scratch = try Scratch(config: config)
    defer { scratch.remove() }
    let rex = FakeRexSide()

    let outcome = refresher(scratch, rex).run()

    #expect(outcome == .needsSetup && outcome.showsNote)
    #expect(try scratch.read(scratch.config) == config)
    #expect(!FileManager.default.fileExists(atPath: scratch.backup.path))
    #expect(rex.reloads == 0)
    #expect(rex.lines.contains { $0.contains("rexmd setup") })
    // The note is shown once for this version.
    #expect(refresher(scratch, rex).run() == .handledBefore)
  }

  @Test func twoBlocksAreLeftForSetup() throws {
    let config = KeyBlockUpdateTests.unstampedCurrentBody + "\n" + RexKeyBlock.block
    let scratch = try Scratch(config: config)
    defer { scratch.remove() }
    #expect(refresher(scratch, FakeRexSide()).run() == .needsSetup)
    #expect(try scratch.read(scratch.config) == config)
  }

  /// Never a block where the user has none, and nothing to do for the current block or a newer rexmd's.
  @Test func noBlockTheCurrentOneOrANewerOneAreLeftAlone() throws {
    let body = RexKeyBlock.body + "\n-- later"
    let newer = KeyBlockUpdateTests.stamped("v\(RexKeyBlock.revision + 1)-\(RexKeyBlock.hash(of: body))", body: body)
    for config in [userBefore, userBefore + RexKeyBlock.block, newer] {
      let scratch = try Scratch(config: config)
      defer { scratch.remove() }
      let rex = FakeRexSide()
      #expect(refresher(scratch, rex).run() == .nothing)
      #expect(try scratch.read(scratch.config) == config)
      #expect(rex.reloads == 0 && KeyBlockRecord.load(from: scratch.support) == nil)
    }
    let scratch = try Scratch(config: nil)
    defer { scratch.remove() }
    #expect(refresher(scratch, FakeRexSide()).run() == .nothing)
    #expect(!FileManager.default.fileExists(atPath: scratch.config.path))
  }

  /// Without Rex running there is nothing to reload into: the next viewer started in Rex tries.
  @Test func nothingHappensWhileRexIsNotRunning() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    #expect(refresher(scratch, FakeRexSide(), rexRunning: false).run() == .nothing)
    #expect(try scratch.read(scratch.config) == upgradedConfig)
    #expect(KeyBlockRecord.load(from: scratch.support) == nil)
  }

  @Test func aFailedReloadRestoresTheOldBlock() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    let rex = FakeRexSide()
    rex.reloadSucceeds = false

    let outcome = refresher(scratch, rex).run()

    #expect(outcome == .failed && outcome.showsNote)
    #expect(try scratch.read(scratch.config) == upgradedConfig)
    #expect(rex.reloads == 2)
    #expect(rex.lines.contains { $0.contains("restored") })
    #expect(KeyBlockRecord.load(from: scratch.support)?.outcome == .failed)
  }

  /// Rex reloaded, but its actions lack the sidebar swipe pair (another config is in use, say): the old block goes back,
  /// and Rex reads it again.
  @Test func missingSwipeActionsRestoreTheOldBlock() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    let rex = FakeRexSide()
    rex.hasActions = false

    #expect(refresher(scratch, rex).run() == .failed)
    #expect(try scratch.read(scratch.config) == upgradedConfig)
    #expect(rex.reloads == 2 && rex.actionsChecks == KeyBlockRefresher.actionChecks)
  }

  /// Another pane at work holds the lock: this one leaves it to that one.
  @Test func anotherPaneAtWorkIsLeftToIt() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    try FileManager.default.createDirectory(at: scratch.support, withIntermediateDirectories: true)
    let lock = open(scratch.support.appendingPathComponent("key-block.lock").path, O_RDWR | O_CREAT, 0o600)
    defer { close(lock) }
    #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
    // A second descriptor's flock conflicts with the first, even in this process.
    #expect(refresher(scratch, FakeRexSide()).run() == .busy)
    #expect(try scratch.read(scratch.config) == upgradedConfig)
  }

  @Test func onlyAFailureOrKeysForSetupShowTheNote() {
    #expect(KeyBlockRefresher.Outcome.allCases.filter(\.showsNote) == [.needsSetup, .failed])
    #expect(KeyBlockRefresher.note == "Run rexmd setup to update Rex keys")
  }
}

/// Doctor says what a viewer does with an out-of-date block, or why it leaves it to `rexmd setup`.
@Suite struct DoctorKeyBlockTests {
  private struct NoRex: RexCommands {
    func reloadConfig(rexPath: String) -> Bool { false }
    func keymap(rexPath: String) -> String? { nil }
  }

  private struct NoLaunchServices: LaunchServicesClient {
    func register(appAt url: URL) throws {}
    func defaultHandler(forContentType type: String) -> String? { nil }
    func defaultHandlerURL(forContentType type: String) -> URL? { nil }
    func setDefaultHandler(appAt url: URL, forContentType type: String) throws {}
    func appURL(forBundleID bundleID: String) -> URL? { nil }
  }

  private func line(_ scratch: Scratch) -> DoctorLine {
    Doctor(
      paths: SupportPaths(home: scratch.root), launchServices: NoLaunchServices(), rexConfigFile: scratch.config,
      rex: NoRex()
    ).rexKeysLine(scratch.config)
  }

  @Test func anEarlierBlockWithTheSameKeysIsRefreshedByTheNextViewer() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    let found = line(scratch)
    #expect(found.status == .fail && found.text.contains("out of date") && found.text.contains("next rexmd viewer"))
    #expect(found.text.contains("rexmd setup"))
  }

  @Test func aRefreshThatFailedSaysSo() throws {
    let scratch = try Scratch(config: upgradedConfig)
    defer { scratch.remove() }
    let support = SupportPaths(home: scratch.root).directory
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    #expect(KeyBlockRecord(stamp: RexKeyBlock.stamp.text, outcome: .failed, at: 0).save(to: support))
    let found = line(scratch)
    #expect(found.status == .fail && found.text.contains("could not refresh") && found.text.contains("viewer.log"))
    #expect(found.text.contains("rexmd setup"))
  }

  @Test func otherKeysAreLeftToSetup() throws {
    let config = upgradedConfig.replacingOccurrences(of: "rex.bind(\"cmd+f\", \"rexmd_find\")\n", with: "")
    let scratch = try Scratch(config: config)
    defer { scratch.remove() }
    let found = line(scratch)
    #expect(found.status == .fail && found.text.contains("keys changed") && found.text.contains("rexmd setup"))
  }

  @Test func aNewerBlockAsksForANewerRexmd() throws {
    let body = RexKeyBlock.body + "\n-- later"
    let scratch = try Scratch(
      config: KeyBlockUpdateTests.stamped("v\(RexKeyBlock.revision + 1)-\(RexKeyBlock.hash(of: body))", body: body))
    defer { scratch.remove() }
    let found = line(scratch)
    #expect(found.status == .fail && found.text.contains("newer rexmd"))
  }
}
