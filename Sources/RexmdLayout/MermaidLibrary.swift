import Foundation

/// Where the vendored Mermaid library, `mermaid.min.js`, is installed.
///
/// It is not compiled into the binary: `scripts/build-app.sh` puts it in the handler app's resources. The install puts
/// the app beside the real `rexmd` (in ~/.local/bin, or in the libexec of a Homebrew keg that bin/rexmd links to), and
/// `rexmd setup` copies it into Application Support.
public enum MermaidLibrary {
  static let fileName = "mermaid.min.js"

  /// The places looked in, in order: the handler app beside the running executable, its symlinks resolved, and the
  /// handler app `rexmd setup` installed.
  static func candidates(
    executable: URL? = Bundle.main.executableURL, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> [URL] {
    let resources = "rexmd-handler.app/Contents/Resources/" + fileName
    var places: [URL] = []
    if let executable {
      places.append(executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(resources))
    }
    places.append(home.appendingPathComponent("Library/Application Support/rexmd/" + resources))
    return places
  }

  /// The first readable file among `candidates`, without reading it.
  static func locate(in candidates: [URL] = candidates()) -> URL? {
    candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
  }

  /// The library this process draws diagrams with, or nil when none is installed. For `rexmd doctor`.
  public static func installed() -> URL? { locate() }

  /// What tells one copy of the library from another without reading it: its size and modification time, which a new
  /// version changes. Nil when `library` cannot be read.
  static func stamp(of library: URL) -> String? {
    guard FileManager.default.isReadableFile(atPath: library.path),
      let attributes = try? FileManager.default.attributesOfItem(atPath: library.path),
      let size = attributes[.size] as? NSNumber, let modified = attributes[.modificationDate] as? Date
    else { return nil }
    return "mermaid \(size.int64Value) \(modified.timeIntervalSince1970)"
  }
}
