import AppKit
import CoreServices
import UniformTypeIdentifiers

/// The four LaunchServices operations setup, uninstall, doctor and the handler need. Everything that changes which
/// app opens a file goes through here, so the logic around it can be tested without touching the machine.
public protocol LaunchServicesClient {
  /// Registers the app bundle at `url` with LaunchServices.
  func register(appAt url: URL) throws
  /// The bundle identifier of the app that opens files of `type` (a uniform type identifier), or nil when none does.
  func defaultHandler(forContentType type: String) -> String?
  /// The app bundle LaunchServices launches for files of `type`, or nil when none does.
  func defaultHandlerURL(forContentType type: String) -> URL?
  /// Makes the app at `url` the one that opens files of `type`.
  func setDefaultHandler(appAt url: URL, forContentType type: String) throws
  /// Where the app with `bundleID` is installed, or nil when it is not.
  func appURL(forBundleID bundleID: String) -> URL?
}

/// LaunchServices itself.
public struct SystemLaunchServices: LaunchServicesClient {
  /// The longest wait for macOS to confirm a new default handler.
  static let setDefaultTimeout: TimeInterval = 10

  public init() {}

  public func register(appAt url: URL) throws {
    let status = LSRegisterURL(url as CFURL, true)
    guard status == noErr else {
      throw SetupError("macOS did not register \(url.path) (LaunchServices error \(status))")
    }
  }

  public func defaultHandler(forContentType type: String) -> String? {
    guard let app = defaultHandlerURL(forContentType: type) else { return nil }
    return Bundle(url: app)?.bundleIdentifier
  }

  public func defaultHandlerURL(forContentType type: String) -> URL? {
    NSWorkspace.shared.urlForApplication(toOpen: Self.contentType(type))
  }

  public func setDefaultHandler(appAt url: URL, forContentType type: String) throws {
    let outcome = Outcome()
    NSWorkspace.shared.setDefaultApplication(at: url, toOpen: Self.contentType(type)) { error in
      outcome.finish(error)
    }
    // The completion may arrive on the main queue, so the run loop turns while waiting.
    let deadline = Date().addingTimeInterval(Self.setDefaultTimeout)
    while !outcome.isFinished, Date() < deadline {
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    guard outcome.isFinished else {
      throw SetupError("macOS did not confirm \(url.lastPathComponent) as the handler for \(type) within 10 s")
    }
    if let error = outcome.error {
      throw SetupError(
        "macOS refused \(url.lastPathComponent) as the handler for \(type): \(error.localizedDescription)")
    }
  }

  public func appURL(forBundleID bundleID: String) -> URL? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
  }

  /// The declared type, or one imported under that identifier when no installed app declares it.
  static func contentType(_ identifier: String) -> UTType {
    UTType(identifier) ?? UTType(importedAs: identifier)
  }
}

/// The result of an asynchronous LaunchServices call, written on whatever thread it completes on.
private final class Outcome: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private var storedError: (any Error)?

  var isFinished: Bool { lock.withLock { finished } }
  var error: (any Error)? { lock.withLock { storedError } }

  func finish(_ error: (any Error)?) {
    lock.withLock {
      finished = true
      storedError = error
    }
  }
}
