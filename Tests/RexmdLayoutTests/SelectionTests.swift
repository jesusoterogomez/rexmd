import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import Testing

@MainActor @Suite struct SelectionTests {
  let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)

  func preview(_ markdown: String) -> Page {
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics, images: NoImages(),
      highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    return page
  }

  func raw(_ markdown: String) -> Page {
    let page = Page(raw: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics)
    page.ensureLayout(throughY: .infinity)
    return page
  }

  func range(of text: String, in page: Page) -> NSRange {
    page.storage.mutableString.range(of: text)
  }

  /// The page position of the middle of character `index`'s glyph.
  func center(ofCharacter index: Int, in page: Page) -> (x: Double, y: Double) {
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
    let rect = page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.container)
    return (Double(rect.midX + page.typography.contentX), Double(rect.midY + page.textTop))
  }

  @Test func changedCharactersAreOnlyWhatTheHeadCrossed() {
    let old = NSRange(location: 10, length: 20)
    #expect(changedCharacters(from: old, to: NSRange(location: 10, length: 25)) == [NSRange(location: 30, length: 5)])
    #expect(changedCharacters(from: old, to: NSRange(location: 5, length: 25)) == [NSRange(location: 5, length: 5)])
    #expect(changedCharacters(from: old, to: old) == [])
    #expect(changedCharacters(from: nil, to: old) == [old])
    #expect(changedCharacters(from: old, to: nil) == [old])
    #expect(changedCharacters(from: old, to: NSRange(location: 50, length: 5)) == [old, NSRange(location: 50, length: 5)])
    #expect(changedCharacters(from: NSRange(location: 3, length: 0), to: nil) == [])
  }

  @Test func hitTestingFindsTheCharacterUnderThePointer() {
    let page = preview("Hello wonderful world\n\nSecond paragraph here")
    let w = range(of: "wonderful", in: page).location
    let point = center(ofCharacter: w, in: page)
    // Left half of the glyph: the boundary before it; right half: after it.
    #expect(page.characterIndex(atX: point.x - 2, y: point.y) == w)
    #expect(page.characterIndex(atX: point.x + 4, y: point.y) == w + 1)
    let s = range(of: "Second", in: page).location
    let second = center(ofCharacter: s + 2, in: page)
    #expect(page.characterIndex(atX: second.x - 1, y: second.y) == s + 2)
  }

  @Test func rawHitTestingStaysOutOfTheLineNumbers() {
    let page = raw("first line\nsecond line")
    let start = range(of: "second", in: page).location
    let point = center(ofCharacter: start, in: page)
    // Far left, over the gutter: the start of the line's text.
    #expect(page.characterIndex(atX: 0, y: point.y) == start)
  }

  @Test func wordsAndParagraphsGrowFromTheBoundary() {
    let page = preview("Hello wonderful world\n\nSecond paragraph here")
    let w = range(of: "wonderful", in: page)
    #expect(page.range(of: .word, at: w.location + 3) == w)
    #expect(page.range(of: .character, at: w.location + 3) == NSRange(location: w.location + 3, length: 0))
    let paragraph = page.range(of: .paragraph, at: w.location)
    #expect(page.storage.mutableString.substring(with: paragraph) == "Hello wonderful world\n")
  }

  @Test func plainTextIsTheTextAsShown() {
    let page = preview(
      """
      # Title

      Some *emphasis* and `code` here.

      - one
      - two

      1. first
      2. second

      - [x] done

      ```swift
      let x = 1
      let y = 2
      ```
      """)
    let all = NSRange(location: 0, length: page.storage.length)
    let text = page.plainText(for: all)
    #expect(
      text == """
        Title
        Some emphasis and code here.
        • one
        • two
        1. first
        2. second
        ☑ done
        let x = 1
        let y = 2
        """)
    #expect(!text.contains("\u{FFFC}") && !text.contains("\u{2060}"))
  }

  @Test func plainTextLeavesOutTablesAndImages() {
    let page = preview("before\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nafter")
    let text = page.plainText(for: NSRange(location: 0, length: page.storage.length))
    #expect(text.hasPrefix("before\n"))
    #expect(text.hasSuffix("after"))
    #expect(!text.contains("\u{FFFC}"))
  }

  @Test func rawPlainTextHasNoLineNumbers() {
    let page = raw("# Title\n\n- item one\n- item two")
    let start = range(of: "Title", in: page).location
    let end = range(of: "item two", in: page)
    let text = page.plainText(for: NSRange(location: start, length: end.upperBound - start))
    #expect(text == "Title\n\n- item one\n- item two")
  }

  /// The x where the glyph of character `index` starts, from the text container's left edge.
  func glyphX(_ index: Int, in page: Page) -> CGFloat {
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
    return page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.container).minX
  }

  func glyphMaxX(_ index: Int, in page: Page) -> CGFloat {
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
    return page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.container).maxX
  }

  func allGlyphs(_ page: Page) -> NSRange {
    page.layoutManager.glyphRange(forCharacterRange: NSRange(location: 0, length: page.storage.length), actualCharacterRange: nil)
  }

  @Test func theHighlightEndsAtEachLinesLastSelectedGlyph() {
    let page = preview("Short line.\n\nAnother short one.\n\nEnd here")
    let start = range(of: "Short", in: page).location
    let end = range(of: "End", in: page).upperBound
    page.selection = NSRange(location: start, length: end - start)
    let rects = page.selectionRects(in: allGlyphs(page))
    let lastOfFirst = range(of: "line.", in: page).upperBound - 1
    let lastOfSecond = range(of: "one.", in: page).upperBound - 1
    // One rect per line: the two text lines end at their last glyph, never at the container's edge.
    #expect(rects.count == 3)
    #expect(abs(rects[0].maxX - glyphMaxX(lastOfFirst, in: page)) < 0.5)
    #expect(abs(rects[1].maxX - glyphMaxX(lastOfSecond, in: page)) < 0.5)
    #expect(rects.allSatisfy { $0.maxX < page.container.size.width / 2 })
    #expect(abs(rects[2].maxX - glyphMaxX(end - 1, in: page)) < 0.5)
  }

  @Test func aBlankLineInsideTheSelectionGetsASmallMark() {
    let page = raw("first\n\nthird")
    let start = range(of: "first", in: page).location
    let end = range(of: "third", in: page).upperBound
    page.selection = NSRange(location: start, length: end - start)
    let rects = page.selectionRects(in: allGlyphs(page))
    #expect(rects.count == 3)
    #expect(rects[1].width > 0 && rects[1].width <= page.typography.px(4) + 0.5)
  }

  @Test func rawLineNumbersAreNeverHighlightedNorCopied() {
    // Long enough lines to wrap at this width, and enough lines for two-digit numbers.
    let long = String(repeating: "wrapping words ", count: 30)
    let source = (1...12).map { "line \($0) \($0 == 5 ? long : "")" }.joined(separator: "\n")
    let page = raw(source)
    let textX = glyphX(range(of: "line 1 ", in: page).location, in: page)
    func check(_ selection: NSRange) {
      page.selection = selection
      let rects = page.selectionRects(in: allGlyphs(page))
      #expect(!rects.isEmpty)
      #expect(rects.allSatisfy { $0.minX >= textX - 0.5 })
      let text = page.plainText(for: selection)
      #expect(!text.split(separator: "\n").contains { $0.first?.isNumber == true })
    }
    // A drag from the gutter of line 3 to the gutter of line 11, as the hit test gives it.
    let y3 = center(ofCharacter: range(of: "line 3", in: page).location, in: page).y
    let y11 = center(ofCharacter: range(of: "line 11", in: page).location, in: page).y
    let a = page.characterIndex(atX: 0, y: y3), b = page.characterIndex(atX: 0, y: y11)
    #expect(a == range(of: "line 3", in: page).location)
    check(NSRange(location: a, length: b - a))
    // The whole text, as select-all clamps it, numbers and all.
    check(NSRange(location: 0, length: page.storage.length))
    // A triple click on the wrapped line.
    check(page.range(of: .paragraph, at: range(of: "wrapping", in: page).location))
    #expect(page.plainText(for: NSRange(location: 0, length: page.storage.length)).hasPrefix("line 1 \nline 2"))
  }

  @Test func keyboardStepsMoveTheFocusLikeATextView() {
    let page = preview("Hello wonderful world\n\nSecond paragraph here\nwith a second line")
    var goal: Double?
    let w = range(of: "wonderful", in: page)
    #expect(page.moved(w.location, by: .characterForward, goalX: &goal) == w.location + 1)
    #expect(page.moved(w.location, by: .characterBackward, goalX: &goal) == w.location - 1)
    #expect(page.moved(w.location, by: .wordForward, goalX: &goal) == w.upperBound)
    #expect(page.moved(w.upperBound, by: .wordBackward, goalX: &goal) == w.location)
    #expect(page.moved(w.location + 2, by: .lineStart, goalX: &goal) == 0)
    #expect(page.moved(w.location + 2, by: .lineEnd, goalX: &goal) == range(of: "world", in: page).upperBound)
    let second = range(of: "Second", in: page).location
    #expect(page.moved(second + 3, by: .paragraphStart, goalX: &goal) == second)
    #expect(page.moved(second, by: .paragraphStart, goalX: &goal) < second)
    // The soft break joins both source lines into one paragraph.
    #expect(page.moved(second, by: .paragraphEnd, goalX: &goal) == range(of: "second line", in: page).upperBound)
    #expect(page.moved(5, by: .documentStart, goalX: &goal) == 0)
    #expect(page.moved(5, by: .documentEnd, goalX: &goal) == Page.documentEnd)
    // Down a line and back up keeps the horizontal position.
    let down = page.moved(w.location + 2, by: .lineDown, goalX: &goal)
    #expect(goal != nil)
    #expect(down > w.upperBound)
    #expect(page.moved(down, by: .lineUp, goalX: &goal) == w.location + 2)
    _ = page.moved(down, by: .characterForward, goalX: &goal)
    #expect(goal == nil)
  }

  @Test func rawKeyboardStepsSkipTheLineNumbers() {
    let page = raw("ab\ncd")
    var goal: Double?
    let c = range(of: "cd", in: page).location
    // Left from the start of line 2's text goes to the end of line 1, right from there back again.
    #expect(page.moved(c, by: .characterBackward, goalX: &goal) == range(of: "ab", in: page).upperBound)
    #expect(page.moved(range(of: "ab", in: page).upperBound, by: .characterForward, goalX: &goal) == c)
    #expect(page.moved(c + 1, by: .lineStart, goalX: &goal) == c)
    #expect(page.documentStart == range(of: "ab", in: page).location)
  }

  @Test func selectAllHighlightsTheWholeLongPageTopToBottom() {
    let page = preview((1...400).map { "Paragraph \($0) of the long page." }.joined(separator: "\n\n"))
    page.selection = NSRange(location: 0, length: Page.documentEnd)
    let height = CGFloat(page.heightPx)
    // Every band of the page down to its last line has highlighted lines.
    for top in stride(from: CGFloat(0), to: height - 200, by: 512) {
      let glyphs = page.layoutManager.glyphRange(
        forBoundingRectWithoutAdditionalLayout: CGRect(x: 0, y: top, width: 2000, height: 512), in: page.container)
      #expect(!page.selectionRects(in: glyphs).isEmpty, "band at \(top)")
    }
    let last = range(of: "Paragraph 400", in: page)
    let lastGlyphs = page.layoutManager.glyphRange(forCharacterRange: last, actualCharacterRange: nil)
    #expect(!page.selectionRects(in: lastGlyphs).isEmpty)
  }

  @Test func rawShiftUpUndoesShiftDownAndExtendsUpward() {
    let long = String(repeating: "wrapping words ", count: 30)
    let page = raw((1...30).map { "line \($0) \($0 == 12 ? long : "")" }.joined(separator: "\n"))
    func start(_ n: Int) -> Int { range(of: "line \(n) ", in: page).location }
    var goal: Double?
    // From the start of line 5: down three lines, then up two, leaves one line selected.
    let anchor = start(5)
    var focus = anchor
    for _ in 0..<3 { focus = page.moved(focus, by: .lineDown, goalX: &goal) }
    #expect(focus == start(8))
    for _ in 0..<2 { focus = page.moved(focus, by: .lineUp, goalX: &goal) }
    #expect(focus == start(6))
    // Up from a fresh origin extends upward, line by line.
    goal = nil
    focus = page.moved(start(5), by: .lineUp, goalX: &goal)
    #expect(focus == start(4))
    focus = page.moved(focus, by: .lineUp, goalX: &goal)
    #expect(focus == start(3))
    // Across the wrapped line 12: up from line 13 lands on 12's last row, then on its earlier rows, then on line 11.
    goal = nil
    focus = start(13)
    var seen: [Int] = []
    for _ in 0..<12 {
      focus = page.moved(focus, by: .lineUp, goalX: &goal)
      seen.append(focus)
      if focus <= start(11) { break }
    }
    #expect(seen.last == start(11))
    #expect(seen.count > 3)
    #expect(seen.dropLast().allSatisfy { $0 >= start(12) && $0 < start(13) })
    // Up and down through empty lines, which have only their break: a case met in real use, as raw Markdown is full of them.
    let gaps = raw("one\n\n\nfour")
    let one = gaps.storage.mutableString.range(of: "one").location
    let four = gaps.storage.mutableString.range(of: "four").location
    goal = nil
    var at = four
    var ups: [Int] = []
    for _ in 0..<3 {
      at = gaps.moved(at, by: .lineUp, goalX: &goal)
      ups.append(at)
    }
    #expect(ups.count == Set(ups).count && ups.last == one)
    for _ in 0..<3 { at = gaps.moved(at, by: .lineDown, goalX: &goal) }
    #expect(at == four)
    // Option-Up and Cmd-Up go up too.
    goal = nil
    #expect(page.moved(start(8) + 3, by: .paragraphStart, goalX: &goal) == start(8))
    #expect(page.moved(start(8), by: .paragraphStart, goalX: &goal) == start(7))
    #expect(page.moved(start(8), by: .documentStart, goalX: &goal) == start(1))
  }

  @Test func aSelectionToTheDocumentEndIsClampedToTheBuiltText() {
    let page = preview("one\n\ntwo")
    page.selection = NSRange(location: 0, length: Page.documentEnd)
    #expect(page.plainText(for: page.selection!) == "one\ntwo")
    #expect(!page.selectionRects(in: allGlyphs(page)).isEmpty)
  }

  @Test func aDragRedrawsOnlyTheLinesTheHeadCrossed() {
    let page = preview((1...200).map { "Paragraph number \($0)." }.joined(separator: "\n\n"))
    let start = range(of: "Paragraph number 1.", in: page).location
    let to150 = range(of: "Paragraph number 150.", in: page)
    let to151 = range(of: "Paragraph number 151.", in: page)
    let old = NSRange(location: start, length: to150.upperBound - start)
    let new = NSRange(location: start, length: to151.upperBound - start)
    let rects = page.selectionChangeRects(from: old, to: new)
    #expect(rects.count == 1)
    let line = page.laidOutRect(of: to151)!
    // The changed characters start at the end of paragraph 150 and run through paragraph 151: two lines at most.
    #expect(rects[0].height <= line.height * 2 + 1)
    #expect(rects[0].maxY >= line.maxY - 0.5)
  }

  @Test func cleanedPlainTextTidiesTheShownText() {
    #expect(Page.cleanedPlainText("\t1.\tfirst  \n\u{2060}x\u{FFFC}y\u{2028}z\n\u{00A0}\n\n") == "1. first\nxy\nz")
    #expect(Page.cleanedPlainText("key\tvalue") == "key\tvalue")
  }
}
