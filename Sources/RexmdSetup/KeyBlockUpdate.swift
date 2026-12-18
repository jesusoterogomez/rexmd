import CryptoKit
import Foundation

// What an installed key block is to the running rexmd, and what a viewer may do about it without asking.
//
// `brew upgrade` replaces the program and leaves init.lua alone, so after an upgrade the block in init.lua can be an
// earlier rexmd's. A viewer refreshes it itself only when the two blocks bind the same keys: what changed is then the
// block's own actions (how a key reaches rexmd, the sidebar swipe actions), which the user agreed to when they ran setup.
// A block whose keys differ waits for `rexmd setup`, so no key changes without the user asking.

extension RexKeyBlock {
  /// The block's revision. Raise it by one whenever `body` changes (KeyBlockUpdateTests pins the stamp): a viewer
  /// refreshes the blocks of earlier revisions and leaves those of later ones, written by a newer rexmd, alone.
  static let revision = 1

  /// What a block's begin line says about it: `v<revision>-<hash>`, the hash being the first 12 hex digits of the
  /// SHA-256 of its body. Blocks written before revision 1 have none.
  public struct Stamp: Equatable, Sendable {
    public var revision: Int
    public var hash: String

    public init(revision: Int, hash: String) {
      self.revision = revision
      self.hash = hash
    }

    /// The stamp in `beginLine`, the first word after `-- >>> rexmd`; nil when there is none.
    public init?(beginLine: String) {
      let lead = RexKeyBlock.beginPrefix + " "
      guard beginLine.hasPrefix(lead) else { return nil }
      let word = beginLine.dropFirst(lead.count).prefix { $0 != " " }
      guard word.first == "v", let dash = word.firstIndex(of: "-"),
        let revision = Int(word[word.index(after: word.startIndex)..<dash])
      else { return nil }
      let hash = word[word.index(after: dash)...]
      guard hash.count == 12, hash.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
      self.init(revision: revision, hash: String(hash))
    }

    /// As the begin line has it: `v1-0123456789ab`.
    public var text: String { "v\(revision)-\(hash)" }
  }

  /// This rexmd's stamp.
  public static let stamp = Stamp(revision: revision, hash: hash(of: body))

  /// The first 12 hex digits of the SHA-256 of `body`.
  static func hash(of body: String) -> String {
    SHA256.hash(data: Data(body.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
  }

  /// What a viewer may do with the rexmd block in an init.lua.
  public enum Update: Equatable, Sendable {
    /// No rexmd block: the user never ran setup, or uninstalled. Nothing is ever added.
    case missing
    /// The block this rexmd writes.
    case current
    /// A later revision's block, written by a newer rexmd: left alone.
    case newer
    /// An earlier or edited block that binds the same keys as this rexmd's: a viewer may replace it.
    case refresh
    /// Replacing it is the user's to ask for, with `rexmd setup`.
    case needsSetup(NeedsSetup)
  }

  public enum NeedsSetup: Equatable, Sendable {
    /// The block binds other keys, or binds them to other actions.
    case keysChanged
    /// More than one rexmd block.
    case several
  }

  /// What a viewer may do with the rexmd block in `text`.
  static func update(for text: String) -> Update {
    let ranges = blockRanges(in: text)
    guard let range = ranges.first else { return .missing }
    guard ranges.count == 1 else { return .needsSetup(.several) }
    let installed = text[range]
    if installed == block { return .current }
    var lines = installed.split(separator: "\n", omittingEmptySubsequences: false)
    let beginLine = String(lines.removeFirst())
    if let stamp = Stamp(beginLine: beginLine), stamp.revision > revision { return .newer }
    // The body: what is left without the end line and the newline after it.
    while let last = lines.last, last.isEmpty || last.trimmingCharacters(in: .whitespaces) == end { lines.removeLast() }
    let installedBody = lines.joined(separator: "\n")
    return bindings(in: installedBody) == bindings(in: body) ? .refresh : .needsSetup(.keysChanged)
  }

  /// The key bindings in `lua`, in order: each `rex.bind(...)` and `rex.unbind(...)` call, with the spaces and line
  /// breaks outside its strings taken out. Calls in comments or inside strings are not bindings.
  static func bindings(in lua: String) -> [String] {
    let characters = Array(withoutComments(lua))
    let calls = ["rex.bind(", "rex.unbind("].map(Array.init)
    var found: [String] = []
    var quote: Character?
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if let open = quote {
        if character == "\\" {
          index += 2
          continue
        }
        if character == open || character == "\n" { quote = nil }
        index += 1
        continue
      }
      if character == "\"" || character == "'" {
        quote = character
        index += 1
        continue
      }
      let startsCall = calls.contains { call in
        index + call.count <= characters.count && Array(characters[index..<index + call.count]) == call
      }
      let afterName = index > 0 && (characters[index - 1].isLetter || characters[index - 1].isNumber
        || characters[index - 1] == "_" || characters[index - 1] == ".")
      if startsCall, !afterName {
        let (call, next) = Self.call(in: characters, from: index)
        found.append(call)
        index = next
        continue
      }
      index += 1
    }
    return found
  }

  /// The call starting at `start` through its closing parenthesis, without spaces outside strings, and the index after
  /// it.
  private static func call(in characters: [Character], from start: Int) -> (String, Int) {
    var text = ""
    var depth = 0
    var quote: Character?
    var index = start
    while index < characters.count {
      let character = characters[index]
      index += 1
      if let open = quote {
        text.append(character)
        if character == "\\", index < characters.count {
          text.append(characters[index])
          index += 1
        } else if character == open {
          quote = nil
        }
        continue
      }
      if character.isWhitespace { continue }
      text.append(character)
      switch character {
      case "\"", "'": quote = character
      case "(": depth += 1
      case ")":
        depth -= 1
        if depth == 0 { return (text, index) }
      default: break
      }
    }
    return (text, index)
  }

  /// `lua` with each line's `--` comment taken out; a `--` inside a string is kept.
  private static func withoutComments(_ lua: String) -> String {
    lua.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
      var quote: Character?
      var escaped = false
      var previous: Character?
      for index in line.indices {
        let character = line[index]
        defer { previous = character }
        if let open = quote {
          if escaped {
            escaped = false
          } else if character == "\\" {
            escaped = true
          } else if character == open {
            quote = nil
          }
          continue
        }
        if character == "\"" || character == "'" {
          quote = character
        } else if character == "-", previous == "-" {
          return line[..<line.index(before: index)]
        }
      }
      return line
    }.joined(separator: "\n")
  }

  /// `data` with its one rexmd block replaced by the current block, every byte outside it as it was; nil when `data` is
  /// not UTF-8 or does not hold exactly one rexmd block.
  static func refreshed(_ data: Data) -> Data? {
    let data = Data(data)
    let text = String(decoding: data, as: UTF8.self)
    guard Data(text.utf8) == data else { return nil }
    let ranges = blockRanges(in: text)
    guard ranges.count == 1, let range = ranges.first else { return nil }
    let lower = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
    let upper = text.utf8.distance(from: text.startIndex, to: range.upperBound)
    return data[0..<lower] + Data(block.utf8) + data[upper...]
  }
}
