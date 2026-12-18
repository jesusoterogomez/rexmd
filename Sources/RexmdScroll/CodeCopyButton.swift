import CoreGraphics

/// How the copy button on a hovered code block looks.
public enum CodeCopyState: Equatable, Sendable {
  /// The pointer is over the block.
  case normal
  /// The pointer is over the button itself.
  case hover
  /// The block was just copied: a check mark and `Copied`.
  case copied
}

/// What the button in a hovered block's corner does: copy a code block, or open a diagram in the diagram viewer. Both
/// look and sit alike; only the icon differs.
public enum CodeCopyIcon: Equatable, Sendable {
  case copy
  /// Two diagonal arrows pointing out.
  case expand
}

/// Where the copy button goes on a code block, in pane pixels with y growing downward from the pane's top-left corner.
/// A drawn diagram's expand button goes the same way, its box being the part of its picture in the column.
///
/// It is a `sizePoints` (22 pt) square, `insetPoints` (6 pt) in from the top and right edges of the part of the block that
/// shows in the page area. A block whose top is scrolled out of the area has the button at the top of what shows, so it
/// is always within reach; the block's sideways scroll does not move it.
public enum CodeCopyButton {
  public static let sizePoints = 22.0
  public static let insetPoints = 6.0
  /// How long a click's check mark and `Copied` stay.
  public static let copiedSeconds = 1.5

  public static func sizePx(scale: Double) -> Int { max(1, Int((sizePoints * scale).rounded())) }
  public static func insetPx(scale: Double) -> Int { max(1, Int((insetPoints * scale).rounded())) }

  /// The button's square for a block whose box is `box` in the pane, in a page area from `viewTopPx` down to
  /// `viewBottomPx`. Nil when less than a button's height of the block shows there.
  public static func rect(box: CGRect, viewTopPx: Double, viewBottomPx: Double, scale: Double) -> CGRect? {
    let size = Double(sizePx(scale: scale)), inset = Double(insetPx(scale: scale))
    let top = max(box.minY, viewTopPx), bottom = min(box.maxY, viewBottomPx)
    guard bottom - top >= size, box.width >= size + inset else { return nil }
    // Within the part that shows, even when that is barely a button's height.
    let y = min(top + inset, bottom - size)
    return CGRect(x: box.maxX - inset - size, y: y, width: size, height: size)
  }
}
