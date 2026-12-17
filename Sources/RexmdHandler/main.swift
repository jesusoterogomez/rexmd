import AppKit
import RexmdSetup

/// What an open needs from the config, read once per batch of files.
private struct OpenContext {
  var previousHandler: String?
  var rexmdPath: String?
}

/// rexmd-handler.app: the background app macOS asks to open Markdown files. An open sent by Rex becomes a rexmd pane
/// (`rexmd open`); any other goes to the app that handled Markdown before rexmd. A file whose open fails falls back
/// (`nextOpenStep`) until something opens it. It quits once every file is done, or 5 seconds after launch when none
/// arrived.
@MainActor final class HandlerDelegate: NSObject, NSApplicationDelegate {
  static let idleQuitSeconds = 5.0
  /// The wait after the last file before quitting, so an open arriving meanwhile is not lost to the quit.
  static let quitGraceSeconds = 0.5
  /// How long `rexmd open` may take before the file falls back to the next way of opening it.
  static let openTimeoutSeconds = 10.0

  let paths = SupportPaths.current
  let launchServices = SystemLaunchServices()
  /// Files received and not yet finished.
  private var pending = 0
  /// Bumped by every open, so a quit scheduled before it is cancelled.
  private var quitGeneration = 0

  func applicationDidFinishLaunching(_ notification: Notification) {
    scheduleQuit(after: Self.idleQuitSeconds)
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    quitGeneration += 1
    let sender = senderBundleID()
    let config: Config?
    do {
      config = try Config.load(from: paths.configFile)
    } catch {
      log("cannot read \(paths.configFile.path): \(error.localizedDescription)")
      config = nil
    }
    let context = OpenContext(previousHandler: config?.previousHandler, rexmdPath: config?.rexmdPath)
    let decision = route(
      senderBundleID: sender, previousHandler: context.previousHandler, handlerExists: handlerExists)
    // Every file counts before any starts, so an early failure cannot quit before the rest are tried.
    pending += urls.count
    for url in urls { attempt(decision, file: url, context: context) }
  }

  private func handlerExists(_ bundleID: String) -> Bool {
    launchServices.appURL(forBundleID: bundleID) != nil
  }

  /// The bundle identifier of the process that sent the open Apple Event being handled, or nil when it is not an app.
  private func senderBundleID() -> String? {
    guard
      let event = NSAppleEventManager.shared().currentAppleEvent,
      let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0
    else { return nil }
    return NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier
  }

  // MARK: Attempts

  private func attempt(_ way: OpenRoute, file: URL, context: OpenContext) {
    switch way {
    case .rexPreview:
      guard let rexmdPath = context.rexmdPath else {
        log("no config at \(paths.configFile.path), so no rexmd to run for \(file.path): run \"rexmd setup\"")
        finished(way, file: file, outcome: .failed, context: context)
        return
      }
      runRexmdOpen(rexmdPath: rexmdPath, file: file, context: context)
    case .forward(let bundleID):
      guard let app = launchServices.appURL(forBundleID: bundleID) else {
        log("\(bundleID) is no longer installed, so \(file.path) cannot go to it")
        finished(way, file: file, outcome: .failed, context: context)
        return
      }
      open(file, with: app, as: way, context: context)
    case .textEdit:
      let textEdit =
        launchServices.appURL(forBundleID: HandlerIdentity.textEditBundleID)
        ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
      open(file, with: textEdit, as: way, context: context)
    }
  }

  private func finished(_ way: OpenRoute, file: URL, outcome: OpenOutcome, context: OpenContext) {
    switch nextOpenStep(
      after: way, outcome: outcome, previousHandler: context.previousHandler, handlerExists: handlerExists)
    {
    case .done:
      fileDone()
    case .retry(let next):
      attempt(next, file: file, context: context)
    case .giveUp:
      log("nothing could open \(file.path)")
      fileDone()
    }
  }

  /// Runs `rexmd open`, giving up on it after `openTimeoutSeconds` (a hung `rex`), which counts as a failed open.
  private func runRexmdOpen(rexmdPath: String, file: URL, context: OpenContext) {
    TimedProcess.run(
      executable: URL(fileURLWithPath: rexmdPath), arguments: ["open", file.path], timeout: Self.openTimeoutSeconds
    ) { [weak self] result in
      Task { @MainActor in
        guard let self else { return }
        let opened: Bool
        switch result {
        case .finished(let status, let byExit, let message):
          opened = byExit && status == 0
          if !opened {
            let how = byExit ? "exit status \(status)" : "signal \(status)"
            self.log("rexmd open \(file.path) failed (\(how)): \(message)")
          }
        case .timedOut(let message):
          opened = false
          self.log("rexmd open \(file.path) did not finish within \(Int(Self.openTimeoutSeconds)) s: \(message)")
        case .notStarted(let reason):
          opened = false
          self.log("cannot run \(rexmdPath): \(reason)")
        }
        self.finished(.rexPreview, file: file, outcome: opened ? .opened : .failed, context: context)
      }
    }
  }

  private func open(_ file: URL, with app: URL, as way: OpenRoute, context: OpenContext) {
    NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) {
      [weak self] _, error in
      let description = error?.localizedDescription
      Task { @MainActor in
        guard let self else { return }
        if let description { self.log("cannot open \(file.path) with \(app.path): \(description)") }
        self.finished(way, file: file, outcome: description == nil ? .opened : .failed, context: context)
      }
    }
  }

  // MARK: Quitting

  private func fileDone() {
    pending -= 1
    if pending <= 0 { scheduleQuit(after: Self.quitGraceSeconds) }
  }

  /// Quits after `seconds` unless an open arrives meanwhile or files are still in progress. The only place that quits.
  private func scheduleQuit(after seconds: Double) {
    let generation = quitGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.quitGeneration == generation, self.pending <= 0 else { return }
        NSApp.terminate(nil)
      }
    }
  }

  // MARK: Log

  /// Appends a line to the shared log with the viewer's rotation (`appendLogLine`). Nothing is written when the
  /// support directory is gone (rexmd uninstalled).
  private func log(_ message: String) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: paths.directory.path, isDirectory: &isDirectory), isDirectory.boolValue
    else { return }
    let time = ISO8601DateFormatter().string(from: Date())
    appendLogLine("\(time) [\(getpid())] handler: \(message)", to: paths.log)
  }
}

let app = NSApplication.shared
let delegate = HandlerDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
