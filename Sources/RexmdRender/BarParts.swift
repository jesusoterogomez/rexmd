import RexmdScroll

/// What the bar shows just left of the toggle.
public enum BarNote: Equatable, Sendable {
  /// `Copied`, or a zoom level, in the accent colour.
  case text(String)
  /// A key cap with this letter: the key that does what the pointer is over.
  case keyHint(String)
}

/// The find field in the bar's centre while find is open.
public struct BarFind: Equatable, Sendable {
  /// What has been typed; empty shows the hint `Find`.
  public var query: String
  /// The count at the field's right end: `3 of 17`, `No matches`, empty for none.
  public var status: String
  /// Whether the query is shown selected, so that typing replaces it.
  public var isSelected: Bool

  public init(query: String, status: String, isSelected: Bool = false) {
    self.query = query
    self.status = status
    self.isSelected = isSelected
  }
}

/// The bar part under the pointer, drawn as hovered.
public enum BarHover: Equatable, Sendable {
  /// A toggle segment: a faint fill.
  case segment(ViewMode)
  /// The path: accent and underlined, as a link that reveals the file in Finder.
  case path
}
