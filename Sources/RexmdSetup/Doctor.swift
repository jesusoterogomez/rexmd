import Foundation

/// One line of `rexmd doctor`.
public struct DoctorLine: Equatable, Sendable {
  public enum Status: Equatable, Sendable {
    case ok, fail, skipped
  }

  public var status: Status
  /// What was found, with the reason and the fix when it failed.
  public var message: String

  public init(_ status: Status, _ message: String) {
    self.status = status
    self.message = message
  }

  /// The printed line: `ok`, `FAIL` or `skip`, then the message.
  public var text: String {
    switch status {
    case .ok: "ok   \(message)"
    case .fail: "FAIL \(message)"
    case .skipped: "skip \(message)"
    }
  }
}

/// `rexmd doctor`: checks the installation and reports one line per check.
public struct Doctor {
  /// How long the native-scroll check listens.
  public static let scrollListenSeconds: TimeInterval = 3

  let paths: SupportPaths
  let launchServices: any LaunchServicesClient
  /// Rex's init.lua, for the key block check; nil leaves the check out.
  let rexConfigFile: URL?
  let rex: any RexCommands

  public init(
    paths: SupportPaths, launchServices: any LaunchServicesClient, rexConfigFile: URL? = nil,
    rex: any RexCommands = SystemRexCommands()
  ) {
    self.paths = paths
    self.launchServices = launchServices
    self.rexConfigFile = rexConfigFile
    self.rex = rex
  }

  /// The checks that need nothing from the user: the handler app is installed, it opens Markdown files, `rex` is
  /// where setup recorded it, and (with `rexConfigFile`) the running Rex sends Cmd-A to rexmd panes.
  public func checks() -> [DoctorLine] {
    [handlerAppLine(), defaultHandlerLine(), rexLine()] + (rexConfigFile.map { [rexKeysLine($0)] } ?? [])
  }

  /// The key block is in init.lua, and `rex keymap` shows Cmd-A and Cmd-F bound to rexmd's actions.
  func rexKeysLine(_ file: URL) -> DoctorLine {
    let text = (try? ConfigFileWrite.read(file)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) } ?? ""
    let block = "rexmd's key block (Cmd-A, Cmd-F, Cmd-=/-/0, sidebar swipe actions)"
    switch RexKeyBlock.update(for: text) {
    case .current: break
    case .missing:
      return DoctorLine(.fail, "\(block) is missing in \(file.path): run \"rexmd setup\"")
    case .newer:
      return DoctorLine(
        .fail,
        "\(block) in \(file.path) was written by a newer rexmd: update this rexmd, or run \"rexmd setup\" to write "
          + "this one's")
    case .needsSetup(.several):
      return DoctorLine(.fail, "\(block) in \(file.path) is out of date and there more than once: run \"rexmd setup\"")
    case .needsSetup(.keysChanged):
      return DoctorLine(
        .fail,
        "\(block) in \(file.path) is out of date and its keys changed, which viewers leave to you: "
          + "run \"rexmd setup\"")
    case .refresh:
      let record = KeyBlockRecord.load(from: paths.directory)
      if record?.stamp == RexKeyBlock.stamp.text, record?.outcome == .failed {
        return DoctorLine(
          .fail,
          "\(block) in \(file.path) is out of date, and a viewer could not refresh it (see \(paths.log.path)): "
            + "run \"rexmd setup\"")
      }
      return DoctorLine(
        .fail,
        "\(block) in \(file.path) is out of date; its keys are the same, so the next rexmd viewer started in Rex "
          + "refreshes it, or run \"rexmd setup\"")
    }
    guard let rexPath = (try? Config.load(from: paths.configFile))??.rexPath, let keymap = rex.keymap(rexPath: rexPath)
    else {
      return DoctorLine(.fail, "rexmd's key block is in \(file.path), but \"rex keymap\" could not be run to check it")
    }
    let missing = RexKeyBlock.keymapMissingBindings(keymap)
    guard missing.isEmpty else {
      let keys = missing.map { "Cmd-" + $0.dropFirst(4).uppercased() }.joined(separator: " and ")
      return DoctorLine(
        .fail,
        "rexmd's key block is in \(file.path), but Rex does not bind \(keys) to it: run \"rex config reload\", "
          + "or \"rexmd setup\" if a later block in the file binds the key")
    }
    return DoctorLine(
      .ok,
      "Rex sends Cmd-A, Cmd-F, Cmd-=/-/0 to rexmd panes and has rexmd's sidebar swipe actions "
        + "(key block in \(file.path))")
  }

  /// The handler app `rexmd setup` copies, beside the real `executable` (symlinks resolved).
  public static func bundledHandlerLine(executable: URL) -> DoctorLine {
    let app = SupportPaths.bundledHandlerApp(besideExecutable: executable)
    guard FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path) else {
      return DoctorLine(
        .fail,
        "\(SupportPaths.handlerAppName) missing beside rexmd in \(app.deletingLastPathComponent().path): "
          + "reinstall rexmd")
    }
    return DoctorLine(.ok, "\(SupportPaths.handlerAppName) beside rexmd at \(app.path)")
  }

  /// The Mermaid library diagrams are drawn with, as the viewer finds it; nil when it found none.
  public static func mermaidLine(library: URL?) -> DoctorLine {
    guard let library else {
      return DoctorLine(
        .fail,
        "Mermaid library (mermaid.min.js) not found beside rexmd or in the installed handler app, so diagrams show "
          + "as code: reinstall rexmd")
    }
    return DoctorLine(.ok, "Mermaid library at \(library.path)")
  }

  func handlerAppLine() -> DoctorLine {
    let plist = paths.handlerApp.appendingPathComponent("Contents/Info.plist")
    guard FileManager.default.fileExists(atPath: plist.path) else {
      return DoctorLine(.fail, "handler app missing at \(paths.handlerApp.path): run \"rexmd setup\"")
    }
    return DoctorLine(.ok, "handler app at \(paths.handlerApp.path)")
  }

  func defaultHandlerLine() -> DoctorLine {
    let markdown = HandlerIdentity.markdownContentType
    switch launchServices.defaultHandler(forContentType: markdown) {
    case HandlerIdentity.bundleID:
      // Several copies share the bundle id (the build directory, ~/.local/bin); only the installed one is current.
      let resolved = launchServices.defaultHandlerURL(forContentType: markdown)
      guard let resolved, resolved.resolvingSymlinksInPath().path == paths.handlerApp.resolvingSymlinksInPath().path
      else {
        return DoctorLine(
          .fail,
          "Markdown files open with another copy of the handler app, \(resolved?.path ?? "unknown"), "
            + "not \(paths.handlerApp.path): run \"rexmd setup\" again, and delete that copy if this persists")
      }
      return DoctorLine(.ok, "the handler app opens Markdown files: \(resolved.path)")
    case let other?:
      return DoctorLine(.fail, "Markdown files open with \(other), not the handler app: run \"rexmd setup\"")
    case nil:
      return DoctorLine(.fail, "no app opens Markdown files: run \"rexmd setup\"")
    }
  }

  func rexLine() -> DoctorLine {
    let config: Config?
    do {
      config = try Config.load(from: paths.configFile)
    } catch {
      return DoctorLine(.fail, "cannot read \(paths.configFile.path): run \"rexmd setup\" again")
    }
    guard let config else {
      return DoctorLine(.fail, "no config at \(paths.configFile.path), so no rex path: run \"rexmd setup\"")
    }
    guard FileManager.default.isExecutableFile(atPath: config.rexPath) else {
      return DoctorLine(.fail, "rex not found at \(config.rexPath): run \"rexmd setup\" again from a Rex pane")
    }
    return DoctorLine(.ok, "rex at \(config.rexPath)")
  }

  /// The swipe guard's line, after doctor ended any pause left behind (`result`, from `SwipeGuardStore.perform`
  /// `.recover`). `stored` is Rex's stored setting; `enabled` whether `REXMD_SWIPE_GUARD` leaves the guard on here.
  /// The switch runs Rex's own setting action through AppleScript, so it needs nothing from the key block to be quiet.
  public static func swipeGuardLine(stored: String?, result: SwipeGuardResult, enabled: Bool) -> DoctorLine {
    let owner = result.before.map { "rexmd (pid \($0.owner))" } ?? "rexmd"
    if result.step.change != nil {
      if result.deferred {
        return DoctorLine(
          .ok,
          "sidebar swipe guard: \(owner) left Rex's sidebar swipe paused, and a detached Rex window is in front: it is "
            + "turned back on once a main window is, or after a minute")
      }
      guard result.applied else {
        return DoctorLine(
          .fail,
          "sidebar swipe guard: \(owner) left Rex's sidebar swipe off and it could not be turned back on: "
            + "run \"rexmd doctor\" again with Rex running")
      }
      return DoctorLine(.ok, "sidebar swipe guard: turned Rex's sidebar swipe back on, left off by \(owner), now gone")
    }
    if let after = result.after {
      return DoctorLine(
        .ok, "sidebar swipe guard: Rex's sidebar swipe is paused by rexmd (pid \(after.owner)), the pointer is over it")
    }
    guard enabled else { return DoctorLine(.ok, "sidebar swipe guard: turned off here by REXMD_SWIPE_GUARD") }
    switch SidebarSwipe(stored: stored) {
    case .swipe:
      return DoctorLine(
        .ok,
        "sidebar swipe guard: Rex's sidebar swipe pauses while the pointer is over a diagram or a sideways-scrolling "
          + "code block, switched through AppleScript with no notice (if macOS denies it Automation for Rex, Rex "
          + "shows a notice at each switch)")
    case let setting?:
      return DoctorLine(.ok, "sidebar swipe guard: not needed, Rex's sidebar swipe is \(setting.rawValue)")
    case nil:
      return DoctorLine(.skipped, "sidebar swipe guard: Rex's sidebar swipe is \"\(stored ?? "")\", left alone")
    }
  }

  /// What listening for trackpad scroll events found.
  public enum ScrollListenResult: Equatable, Sendable {
    case received, noEvents, monitorUnavailable
  }

  /// The native-scroll check. `listen` waits for trackpad scroll events; it is only called when someone is at the
  /// terminal to scroll, so a script or pipe does not wait for nothing.
  public static func nativeScroll(interactive: Bool, listen: () -> ScrollListenResult) -> DoctorLine {
    guard interactive else {
      return DoctorLine(.skipped, "native scroll events: not checked, standard input is not a terminal")
    }
    switch listen() {
    case .received:
      return DoctorLine(.ok, "native scroll events received")
    case .noEvents:
      return DoctorLine(
        .fail,
        "no native scroll events in \(Int(scrollListenSeconds)) s: the viewer will scroll by whole wheel ticks")
    case .monitorUnavailable:
      return DoctorLine(.fail, "native scroll: could not install the event monitor")
    }
  }
}
