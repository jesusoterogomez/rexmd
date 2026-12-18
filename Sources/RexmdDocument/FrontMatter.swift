import Foundation

/// A leading block split off before cmark runs: YAML `key: value` lines fenced by `---` lines, or TOML `key = value`
/// lines fenced by `+++` lines, as Hugo and Zola write.
struct FrontMatter {
  var entries: [FrontMatterEntry]
  /// Lines the block covers, both fences included.
  var lineCount: Int
  /// The text after the closing fence's line.
  var body: Substring

  /// Returns `nil` unless `source` starts with a `---` or `+++` line that a later line of the same kind closes, and the
  /// lines between them hold at least one entry and nothing that is not part of an entry (see `entries(in:)` and
  /// `tomlEntries(in:)`).
  init?(splitting source: String) {
    var inner: [Substring] = []
    var fence: Substring?
    var lineStart = source.startIndex
    while lineStart < source.endIndex {
      let (line, next) = Self.line(in: source, from: lineStart)
      let marker = line.prefix(3)
      let isFence =
        (marker == "---" || marker == "+++") && line.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" }
      if fence == nil {
        guard isFence else { return nil }
        fence = marker
      } else if isFence && marker == fence {
        let entries = fence == "+++" ? Self.tomlEntries(in: inner) : Self.entries(in: inner)
        guard let entries, !entries.isEmpty else { return nil }
        self.entries = entries
        lineCount = inner.count + 2
        body = source[next...]
        return
      } else {
        inner.append(line)
      }
      lineStart = next
    }
    return nil
  }

  /// The entries the lines spell out, or `nil` when a line is not one of these: a `key: value` line,
  /// a blank line, a `#` comment, or a continuation of the entry above it. A continuation is an indented
  /// line, appended to the value with a space, or a `- ` list item, appended with ", ".
  private static func entries(in lines: [Substring]) -> [FrontMatterEntry]? {
    var entries: [FrontMatterEntry] = []
    for line in lines {
      let content = line.trimmingCharacters(in: .whitespaces)
      if content.isEmpty || content.hasPrefix("#") { continue }
      let isListItem = content == "-" || content.hasPrefix("- ")
      if isListItem || line.first == " " || line.first == "\t" {
        guard let last = entries.indices.last else { return nil }
        let piece = isListItem ? content.dropFirst().trimmingCharacters(in: .whitespaces) : content
        let value = entries[last].value
        entries[last].value = value.isEmpty ? piece : value + (isListItem ? ", " : " ") + piece
        continue
      }
      guard let entry = entry(content) else { return nil }
      entries.append(entry)
    }
    return entries
  }

  /// The entries TOML lines spell out, or `nil` when a line is not one of these: a `key = value` line, a `[table]` or
  /// `[[array]]` header, whose name prefixes the keys under it (`table.key`), a blank line, a `#` comment, or a
  /// continuation of the value above it, as a multi-line array is, appended with a space. Values are kept as written.
  private static func tomlEntries(in lines: [Substring]) -> [FrontMatterEntry]? {
    var entries: [FrontMatterEntry] = []
    var table = ""
    for line in lines {
      let content = line.trimmingCharacters(in: .whitespaces)
      if content.isEmpty || content.hasPrefix("#") { continue }
      if content.hasPrefix("[") && content.hasSuffix("]") && !content.contains("=") {
        table = content.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t"))
        continue
      }
      if let equals = content.firstIndex(of: "="), !content[..<equals].contains("\"") || content.first == "\"" {
        let key = content[..<equals].trimmingCharacters(in: .whitespaces)
        if !key.isEmpty, !key.contains(" ") || key.first == "\"" {
          let value = content[content.index(after: equals)...].trimmingCharacters(in: .whitespaces)
          entries.append(FrontMatterEntry(key: table.isEmpty ? key : table + "." + key, value: value))
          continue
        }
      }
      guard let last = entries.indices.last else { return nil }
      entries[last].value += " " + content
    }
    return entries
  }

  /// The line starting at `start` without its line ending, and where the next line starts.
  /// A line ends at `\n`, `\r\n` or `\r`, as in cmark.
  private static func line(in source: String, from start: String.Index) -> (Substring, String.Index) {
    let utf8 = source.utf8
    var end = start
    while end < utf8.endIndex, utf8[end] != UInt8(ascii: "\n"), utf8[end] != UInt8(ascii: "\r") {
      end = utf8.index(after: end)
    }
    var next = end
    if next < utf8.endIndex {
      let wasCarriageReturn = utf8[next] == UInt8(ascii: "\r")
      next = utf8.index(after: next)
      if wasCarriageReturn, next < utf8.endIndex, utf8[next] == UInt8(ascii: "\n") {
        next = utf8.index(after: next)
      }
    }
    return (source[start..<end], next)
  }

  /// A `key: value` line. As in YAML, the colon is followed by a space or ends the line.
  private static func entry(_ line: String) -> FrontMatterEntry? {
    guard let colon = line.firstIndex(of: ":") else { return nil }
    let afterColon = line.index(after: colon)
    guard afterColon == line.endIndex || line[afterColon] == " " || line[afterColon] == "\t" else { return nil }
    let key = line[..<colon].trimmingCharacters(in: .whitespaces)
    guard !key.isEmpty else { return nil }
    return FrontMatterEntry(key: key, value: line[afterColon...].trimmingCharacters(in: .whitespaces))
  }
}
