import CoreGraphics

/// What the pointer is over in the find panel.
public enum FindPanelTarget: Equatable, Sendable {
  /// The query area (and any other part of the panel that is no button): a click there only keeps focus.
  case field
  case previous, next, close

  /// Whether this is one of the three buttons, which are drawn hovered.
  public var isButton: Bool { self != .field }
}

/// Where the find panel and its parts go, in pane pixels with y growing downward from the pane's top-left corner.
///
/// The panel floats at the top right of the page area, just under the bar: `heightPoints` (36 pt) tall and up to
/// `widthPoints` (320 pt) wide, `marginPoints` (8 pt) under the bar, and ending `gapPoints` (4 pt) left of the scrollbar's
/// column (`rightLimitPx`). In a narrow pane it narrows too, down to the room its three buttons need, and in one with less
/// room than that there is no panel (`init` gives nil). Inside, from the right: the close, next and previous buttons
/// (`buttonWidthPoints` wide, the panel's full height, so a click just above or below an icon lands), a divider, and left of
/// that the query and the count.
public struct FindPanelLayout: Equatable, Sendable {
  public static let widthPoints = 320.0
  public static let heightPoints = 36.0
  static let marginPoints = 8.0
  static let gapPoints = 4.0
  static let buttonWidthPoints = 30.0
  static let paddingPoints = 6.0
  static let textPaddingPoints = 14.0
  static let minimumWidthPoints = 3 * buttonWidthPoints + 2 * paddingPoints + 10

  /// The panel, in the pane.
  public let box: CGRect
  /// The buttons' hit boxes, in the pane; each is the panel's full height.
  public let previousButton, nextButton, closeButton: CGRect
  /// Where the divider's line is, left of the buttons.
  public let dividerX: CGFloat
  /// The query's room runs from `textLeftPx` to `textRightPx`, the count's right end.
  public let textLeftPx, textRightPx: CGFloat

  /// The panel for a pane `paneWidthPx` wide whose bar is `barHeightPx` tall and whose scrollbar's column starts at
  /// `rightLimitPx`; nil when there is no room for it.
  public init?(paneWidthPx: Int, barHeightPx: Int, rightLimitPx: Int, scale: Double) {
    func px(_ points: Double) -> CGFloat { CGFloat((points * scale).rounded()) }
    let right = CGFloat(min(rightLimitPx, paneWidthPx)) - px(Self.gapPoints)
    let width = min(px(Self.widthPoints), right - px(Self.marginPoints))
    guard width >= px(Self.minimumWidthPoints), barHeightPx >= 0 else { return nil }
    box = CGRect(
      x: right - width, y: CGFloat(barHeightPx) + px(Self.marginPoints), width: width, height: px(Self.heightPoints))
    let buttonWidth = px(Self.buttonWidthPoints)
    let closeX = box.maxX - px(Self.paddingPoints) - buttonWidth
    closeButton = CGRect(x: closeX, y: box.minY, width: buttonWidth, height: box.height)
    nextButton = closeButton.offsetBy(dx: -buttonWidth, dy: 0)
    previousButton = nextButton.offsetBy(dx: -buttonWidth, dy: 0)
    dividerX = previousButton.minX - px(Self.paddingPoints)
    textLeftPx = box.minX + px(Self.textPaddingPoints)
    textRightPx = dividerX - px(10)
  }

  /// The part of the panel at pane position (`x`, `y`); nil outside it. Any place in the panel that is no button is its field.
  public func target(atX x: Int, y: Int) -> FindPanelTarget? {
    let point = CGPoint(x: x, y: y)
    guard box.contains(point) else { return nil }
    if previousButton.contains(point) { return .previous }
    if nextButton.contains(point) { return .next }
    if closeButton.contains(point) { return .close }
    return .field
  }
}
