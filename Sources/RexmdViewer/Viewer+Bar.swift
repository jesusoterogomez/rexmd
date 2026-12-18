import AppKit
import RexmdRender
import RexmdScroll

/// The pointer over the bar.
struct BarPointer {
  /// The bar part under the pointer; nil when it is over none (or not over the pane).
  var hover: BarHover?
  /// The system pointer's place on screen at the last motion report, to tell when it left the pane: the terminal
  /// reports no motion outside the pane and sends nothing when the pointer leaves.
  var screenLocation: CGPoint?
  /// Whether the last motion report was over the page area, where the pointer is the I-beam.
  var overPage = false
}

/// The bar part at pane position (`x`, `y`): a toggle segment (the bar's full height over the segment's width), the
/// path's text (the bar's full height over the text's extent), or nil.
func barHover(x: Int, y: Int, layout: ChromeLayout, pathExtent: Range<Int>?) -> BarHover? {
  guard (0..<layout.barHeightPx).contains(y) else { return nil }
  if let mode = layout.mode(atX: x, y: y) { return .segment(mode) }
  if let pathExtent, pathExtent.contains(x) { return .path }
  return nil
}

/// What shows just left of the toggle: a note (`Copied`, a zoom level) while it lasts, else the hint of the link under
/// the pointer (`linkHint`), else the `R` key cap while the pointer is over the toggle, else nothing.
func barNote(text: String?, hover: BarHover?, linkHint: String? = nil) -> BarNote? {
  if let text { return .text(text) }
  if let linkHint { return .text(linkHint) }
  if case .segment = hover { return .keyHint("R") }
  return nil
}

/// The hint shown while the pointer is over a link that opens only with Cmd held.
let linkCommandHint = "Cmd-click to open"

/// The bar's pointer: hover, and a click on the path revealing the file in Finder.
extension Viewer {
  /// What shows left of the toggle at time `t`.
  func barNoteShown(at t: Double) -> BarNote? {
    barNote(
      text: barStatus(at: t) ?? keptFindNote, hover: barPointer.hover,
      linkHint: links.needsCommand ? linkCommandHint : nil)
  }

  /// The path's clickable extent with what the bar shows at time `t`.
  private func pathExtent(at t: Double) -> Range<Int>? {
    guard let layout = currentChromeLayout else { return nil }
    return ChromeRenderer.pathExtent(
      layout: layout, path: shownPath, scale: scale, note: barNoteShown(at: t), finding: find.field.isOpen)
  }

  /// A motion report with no button held: what the pointer hovers in the bar, and the pointer's shape: the I-beam over
  /// the page's text, the default over the bar.
  func pointerMovedOverBar(x: Int, y: Int) {
    guard let layout = currentChromeLayout else { return }
    barPointer.hover = barHover(x: x, y: y, layout: layout, pathExtent: pathExtent(at: monotonicSeconds()))
    barPointer.screenLocation = NSEvent.mouseLocation
    barPointer.overPage = y >= layout.barHeightPx
    setPointer(text: barPointer.overPage)
  }

  /// Drops the hover once the system pointer has moved with no report from the terminal: it left the pane. Called once
  /// a frame.
  func checkBarPointerLeft() {
    guard barPointer.hover != nil, let seen = barPointer.screenLocation else { return }
    if !pointerStayed(at: NSEvent.mouseLocation, since: seen) { barPointer.hover = nil }
  }

  /// A press on the path's text reveals the file in Finder: with Cmd held or without, since a click
  /// on the path means nothing else and Rex may keep Cmd-clicks for itself. Returns whether the press was on the path.
  func pressPath(x: Int, y: Int) -> Bool {
    guard let layout = currentChromeLayout,
      barHover(x: x, y: y, layout: layout, pathExtent: pathExtent(at: monotonicSeconds())) == .path
    else { return false }
    inputTrace?.note("press on the path, Cmd \(NSEvent.modifierFlags.contains(.command) ? "held" : "not held")")
    let file = file
    // Off the frame path: Finder's answer can take a moment.
    DispatchQueue.global(qos: .userInitiated).async {
      guard FileManager.default.fileExists(atPath: file.path) else { return }
      NSWorkspace.shared.activateFileViewerSelecting([file])
    }
    return true
  }
}
