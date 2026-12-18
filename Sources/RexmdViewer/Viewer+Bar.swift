import AppKit
import RexmdRender
import RexmdScroll

/// The pointer over the bar.
struct BarPointer {
  /// The bar part under the pointer; nil when it is over none (or not over the pane).
  var hover: BarHover?
  /// The find panel part under the pointer; nil when it is over none (or the panel is closed).
  var panel: FindPanelTarget?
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

/// What shows just left of the toggle: a note (`Copied`, a zoom level) while it lasts, else the `R` key cap while the
/// pointer is over the toggle, else the `faint` note (the key block's, `keyBlockNote`), else nothing. A hovered link
/// changes nothing in the bar (the link footer says where it leads).
func barNote(text: String?, faint: String? = nil, hover: BarHover?) -> BarNote? {
  if let text { return .text(text) }
  if case .segment = hover { return .keyHint("R") }
  if let faint { return .faint(faint) }
  return nil
}

/// The bar part drawn as hovered: the path lights up (accent, underlined) only while Cmd is held, when a click on it
/// would reveal the file; a toggle segment shows its hover either way.
func barHoverDrawn(_ hover: BarHover?, commandHeld: Bool) -> BarHover? {
  hover == .path && !commandHeld ? nil : hover
}

/// The bar's pointer: hover, and a click on the path revealing the file in Finder.
extension Viewer {
  /// What shows left of the toggle at time `t`.
  func barNoteShown(at t: Double) -> BarNote? {
    barNote(text: barStatus(at: t), faint: keyBlockNote(shownAt: keyBlockNoteAt, now: t), hover: barPointer.hover)
  }

  /// The path's clickable extent with what the bar shows at time `t`.
  private func pathExtent(at t: Double) -> Range<Int>? {
    guard let layout = currentChromeLayout else { return nil }
    return ChromeRenderer.pathExtent(
      layout: layout, path: shownPath, scale: scale, note: barNoteShown(at: t))
  }

  /// A motion report with no button held: what the pointer hovers in the bar, and the pointer's shape: the hand over
  /// the view toggle and the path, the I-beam over the page's text, the default over the rest of the bar.
  func pointerMovedOverBar(x: Int, y: Int) {
    guard let layout = currentChromeLayout else { return }
    barPointer.hover = barHover(x: x, y: y, layout: layout, pathExtent: pathExtent(at: monotonicSeconds()))
    barPointer.panel = findPanelLayout?.target(atX: x, y: y)
    barPointer.screenLocation = NSEvent.mouseLocation
    // Over the find panel the pointer is the default arrow, as over the bar, and over the diagram viewer.
    barPointer.overPage = y >= layout.barHeightPx && barPointer.panel == nil && diagramViewer == nil
    setPointer(text: barPointer.overPage)
  }

  /// Drops the hover once the system pointer has moved with no report from the terminal: it left the pane. Called once
  /// a frame.
  func checkBarPointerLeft() {
    guard barPointer.hover != nil || barPointer.panel != nil else { return }
    if !pointerStillOverPane() {
      barPointer.hover = nil
      barPointer.panel = nil
    }
  }

  /// A press on the path's text reveals the file in Finder when Cmd is held, as a link that leaves the page opens only
  /// with Cmd; without it the press does nothing. Returns whether the press was on the path.
  func pressPath(x: Int, y: Int) -> Bool {
    guard let layout = currentChromeLayout,
      barHover(x: x, y: y, layout: layout, pathExtent: pathExtent(at: monotonicSeconds())) == .path
    else { return false }
    let command = NSEvent.modifierFlags.contains(.command)
    inputTrace?.note("press on the path, Cmd \(command ? "held" : "not held")")
    guard command else { return true }
    let file = file
    // Off the frame path: Finder's answer can take a moment.
    DispatchQueue.global(qos: .userInitiated).async {
      guard FileManager.default.fileExists(atPath: file.path) else { return }
      NSWorkspace.shared.activateFileViewerSelecting([file])
    }
    return true
  }
}
