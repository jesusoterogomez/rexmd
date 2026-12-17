import AppKit
import Foundation
import RexmdSetup

/// Opens what a link leads to that the viewer does not show itself: a URL, or a file that is not Markdown. A seam for
/// tests, which must never open anything.
public struct LinkOpener: Sendable {
  /// Opens `target`: a URL, or the absolute path of a file.
  public var open: @Sendable (String) -> Void

  public init(open: @escaping @Sendable (String) -> Void) {
    self.open = open
  }

  /// Through `rex open`, which opens it on the machine the Rex client runs on; the system's own open, here, when `rex`
  /// is missing, fails or does not answer within `timeout` seconds. Runs off the main thread.
  public static func rex(timeout: Double = 10, searchPath: String? = ProcessInfo.processInfo.environment["PATH"])
    -> LinkOpener
  {
    LinkOpener { target in
      guard let rexPath = findExecutable(named: "rex", searchPath: searchPath) else {
        ViewerLog.write("rex not found on PATH; opening \(target) with the system")
        openWithSystem(target)
        return
      }
      TimedProcess.run(executable: URL(fileURLWithPath: rexPath), arguments: ["open", target], timeout: timeout) {
        result in
        if case .finished(let status, true, _) = result, status == 0 { return }
        ViewerLog.write("rex open \(target) did not succeed (\(result)); opening it with the system")
        openWithSystem(target)
      }
    }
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
