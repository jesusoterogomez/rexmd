import Foundation

/// What `rexmd setup` records. The paths are stored because the handler app, launched by macOS, has no shell `PATH`.
public struct Config: Codable, Equatable, Sendable {
  /// The bundle identifier of the app that opened Markdown files before rexmd, or nil when there was none.
  public var previousHandler: String?
  public var rexPath: String
  public var rexmdPath: String

  public init(previousHandler: String?, rexPath: String, rexmdPath: String) {
    self.previousHandler = previousHandler
    self.rexPath = rexPath
    self.rexmdPath = rexmdPath
  }

  /// The config at `url`, or nil when there is no file. A file that cannot be decoded throws.
  public static func load(from url: URL) throws -> Config? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
  }

  /// Writes the config atomically, readable JSON with sorted keys. The directory must exist.
  public func save(to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}
