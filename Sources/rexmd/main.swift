import AppKit
import Foundation
import RexmdLayout
import RexmdSetup
import RexmdViewer

let usage = """
  usage: rexmd view FILE [--debug-state PATH]
         rexmd open FILE
         rexmd setup
         rexmd uninstall
         rexmd doctor
         rexmd --version

  """

func exitWithUsage() -> Never {
  FileHandle.standardError.write(Data(usage.utf8))
  exit(2)
}

/// This executable, so the pane and the handler app run the same `rexmd` the user ran.
func ownExecutable() -> URL {
  Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
}

func installer() -> Installer {
  Installer(
    paths: .current, launchServices: SystemLaunchServices(), rexmdExecutable: ownExecutable(),
    searchPath: ProcessInfo.processInfo.environment["PATH"],
    rexConfigFile: RexKeyBlock.configFile(
      home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment))
}

/// Prints `lines`, or the error and exits 1.
func runInstallStep(_ step: () throws -> [String]) -> Never {
  do {
    for line in try step() { print(line) }
    exit(0)
  } catch let error as SetupError {
    OpenCommand.printError(error.description)
  } catch {
    OpenCommand.printError(error.localizedDescription)
  }
  exit(1)
}

/// Listens for trackpad scroll events for `seconds` through the viewer's own monitor.
@MainActor func listenForNativeScroll(seconds: TimeInterval) -> Doctor.ScrollListenResult {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  var received = false
  let monitor = NativeScrollMonitor(scale: { DisplayScale.fallback }) { _ in received = true }
  guard monitor.isInstalled else { return .monitorUnavailable }
  defer { monitor.stop() }
  print("Scroll on the trackpad now, over any window (\(Int(seconds)) s)...")
  let deadline = Date().addingTimeInterval(seconds)
  while !received, Date() < deadline {
    let until = min(deadline, Date().addingTimeInterval(0.1))
    if let event = app.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
      app.sendEvent(event)
    }
  }
  return received ? .received : .noEvents
}

@MainActor func runDoctor() -> Never {
  let rexConfigFile = RexKeyBlock.configFile(
    home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment)
  // The files installed with this rexmd, found as setup and the viewer find them, then the installation itself.
  var lines = [
    Doctor.bundledHandlerLine(executable: ownExecutable()), Doctor.mermaidLine(library: MermaidLibrary.installed()),
  ]
  lines += Doctor(paths: .current, launchServices: SystemLaunchServices(), rexConfigFile: rexConfigFile).checks()
  // Ends a pause of Rex's sidebar swipe that a rexmd no longer running left behind, then reports the guard.
  let environment = ProcessInfo.processInfo.environment
  let store = SwipeGuardStore.system(environment: environment, log: { _ in })
  let recovered = store.perform(.recover) { result in
    // Deferred for a detached window in front: the watchdog waits for a main window.
    if swipeGuardRecoveryNeedsWatchdog(result) {
      SwipeWatchdog.ensureRunning(store: store, executable: ownExecutable(), log: { _ in })
    }
  }
  lines.append(
    Doctor.swipeGuardLine(
      stored: rexSidebarSwipeSetting(), result: recovered, enabled: swipeGuardEnabled(environment: environment)))
  for line in lines { print(line.text) }
  let scroll = Doctor.nativeScroll(interactive: isatty(STDIN_FILENO) != 0) {
    listenForNativeScroll(seconds: Doctor.scrollListenSeconds)
  }
  print(scroll.text)
  lines.append(scroll)
  exit(lines.contains { $0.status == .fail } ? 1 : 0)
}

var arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "view":
  break
case "open":
  guard arguments.count == 2 else { exitWithUsage() }
  exit(
    OpenCommand.run(
      fileArgument: arguments[1], currentDirectory: FileManager.default.currentDirectoryPath, paths: .current,
      rexmdPath: ownExecutable().path, environment: ProcessInfo.processInfo.environment))
case "setup":
  guard arguments.count == 1 else { exitWithUsage() }
  runInstallStep { try installer().setup() }
case "uninstall":
  guard arguments.count == 1 else { exitWithUsage() }
  // Rex's sidebar swipe goes back on before the record of its pause is removed with the support directory.
  let released = SwipeGuardStore.system(environment: ProcessInfo.processInfo.environment, log: { _ in })
    .perform(.release)
  let swipeLines =
    released.step.change == nil ? []
    : released.applied ? ["Turned Rex's sidebar swipe back on."]
    : ["Could not turn Rex's sidebar swipe back on: choose it again in Rex's settings."]
  runInstallStep { try swipeLines + installer().uninstall() }
case SwipeWatchdog.command:
  // Hidden: started by the viewer, detached from its pane (SwipeGuardStore.swift).
  guard arguments.count == 1 else { exitWithUsage() }
  exit(SwipeWatchdog.main(paths: .current, environment: ProcessInfo.processInfo.environment))
case "doctor":
  guard arguments.count == 1 else { exitWithUsage() }
  runDoctor()
case "--version", "version":
  guard arguments.count == 1 else { exitWithUsage() }
  print("rexmd \(RexmdVersion.current)")
  exit(0)
default:
  exitWithUsage()
}

arguments.removeFirst()
var file: String?
var debugStatePath: String?
while !arguments.isEmpty {
  let argument = arguments.removeFirst()
  if argument == "--debug-state", !arguments.isEmpty {
    debugStatePath = arguments.removeFirst()
  } else if file == nil, !argument.hasPrefix("--") {
    file = argument
  } else {
    exitWithUsage()
  }
}
guard let file else { exitWithUsage() }
Viewer(file: URL(fileURLWithPath: file), debugStatePath: debugStatePath).run()
