import AppKit
import RexmdSetup

/// rexmd-handler.app: the background app macOS asks to open Markdown files. An open sent by Rex becomes a rexmd pane
/// (`rexmd open`); any other goes to the app that handled Markdown before rexmd. It quits once its opens are done, or
/// 5 seconds after launch when none arrived.
@MainActor final class HandlerDelegate: NSObject, NSApplicationDelegate {
  static let idleQuitSeconds = 5.0

  let paths = SupportPaths.current
  let launchServices = SystemLaunchServices()
  private var pending = 0
  private var receivedOpen = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleQuitSeconds) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.receivedOpen else { return }
        NSApp.terminate(nil)
      }
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    receivedOpen = true
    let sender = senderBundleID()
    let config: Config?
    do {
      config = try Config.load(from: paths.configFile)
    } catch {
      log("cannot read \(paths.configFile.path): \(error.localizedDescription)")
      config = nil
    }
    let launchServices = launchServices
    let decision = route(
      senderBundleID: sender, previousHandler: config?.previousHandler,
      handlerExists: { launchServices.appURL(forBundleID: $0) != nil })
    switch decision {
    case .rexPreview:
      guard let config else {
        log("no config at \(paths.configFile.path), so no rexmd to run: opening with TextEdit; run \"rexmd setup\"")
        openWithTextEdit(urls)
        return
      }
      for url in urls { runRexmdOpen(rexmdPath: config.rexmdPath, file: url) }
    case .forward(let bundleID):
      guard let app = launchServices.appURL(forBundleID: bundleID) else {
        openWithTextEdit(urls)
        return
      }
      open(urls, with: app)
    case .textEdit:
      openWithTextEdit(urls)
    }
  }

  /// The bundle identifier of the process that sent the open Apple Event being handled, or nil when it is not an app.
  private func senderBundleID() -> String? {
    guard
      let event = NSAppleEventManager.shared().currentAppleEvent,
      let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0
    else { return nil }
    return NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier
  }

  private func runRexmdOpen(rexmdPath: String, file: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: rexmdPath)
    process.arguments = ["open", file.path]
    let errors = Pipe()
    process.standardError = errors
    process.standardOutput = FileHandle.nullDevice
    process.terminationHandler = { [weak self] finished in
      let status = finished.terminationStatus
      let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      Task { @MainActor in
        if status != 0 { self?.log("rexmd open \(file.path) failed (\(status)): \(message)") }
        self?.finishOne()
      }
    }
    pending += 1
    do {
      try process.run()
    } catch {
      log("cannot run \(rexmdPath): \(error.localizedDescription)")
      finishOne()
    }
  }

  private func openWithTextEdit(_ urls: [URL]) {
    let textEdit =
      launchServices.appURL(forBundleID: HandlerIdentity.textEditBundleID)
      ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    open(urls, with: textEdit)
  }

  private func open(_ urls: [URL], with app: URL) {
    pending += 1
    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) {
      [weak self] _, error in
      let description = error?.localizedDescription
      Task { @MainActor in
        if let description { self?.log("cannot open with \(app.path): \(description)") }
        self?.finishOne()
      }
    }
  }

  private func finishOne() {
    pending -= 1
    if pending <= 0 { NSApp.terminate(nil) }
  }

  /// Appends a line to the shared log; failures are ignored, there is nowhere else to report them.
  private func log(_ message: String) {
    let manager = FileManager.default
    try? manager.createDirectory(at: paths.directory, withIntermediateDirectories: true)
    if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil) }
    guard let handle = try? FileHandle(forWritingTo: paths.log) else { return }
    defer { try? handle.close() }
    let time = ISO8601DateFormatter().string(from: Date())
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data("\(time) [\(getpid())] handler: \(message)\n".utf8))
  }
}

let app = NSApplication.shared
let delegate = HandlerDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
