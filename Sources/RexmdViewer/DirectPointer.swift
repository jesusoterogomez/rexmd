import AppKit
import Darwin

/// An experiment, on only with `REXMD_POINTER=direct`: the viewer sets the system pointer to the I-beam itself while a
/// selection drag is in progress, since Rex does not apply the OSC 22 shape the viewer asks for.
///
/// PRIVATE API: a background app may set the pointer only after the undocumented CoreGraphics connection property
/// `SetsCursorInBackground` is set on its connection (`CGSSetConnectionProperty`, `_CGSDefaultConnection`). Both are
/// looked up with `dlsym`, so a system without them just leaves the feature off. Nothing here asks for a permission.
@MainActor final class DirectPointer {
  /// The direct pointer when `REXMD_POINTER=direct` is set and the private functions exist; else nil.
  static let shared: DirectPointer? = {
    guard ProcessInfo.processInfo.environment["REXMD_POINTER"] == "direct" else { return nil }
    return DirectPointer()
  }()

  private var isShowing = false

  private init?() {
    typealias DefaultConnection = @convention(c) () -> Int32
    typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    let handle = dlopen(nil, RTLD_NOW)
    guard let connectionSymbol = dlsym(handle, "_CGSDefaultConnection"),
      let setSymbol = dlsym(handle, "CGSSetConnectionProperty")
    else { return nil }
    let connection = unsafeBitCast(connectionSymbol, to: DefaultConnection.self)()
    let set = unsafeBitCast(setSymbol, to: SetProperty.self)
    guard set(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0 else { return nil }
  }

  /// Shows the I-beam; called on every frame of a drag, as Rex sets its own pointer whenever the mouse moves.
  func showIBeam() {
    NSCursor.iBeam.set()
    isShowing = true
  }

  /// Back to the arrow once the drag ends.
  func release() {
    guard isShowing else { return }
    NSCursor.arrow.set()
    isShowing = false
  }

  /// Whether the system pointer, whoever set it, is the I-beam: same hot spot and image size as `NSCursor.iBeam`.
  static func systemPointerIsIBeam() -> Bool {
    guard let current = NSCursor.currentSystem else { return false }
    let iBeam = NSCursor.iBeam
    return current.hotSpot == iBeam.hotSpot && current.image.size == iBeam.image.size
  }
}
