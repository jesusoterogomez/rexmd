/// What separates a link's destination from the hint in the link footer.
public let linkFooterSeparator = "  ·  "

/// The text of the link footer, as `width` measures text, within `maxWidth`: the link's `destination` (shortened as
/// `displayDestination` does, in the middle), then the separator and `hint` when there is one. The hint is always kept
/// whole: only the destination gives way. When no destination fits beside the hint, the hint stands alone.
public func linkFooterLabel(destination: String, hint: String?, maxWidth: Double, width: (String) -> Double) -> String {
  guard let hint else { return displayDestination(destination, maxWidth: maxWidth, width: width) }
  let tail = linkFooterSeparator + hint
  let shown = displayDestination(destination, maxWidth: maxWidth - width(tail), width: width)
  return shown.isEmpty ? hint : shown + tail
}

/// Where the link footer goes in a pane, in pane pixels from its top-left corner.
public struct LinkFooterPlace: Equatable, Sendable {
  public var x, y: Int
  /// Whether it is at the bottom-right instead of the bottom-left.
  public var isRight: Bool

  public init(x: Int, y: Int, isRight: Bool) {
    self.x = x
    self.y = y
    self.isRight = isRight
  }
}

/// The place of a footer `widthPx` by `heightPx`: at the pane's bottom-left, `insetPx` in from the left edge and up from
/// the bottom (`paneHeightPx`). When the pointer is over that spot it goes to the bottom-right instead, `insetPx` left of
/// `rightLimitPx` (the scrollbar's left edge), as the link bubble of a browser does.
public func linkFooterPlace(
  widthPx: Int, heightPx: Int, paneHeightPx: Int, rightLimitPx: Int, insetPx: Int, pointer: (x: Int, y: Int)?
) -> LinkFooterPlace {
  let y = max(0, paneHeightPx - insetPx - heightPx)
  if let pointer, (insetPx..<insetPx + widthPx).contains(pointer.x), (y..<y + heightPx).contains(pointer.y) {
    return LinkFooterPlace(x: max(insetPx, rightLimitPx - insetPx - widthPx), y: y, isRight: true)
  }
  return LinkFooterPlace(x: insetPx, y: y, isRight: false)
}
