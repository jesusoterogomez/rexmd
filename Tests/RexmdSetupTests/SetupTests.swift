import Foundation
import RexmdSetup
import Testing

// MARK: Routing

@Test func routing() {
  #expect(route(senderBundleID: "com.superlogical.rex", previousHandler: "com.cursor", handlerExists: { _ in true }) == .rexPreview)
  #expect(route(senderBundleID: "com.apple.finder", previousHandler: "com.cursor", handlerExists: { _ in true }) == .forward(bundleID: "com.cursor"))
  #expect(route(senderBundleID: nil, previousHandler: "com.gone", handlerExists: { _ in false }) == .textEdit)
  #expect(route(senderBundleID: "com.apple.finder", previousHandler: HandlerIdentity.bundleID, handlerExists: { _ in true }) == .textEdit)
}

@Test func takesOverFromMdViewer() {
  #expect(previousHandlerToRecord(current: HandlerIdentity.mdViewerBundleID, mdViewerRecorded: "com.todesktop.230313mzl4w4u92") == "com.todesktop.230313mzl4w4u92")
  #expect(previousHandlerToRecord(current: "com.apple.TextEdit", mdViewerRecorded: nil) == "com.apple.TextEdit")
  #expect(previousHandlerToRecord(current: HandlerIdentity.bundleID, mdViewerRecorded: nil) == nil)
}

@Test func openArgumentsKeepPathWhole() {
  let args = openArguments(file: URL(fileURLWithPath: "/Users/j/my notes/план.md"), rexmdPath: "/Users/j/.local/bin/rexmd")
  #expect(args == ["run", "--split", "right", "--label", "rexmd", "--shell", "none", "--", "/Users/j/.local/bin/rexmd", "view", "/Users/j/my notes/план.md"])
}

@Test func configRoundTrips() throws {
  let c = Config(previousHandler: "com.cursor", rexPath: "/x/rex", rexmdPath: "/y/rexmd")
  #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c)) == c)
}

// MARK: Routing and recording edge cases

@Test func routingEdges() {
  // Any Rex build (the server, a beta) counts as Rex.
  let beta = "com.superlogical.rex.beta"
  #expect(route(senderBundleID: beta, previousHandler: nil, handlerExists: { _ in true }) == .rexPreview)
  #expect(route(senderBundleID: "com.apple.finder", previousHandler: nil, handlerExists: { _ in true }) == .textEdit)
  // A recorded md-viewer is for uninstall only: forwarding to it could hand the open back to rexmd.
  let finder = "com.apple.finder"
  #expect(
    route(senderBundleID: finder, previousHandler: HandlerIdentity.mdViewerBundleID, handlerExists: { _ in true })
      == .textEdit)
}

@Test func mdViewerWithoutUsableRecordIsRecorded() {
  let mdViewer = HandlerIdentity.mdViewerBundleID
  #expect(previousHandlerToRecord(current: mdViewer, mdViewerRecorded: nil) == mdViewer)
  #expect(previousHandlerToRecord(current: mdViewer, mdViewerRecorded: HandlerIdentity.bundleID) == mdViewer)
  #expect(previousHandlerToRecord(current: mdViewer, mdViewerRecorded: mdViewer) == mdViewer)
  #expect(previousHandlerToRecord(current: nil, mdViewerRecorded: nil) == nil)
}

@Test func failedOpensFallBack() {
  let cursor = "com.cursor"
  func next(_ attempt: OpenRoute, _ outcome: OpenOutcome, previous: String?, exists: Bool = true) -> NextOpenStep {
    nextOpenStep(after: attempt, outcome: outcome, previousHandler: previous, handlerExists: { _ in exists })
  }
  // Opened: done, whatever the way.
  #expect(next(.rexPreview, .opened, previous: cursor) == .done)
  #expect(next(.forward(bundleID: cursor), .opened, previous: cursor) == .done)
  #expect(next(.textEdit, .opened, previous: cursor) == .done)
  // A failed preview goes to the previous handler, else TextEdit; never back to rexmd or to md-viewer.
  #expect(next(.rexPreview, .failed, previous: cursor) == .retry(.forward(bundleID: cursor)))
  #expect(next(.rexPreview, .failed, previous: cursor, exists: false) == .retry(.textEdit))
  #expect(next(.rexPreview, .failed, previous: nil) == .retry(.textEdit))
  #expect(next(.rexPreview, .failed, previous: HandlerIdentity.bundleID) == .retry(.textEdit))
  #expect(next(.rexPreview, .failed, previous: HandlerIdentity.mdViewerBundleID) == .retry(.textEdit))
  // A failed forward goes to TextEdit; a failed TextEdit gives up.
  #expect(next(.forward(bundleID: cursor), .failed, previous: cursor) == .retry(.textEdit))
  #expect(next(.textEdit, .failed, previous: cursor) == .giveUp)
}

// MARK: Fakes and helpers

/// LaunchServices with no system behind it: a table of installed apps and the current default, and a log of every
/// call that would change the machine.
private final class RecordingLaunchServices: LaunchServicesClient {
  var apps: [String: URL]
  var defaults: [String: String]
  var registered: [URL] = []
  var defaultsSet: [(app: URL, type: String)] = []
  /// Registering a bundle makes its identifier resolvable, as LaunchServices does.
  var registeredBundleID: String?

  init(apps: [String: URL] = [:], markdownDefault: String? = nil) {
    self.apps = apps
    defaults = markdownDefault.map { [HandlerIdentity.markdownContentType: $0] } ?? [:]
  }

  var changedAnything: Bool { !registered.isEmpty || !defaultsSet.isEmpty }

  func register(appAt url: URL) throws {
    registered.append(url)
    if let registeredBundleID { apps[registeredBundleID] = url }
  }

  func defaultHandler(forContentType type: String) -> String? { defaults[type] }

  /// Where the default resolves to; `resolvedOverride` stands in for LaunchServices picking another copy.
  var resolvedOverride: URL?
  func defaultHandlerURL(forContentType type: String) -> URL? {
    resolvedOverride ?? defaults[type].flatMap { apps[$0] }
  }

  func setDefaultHandler(appAt url: URL, forContentType type: String) throws {
    defaultsSet.append((url, type))
    defaults[type] = apps.first(where: { $0.value == url })?.key ?? url.lastPathComponent
  }

  func appURL(forBundleID bundleID: String) -> URL? { apps[bundleID] }
}

/// A temporary home, an install directory holding `rexmd` and the handler app, and a directory standing in for PATH
/// with an executable `rex`.
private struct Sandbox {
  let root: URL
  var home: URL { root.appendingPathComponent("home with space") }
  var bin: URL { root.appendingPathComponent("bin") }
  var pathDirectory: URL { root.appendingPathComponent("path") }
  var rexmd: URL { bin.appendingPathComponent("rexmd") }
  var rex: URL { pathDirectory.appendingPathComponent("rex") }
  var paths: SupportPaths { SupportPaths(home: home) }

  init(handlerApp: Bool = true, rex: Bool = true) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-setup-\(UUID().uuidString)")
    let manager = FileManager.default
    for dir in [home, bin, pathDirectory] { try manager.createDirectory(at: dir, withIntermediateDirectories: true) }
    manager.createFile(atPath: rexmd.path, contents: Data(), attributes: [.posixPermissions: 0o755])
    if handlerApp {
      let contents = bin.appendingPathComponent("rexmd-handler.app/Contents")
      try manager.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
      try Data("plist".utf8).write(to: contents.appendingPathComponent("Info.plist"))
    }
    if rex { manager.createFile(atPath: self.rex.path, contents: Data(), attributes: [.posixPermissions: 0o755]) }
  }

  func installer(_ launchServices: RecordingLaunchServices, executable: URL? = nil) -> Installer {
    Installer(
      paths: paths, launchServices: launchServices, rexmdExecutable: executable ?? rexmd,
      searchPath: "/nonexistent:\(pathDirectory.path)")
  }

  /// Homebrew's layout around `bin`, which stands for the keg's libexec: prefix/bin/rexmd links to the keg's
  /// bin/rexmd, which links to the rexmd beside the handler app. Returns the first link.
  func linkLikeHomebrew() throws -> URL {
    let manager = FileManager.default
    for dir in ["keg/bin", "prefix/bin"] {
      try manager.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
    }
    try manager.createSymbolicLink(
      atPath: root.appendingPathComponent("keg/bin/rexmd").path, withDestinationPath: "../../bin/rexmd")
    let linked = root.appendingPathComponent("prefix/bin/rexmd")
    try manager.createSymbolicLink(atPath: linked.path, withDestinationPath: "../../keg/bin/rexmd")
    return linked
  }

  func writeMdViewerConfig(previous: String) throws {
    try writeMdViewerConfig(
      raw: #"{"editor": "cursor --wait", "previousHandlers": {"net.daringfireball.markdown": "\#(previous)"}}"#)
  }

  func writeMdViewerConfig(raw: String) throws {
    let dir = home.appendingPathComponent("Library/Application Support/md-viewer")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(raw.utf8).write(to: dir.appendingPathComponent("config.json"))
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

private let cursorID = "com.todesktop.230313mzl4w4u92"
private let cursorURL = URL(fileURLWithPath: "/Applications/Cursor.app")
private let mdViewerURL = URL(fileURLWithPath: "/opt/homebrew/md-viewer.app")

// MARK: Setup

@Test func setupTakesOverFromMdViewer() throws {
  let box = try Sandbox()
  defer { box.remove() }
  try box.writeMdViewerConfig(previous: cursorID)
  let ls = RecordingLaunchServices(
    apps: [cursorID: cursorURL, HandlerIdentity.mdViewerBundleID: mdViewerURL],
    markdownDefault: HandlerIdentity.mdViewerBundleID)
  ls.registeredBundleID = HandlerIdentity.bundleID

  let messages = try box.installer(ls).setup()

  let paths = box.paths
  #expect(FileManager.default.fileExists(atPath: paths.handlerApp.appendingPathComponent("Contents/Info.plist").path))
  #expect(ls.registered == [paths.handlerApp])
  #expect(ls.defaultsSet.map(\.app) == [paths.handlerApp])
  #expect(ls.defaultsSet.map(\.type) == ["net.daringfireball.markdown"])
  let config = try #require(try Config.load(from: paths.configFile))
  #expect(config == Config(previousHandler: cursorID, rexPath: box.rex.path, rexmdPath: box.rexmd.path))
  #expect(messages.contains("The previous Markdown handler was md-viewer. Run \"md-viewer uninstall\" to remove it."))
}

@Test func secondSetupKeepsRecordedHandler() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  let messages = try box.installer(ls).setup()
  #expect(!messages.contains { $0.contains("md-viewer") })
  #expect(ls.defaults[HandlerIdentity.markdownContentType] == HandlerIdentity.bundleID)

  // rexmd is now the handler; running setup again must not record rexmd as the previous handler, nor lose Cursor.
  _ = try box.installer(ls).setup()
  let config = try #require(try Config.load(from: box.paths.configFile))
  #expect(config.previousHandler == cursorID)
  #expect(ls.defaultsSet.count == 2)
}

@Test func setupFindsTheHandlerAppBesideTheRealRexmdAndRecordsTheLinkRun() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let linked = try box.linkLikeHomebrew()
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID

  _ = try box.installer(ls, executable: linked).setup()

  #expect(ls.registered == [box.paths.handlerApp])
  // The link the user ran, which an upgrade keeps, not the versioned path it resolves to.
  let config = try #require(try Config.load(from: box.paths.configFile))
  #expect(config.rexmdPath == linked.path)
}

@Test func setupWithoutHandlerAppChangesNothing() throws {
  let box = try Sandbox(handlerApp: false)
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  do {
    _ = try box.installer(ls).setup()
    Issue.record("setup succeeded without a handler app")
  } catch let error as SetupError {
    #expect(error.description.contains("rexmd-handler.app"))
    #expect(error.description.contains(box.bin.path))
  }
  #expect(!ls.changedAnything)
  #expect(!FileManager.default.fileExists(atPath: box.paths.directory.path))
}

@Test func setupRecordsMdViewerWhenItsConfigSaysNothing() throws {
  let mdViewer = HandlerIdentity.mdViewerBundleID
  // Missing, malformed, and without the Markdown entry.
  for raw in [nil, "{not json", #"{"previousHandlers": {"public.plain-text": "com.x"}}"#] {
    let box = try Sandbox()
    defer { box.remove() }
    if let raw { try box.writeMdViewerConfig(raw: raw) }
    let ls = RecordingLaunchServices(apps: [mdViewer: mdViewerURL], markdownDefault: mdViewer)
    ls.registeredBundleID = HandlerIdentity.bundleID

    let messages = try box.installer(ls).setup()

    #expect(try Config.load(from: box.paths.configFile)?.previousHandler == mdViewer)
    #expect(messages.contains(Installer.mdViewerMessage))
    #expect(messages.contains { $0.contains("other opens go to TextEdit") })
    #expect(messages.contains { $0.contains(box.paths.mdViewerConfigFile.path) })
    // Uninstall gives md-viewer back.
    _ = try box.installer(ls).uninstall()
    #expect(ls.defaults[HandlerIdentity.markdownContentType] == mdViewer)
  }
}

@Test func setupKeepsEarlierRecordOverUninformativeMdViewer() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let mdViewer = HandlerIdentity.mdViewerBundleID
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL, mdViewer: mdViewerURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  // md-viewer takes the role back and records rexmd as what it replaced.
  ls.defaults[HandlerIdentity.markdownContentType] = mdViewer
  try box.writeMdViewerConfig(previous: HandlerIdentity.bundleID)

  _ = try box.installer(ls).setup()

  #expect(try Config.load(from: box.paths.configFile)?.previousHandler == cursorID)
}

@Test func setupRefusesUnreadableConfig() throws {
  let box = try Sandbox()
  defer { box.remove() }
  try FileManager.default.createDirectory(at: box.paths.directory, withIntermediateDirectories: true)
  try Data("{broken".utf8).write(to: box.paths.configFile)
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  do {
    _ = try box.installer(ls).setup()
    Issue.record("setup succeeded over an unreadable config")
  } catch let error as SetupError {
    #expect(error.description.contains(box.paths.configFile.path))
  }
  #expect(!ls.changedAnything)
  #expect(!FileManager.default.fileExists(atPath: box.paths.handlerApp.path))
  #expect(try String(contentsOf: box.paths.configFile, encoding: .utf8) == "{broken")
}

@Test func setupWithoutRexChangesNothing() throws {
  let box = try Sandbox(rex: false)
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  #expect(throws: SetupError.self) { _ = try box.installer(ls).setup() }
  #expect(!ls.changedAnything)
  #expect(!FileManager.default.fileExists(atPath: box.paths.directory.path))
}

// MARK: Uninstall

@Test func uninstallRestoresPreviousHandler() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  #expect(ls.defaults[HandlerIdentity.markdownContentType] == HandlerIdentity.bundleID)

  let messages = try box.installer(ls).uninstall()

  #expect(ls.defaultsSet.last?.app == cursorURL)
  #expect(ls.defaults[HandlerIdentity.markdownContentType] == cursorID)
  #expect(!FileManager.default.fileExists(atPath: box.paths.directory.path))
  #expect(messages.contains { $0.contains(cursorID) })
}

@Test func uninstallWithoutConfig() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  let messages = try box.installer(ls).uninstall()
  // The default belongs to another app: left alone.
  #expect(!ls.changedAnything)
  #expect(!messages.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: box.paths.directory.path))
}

@Test func uninstallSaysWhereRexmdIsLeft() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  let messages = try box.installer(ls).uninstall()
  #expect(
    messages.last
      == "rexmd and rexmd-handler.app are still in \(box.bin.path); delete them to remove rexmd completely.")

  // Installed by Homebrew: a link into a keg in the Cellar.
  let keg = box.root.appendingPathComponent("Cellar/rexmd/1.0/libexec")
  try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
  FileManager.default.createFile(atPath: keg.appendingPathComponent("rexmd").path, contents: Data())
  let linked = box.root.appendingPathComponent("rexmd")
  try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "Cellar/rexmd/1.0/libexec/rexmd")
  let brewMessages = try box.installer(ls, executable: linked).uninstall()
  #expect(brewMessages.last == "rexmd itself is still installed: run \"brew uninstall rexmd\" to remove it completely.")
}

@Test func uninstallFallsBackToTextEdit() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
  // rexmd is the handler but nothing usable was recorded: the recorded app is gone.
  let ls = RecordingLaunchServices(
    apps: [HandlerIdentity.textEditBundleID: textEdit, HandlerIdentity.bundleID: box.paths.handlerApp],
    markdownDefault: HandlerIdentity.bundleID)
  try FileManager.default.createDirectory(at: box.paths.directory, withIntermediateDirectories: true)
  let config = Config(previousHandler: "com.gone", rexPath: box.rex.path, rexmdPath: box.rexmd.path)
  try config.save(to: box.paths.configFile)

  _ = try box.installer(ls).uninstall()

  #expect(ls.defaultsSet.map(\.app) == [textEdit])
  #expect(!FileManager.default.fileExists(atPath: box.paths.directory.path))
}

@Test func uninstallTwice() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  _ = try box.installer(ls).uninstall()
  let setCount = ls.defaultsSet.count

  let messages = try box.installer(ls).uninstall()

  #expect(ls.defaultsSet.count == setCount)
  #expect(ls.defaults[HandlerIdentity.markdownContentType] == cursorID)
  #expect(messages.contains("Nothing installed at \(box.paths.directory.path)."))
}

@Test func uninstallLeavesAnotherAppsDefault() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
  let ls = RecordingLaunchServices(
    apps: [cursorID: cursorURL, HandlerIdentity.textEditBundleID: textEdit], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  // The user picks TextEdit for Markdown after setup; the config still records Cursor.
  ls.defaults[HandlerIdentity.markdownContentType] = HandlerIdentity.textEditBundleID
  let setCount = ls.defaultsSet.count

  _ = try box.installer(ls).uninstall()

  #expect(ls.defaultsSet.count == setCount)
  #expect(ls.defaults[HandlerIdentity.markdownContentType] == HandlerIdentity.textEditBundleID)
  #expect(!FileManager.default.fileExists(atPath: box.paths.directory.path))
}

// MARK: Doctor

@Test func doctorAllGood() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  let lines = Doctor(paths: box.paths, launchServices: ls).checks()
  #expect(lines.count == 3)
  #expect(lines.allSatisfy { $0.status == .ok })
  #expect(lines.allSatisfy { $0.text.hasPrefix("ok ") })
}

@Test func doctorReportsEachFailure() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)

  // Never set up: no handler app, another app handles Markdown, no config.
  var lines = Doctor(paths: box.paths, launchServices: ls).checks()
  #expect(lines.map(\.status) == [.fail, .fail, .fail])
  #expect(lines.allSatisfy { $0.text.hasPrefix("FAIL ") })
  #expect(lines[0].text.contains(box.paths.handlerApp.path))
  #expect(lines[1].text.contains(cursorID))
  #expect(lines[2].text.contains("rexmd setup"))

  // Set up, then rex moves away.
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  try FileManager.default.removeItem(at: box.rex)
  lines = Doctor(paths: box.paths, launchServices: ls).checks()
  #expect(lines.map(\.status) == [.ok, .ok, .fail])
  #expect(lines[2].text.contains(box.rex.path))

  // No default handler at all.
  ls.defaults = [:]
  lines = Doctor(paths: box.paths, launchServices: ls).checks()
  #expect(lines[1].status == .fail)
}

@Test func doctorNamesTheResolvedHandlerCopy() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  _ = try box.installer(ls).setup()
  let line = Doctor(paths: box.paths, launchServices: ls).checks()[1]
  #expect(line.status == .ok)
  #expect(line.text.hasSuffix(box.paths.handlerApp.path))

  // LaunchServices resolves the bundle id to another copy, such as the one in ~/.local/bin.
  let otherCopy = box.bin.appendingPathComponent("rexmd-handler.app")
  ls.resolvedOverride = otherCopy
  let other = Doctor(paths: box.paths, launchServices: ls).checks()[1]
  #expect(other.status == .fail)
  #expect(other.text.contains(otherCopy.path))
}

@Test func doctorFindsTheFilesInstalledBesideTheRealRexmd() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let linked = try box.linkLikeHomebrew()
  let app = box.bin.appendingPathComponent("rexmd-handler.app")

  let found = Doctor.bundledHandlerLine(executable: linked)
  #expect(found == DoctorLine(.ok, "rexmd-handler.app beside rexmd at \(app.path)"))

  try FileManager.default.removeItem(at: app)
  let missing = Doctor.bundledHandlerLine(executable: linked)
  #expect(missing.status == .fail)
  #expect(missing.message.contains(box.bin.path) && missing.message.contains("reinstall rexmd"))
}

@Test func doctorReportsTheMermaidLibrary() {
  let library = URL(fileURLWithPath: "/opt/rexmd/rexmd-handler.app/Contents/Resources/mermaid.min.js")
  #expect(Doctor.mermaidLine(library: library) == DoctorLine(.ok, "Mermaid library at \(library.path)"))
  let missing = Doctor.mermaidLine(library: nil)
  #expect(missing.status == .fail)
  #expect(missing.message.contains("mermaid.min.js") && missing.message.contains("reinstall rexmd"))
}

@Test func doctorNativeScroll() {
  var listened = false
  let skipped = Doctor.nativeScroll(interactive: false) {
    listened = true
    return .received
  }
  #expect(skipped.status == .skipped)
  #expect(!listened)
  #expect(Doctor.nativeScroll(interactive: true) { .received }.status == .ok)
  let failed = Doctor.nativeScroll(interactive: true) { .noEvents }
  #expect(failed.status == .fail)
  #expect(failed.text.hasPrefix("FAIL no native scroll events in 3 s"))
  let unavailable = Doctor.nativeScroll(interactive: true) { .monitorUnavailable }
  #expect(unavailable.text == "FAIL native scroll: could not install the event monitor")
}

// MARK: Open

@Test func openResolvesFiles() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let dir = box.root.appendingPathComponent("my notes")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let file = dir.appendingPathComponent("план.md")
  try Data("# hi".utf8).write(to: file)

  #expect(try OpenCommand.resolveFile("план.md", currentDirectory: dir.path).path == file.path)
  #expect(try OpenCommand.resolveFile("../my notes/./план.md", currentDirectory: dir.path).path == file.path)
  #expect(try OpenCommand.resolveFile(file.path, currentDirectory: "/").path == file.path)
  #expect(throws: SetupError.self) { try OpenCommand.resolveFile("missing.md", currentDirectory: dir.path) }
  #expect(throws: SetupError.self) { try OpenCommand.resolveFile(dir.path, currentDirectory: "/") }
}

@Test func openFindsRex() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let elsewhere = box.root.appendingPathComponent("elsewhere/rex")
  try FileManager.default.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
  FileManager.default.createFile(atPath: elsewhere.path, contents: Data(), attributes: [.posixPermissions: 0o755])
  let config = Config(previousHandler: nil, rexPath: elsewhere.path, rexmdPath: box.rexmd.path)

  // The recorded path wins: the handler app runs with no shell PATH.
  #expect(OpenCommand.rexPath(config: config, searchPath: box.pathDirectory.path) == elsewhere.path)
  #expect(OpenCommand.rexPath(config: config, searchPath: nil) == elsewhere.path)
  #expect(OpenCommand.rexPath(config: nil, searchPath: box.pathDirectory.path) == box.rex.path)
  try FileManager.default.removeItem(at: elsewhere)
  #expect(OpenCommand.rexPath(config: config, searchPath: box.pathDirectory.path) == box.rex.path)
  #expect(OpenCommand.rexPath(config: config, searchPath: "/nonexistent") == nil)
  #expect(findExecutable(named: "rex", searchPath: "::\(box.pathDirectory.path)") == box.rex.path)
}

@Test func openRunsRexWithWholePath() throws {
  let box = try Sandbox(rex: false)
  defer { box.remove() }
  // A stand-in rex that writes each argument on its own line and exits with the status in REXMD_TEST_STATUS.
  let log = box.root.appendingPathComponent("args.txt")
  let script = """
    #!/bin/sh
    for a in "$@"; do printf '%s\\n' "$a"; done > "\(log.path)"
    echo "block:123"
    exit ${REXMD_TEST_STATUS:-0}
    """
  FileManager.default.createFile(
    atPath: box.rex.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
  let dir = box.root.appendingPathComponent("my notes")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let file = dir.appendingPathComponent("план.md")
  try Data("# hi".utf8).write(to: file)

  var errors: [String] = []
  func open(_ argument: String, in directory: String, _ environment: [String: String]) -> Int32 {
    OpenCommand.run(
      fileArgument: argument, currentDirectory: directory, paths: box.paths, rexmdPath: box.rexmd.path,
      environment: environment, lastFocusedSession: { nil }, report: { errors.append($0) })
  }

  #expect(open("план.md", in: dir.path, ["PATH": box.pathDirectory.path]) == 0)
  #expect(errors.isEmpty)
  let written = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
  #expect(written == openArguments(file: file, rexmdPath: box.rexmd.path))

  #expect(open(file.path, in: "/", ["PATH": box.pathDirectory.path, "REXMD_TEST_STATUS": "3"]) == 3)
  #expect(errors.last?.contains("exit status 3") == true)
  #expect(open(file.path, in: "/", ["PATH": "/nonexistent"]) == 1)
  #expect(errors.last?.hasPrefix("rex not found") == true)
  #expect(open("nope.md", in: dir.path, ["PATH": box.pathDirectory.path]) == 1)
  #expect(errors.last == "no such file: \(dir.appendingPathComponent("nope.md").path)")
}

@Test func openOutsideRexTargetsTheSessionRexShows() {
  let shown = "session:01a27a25-26c9-7eb1-8ab5-5230f925d315"
  let record = Data(#"{"sessionID":"session:01a27a25-26c9-7eb1-8ab5-5230f925d315"}"#.utf8)
  #expect(OpenCommand.sessionID(fromLastFocused: record) == shown)
  #expect(OpenCommand.sessionID(fromLastFocused: Data("garbage".utf8)) == nil)
  #expect(OpenCommand.sessionID(fromLastFocused: Data(#"{"sessionID":""}"#.utf8)) == nil)

  // From a Rex pane, rex already knows the session.
  let inPane = ["PATH": "/bin", "REX_BLOCK": "block:1"]
  #expect(OpenCommand.rexEnvironment(inPane, lastFocusedSession: { shown }) == inPane)
  let named = ["REX_SESSION": "session:mine"]
  #expect(OpenCommand.rexEnvironment(named, lastFocusedSession: { shown }) == named)
  // From the handler app or another terminal, the session Rex.app last focused.
  let outside = OpenCommand.rexEnvironment(["PATH": "/bin"], lastFocusedSession: { shown })
  #expect(outside == ["PATH": "/bin", "REX_SESSION": shown])
  #expect(OpenCommand.rexEnvironment(["PATH": "/bin"], lastFocusedSession: { nil }) == ["PATH": "/bin"])
}

// MARK: Paths and config

@Test func supportPathsAndConfigFile() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let paths = box.paths
  #expect(paths.directory.path == box.home.appendingPathComponent("Library/Application Support/rexmd").path)
  #expect(paths.configFile.lastPathComponent == "config.json")
  #expect(paths.handlerApp.lastPathComponent == "rexmd-handler.app")
  #expect(paths.log.lastPathComponent == "viewer.log")
  #expect(try Config.load(from: paths.configFile) == nil)
  try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)
  let config = Config(previousHandler: nil, rexPath: "/a b/rex", rexmdPath: "/c/rexmd")
  try config.save(to: paths.configFile)
  #expect(try Config.load(from: paths.configFile) == config)
}

// MARK: Rex's key block

/// A stand-in for `rex`: records reloads and answers `rex keymap` with `keymap`.
private final class FakeRex: RexCommands, @unchecked Sendable {
  var reloads: [String] = []
  var reloadSucceeds = true
  var keymap: String?

  init(keymap: String? = nil) { self.keymap = keymap }

  func reloadConfig(rexPath: String) -> Bool {
    reloads.append(rexPath)
    return reloadSucceeds
  }

  func keymap(rexPath: String) -> String? { keymap }
}

@Test func setupAndUninstallReloadRexAfterChangingTheKeyBlock() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let initLua = box.home.appendingPathComponent(".config/rex/init.lua")
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  let rex = FakeRex()
  let installer = Installer(
    paths: box.paths, launchServices: ls, rexmdExecutable: box.rexmd, searchPath: "/nonexistent:\(box.pathDirectory.path)",
    rexConfigFile: initLua, rex: rex)
  let messages = try installer.setup()
  #expect(rex.reloads == [box.rex.path])
  #expect(messages.contains { $0.contains(initLua.path) })
  #expect(!messages.contains { $0.contains("rex config reload") })

  // A reload that fails only prints how to do it.
  rex.reloadSucceeds = false
  let uninstalled = try installer.uninstall()
  #expect(rex.reloads == [box.rex.path, box.rex.path])
  #expect(uninstalled.contains { $0.contains("rex config reload") })
  #expect(try !String(contentsOf: initLua, encoding: .utf8).contains("rexmd_select_all"))
}

/// An init.lua that cannot be read or written is reported, not passed over.
@Test func uninstallReportsAKeyBlockItCouldNotRemove() throws {
  let box = try Sandbox()
  defer { box.remove() }
  // A folder where init.lua should be: there, but not readable as a file.
  let initLua = box.home.appendingPathComponent(".config/rex/init.lua")
  try FileManager.default.createDirectory(at: initLua, withIntermediateDirectories: true)
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  let rex = FakeRex()
  let installer = Installer(
    paths: box.paths, launchServices: ls, rexmdExecutable: box.rexmd, searchPath: "/nonexistent:\(box.pathDirectory.path)",
    rexConfigFile: initLua, rex: rex)
  let messages = try installer.uninstall()
  #expect(messages.contains { $0.hasPrefix("Could not remove rexmd's keys from \(initLua.path)") })
  #expect(rex.reloads.isEmpty)
}

@Test func doctorChecksTheKeyBlockAndRexsKeymap() throws {
  let box = try Sandbox()
  defer { box.remove() }
  let initLua = box.home.appendingPathComponent(".config/rex/init.lua")
  let ls = RecordingLaunchServices(apps: [cursorID: cursorURL], markdownDefault: cursorID)
  ls.registeredBundleID = HandlerIdentity.bundleID
  let bound =
    "KEY    ACTION            ARGS  SOURCE\ncmd+a  rexmd_select_all  -     init.lua:40\ncmd+f  rexmd_find        -     init.lua:41\n"
  func keysLine(_ rex: FakeRex) -> DoctorLine {
    Doctor(paths: box.paths, launchServices: ls, rexConfigFile: initLua, rex: rex).checks().last!
  }
  // No block yet.
  _ = try box.installer(ls).setup()
  #expect(keysLine(FakeRex(keymap: bound)).status == .fail)
  _ = try Installer(
    paths: box.paths, launchServices: ls, rexmdExecutable: box.rexmd, searchPath: "/nonexistent:\(box.pathDirectory.path)",
    rexConfigFile: initLua, rex: FakeRex()
  ).setup()
  #expect(keysLine(FakeRex(keymap: bound)).status == .ok)
  // In the file but not loaded, or rex not answering.
  #expect(keysLine(FakeRex(keymap: "KEY ACTION\ncmd+f  md_viewer_find\n")).text.contains("rex config reload"))
  // Cmd-A bound but Cmd-F taken by md-viewer's block, which sits after rexmd's: the line names the key and both fixes.
  let taken = keysLine(FakeRex(keymap: "cmd+a  rexmd_select_all  -  init.lua:40\ncmd+f  md_viewer_find  -  init.lua:60\n"))
  #expect(taken.status == .fail && taken.text.contains("Cmd-F") && !taken.text.contains("Cmd-A and"))
  #expect(taken.text.contains("rex config reload") && taken.text.contains("rexmd setup"))
  #expect(keysLine(FakeRex(keymap: nil)).status == .fail)
  // A second block (an earlier version's) is out of date even beside the current one.
  let installed = try String(contentsOf: initLua, encoding: .utf8)
  try (installed + "\n-- >>> rexmd: Cmd-A and Cmd-=/-/0 in rexmd panes >>>\nlocal x = 1\n-- <<< rexmd <<<\n").write(
    to: initLua, atomically: true, encoding: .utf8)
  let twice = keysLine(FakeRex(keymap: bound))
  #expect(twice.status == .fail && twice.text.contains("out of date") && twice.text.contains("rexmd setup"))
  // Without an init.lua to check, doctor keeps its three lines.
  #expect(Doctor(paths: box.paths, launchServices: ls).checks().count == 3)
}
