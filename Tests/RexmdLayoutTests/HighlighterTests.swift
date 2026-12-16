import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

@Suite struct HighlighterTests {
  @Test func tokensForSwift() async {
    let store = HighlightStore()
    await withCheckedContinuation { done in
      store.request(language: "swift", code: "let x = \"hi\" // c") { done.resume() }
    }
    let tokens = store.tokens(language: "swift", code: "let x = \"hi\" // c")!
    #expect(tokens.contains { $0.scope == "keyword" && $0.range == 0..<3 })
    #expect(tokens.contains { $0.scope == "string" })
    #expect(tokens.contains { $0.scope == "comment" })
  }

  @Test func unknownLanguageIsEmptyNotAnError() async {
    let store = HighlightStore()
    await withCheckedContinuation { done in store.request(language: "nope", code: "x") { done.resume() } }
    #expect(store.tokens(language: "nope", code: "x") == [])
  }

  @MainActor @Test func highlightingDoesNotChangeHeight() async {
    let store = HighlightStore()
    let p = Page(
      preview: parseMarkdown(Data("```swift\nlet a = 1\nlet b = 2\n```\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    p.ensureLayout(throughY: .infinity)
    let before = p.heightPx
    await withCheckedContinuation { done in
      store.request(language: "swift", code: "let a = 1\nlet b = 2\n") { done.resume() }
    }
    #expect(!p.applyPendingHighlights().isEmpty)
    #expect(p.heightPx == before)
  }

  @Test func aliasesResolveThroughHighlightJS() async {
    let store = HighlightStore()
    let samples = [
      ("js", "const a = 1"), ("ts", "let a: number = 1"), ("sh", "echo \"hi\""), ("yml", "key: \"value\""),
    ]
    for (language, code) in samples {
      await withCheckedContinuation { done in store.request(language: language, code: code) { done.resume() } }
      #expect(store.tokens(language: language, code: code)?.isEmpty == false, "\(language)")
    }
  }

  /// Offsets count UTF-16 code units, so a two-unit emoji and a one-unit accented letter before a keyword
  /// move it by three.
  @Test func tokenOffsetsAreUTF16() async {
    let store = HighlightStore()
    let comment = "// \u{E9}\u{1F600}\n"
    let code = comment + "return"
    await withCheckedContinuation { done in store.request(language: "swift", code: code) { done.resume() } }
    let start = (comment as NSString).length
    #expect(start == 7)
    #expect(store.tokens(language: "swift", code: code)?.contains { $0.scope == "keyword" && $0.range == start..<start + 6 } == true)
  }

  /// Nested scopes: the innermost wins, and a dotted scope such as `title.function` keeps its full name.
  @Test func innermostScopeWins() async throws {
    let store = HighlightStore()
    let code = "func go() {}"
    await withCheckedContinuation { done in store.request(language: "swift", code: code) { done.resume() } }
    let tokens = try #require(store.tokens(language: "swift", code: code))
    #expect(tokens.contains { $0.scope == "keyword" && $0.range == 0..<4 })
    #expect(tokens.contains { $0.scope.hasPrefix("title") && $0.range == 5..<7 })
    // Tokens never overlap.
    #expect(zip(tokens, tokens.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound })
  }

  @Test func codeOverTheSizeCapStaysUnhighlighted() async {
    let store = HighlightStore()
    let code = String(repeating: "let a = 1\n", count: HighlightStore.maximumCodeLength / 10 + 1)
    await withCheckedContinuation { done in store.request(language: "swift", code: code) { done.resume() } }
    #expect(store.tokens(language: "swift", code: code) == [])
  }

  /// A request for a pair already cached or in flight highlights nothing more, and every `onReady` runs once,
  /// on the main queue.
  @Test func repeatedRequestsHighlightOnceAndCallEveryOnReadyOnce() async {
    let store = HighlightStore()
    let calls = Counter()
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      for _ in 0..<3 {
        store.request(language: "swift", code: "let a = 1") {
          #expect(Thread.isMainThread)
          if calls.increment() == 4 { done.resume() }
        }
      }
      // Cached or in flight: either way it must not highlight again.
      store.request(language: "swift", code: "let a = 1") {
        if calls.increment() == 4 { done.resume() }
      }
    }
    await withCheckedContinuation { done in store.request(language: "swift", code: "let a = 1") { done.resume() } }
    #expect(calls.value == 4)
    #expect(store.highlightCount == 1)
  }

  /// A page built after the tokens arrived draws keywords in `palette[5]`; one built before shows none until
  /// `applyPendingHighlights`.
  @MainActor @Test func keywordIsDrawnInPalette5() async {
    let markdown = "```swift\nlet a = 1\n```\n"
    let keyword = Theme.fallbackDark.palette[5]
    let store = HighlightStore()
    let early = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    #expect(!containsColor(drawWhole(early), keyword))
    await withCheckedContinuation { done in store.request(language: "swift", code: "let a = 1") { done.resume() } }
    let late = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    #expect(containsColor(drawWhole(late), keyword))
    #expect(late.applyPendingHighlights().isEmpty)
    #expect(!early.applyPendingHighlights().isEmpty)
    #expect(containsColor(drawWhole(early), keyword))
  }

  /// The keyword after an accented letter and an emoji is coloured exactly: the comment line has no keyword
  /// colour and the keyword line no foreground colour.
  @MainActor @Test func keywordAfterNonASCIITextIsColouredAtTheRightCharacters() async throws {
    let code = "// \u{E9}\u{1F600}\nreturn"
    let store = HighlightStore()
    await withCheckedContinuation { done in store.request(language: "swift", code: code) { done.resume() } }
    let p = Page(
      preview: parseMarkdown(Data("```swift\n\(code)\n```\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    let theme = Theme.fallbackDark
    let ctx = drawWhole(p)
    let keywordRows = try #require(rows(of: theme.palette[5], in: ctx))
    let commentRows = try #require(rows(of: theme.muted, in: ctx))
    #expect(commentRows.upperBound < keywordRows.lowerBound)
    #expect(!containsColor(ctx, theme.foreground))
  }

  /// Colouring code that is already laid out changes no position and invalidates no layout.
  @MainActor @Test func applyingHighlightsKeepsLayout() async throws {
    var markdown = ""
    for n in 1...40 {
      markdown += "## Section \(n)\n\nSome words in paragraph \(n).\n\n```swift\nlet value\(n) = \(n)\nreturn value\(n)\n```\n\n"
    }
    let store = HighlightStore()
    let p = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    p.ensureLayout(throughY: 2_000)
    #expect(!p.isLayoutComplete)
    let height = p.heightPx, laidOut = p.laidOutHeightPx, unlaid = p.firstUnlaidCharacterIndex
    let last = 40
    await withCheckedContinuation { done in
      store.request(language: "swift", code: "let value\(last) = \(last)\nreturn value\(last)") { done.resume() }
    }
    let rects = p.applyPendingHighlights()
    #expect(!rects.isEmpty)
    #expect(rects.allSatisfy { $0.maxY <= laidOut + 0.5 && $0.minY >= 0 })
    #expect(p.heightPx == height)
    #expect(p.laidOutHeightPx == laidOut)
    #expect(p.firstUnlaidCharacterIndex == unlaid)
  }
}

/// A count shared between the test and the main queue.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func increment() -> Int { lock.withLock { count += 1; return count } }
  var value: Int { lock.withLock { count } }
}
