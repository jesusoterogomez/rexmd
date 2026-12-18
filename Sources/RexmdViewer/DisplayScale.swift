import AppKit
import CoreGraphics
import os

/// `DisplayScale.measure()` run once on a background queue at launch, while the file is parsed, so the first paint
/// does not wait for the window list.
final class LaunchScale: Sendable {
  private let measured = OSAllocatedUnfairLock<DisplayReading?>(initialState: nil)
  private let done = DispatchSemaphore(value: 0)

  func start() {
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      let reading = DisplayScale.measure()
      measured.withLock { $0 = reading }
      done.signal()
    }
  }

  /// The measured display, waiting up to 100 ms for it; nil if it is not there by then or no Rex window was found
  /// (the scale is then `DisplayScale.fallback`).
  func value() -> DisplayReading? {
    if done.wait(timeout: .now() + 0.1) == .success { done.signal() }
    return measured.withLock { $0 }
  }
}

/// The display showing the pane, as `DisplayScale.measure()` found it.
public struct DisplayReading: Equatable, Sendable {
  /// Device pixels per point.
  public var scale: Double
  /// The display, whose refreshes run the frames (`FramePacing`).
  public var display: CGDirectDisplayID

  public init(scale: Double, display: CGDirectDisplayID) {
    self.scale = scale
    self.display = display
  }
}

/// Device pixels per point of the display showing the pane, and which display that is.
///
/// Rex gives no pane position, so this takes the display holding the centre of Rex.app's frontmost window, found with
/// `CGWindowListCopyWindowInfo`, which needs no permission for window bounds and owners. Unknown (nil) when no Rex.app
/// window is on screen (Rex hidden, minimised, on another Space or behind a full-screen app) or its display is not
/// found: the launch then uses `fallback`, and a later check keeps the scale in use (`afterCheck`).
public enum DisplayScale {
  static let rexBundleIdentifier = "com.superlogical.rex"
  public static let fallback = 2.0

  /// Callable from any thread. It can take tens of milliseconds (the window list), so the viewer calls it off the main
  /// thread.
  public static func measure() -> DisplayReading? {
    measure(windowBounds: frontmostRexWindowBounds, displayAt: reading(at:))
  }

  /// What `displayAt` gives at the centre of the window `windowBounds` gives; nil when either gives none.
  public static func measure<Reading>(windowBounds: () -> CGRect?, displayAt: (CGPoint) -> Reading?) -> Reading? {
    guard let bounds = windowBounds() else { return nil }
    return displayAt(CGPoint(x: bounds.midX, y: bounds.midY))
  }

  /// The scale to use after a periodic check that measured `measured`: the measured one, or `current` when the check
  /// found none, so a Rex window briefly off screen never rescales the page.
  public static func afterCheck(current: Double, measured: Double?) -> Double {
    measured ?? current
  }

  /// The display holding `point`, in global display coordinates, and its backing scale; nil when there is none.
  private static func reading(at point: CGPoint) -> DisplayReading? {
    var display: CGDirectDisplayID = 0
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0,
      let mode = CGDisplayCopyDisplayMode(display), mode.width > 0
    else { return nil }
    // The backing scale: device pixels across the mode over points across it.
    return DisplayReading(scale: (Double(mode.pixelWidth) / Double(mode.width)).rounded(), display: display)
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
