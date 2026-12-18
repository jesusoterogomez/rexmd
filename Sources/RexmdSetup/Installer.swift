import Foundation

/// A failure to report to the user as is, one line without the `rexmd:` prefix.
public struct SetupError: Error, CustomStringConvertible, Equatable {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// `rexmd setup` and `rexmd uninstall`: make rexmd-handler.app the Markdown handler, and give the role back.
public struct Installer {
  public static let mdViewerMessage = "The previous Markdown handler was md-viewer. Run \"md-viewer uninstall\" to remove it."

  let paths: SupportPaths
  let launchServices: any LaunchServicesClient
  let rexmdExecutable: URL
  let searchPath: String?
  /// Rex's init.lua, where setup keeps `RexKeyBlock`; nil to leave Rex's config alone.
  let rexConfigFile: URL?
  /// Runs `rex config reload` after the block changes, so the running Rex takes it at once.
  let rex: any RexCommands

  /// `rexmdExecutable` is the running `rexmd`; the handler app is taken from beside it. `searchPath` is the shell's
  /// `PATH`, where `rex` is looked up. `rexConfigFile` is Rex's init.lua (`RexKeyBlock.configFile`).
  public init(
    paths: SupportPaths, launchServices: any LaunchServicesClient, rexmdExecutable: URL, searchPath: String?,
    rexConfigFile: URL? = nil, rex: any RexCommands = SystemRexCommands()
  ) {
    self.paths = paths
    self.launchServices = launchServices
    self.rexmdExecutable = rexmdExecutable
    self.searchPath = searchPath
    self.rexConfigFile = rexConfigFile
    self.rex = rex
  }

  /// The line to print after the block changed: loaded into the running Rex, or how to load it.
  private func reloadRex(rexPath: String?) -> String? {
    guard let rexPath else { return "Run \"rex config reload\" so the running Rex takes the change." }
    return rex.reloadConfig(rexPath: rexPath)
      ? nil : "Could not reload Rex's config; run \"rex config reload\" so the running Rex takes the change."
  }

  /// Copies the handler app into the support directory, registers it, records the previous handler and the paths,
  /// and makes the handler app the default for Markdown. Everything is checked before anything changes. Running it
  /// again refreshes the app and the paths and keeps the recorded handler. Returns the lines to print.
  public func setup() throws -> [String] {
    let manager = FileManager.default
    let builtApp = SupportPaths.bundledHandlerApp(besideExecutable: rexmdExecutable)
    guard manager.fileExists(atPath: builtApp.appendingPathComponent("Contents/Info.plist").path) else {
      throw SetupError(
        "\(SupportPaths.handlerAppName) not found beside rexmd in \(builtApp.deletingLastPathComponent().path): "
          + "reinstall rexmd (from a checkout, scripts/install.sh builds both) and run setup again")
    }
    guard let rexPath = findExecutable(named: "rex", searchPath: searchPath) else {
      throw SetupError("rex not found on PATH: run \"rexmd setup\" from a Rex pane")
    }

    // An unreadable config would lose the recorded handler; only a missing one is a fresh setup.
    let existing: Config?
    do {
      existing = try Config.load(from: paths.configFile)
    } catch {
      throw SetupError(
        "cannot read \(paths.configFile.path), which records the previous Markdown handler: "
          + "fix it, or delete it to start over, and run setup again")
    }

    let markdown = HandlerIdentity.markdownContentType
    let current = launchServices.defaultHandler(forContentType: markdown)
    let mdViewerWasHandler = current == HandlerIdentity.mdViewerBundleID
    let mdViewerRecorded = mdViewerWasHandler ? paths.mdViewerRecordedHandler() : nil
    let fromCurrent = previousHandlerToRecord(current: current, mdViewerRecorded: mdViewerRecorded)
    // md-viewer without a usable record: a handler rexmd recorded earlier says more than md-viewer itself.
    let mdViewerUnknown = fromCurrent == HandlerIdentity.mdViewerBundleID
    let previous =
      mdViewerUnknown ? (existing?.previousHandler ?? fromCurrent) : (fromCurrent ?? existing?.previousHandler)

    try manager.createDirectory(at: paths.directory, withIntermediateDirectories: true)
    if manager.fileExists(atPath: paths.handlerApp.path) { try manager.removeItem(at: paths.handlerApp) }
    try manager.copyItem(at: builtApp, to: paths.handlerApp)
    try launchServices.register(appAt: paths.handlerApp)
    // Recorded before the takeover, so the previous handler is never lost.
    try Config(previousHandler: previous, rexPath: rexPath, rexmdPath: rexmdExecutable.path).save(to: paths.configFile)
    try launchServices.setDefaultHandler(appAt: paths.handlerApp, forContentType: markdown)

    var messages = ["Installed \(paths.handlerApp.path) as the Markdown handler."]
    if let previous, isForwardable(previous) {
      messages.append("Markdown paths cmd+clicked in Rex open in rexmd; other opens go to \(previous).")
    } else {
      messages.append("Markdown paths cmd+clicked in Rex open in rexmd; other opens go to TextEdit.")
    }
    if mdViewerUnknown {
      messages.append(
        "The previous handler's config at \(paths.mdViewerConfigFile.path) names no earlier Markdown app; "
          + "\"rexmd uninstall\" will give the role back to \(previous ?? "TextEdit").")
    }
    if mdViewerWasHandler { messages.append(Self.mdViewerMessage) }
    if let rexConfigFile {
      do {
        try RexKeyBlock.install(in: rexConfigFile)
        messages.append(
          "Cmd-A, Cmd-F and Cmd-=/-/0 reach rexmd panes, and rexmd pauses Rex's sidebar swipe without a notice "
            + "(a marked block in \(rexConfigFile.path)).")
        if let hint = reloadRex(rexPath: rexPath) { messages.append(hint) }
      } catch {
        messages.append("Could not add rexmd's keys to \(rexConfigFile.path): \(error.localizedDescription)")
      }
    }
    return messages
  }

  /// Gives the Markdown role back to the recorded handler (TextEdit when it is gone) if rexmd still holds it, and
  /// removes the support directory with the handler app, the config and the log. Returns the lines to print.
  public func uninstall() throws -> [String] {
    let manager = FileManager.default
    let markdown = HandlerIdentity.markdownContentType
    var messages: [String] = []
    let config: Config?
    do {
      config = try Config.load(from: paths.configFile)
    } catch {
      config = nil
      messages.append("Cannot read \(paths.configFile.path); the previous Markdown handler is unknown.")
    }

    let current = launchServices.defaultHandler(forContentType: markdown)
    if current == HandlerIdentity.bundleID {
      let recorded = config?.previousHandler.flatMap { id -> (String, URL)? in
        guard id != HandlerIdentity.bundleID, let url = launchServices.appURL(forBundleID: id) else { return nil }
        return (id, url)
      }
      let textEdit = launchServices.appURL(forBundleID: HandlerIdentity.textEditBundleID).map {
        (HandlerIdentity.textEditBundleID, $0)
      }
      if let (id, url) = recorded ?? textEdit {
        try launchServices.setDefaultHandler(appAt: url, forContentType: markdown)
        messages.append("Markdown files open with \(id) again.")
      } else {
        messages.append("No app to give Markdown files back to; macOS will ask which app to use.")
      }
    } else if let current {
      messages.append("Markdown files open with \(current); left as it is.")
    }

    if manager.fileExists(atPath: paths.directory.path) {
      try manager.removeItem(at: paths.directory)
      messages.append("Removed \(paths.directory.path).")
    } else {
      messages.append("Nothing installed at \(paths.directory.path).")
    }
    if let rexConfigFile {
      do {
        if try RexKeyBlock.uninstall(from: rexConfigFile) {
          messages.append("Removed rexmd's keys from \(rexConfigFile.path).")
          let rexPath = config?.rexPath ?? findExecutable(named: "rex", searchPath: searchPath)
          if let hint = reloadRex(rexPath: rexPath) { messages.append(hint) }
        }
      } catch {
        messages.append(
          "Could not remove rexmd's keys from \(rexConfigFile.path): \(error.localizedDescription). "
            + "Delete the lines from \"-- >>> rexmd\" through \"-- <<< rexmd <<<\" by hand.")
      }
    }
    // Homebrew keeps the files in a keg under its Cellar, which `brew uninstall` removes with the links into it.
    let realDirectory = rexmdExecutable.resolvingSymlinksInPath().deletingLastPathComponent()
    if realDirectory.pathComponents.contains("Cellar") {
      messages.append("rexmd itself is still installed: run \"brew uninstall rexmd\" to remove it completely.")
    } else {
      messages.append(
        "rexmd and \(SupportPaths.handlerAppName) are still in \(realDirectory.path); "
          + "delete them to remove rexmd completely.")
    }
    return messages
  }
}
