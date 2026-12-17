import AppKit
import CoreGraphics
import os

/// `DisplayScale.measure()` run once on a background queue at launch, while the file is parsed, so the first paint
/// does not wait for the window list.
final class LaunchScale: Sendable {
  private let measured = OSAllocatedUnfairLock<Double?>(initialState: nil)
  private let done = DispatchSemaphore(value: 0)

  func start() {
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      let scale = DisplayScale.measure()
      measured.withLock { $0 = scale }
      done.signal()
    }
  }

  /// The measured scale, waiting up to 100 ms for it; `DisplayScale.fallback` if it is not there by then.
  func value() -> Double {
    if done.wait(timeout: .now() + 0.1) == .success { done.signal() }
    return measured.withLock { $0 } ?? DisplayScale.fallback
  }
}

/// Device pixels per point of the display showing the pane.
///
/// Rex gives no pane position, so this takes the display holding the centre of Rex.app's frontmost window, found with
/// `CGWindowListCopyWindowInfo`, which needs no permission for window bounds and owners. 2 when no Rex.app window is
/// on screen or its display is not found.
public enum DisplayScale {
  static let rexBundleIdentifier = "com.superlogical.rex"
  public static let fallback = 2.0

  @MainActor public static func current() -> Double { measure() }

  /// `current()`, callable from any thread. It can take tens of milliseconds (the window list), so the viewer calls it
  /// off the main thread once the first paint is done.
  public static func measure() -> Double {
    guard let bounds = frontmostRexWindowBounds() else { return fallback }
    var display: CGDirectDisplayID = 0
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(CGPoint(x: bounds.midX, y: bounds.midY), 1, &display, &count) == .success, count > 0,
      let mode = CGDisplayCopyDisplayMode(display), mode.width > 0
    else { return fallback }
    // The backing scale: device pixels across the mode over points across it.
    return (Double(mode.pixelWidth) / Double(mode.width)).rounded()
  }

  /// The bounds, in global display coordinates (origin at the top-left of the main display), of the frontmost
  /// ordinary window of Rex.app.
  private static func frontmostRexWindowBounds() -> CGRect? {
    let pids = Set(
      NSRunningApplication.runningApplications(withBundleIdentifier: rexBundleIdentifier).map(\.processIdentifier))
    guard !pids.isEmpty,
      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
    else { return nil }
    // Front to back.
    for window in windows {
      guard let pid = window[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
        (window[kCGWindowLayer as String] as? Int) == 0,
        let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
        let bounds = CGRect(dictionaryRepresentation: dictionary), bounds.width > 0, bounds.height > 0
      else { continue }
      return bounds
    }
    return nil
  }
}
