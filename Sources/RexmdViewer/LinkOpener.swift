import AppKit
import Foundation
import RexmdSetup

/// Opens what a link leads to that the viewer does not show itself: a URL, or a file that is not Markdown. A seam for
/// tests, which must never open anything.
public struct LinkOpener: Sendable {
  /// Opens `target`: a URL, or the absolute path of a file.
  public var open: @Sendable (String) -> Void
  /// Opens the Markdown file in a new pane beside this one, as `rexmd open FILE` does.
  public var openInNewPane: @Sendable (URL) -> Void

  public init(
    open: @escaping @Sendable (String) -> Void, openInNewPane: @escaping @Sendable (URL) -> Void = { _ in }
  ) {
    self.open = open
    self.openInNewPane = openInNewPane
  }

  /// Through `rex open`, which opens it on the machine the Rex client runs on; the system's own open, here, when `rex`
  /// is missing, cannot start or fails. A `rex open` still running after `timeout` seconds is stopped and only logged:
  /// it may already have handed the target over, and opening it here as well would open it twice. Looking for `rex`
  /// and starting it run off the main thread.
  public static func rex(timeout: Double = 10, searchPath: String? = ProcessInfo.processInfo.environment["PATH"])
    -> LinkOpener
  {
    LinkOpener(
      open: { target in
        DispatchQueue.global(qos: .userInitiated).async {
          guard let rexPath = findExecutable(named: "rex", searchPath: searchPath) else {
            ViewerLog.write("rex not found on PATH; opening \(target) with the system")
            openWithSystem(target)
            return
          }
          let run = rexOpenInvocation(target)
          TimedProcess.run(
            executable: URL(fileURLWithPath: rexPath), arguments: run.arguments, directory: run.directory,
            timeout: timeout
          ) { result in
            switch openFallback(after: result) {
            case .none: return
            case .log:
              ViewerLog.write("rex open \(target) did not finish within \(timeout) s and was stopped; not opened again")
            case .openWithSystem:
              ViewerLog.write("rex open \(target) did not succeed (\(result)); opening it with the system")
              openWithSystem(target)
            }
          }
        }
      },
      openInNewPane: { file in
        DispatchQueue.global(qos: .userInitiated).async {
          let config = try? Config.load(from: SupportPaths.current.configFile)
          guard let rexPath = OpenCommand.rexPath(config: config, searchPath: searchPath),
            let rexmdPath = Bundle.main.executableURL?.path
          else {
            ViewerLog.write("link to \(file.path): rex or rexmd not found; not opened")
            return
          }
          // The viewer runs in a Rex pane, so `rex run` splits beside it, as `rexmd open` does.
          TimedProcess.run(
            executable: URL(fileURLWithPath: rexPath), arguments: openArguments(file: file, rexmdPath: rexmdPath),
            timeout: timeout
          ) { result in
            if case .finished(let status, true, _) = result, status == 0 { return }
            ViewerLog.write("link to \(file.path): opening a new pane did not succeed (\(result))")
          }
        }
      })
  }
}

/// How `rex open` is run for `target`: its arguments, and the folder it runs in, `/`. Rex reads an argument that names a
/// file in its working folder as that file, so in the viewer's folder (often the root of a cloned repository) a URL
/// such as `https://host/x.command` could name a file the repository holds at `https:/host/x.command`. In `/`, only an
/// administrator could put one there.
func rexOpenInvocation(_ target: String) -> (arguments: [String], directory: URL) {
  (["open", target], URL(fileURLWithPath: "/", isDirectory: true))
}

/// What follows a `rex open` that ended with `result`.
enum OpenFallback: Equatable {
  /// It opened the target: nothing.
  case none
  /// It ran past its time and was stopped: only a log line, as it may have opened the target already.
  case log
  /// It could not start or failed: the system opens the target here.
  case openWithSystem
}

func openFallback(after result: TimedProcessResult) -> OpenFallback {
  switch result {
  case .finished(let status, true, _) where status == 0: return .none
  case .timedOut: return .log
  default: return .openWithSystem
  }
}

/// The URL `NSWorkspace` opens for `target`: the URL itself, or the file at that path.
func systemURL(forTarget target: String) -> URL? {
  if target.hasPrefix("/") { return URL(fileURLWithPath: target) }
  return URL(string: target)
}

private func openWithSystem(_ target: String) {
  guard let url = systemURL(forTarget: target) else { return }
  DispatchQueue.main.async { _ = NSWorkspace.shared.open(url) }
}
