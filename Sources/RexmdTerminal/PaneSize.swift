import Darwin

/// The pane's size in cells and in device pixels, as the terminal reports it.
public struct PaneSize: Equatable, Sendable {
  public var columns, rows, widthPx, heightPx: Int

  public init(columns: Int, rows: Int, widthPx: Int, heightPx: Int) {
    self.columns = columns
    self.rows = rows
    self.widthPx = widthPx
    self.heightPx = heightPx
  }

  /// Width of one cell in pixels, rounded down; 0 when there are no columns.
  public var cellWidthPx: Int { columns == 0 ? 0 : widthPx / columns }

  /// Height of one cell in pixels, rounded down; 0 when there are no rows.
  public var cellHeightPx: Int { rows == 0 ? 0 : heightPx / rows }

  /// True for the placeholder size Rex reports before Rex.app has shown the pane.
  public var isRexDefault: Bool { columns == 80 && rows == 24 && widthPx == 640 && heightPx == 384 }

  /// Reads the size of the terminal on `fd`. Nil when the query fails or any
  /// dimension is zero.
  public static func read(fd: Int32) -> PaneSize? {
    var ws = winsize()
    guard ioctl(fd, TIOCGWINSZ, &ws) == 0,
      ws.ws_col > 0, ws.ws_row > 0, ws.ws_xpixel > 0, ws.ws_ypixel > 0
    else { return nil }
    return PaneSize(
      columns: Int(ws.ws_col), rows: Int(ws.ws_row), widthPx: Int(ws.ws_xpixel), heightPx: Int(ws.ws_ypixel))
  }
}
