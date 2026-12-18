import CoreGraphics

/// What the pointer is over among the diagram viewer's controls.
public enum DiagramViewerTarget: Equatable, Sendable {
  case zoomOut, zoomIn, fit, close
  /// The zoom percentage between `−` and `+`: part of the pill, but no button.
  case label

  /// Whether this is a button, drawn hovered and acting on a click.
  public var isButton: Bool { self != .label }
}

/// Where the diagram viewer's controls go, in pane pixels with y growing downward from the pane's top-left corner, in the
/// find panel's style.
///
/// At the page area's bottom right, `marginPoints` (8 pt) in from the pane's right and bottom edges, a pill
/// `heightPoints` (32 pt) tall holds, left to right, the `−` button, the zoom percentage, the `+` button, a divider and
/// the fit button; each button is `buttonWidthPoints` wide and the pill's full height. At the page area's top right, as
/// far in, the close button is a `heightPoints` square of its own. A pane with too little room for the pill and the close
/// button one above the other has no controls (`init` gives nil); the keys still work there.
public struct DiagramViewerLayout: Equatable, Sendable {
  public static let heightPoints = 32.0
  static let marginPoints = 8.0
  static let buttonWidthPoints = 30.0
  static let labelWidthPoints = 52.0
  static let paddingPoints = 4.0

  /// The pill, the close button's box, and the buttons' hit boxes in the pill, in the pane.
  public let pill, closeButton: CGRect
  public let zoomOutButton, label, zoomInButton, fitButton: CGRect
  /// Where the divider's line is, between `+` and the fit button.
  public let dividerX: CGFloat

  /// The controls for a pane `paneWidthPx` by `paneHeightPx` whose page area starts `viewTopPx` down; nil when there is no
  /// room for them.
  public init?(paneWidthPx: Int, paneHeightPx: Int, viewTopPx: Int, scale: Double) {
    func px(_ points: Double) -> CGFloat { CGFloat((points * scale).rounded()) }
    let margin = px(Self.marginPoints), height = px(Self.heightPoints), button = px(Self.buttonWidthPoints)
    let padding = px(Self.paddingPoints)
    let width = 2 * padding + 3 * button + px(Self.labelWidthPoints) + padding
    let right = CGFloat(paneWidthPx) - margin, bottom = CGFloat(paneHeightPx) - margin
    let top = CGFloat(viewTopPx) + margin
    guard right - width >= margin, bottom - height >= top + height + margin else { return nil }
    pill = CGRect(x: right - width, y: bottom - height, width: width, height: height)
    closeButton = CGRect(x: right - height, y: top, width: height, height: height)
    zoomOutButton = CGRect(x: pill.minX + padding, y: pill.minY, width: button, height: height)
    label = CGRect(x: zoomOutButton.maxX, y: pill.minY, width: px(Self.labelWidthPoints), height: height)
    zoomInButton = CGRect(x: label.maxX, y: pill.minY, width: button, height: height)
    dividerX = (zoomInButton.maxX + padding / 2).rounded()
    fitButton = CGRect(x: zoomInButton.maxX + padding, y: pill.minY, width: button, height: height)
  }

  /// The control at pane position (`x`, `y`); nil outside them. Any place in the pill that is no button is its label.
  public func target(atX x: Int, y: Int) -> DiagramViewerTarget? {
    let point = CGPoint(x: x, y: y)
    if closeButton.contains(point) { return .close }
    guard pill.contains(point) else { return nil }
    if zoomOutButton.contains(point) { return .zoomOut }
    if zoomInButton.contains(point) { return .zoomIn }
    if fitButton.contains(point) { return .fit }
    return .label
  }
}
