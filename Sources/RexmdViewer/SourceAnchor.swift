import RexmdLayout

/// A page that maps page positions to source lines and back, as `Page` does.
@MainActor public protocol SourceLineMapping: AnyObject {
  func sourceLine(atY y: Double) -> Int
  func y(forSourceLine line: Int) -> Double
  func ensureLayout(throughSourceLine line: Int)
}

extension Page: SourceLineMapping {}

/// A place in the document that survives a rebuild of the page or a switch to the other page: a source line, and how
/// far the place is from that line's top toward the next line's top.
///
/// Positions in a block that crosses the end of the laid-out part are estimates, so both directions lay the page out
/// through the line after the anchor before reading positions.
public struct SourceAnchor: Equatable, Sendable {
  public var line: Int
  /// 0 at the line's top, toward 1 at the next line's top. Above the first line, in the page's top margin, it runs
  /// from 0 at the line's top to -1 at the top of the page, so the top of one page maps to the top of the other.
  public var fraction: Double

  public init(line: Int, fraction: Double) {
    self.line = line
    self.fraction = fraction
  }

  /// The anchor for page position `y` of `page`.
  @MainActor public static func capture(in page: some SourceLineMapping, atY y: Double) -> SourceAnchor {
    page.ensureLayout(throughSourceLine: page.sourceLine(atY: y) + 1)
    let line = page.sourceLine(atY: y)
    page.ensureLayout(throughSourceLine: line + 1)
    let top = page.y(forSourceLine: line), next = page.y(forSourceLine: line + 1)
    if y < top {
      return SourceAnchor(line: line, fraction: top > 0 ? max(-1, (y - top) / top) : 0)
    }
    let fraction = next > top ? min((y - top) / (next - top), 1) : 0
    return SourceAnchor(line: line, fraction: fraction)
  }

  /// This place's position on `page`.
  @MainActor public func y(in page: some SourceLineMapping) -> Double {
    page.ensureLayout(throughSourceLine: line + 1)
    return estimatedY(in: page)
  }

  /// This place's position on `page` as it stands, laying nothing out: exact where `page` is laid out through the line
  /// after it, an estimate below that.
  @MainActor public func estimatedY(in page: some SourceLineMapping) -> Double {
    let top = page.y(forSourceLine: line), next = page.y(forSourceLine: line + 1)
    if fraction < 0 { return top + fraction * max(0, top) }
    return top + fraction * max(0, next - top)
  }
}
