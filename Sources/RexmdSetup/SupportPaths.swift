import Foundation

/// Where rexmd keeps its files for one user. Everything lives in one directory so `rexmd uninstall` removes it whole.
public struct SupportPaths: Sendable {
  public static let handlerAppName = "rexmd-handler.app"

  public let home: URL

  public init(home: URL) {
    self.home = home
  }

  /// The paths for the user running this process.
  public static var current: SupportPaths {
    SupportPaths(home: FileManager.default.homeDirectoryForCurrentUser)
  }

  /// `~/Library/Application Support/rexmd`.
  public var directory: URL { home.appendingPathComponent("Library/Application Support/rexmd", isDirectory: true) }
  /// The installed paths and the Markdown handler recorded at setup.
  public var configFile: URL { directory.appendingPathComponent("config.json") }
  /// The installed handler app, the one registered with macOS.
  public var handlerApp: URL { directory.appendingPathComponent(Self.handlerAppName, isDirectory: true) }
  /// The handler app installed with rexmd, the one `rexmd setup` copies into `directory`: beside the real
  /// `executable`, its symlinks resolved. Homebrew links bin/rexmd to the keg's libexec/rexmd, which has the app beside
  /// it; an install into ~/.local/bin has the binary and the app side by side.
  public static func bundledHandlerApp(besideExecutable executable: URL) -> URL {
    executable.resolvingSymlinksInPath().deletingLastPathComponent()
      .appendingPathComponent(handlerAppName, isDirectory: true)
  }

  /// The viewer's and the handler's error log.
  public var log: URL { directory.appendingPathComponent("viewer.log") }

  /// md-viewer's settings, read once at setup to find the handler it replaced. rexmd never writes there.
  public var mdViewerConfigFile: URL {
    home.appendingPathComponent("Library/Application Support/md-viewer/config.json")
  }

  /// The Markdown handler md-viewer recorded before it took over, or nil when md-viewer's config is missing or has
  /// none.
  public func mdViewerRecordedHandler() -> String? {
    guard
      let data = try? Data(contentsOf: mdViewerConfigFile),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let handlers = object["previousHandlers"] as? [String: Any]
    else { return nil }
    return handlers[HandlerIdentity.markdownContentType] as? String
  }
}
