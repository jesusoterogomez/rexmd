import Foundation
import RexmdTerminal

/// With `REXMD_INPUT_TRACE=1`, every read of input is appended to `~/Library/Application Support/rexmd/input-trace.log`:
/// the bytes, escaped, and the events they were parsed into. For finding out what the terminal sends for a key.
struct InputTrace {
  static var url: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/rexmd/input-trace.log")
  }

  /// A trace when the environment asks for one, else nil.
  static func fromEnvironment() -> InputTrace? {
    ProcessInfo.processInfo.environment["REXMD_INPUT_TRACE"] == "1" ? InputTrace() : nil
  }

  func record(_ bytes: ArraySlice<UInt8>, events: [InputEvent]) {
    // Mouse motion floods the trace; only motion-free reads, or reads with other events, are kept.
    let isMotionOnly = !events.isEmpty && events.allSatisfy {
      if case .mouse(let mouse) = $0 { mouse.kind == .move } else { false }
    }
    guard !isMotionOnly else { return }
    let line = "\(Self.escaped(bytes)) -> \(events.map { "\($0)" }.joined(separator: ", "))"
    ViewerLog.write(line, to: Self.url)
  }

  /// Something the viewer did with input, such as a press on the path and whether Cmd was held.
  func note(_ text: String) {
    ViewerLog.write(text, to: Self.url)
  }

  /// A new pane size, as the viewer read it: shows whether the terminal resizes the pane during a divider drag or only
  /// at its end.
  func recordSize(_ size: PaneSize) {
    ViewerLog.write("size \(size.columns)x\(size.rows) \(size.widthPx)x\(size.heightPx)px", to: Self.url)
  }

  /// `bytes` with ESC as `\e` and other control bytes and non-ASCII bytes as `\xNN`.
  static func escaped(_ bytes: ArraySlice<UInt8>) -> String {
    bytes.map { byte -> String in
      switch byte {
      case 0x1B: return "\\e"
      case 0x20...0x7E: return String(UnicodeScalar(byte))
      default: return String(format: "\\x%02X", byte)
      }
    }.joined()
  }
}
