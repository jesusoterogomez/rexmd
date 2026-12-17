/// Lines of the source file, 1-based and inclusive, counted from the top of the file.
public struct LineRange: Equatable, Sendable {
  public var start, end: Int

  public init(start: Int, end: Int) {
    self.start = start
    self.end = end
  }
}

public indirect enum Inline: Equatable, Sendable {
  case text(String), code(String), softBreak, lineBreak
  /// One raw HTML tag written inline, such as `<br>` or `</kbd>`, kept apart from the text around it. Text that only
  /// spells a tag, with a backslash or entities, is `.text`.
  case html(String)
  case emphasis([Inline]), strong([Inline]), strikethrough([Inline])
  case link(destination: String, children: [Inline]), image(source: String, alt: String), footnoteReference(String)
}

/// The kind of a GitHub alert, written `> [!NOTE]` and so on.
public enum AlertKind: String, Equatable, Sendable {
  case note, tip, important, warning, caution
}

public struct ListItem: Equatable, Sendable {
  /// `nil` for a plain item, `true` or `false` for a task list item.
  public var checked: Bool?
  public var blocks: [Block]

  public init(checked: Bool?, blocks: [Block]) {
    self.checked = checked
    self.blocks = blocks
  }
}

public struct TableData: Equatable, Sendable {
  /// One cell per column.
  public var header: [[Inline]]
  public var rows: [[[Inline]]]
  /// One entry per column. A column without an alignment marker is `.left`.
  public var alignments: [TableAlignment]

  public init(header: [[Inline]], rows: [[[Inline]]], alignments: [TableAlignment]) {
    self.header = header
    self.rows = rows
    self.alignments = alignments
  }
}

public enum TableAlignment: Equatable, Sendable {
  case left, center, right
}

public struct Block: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case heading(level: Int, content: [Inline], slug: String), paragraph([Inline])
    /// `text` has no trailing newline.
    case codeBlock(language: String?, text: String), blockQuote([Block]), alert(AlertKind, [Block])
    /// `start` is the first number of an ordered list and 1 for an unordered list.
    case list(ordered: Bool, start: Int, items: [ListItem]), table(TableData), thematicBreak
    /// `html` is the raw HTML block without a trailing newline.
    case footnoteDefinition(label: String, blocks: [Block]), frontMatter([FrontMatterEntry]), html(String)
  }

  public var kind: Kind
  public var lines: LineRange

  public init(kind: Kind, lines: LineRange) {
    self.kind = kind
    self.lines = lines
  }
}

public struct FrontMatterEntry: Equatable, Sendable {
  public var key, value: String

  public init(key: String, value: String) {
    self.key = key
    self.value = value
  }
}

public struct Document: Equatable, Sendable {
  public var blocks: [Block]
  /// The decoded file text, front matter included.
  public var source: String
  /// The number of lines in `source`. A last line without a newline counts; an empty source has 0.
  public var lineCount: Int

  public init(blocks: [Block], source: String, lineCount: Int) {
    self.blocks = blocks
    self.source = source
    self.lineCount = lineCount
  }
}
