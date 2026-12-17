import RexmdScroll
import RexmdTerminal

/// What a key asks the viewer to do.
public enum ViewerAction: Equatable, Sendable {
  /// Move the page by this many device pixels, animated; positive goes down the page.
  case scroll(byPx: Double)
  case jumpToTop, jumpToEnd, toggleMode, quit
  /// Back and forward through the places links were followed from.
  case historyBack, historyForward
}

/// The action for `key`: arrows and `j`/`k` move 3 rows, space and page down 0.9 of the view, `b` and page up the
/// reverse, `g`/home and `G`/end jump, `r` switches between preview and raw, `[` and Cmd-[ go back, `]` and Cmd-]
/// forward, Ctrl-C quits. Nil for other keys, `q` among them: it does nothing, so a stray `q` never closes the pane.
public func keyAction(_ key: Key, rowHeightPx: Double, viewHeightPx: Double) -> ViewerAction? {
  let rows = 3 * rowHeightPx, page = 0.9 * viewHeightPx
  switch key {
  case .down, .char("j"): return .scroll(byPx: rows)
  case .up, .char("k"): return .scroll(byPx: -rows)
  case .pageDown, .char(" "): return .scroll(byPx: page)
  case .pageUp, .char("b"): return .scroll(byPx: -page)
  case .home, .char("g"): return .jumpToTop
  case .end, .char("G"): return .jumpToEnd
  case .char("r"): return .toggleMode
  case .char("["), .command("["): return .historyBack
  case .char("]"), .command("]"): return .historyForward
  case .control("c"): return .quit
  default: return nil
  }
}

/// What a press did to the scrollbar.
public enum ScrollbarPress: Equatable, Sendable {
  /// Not on the scrollbar, or there is no thumb.
  case missed
  /// On the thumb: a drag starts with the thumb where it is.
  case grabbedThumb
  /// On the track beside the thumb: the page moves to put the thumb's middle under the pointer, and a drag starts.
  case jumped(toOffset: Double)
}

/// Dragging the scrollbar thumb: the thumb keeps the pointer at the place on it where the press grabbed it.
public struct ScrollbarDrag: Sendable {
  /// How far below the thumb's top the pointer holds it, while dragging.
  public private(set) var grabPx: Int?

  public init() {}

  public var isDragging: Bool { grabPx != nil }

  /// A press at `x`, `y` (pane pixels) with the thumb `thumbLength` long at `thumbTop`.
  public mutating func press(
    x: Int, y: Int, scrollbar: ScrollbarModel, thumbTop: Int, thumbLength: Int, maxOffset: Double
  ) -> ScrollbarPress {
    grabPx = nil
    guard thumbLength > 0 else { return .missed }
    if scrollbar.isOverThumb(x: x, y: y, thumbTop: thumbTop, thumbLength: thumbLength) {
      grabPx = y - thumbTop
      return .grabbedThumb
    }
    guard scrollbar.isOverThumb(x: x, y: y, thumbTop: scrollbar.trackTopPx, thumbLength: scrollbar.trackHeightPx)
    else { return .missed }
    grabPx = thumbLength / 2
    return .jumped(toOffset: scrollbar.offset(forThumbTop: y - thumbLength / 2, maxOffset: maxOffset, thumbLength: thumbLength))
  }

  /// The page offset for the pointer at `y` while dragging; nil when not dragging.
  public func offset(pointerY y: Int, scrollbar: ScrollbarModel, thumbLength: Int, maxOffset: Double) -> Double? {
    guard let grabPx, thumbLength > 0 else { return nil }
    return scrollbar.offset(forThumbTop: y - grabPx, maxOffset: maxOffset, thumbLength: thumbLength)
  }

  public mutating func release() {
    grabPx = nil
  }
}
