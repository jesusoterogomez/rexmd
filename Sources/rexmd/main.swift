import AppKit
import Foundation
import RexmdSetup
import RexmdViewer

let usage = """
  usage: rexmd view FILE [--debug-state PATH]
         rexmd open FILE
         rexmd setup
         rexmd uninstall
         rexmd doctor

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
  var lines = Doctor(paths: .current, launchServices: SystemLaunchServices(), rexConfigFile: rexConfigFile).checks()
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
  runInstallStep { try installer().uninstall() }
case "doctor":
  guard arguments.count == 1 else { exitWithUsage() }
  runDoctor()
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
