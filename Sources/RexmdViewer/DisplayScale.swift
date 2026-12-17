import AppKit
import CoreGraphics

/// Device pixels per point of the display showing the pane.
///
/// Rex gives no pane position, so this takes the screen holding the centre of Rex.app's frontmost window, found with
/// `CGWindowListCopyWindowInfo`, which needs no permission for window bounds and owners. 2 when no Rex.app window is
/// on screen or its screen is not found.
public enum DisplayScale {
  static let rexBundleIdentifier = "com.superlogical.rex"
  static let fallback = 2.0

  @MainActor public static func current() -> Double {
    guard let bounds = frontmostRexWindowBounds() else { return fallback }
    var display: CGDirectDisplayID = 0
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(CGPoint(x: bounds.midX, y: bounds.midY), 1, &display, &count) == .success, count > 0
    else { return fallback }
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    for screen in NSScreen.screens where (screen.deviceDescription[key] as? NSNumber)?.uint32Value == display {
      return Double(screen.backingScaleFactor)
    }
    return fallback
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
