import Foundation

/// A leading block of `key: value` lines fenced by `---` lines, split off before cmark runs.
struct FrontMatter {
  var entries: [FrontMatterEntry]
  /// Lines the block covers, both fences included.
  var lineCount: Int
  /// The text after the closing fence's line.
  var body: Substring

  /// Returns `nil` unless `source` starts with a `---` line that a later `---` line closes, and the lines
  /// between them hold at least one entry and nothing that is not part of an entry (see `entries(in:)`).
  init?(splitting source: String) {
    var inner: [Substring] = []
    var sawOpeningFence = false
    var lineStart = source.startIndex
    while lineStart < source.endIndex {
      let (line, next) = Self.line(in: source, from: lineStart)
      let isFence = line.hasPrefix("---") && line.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" }
      if !sawOpeningFence {
        guard isFence else { return nil }
        sawOpeningFence = true
      } else if isFence {
        guard let entries = Self.entries(in: inner), !entries.isEmpty else { return nil }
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
