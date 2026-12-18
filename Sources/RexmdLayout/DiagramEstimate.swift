import CoreGraphics
import Foundation

/// A guess at a diagram's size before Mermaid has drawn it, so the box it waits in is about as tall as the drawing and
/// the page moves little when the drawing arrives.
extension MermaidDiagram {
  /// The heights, in points, an estimate stays within.
  static let estimateBounds: ClosedRange<CGFloat> = 60...2_400
  /// The most nodes walked; a larger graph is estimated at `estimateBounds`' top.
  static let estimateNodeLimit = 600

  /// `source`'s size in points as Mermaid would roughly draw it, from its kind, its direction and its shape: for a
  /// graph (flowchart, state, class or entity-relationship diagram), the length of its longest path and the most nodes
  /// side by side; for a sequence diagram, its messages and participants; for a Gantt chart, its tasks. Anything else
  /// gets a guess from its line count. Measured against the vendored library's drawings
  /// (`DiagramEstimateTests`), it is usually within a fifth of the drawn height.
  static func estimatedSize(of source: String) -> CGSize {
    let lines = statements(of: source)
    guard let header = lines.first else { return CGSize(width: 400, height: estimateBounds.lowerBound) }
    let words = header.split(whereSeparator: \.isWhitespace).map(String.init)
    let kind = words.first?.lowercased() ?? ""
    let body = Array(lines.dropFirst())
    let size: CGSize
    switch kind {
    case "flowchart", "graph":
      let vertical = !["LR", "RL"].contains(words.dropFirst().first?.uppercased() ?? "TD")
      size = graphSize(body, vertical: vertical, rank: vertical ? 100 : 70, gap: 50, node: vertical ? 200 : 230)
        .adding(height: vertical && body.contains(where: hasEdgeLabel) ? 60 : 0)
    case "statediagram", "statediagram-v2":
      size = graphSize(body, vertical: !isLeftToRight(body), rank: 95, gap: 0, node: 150)
    case "classdiagram", "classdiagram-v2":
      size = graphSize(body, vertical: !isLeftToRight(body), rank: 150, gap: 0, node: 150)
    case "erdiagram":
      size = graphSize(body, vertical: !isLeftToRight(body), rank: 130, gap: 0, node: 160)
    case "sequencediagram":
      size = sequenceSize(body)
    case "gantt":
      let tasks = body.filter { $0.contains(":") && !isKeywordLine($0) }.count
      size = CGSize(width: 1_000, height: 100 + CGFloat(tasks) * 24)
    case "pie":
      size = CGSize(width: 550, height: 450)
    default:
      size = CGSize(width: 400, height: CGFloat(body.count) * 40 + 100)
    }
    return CGSize(
      width: max(100, size.width),
      height: min(max(size.height, estimateBounds.lowerBound), estimateBounds.upperBound))
  }

  /// The lines that say something: no blank lines, `%%` comments or front matter, trimmed.
  private static func statements(of source: String) -> [Substring] {
    var lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces)[...] }
    lines.removeAll { $0.isEmpty || $0.hasPrefix("%%") }
    // Front matter: `---` to `---`.
    if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines.removeSubrange(...end) }
    return lines
  }

  private static func isLeftToRight(_ lines: [Substring]) -> Bool {
    lines.contains { $0.lowercased() == "direction lr" || $0.lowercased() == "direction rl" }
  }

  /// Lines that set things up rather than draw an edge or a node.
  private static func isKeywordLine(_ line: Substring) -> Bool {
    let word = line.prefix { !$0.isWhitespace }.lowercased()
    return [
      "title", "dateformat", "axisformat", "section", "excludes", "includes", "todaymarker", "classdef", "class",
      "style", "linkstyle", "click", "direction", "subgraph", "end", "note", "acctitle", "accdescr",
    ].contains(word) || word.hasSuffix(":")
  }

  private static func hasEdgeLabel(_ line: Substring) -> Bool {
    line.contains("|") || line.range(of: #"(--|==|-\.)\s+[^\s>-][^>]*?(-->|==>|\.->|---)"#, options: .regularExpression) != nil
  }

  /// The size of a graph laid out in ranks along its edges. Top to bottom, a rank is `rank` points tall and a node
  /// `node` points wide; left to right, a rank is `node` points wide and a node `rank` points tall, with `gap` between
  /// nodes. Back edges, which close a cycle, are left out, as a layout does.
  private static func graphSize(_ lines: [Substring], vertical: Bool, rank: CGFloat, gap: CGFloat, node: CGFloat)
    -> CGSize
  {
    guard lines.count <= estimateNodeLimit * 2 else { return CGSize(width: 1_000, height: estimateBounds.upperBound) }
    let (ranks, breadth) = rankShape(edges(in: lines))
    if vertical {
      return CGSize(width: CGFloat(breadth) * node + 30, height: CGFloat(ranks) * rank + 12)
    }
    return CGSize(width: CGFloat(ranks) * node, height: CGFloat(breadth) * rank + CGFloat(breadth - 1) * gap + 12)
  }

  /// The edges of a graph's lines as pairs of node names, in order. Node text in brackets, quotes and edge labels are
  /// dropped first; `A --> B & C` is two edges, and `A --> B --> C` a chain of two.
  private static func edges(in lines: [Substring]) -> [(String, String)] {
    var found: [(String, String)] = []
    var depth = 0
    for line in lines {
      // Inside a class's `{ ... }` body.
      if depth > 0 {
        if line.contains("}") { depth -= 1 }
        continue
      }
      if line.hasSuffix("{"), !line.contains("--") {
        depth += 1
        continue
      }
      guard !isKeywordLine(line) else { continue }
      var text = String(line).replacingOccurrences(of: "[*]", with: "__terminal__")
      for (expression, replacement) in cleanUps {
        text = expression.stringByReplacingMatches(
          in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
      }
      // A label after a colon, as state, class and entity-relationship edges have.
      if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
      text = arrow.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\u{1}")
      let parts = text.split(separator: "\u{1}", omittingEmptySubsequences: false).compactMap { part -> [String]? in
        let names = part.split(separator: "&").compactMap { name -> String? in
          let id = name.trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace }
          return id.isEmpty ? nil : String(id)
        }
        return names.isEmpty ? nil : names
      }
      guard parts.count > 1 else { continue }
      for (from, to) in zip(parts, parts.dropFirst()) {
        for a in from { for b in to { found.append((a, b)) } }
      }
    }
    return found
  }

  /// What is dropped from a graph's line before its edges are read, and what it is replaced with: quoted text, `|edge
  /// labels|`, node text in brackets, `-- labels -->` on edges (left as a plain arrow), and any bracket left over.
  private static let cleanUps: [(NSRegularExpression, String)] = [
    (#""[^"]*""#, ""), (#"\|[^|]*\|"#, ""), (#"\[[^\]]*\]"#, ""), (#"\([^)]*\)"#, ""), (#"\{[^}]*\}"#, ""),
    (#"(--|==|-\.)\s+[^\s>-][^>]*?(-->|==>|\.->|---)"#, " --> "), (#"[\[\](){};]"#, ""),
  ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

  /// Anything Mermaid draws as an edge between two nodes: a run of `-`, `=` or `.` two long or more, with arrow heads
  /// and cardinality marks around it. Brackets are gone by then.
  private static let arrow = try! NSRegularExpression(pattern: #"\s*[<|*]*(?:--|==|-\.|\.\.)[-=.]*[>|ox*]*\s*"#)

  /// The number of ranks on the longest path through `edges`, and the most nodes in one rank.
  private static func rankShape(_ edges: [(String, String)]) -> (ranks: Int, breadth: Int) {
    var index: [String: Int] = [:]
    var order: [String] = []
    for (a, b) in edges {
      for name in [a, b] where index[name] == nil {
        index[name] = order.count
        order.append(name)
      }
    }
    let count = order.count
    guard count > 0 else { return (1, 1) }
    guard count <= estimateNodeLimit else { return (Int.max / 1_000_000, 1) }
    var next = [[Int]](repeating: [], count: count)
    for (a, b) in edges { next[index[a]!].append(index[b]!) }
    // Depth-first, in the order nodes first appear, keeping an edge only when it does not lead back onto the path.
    var state = [UInt8](repeating: 0, count: count)  // 0 new, 1 on the path, 2 done
    var forward = [[Int]](repeating: [], count: count)
    var finished: [Int] = []
    for root in 0..<count where state[root] == 0 {
      var stack: [(node: Int, edge: Int)] = [(root, 0)]
      state[root] = 1
      while let top = stack.last {
        if top.edge < next[top.node].count {
          stack[stack.count - 1].edge += 1
          let target = next[top.node][top.edge]
          if state[target] == 1 { continue }
          forward[top.node].append(target)
          if state[target] == 0 {
            state[target] = 1
            stack.append((target, 0))
          }
        } else {
          state[top.node] = 2
          finished.append(top.node)
          stack.removeLast()
        }
      }
    }
    // Reverse finishing order is a topological order of the forward edges.
    var rank = [Int](repeating: 0, count: count)
    for node in finished.reversed() {
      for target in forward[node] { rank[target] = max(rank[target], rank[node] + 1) }
    }
    var perRank: [Int: Int] = [:]
    for value in rank { perRank[value, default: 0] += 1 }
    return ((rank.max() ?? 0) + 1, perRank.values.max() ?? 1)
  }

  /// A sequence diagram: actor boxes above and below, a row per message or note, a column per participant.
  private static func sequenceSize(_ lines: [Substring]) -> CGSize {
    var participants: Set<String> = []
    var rows = 0, blocks = 0
    for line in lines {
      let word = line.prefix { !$0.isWhitespace }.lowercased()
      if word == "participant" || word == "actor" {
        let name = line.dropFirst(word.count).trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace }
        participants.insert(String(name))
      } else if word == "note" {
        rows += 1
      } else if ["loop", "alt", "opt", "par", "critical", "break", "rect", "else", "and"].contains(word) {
        blocks += 1
      } else if let arrow = line.range(of: #"-{1,2}(>>|>|x|\))"#, options: .regularExpression) {
        rows += 1
        participants.insert(line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces))
        let rest = line[arrow.upperBound...].prefix { $0 != ":" }.trimmingCharacters(in: CharacterSet(charactersIn: " +-"))
        participants.insert(rest)
      }
    }
    return CGSize(
      width: CGFloat(max(1, participants.count)) * 200 + 150,
      height: 150 + CGFloat(rows) * 45 + CGFloat(blocks) * 30)
  }
}

extension CGSize {
  fileprivate func adding(height extra: CGFloat) -> CGSize { CGSize(width: width, height: height + extra) }
}
