import Foundation
import RexmdLayout
import RexmdTerminal

/// The find field's text and what editing does to it.
public struct FindField: Equatable, Sendable {
  public private(set) var query = ""
  public private(set) var isOpen = false
  /// The query is shown selected, as when find is opened again over an earlier query: the next typing replaces it.
  public private(set) var isSelected = false

  /// The longest query; typing and pasting stop there.
  public static let maxLength = 200

  public init(query: String = "") {
    self.query = query
  }

  /// Smart case: a query with an uppercase letter is matched exactly, any other ignores case.
  public var caseSensitive: Bool { query.contains { $0.isUppercase } }

  /// Opens the field. An earlier query stays, selected.
  public mutating func open() {
    isOpen = true
    isSelected = !query.isEmpty
  }

  /// Closes the field; the query stays for the next time it opens.
  public mutating func close() {
    isOpen = false
    isSelected = false
  }

  /// Types `character`: text only, never a line break or a control character.
  public mutating func type(_ character: Character) {
    guard Self.isText(character) else { return }
    replaceSelection()
    if query.count < Self.maxLength { query.append(character) }
  }

  /// Pasted `text`: its first line, with control characters left out.
  public mutating func paste(_ text: String) {
    let line = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let typed = line.filter(Self.isText)
    guard !typed.isEmpty else { return }
    replaceSelection()
    query = String((query + typed).prefix(Self.maxLength))
  }

  /// Backspace: a character, a word (the white space before the caret, then the run of letters and digits or of other
  /// characters before that), or the whole query. A selected query goes whole whichever it is.
  public mutating func delete(_ deletion: Deletion) {
    if isSelected {
      query = ""
      isSelected = false
      return
    }
    switch deletion {
    case .character:
      if !query.isEmpty { query.removeLast() }
    case .line:
      query = ""
    case .word:
      var characters = Array(query)
      while let last = characters.last, last.isWhitespace { characters.removeLast() }
      if let last = characters.last {
        let isWord = Self.isWordCharacter(last)
        while let next = characters.last, !next.isWhitespace, Self.isWordCharacter(next) == isWord {
          characters.removeLast()
        }
      }
      query = String(characters)
    }
  }

  private mutating func replaceSelection() {
    guard isSelected else { return }
    query = ""
    isSelected = false
  }

  private static func isText(_ character: Character) -> Bool {
    !character.isNewline && !character.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }

  private static func isWordCharacter(_ character: Character) -> Bool {
    character.isLetter || character.isNumber || character == "_"
  }
}

/// What a key does to find.
public enum FindCommand: Equatable, Sendable {
  /// Open the field (or select its query again, when it is open).
  case open
  case type(Character)
  case delete(Deletion)
  /// Paste the pasteboard's text into the field.
  case paste
  case next, previous
  /// Close the field and keep the matches shown, to be stepped with `n` and `N`.
  case commit
  /// Close the field, or the kept matches, and clear them.
  case close
}

/// The find command for `key`. Cmd-F opens the field always, and `/` when it is closed. While it is open every printable
/// key goes into it, and Enter steps to the next match, Shift-Enter to the previous, Tab commits, Escape closes; the
/// arrows and paging keys keep scrolling and Ctrl-C quits. With the field closed and matches kept (`hasMatches`), `n` and
/// `N` step and Escape clears them. Nil for any other key.
public func findCommand(for key: Key, isOpen: Bool, hasMatches: Bool) -> FindCommand? {
  if key == .command("f") { return .open }
  if isOpen {
    switch key {
    case .escape: return .close
    case .enter: return .next
    case .shiftEnter: return .previous
    case .tab: return .commit
    case .backspace(let deletion): return .delete(deletion)
    case .control("u"): return .delete(.line)
    case .control("w"): return .delete(.word)
    case .command("v"): return .paste
    case .char(let character): return .type(character)
    default: return nil
    }
  }
  switch key {
  case .char("/"): return .open
  case .char("n") where hasMatches: return .next
  case .char("N") where hasMatches: return .previous
  case .escape where hasMatches: return .close
  default: return nil
  }
}

/// What the bar says of a search: `3 of 17`, with a `+` after the count while the page is not searched through; `No matches`
/// once it is, and none; nothing for an empty query.
public func findStatus(query: String, matchCount: Int, current: Int?, isComplete: Bool) -> String {
  guard !query.isEmpty else { return "" }
  let plus = isComplete ? "" : "+"
  guard matchCount > 0 else { return isComplete ? "No matches" : "Searching…" }
  guard let current else { return "\(matchCount)\(plus) found" }
  return "\(current + 1) of \(matchCount)\(plus)"
}

/// The match to step to from `current` among `count` found so far, or nil when there are none. Stepping past the last
/// match wraps to the first, and before the first to the last, once the page is searched through; before that it stays
/// at the end of what is found, as more matches may come.
public func steppedFindIndex(current: Int, count: Int, isComplete: Bool, forward: Bool) -> Int? {
  guard count > 0 else { return nil }
  if forward { return current + 1 < count ? current + 1 : (isComplete ? 0 : count - 1) }
  return current > 0 ? min(current - 1, count - 1) : (isComplete ? count - 1 : 0)
}

/// Where the current match is chosen from.
public enum FindAnchor: Equatable, Sendable {
  /// A character of the page's text: the match at or after it. Past the last match the search wraps to the first.
  case character(Int)
  /// A source line, as another view or a new page of the same file maps a place: the match at or after the line's
  /// text, else the last.
  case line(Int)
}

/// The match of `page`, among those found so far, to make current from `anchor`; nil while the search has not reached
/// one (more may be found), and for good when the page is searched through with none.
@MainActor public func findMatchToSelect(on page: Page, from anchor: FindAnchor) -> Int? {
  let character: Int
  switch anchor {
  case .character(let index): character = index
  case .line(let line):
    guard let index = page.character(atSourceLine: line) else { return nil }
    character = index
  }
  if let index = page.firstFindMatch(atOrAfter: character) { return index }
  guard page.isFindComplete, page.findMatchCount > 0 else { return nil }
  switch anchor {
  case .character: return 0
  case .line: return page.findMatchCount - 1
  }
}

/// Where to scroll to show a match whose line spans `top` to `bottom` on the page: nil when it is in view with `margin`
/// to spare. A match near the view moves it as little as it takes to bring the line `margin` inside the edge; a far one,
/// more than a view's height away, is put in the middle of the view.
public func offsetRevealingMatch(top: Double, bottom: Double, offset: Double, viewHeight: Double, margin: Double) -> Double? {
  if top >= offset + margin && bottom <= offset + viewHeight - margin { return nil }
  if bottom < offset - viewHeight || top > offset + 2 * viewHeight {
    return max(0, (top + bottom) / 2 - viewHeight / 2)
  }
  if top < offset + margin { return max(0, top - margin) }
  return bottom + margin - viewHeight
}
