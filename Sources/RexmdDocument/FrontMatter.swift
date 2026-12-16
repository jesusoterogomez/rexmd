import Foundation

/// A leading block of `key: value` lines fenced by `---` lines, split off before cmark runs.
struct FrontMatter {
  var entries: [FrontMatterEntry]
  /// Lines the block covers, both fences included.
  var lineCount: Int
  /// The text after the closing fence's line.
  var body: Substring

  /// Returns `nil` unless `source` starts with a `---` line that a later `---` line closes.
  init?(splitting source: String) {
    var lines: [Substring] = []
    var lineStart = source.startIndex
    while lineStart < source.endIndex {
      let (line, next) = Self.line(in: source, from: lineStart)
      let isFence = line.hasPrefix("---") && line.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" }
      if lines.isEmpty && !isFence { return nil }
      if isFence && !lines.isEmpty {
        entries = lines.dropFirst().compactMap(Self.entry)
        lineCount = lines.count + 1
        body = source[next...]
        return
      }
      lines.append(line)
      lineStart = next
    }
    return nil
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

  private static func entry(_ line: Substring) -> FrontMatterEntry? {
    guard let colon = line.firstIndex(of: ":") else { return nil }
    let key = line[..<colon].trimmingCharacters(in: .whitespaces)
    guard !key.isEmpty else { return nil }
    return FrontMatterEntry(key: key, value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
  }
}
