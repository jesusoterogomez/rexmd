import RexmdScroll

/// What the bar shows just left of the toggle.
public enum BarNote: Equatable, Sendable {
  /// `Copied`, or a zoom level, in the accent colour.
  case text(String)
  /// A quiet hint in the muted colour, such as asking for `rexmd setup` once after an upgrade.
  case faint(String)
  /// A key cap with this letter: the key that does what the pointer is over.
  case keyHint(String)
}

/// What the find panel shows while find is open.
public struct FindPanelContent: Equatable, Sendable {
  /// What has been typed; empty shows the hint `Find`.
  public var query: String
  /// The count right of the query: `3/17`, `0/0`, empty for none.
  public var count: String
  /// Whether the query is shown selected, so that typing replaces it.
  public var isSelected: Bool

  public init(query: String, count: String, isSelected: Bool = false) {
    self.query = query
    self.count = count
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
