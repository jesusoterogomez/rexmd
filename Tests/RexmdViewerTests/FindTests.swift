import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdScroll
import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct FindFieldTests {
  private func typed(_ text: String) -> FindField {
    var field = FindField()
    field.open()
    for character in text { field.type(character) }
    return field
  }

  @Test func typingAndBackspaceEditTheQuery() {
    var field = typed("needle")
    #expect(field.query == "needle" && field.isOpen)
    field.delete(.character)
    #expect(field.query == "needl")
    field.delete(.line)
    #expect(field.query.isEmpty)
    // Nothing to delete is no change.
    field.delete(.character)
    field.delete(.word)
    #expect(field.query.isEmpty)
  }

  @Test func optionBackspaceDeletesAWordAtATime() {
    var field = typed("foo bar_baz  qux")
    field.delete(.word)
    #expect(field.query == "foo bar_baz  ")
    // White space before the caret goes first, then the word before it: `_` belongs to words.
    field.delete(.word)
    #expect(field.query == "foo ")
    field.delete(.word)
    #expect(field.query.isEmpty)
    // Punctuation is a run of its own.
    var symbols = typed("a.b->")
    symbols.delete(.word)
    #expect(symbols.query == "a.b")
    symbols.delete(.word)
    #expect(symbols.query == "a.")
  }

  @Test func smartCaseIgnoresCaseUntilTheQueryHasACapital() {
    #expect(!typed("needle").caseSensitive)
    #expect(!typed("n33dle 1").caseSensitive)
    #expect(typed("Needle").caseSensitive)
    #expect(typed("needlE").caseSensitive)
    #expect(typed("é").caseSensitive == false && typed("É").caseSensitive)
    #expect(!FindField().caseSensitive)
  }

  /// Opening over an earlier query selects it: typing replaces it, Backspace clears it.
  @Test func anOpenedQueryIsSelectedAndTypingReplacesIt() {
    var field = typed("old")
    field.close()
    #expect(!field.isOpen && field.query == "old")
    field.open()
    #expect(field.isSelected && field.query == "old")
    field.type("n")
    #expect(field.query == "n" && !field.isSelected)
    field.close()
    field.open()
    field.delete(.character)
    #expect(field.query.isEmpty && !field.isSelected)
    // A new field has nothing to select.
    var fresh = FindField()
    fresh.open()
    #expect(!fresh.isSelected)
  }

  @Test func pastingTakesTheFirstLineWithoutControlCharacters() {
    var field = typed("ab")
    field.paste("cd\nsecond line")
    #expect(field.query == "abcd")
    field.paste("\nonly after a break")
    #expect(field.query == "abcd")
    field.paste("e\u{7}f\tg")
    #expect(field.query == "abcdefg")
    field.paste("")
    #expect(field.query == "abcdefg")
    var selected = typed("old")
    selected.close()
    selected.open()
    selected.paste("new")
    #expect(selected.query == "new")
    // Typed control characters and line breaks are not text.
    field.type("\n")
    field.type("\u{1b}")
    #expect(field.query == "abcdefg")
  }

  @Test func theQueryHasALength() {
    var field = FindField()
    field.open()
    for _ in 0..<(FindField.maxLength + 50) { field.type("a") }
    #expect(field.query.count == FindField.maxLength)
    field.paste(String(repeating: "b", count: 500))
    #expect(field.query.count == FindField.maxLength)
  }
}

@Suite struct FindKeyTests {
  private func command(_ key: Key, open: Bool = false) -> FindCommand? {
    findCommand(for: key, isOpen: open)
  }

  @Test func cmdFOpensTheField() {
    #expect(command(.command("f")) == .open && command(.command("f"), open: true) == .open)
    // `/` does not open find; open, it is a character of the query.
    #expect(command(.char("/")) == nil)
    #expect(command(.char("/"), open: true) == .type("/"))
  }

  @Test func anOpenFieldTakesTypingAndItsEditingKeys() {
    #expect(command(.char("a"), open: true) == .type("a") && command(.char("N"), open: true) == .type("N"))
    #expect(command(.char("n"), open: true) == .type("n") && command(.char(" "), open: true) == .type(" "))
    #expect(command(.char("j"), open: true) == .type("j") && command(.char("r"), open: true) == .type("r"))
    #expect(command(.backspace(.character), open: true) == .delete(.character))
    #expect(command(.backspace(.word), open: true) == .delete(.word))
    #expect(command(.backspace(.line), open: true) == .delete(.line))
    #expect(command(.control("u"), open: true) == .delete(.line))
    #expect(command(.control("w"), open: true) == .delete(.word))
    #expect(command(.command("v"), open: true) == .paste)
    #expect(command(.enter, open: true) == .next && command(.shiftEnter, open: true) == .previous)
    #expect(command(.escape, open: true) == .close)
  }

  /// Tab does nothing to find, and neither do `n` and `N` as keys of find: open they are typed, closed they are the page's.
  @Test func tabAndNAreNotFindKeys() {
    #expect(command(.tab, open: true) == nil && command(.tab) == nil)
    #expect(command(.char("n")) == nil && command(.char("N")) == nil)
    #expect(command(.char("n"), open: true) == .type("n") && command(.char("N"), open: true) == .type("N"))
  }

  /// Scrolling keys and Ctrl-C are not find's while the field is open, and neither are other Cmd keys.
  @Test func scrollingQuittingAndOtherCommandKeysPassThroughAnOpenField() {
    for key in [Key.up, .down, .pageUp, .pageDown, .home, .end, .control("c"), .command("a"), .command("c"), .command("=")] {
      #expect(command(key, open: true) == nil, "\(key)")
    }
  }

  /// With the field closed nothing but Cmd-F is find's: there are no kept matches to step or clear.
  @Test func aClosedFieldTakesOnlyCmdF() {
    let keys: [Key] = [
      .escape, .enter, .shiftEnter, .tab, .backspace(.character), .char("n"), .char("N"), .char("j"), .char("r"),
      .command("v"), .control("u"),
    ]
    for key in keys { #expect(command(key) == nil, "\(key)") }
  }
}

@Suite struct FindPanelClickTests {
  /// A 1200 px pane at scale 2 with a 76 px bar and the scrollbar's column at 1174 px.
  private let layout = FindPanelLayout(paneWidthPx: 1200, barHeightPx: 76, rightLimitPx: 1174, scale: 2)!

  @Test func theButtonsMapToPreviousNextAndClose() {
    #expect(findCommand(forPanel: .previous) == .previous)
    #expect(findCommand(forPanel: .next) == .next)
    #expect(findCommand(forPanel: .close) == .close)
    // The rest of the panel only keeps focus.
    #expect(findCommand(forPanel: .field) == nil)
  }

  @Test func aClickAtAButtonsCentreMapsToItsCommand() {
    func command(_ button: CGRect) -> FindCommand? {
      layout.target(atX: Int(button.midX), y: Int(button.midY)).flatMap { findCommand(forPanel: $0) }
    }
    #expect(command(layout.previousButton) == .previous)
    #expect(command(layout.nextButton) == .next)
    #expect(command(layout.closeButton) == .close)
    // The query area is the panel's, but does nothing.
    #expect(layout.target(atX: Int(layout.textLeftPx) + 4, y: Int(layout.box.midY)) == .field)
  }

  /// The panel is placed above the tiles, thumb and footer, with its own placement.
  @Test func theFrameDrawsThePanelAboveTheRest() {
    let frame = FrameInput(
      slices: [], tileImage: { _ in 1 }, previouslyPlaced: [], bar: 1, progress: 2, progressWidthPx: 0, paneWidthPx: 1200,
      thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 59, cellWidthPx: 16, cellHeightPx: 30,
      barHeightPx: 76, findPanel: 9, findPanelWidthPx: 640, findPanelHeightPx: 72, findPanelX: 500, findPanelY: 92)
    let (out, _) = encodeFrame(frame)
    // Pixel (500, 92) is column 32 and 4 px in, row 4 and 2 px down.
    #expect(
      out.contains(
        Kitty.place(
          id: 9, placement: 4, row: 4, column: 32, srcX: 0, srcY: 0, srcW: 640, srcH: 72, offsetX: 4, offsetY: 2, z: 3)))
    let (without, _) = encodeFrame(
      FrameInput(
        slices: [], tileImage: { _ in 1 }, previouslyPlaced: [], bar: 1, progress: 2, progressWidthPx: 0, paneWidthPx: 1200,
        thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 59, barHeightPx: 76))
    #expect(!without.contains("p=4"))
  }
}

@Suite struct FindSteppingTests {
  @Test func steppingWrapsAroundOnceThePageIsSearchedThrough() {
    #expect(steppedFindIndex(current: 0, count: 3, isComplete: true, forward: true) == 1)
    #expect(steppedFindIndex(current: 2, count: 3, isComplete: true, forward: true) == 0)
    #expect(steppedFindIndex(current: 0, count: 3, isComplete: true, forward: false) == 2)
    #expect(steppedFindIndex(current: 2, count: 3, isComplete: true, forward: false) == 1)
    #expect(steppedFindIndex(current: 0, count: 1, isComplete: true, forward: true) == 0)
    #expect(steppedFindIndex(current: 0, count: 1, isComplete: true, forward: false) == 0)
    #expect(steppedFindIndex(current: 0, count: 0, isComplete: true, forward: true) == nil)
  }

  /// While matches are still being found the last one found is not the last: stepping stays there rather than wrapping.
  @Test func steppingStaysAtTheEndOfWhatIsFoundWhileCounting() {
    #expect(steppedFindIndex(current: 2, count: 3, isComplete: false, forward: true) == 2)
    #expect(steppedFindIndex(current: 0, count: 3, isComplete: false, forward: false) == 0)
    #expect(steppedFindIndex(current: 1, count: 3, isComplete: false, forward: true) == 2)
  }

  @Test func thePanelSaysWhereTheCurrentMatchIs() {
    #expect(findCountText(query: "", matchCount: 0, current: nil, isComplete: true).isEmpty)
    #expect(findCountText(query: "", matchCount: 5, current: 1, isComplete: false).isEmpty)
    #expect(findCountText(query: "a", matchCount: 315, current: 0, isComplete: true) == "1/315")
    #expect(findCountText(query: "a", matchCount: 17, current: 2, isComplete: true) == "3/17")
    #expect(findCountText(query: "a", matchCount: 120, current: 2, isComplete: false) == "3/120+")
    #expect(findCountText(query: "a", matchCount: 0, current: nil, isComplete: true) == "0/0")
    #expect(findCountText(query: "a", matchCount: 0, current: nil, isComplete: false) == "0/0+")
    // Before a current match is chosen it counts as 0.
    #expect(findCountText(query: "a", matchCount: 4, current: nil, isComplete: false) == "0/4+")
  }

  /// A match in view stays; one near the view moves it as little as it takes; one far away is centred.
  @Test func scrollingToAMatchKeepsItAwayFromTheEdges() {
    let view = 1000.0, margin = 90.0
    #expect(offsetRevealingMatch(top: 500, bottom: 530, offset: 400, viewHeight: view, margin: margin) == nil)
    // Just below the view: the line ends a margin inside the bottom edge.
    #expect(offsetRevealingMatch(top: 1400, bottom: 1430, offset: 400, viewHeight: view, margin: margin) == 520)
    // Inside the margin at the bottom or the top is moved too.
    #expect(offsetRevealingMatch(top: 1280, bottom: 1310, offset: 400, viewHeight: view, margin: margin) == nil)
    #expect(offsetRevealingMatch(top: 1290, bottom: 1320, offset: 400, viewHeight: view, margin: margin) == 410)
    #expect(offsetRevealingMatch(top: 420, bottom: 450, offset: 400, viewHeight: view, margin: margin) == 330)
    // Above the view, a margin below the top edge, and never before the page's top.
    #expect(offsetRevealingMatch(top: 300, bottom: 330, offset: 400, viewHeight: view, margin: margin) == 210)
    #expect(offsetRevealingMatch(top: 20, bottom: 50, offset: 100, viewHeight: view, margin: margin) == 0)
    // Far away: in the middle of the view.
    #expect(offsetRevealingMatch(top: 9000, bottom: 9030, offset: 0, viewHeight: view, margin: margin) == 8515)
    #expect(offsetRevealingMatch(top: 5000, bottom: 5030, offset: 9000, viewHeight: view, margin: margin) == 4515)
    #expect(offsetRevealingMatch(top: 100, bottom: 130, offset: 9000, viewHeight: view, margin: margin) == 0)
  }
}

/// The current match follows the reader's place from one page to another: the other mode, a reload.
@MainActor @Suite struct FindMappingTests {
  struct NoImages: ImageProviding {
    func image(source: String) -> CGImage? { nil }
  }

  static let source = """
    # Title with needle

    First paragraph, no match.

    A paragraph that mentions the needle once
    and again on its second line, needle.

    ```
    let needle = 1
    ```

    Closing words about a needle.
    """

  func page(_ kind: PageKind, _ text: String = source) -> Page {
    let document = parseMarkdown(Data(text.utf8))
    let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)
    let page =
      kind == .raw
      ? Page(raw: document, theme: .fallbackDark, metrics: metrics)
      : Page(
        preview: document, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    page.startFind(query: "needle", caseSensitive: false)
    while !page.isFindComplete { _ = page.continueFind(budget: .milliseconds(2)) }
    return page
  }

  func lines(_ page: Page) -> [Int] {
    (0..<page.findMatchCount).map { page.sourceLine(ofCharacter: page.findMatch($0).location) ?? 0 }
  }

  @Test func bothViewsFindTheMatchesOfTheirOwnText() {
    // Preview: one per place the word is shown; raw: the same words in the source.
    #expect(page(.preview).findMatchCount == 5)
    #expect(page(.raw).findMatchCount == 5)
    #expect(lines(page(.raw)) == [1, 5, 6, 9, 12])
    #expect(lines(page(.preview)).first == 1 && lines(page(.preview)).last == 12)
  }

  /// The match chosen on the other page is the one at the same place in the source, or the first after it.
  @Test func theCurrentMatchMapsToTheNearestAtTheSameSourcePosition() {
    let raw = page(.raw), preview = page(.preview)
    for (rawIndex, line) in lines(raw).enumerated() {
      // From raw to preview: its source line gives the place; the preview match chosen is at or after it, and no earlier
      // match of the preview is at or after it.
      let chosen = findMatchToSelect(on: preview, from: .line(line))
      #expect(chosen != nil)
      if let found = chosen {
        #expect(lines(preview)[found] >= line - 1, "raw match \(rawIndex) on line \(line) -> preview \(found)")
        #expect(found == 0 || lines(preview)[found - 1] < line || lines(preview)[found - 1] == lines(preview)[found])
      }
    }
    // The paragraph's two matches on lines 5 and 6 of the raw source: the one on line 6 maps into the same preview block.
    let second = findMatchToSelect(on: preview, from: .line(6))
    #expect(second.map { lines(preview)[$0] } == 5 || second.map { lines(preview)[$0] } == 6)
    // From preview to raw: the line the preview match is on.
    let closing = preview.findMatchCount - 1
    let place = preview.sourceLine(ofCharacter: preview.findMatch(closing).location)!
    #expect(findMatchToSelect(on: raw, from: .line(place)) == raw.findMatchCount - 1)
  }

  /// A place after the last match takes the last for a mapped line and wraps to the first for a typed one; while the page
  /// is not searched through, or has no match, nothing is chosen.
  @Test func pastTheLastMatchTheChoiceWrapsOrTakesTheLast() {
    let raw = page(.raw)
    let end = raw.builtCharacters
    #expect(findMatchToSelect(on: raw, from: .character(end)) == 0)
    #expect(findMatchToSelect(on: raw, from: .line(99)) == raw.findMatchCount - 1)
    #expect(findMatchToSelect(on: raw, from: .character(0)) == 0)
    let second = raw.findMatch(1).location
    #expect(findMatchToSelect(on: raw, from: .character(second)) == 1)
    #expect(findMatchToSelect(on: raw, from: .character(second + 1)) == 2)
    // A search that has not reached the place yet, and one with nothing to find, choose nothing.
    raw.startFind(query: "needle", caseSensitive: false)
    #expect(findMatchToSelect(on: raw, from: .character(0)) == nil)
    raw.startFind(query: "absent", caseSensitive: false)
    while !raw.isFindComplete { _ = raw.continueFind(budget: .milliseconds(2)) }
    #expect(findMatchToSelect(on: raw, from: .character(0)) == nil && findMatchToSelect(on: raw, from: .line(3)) == nil)
  }

  /// A reload re-runs the query on the new text: the match at the place the reader was in is chosen again, though the text
  /// before it changed.
  @Test func aReloadedPageKeepsTheCurrentMatchAtItsPlace() {
    let before = page(.preview)
    let current = before.findMatchCount - 2
    let line = before.sourceLine(ofCharacter: before.findMatch(current).location)!
    // Two paragraphs, one with a match, are added above.
    let after = page(.preview, "Added needle paragraph.\n\nAnother needle one.\n\n" + Self.source)
    let chosen = findMatchToSelect(on: after, from: .line(line + 4))
    #expect(chosen == current + 2)
  }
}
