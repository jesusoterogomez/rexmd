import CoreGraphics
import CryptoKit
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
    // The page's own key: the block's code has no trailing newline.
    await withCheckedContinuation { done in
      store.request(language: "swift", code: "let a = 1\nlet b = 2") { done.resume() }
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

  /// Code over 20,000 UTF-16 code units, or with a line over 2,000, never reaches JavaScript.
  @Test func codeOverTheCapsStaysUnhighlighted() async {
    #expect(HighlightStore.maximumCodeLength == 20_000)
    #expect(HighlightStore.maximumLineLength == 2_000)
    let store = HighlightStore()
    let long = String(repeating: "let a = 1\n", count: HighlightStore.maximumCodeLength / 10 + 1)
    let wide = "let a = 1\n" + String(repeating: "a", count: HighlightStore.maximumLineLength + 1) + "\nlet b = 2"
    for code in [long, wide] {
      await withCheckedContinuation { done in store.request(language: "swift", code: code) { done.resume() } }
      #expect(store.tokens(language: "swift", code: code) == [])
    }
    #expect(store.highlightCount == 0)
    // At the line cap it is still highlighted.
    let atCap = "let a = 1\n" + String(repeating: "a", count: HighlightStore.maximumLineLength)
    await withCheckedContinuation { done in store.request(language: "swift", code: atCap) { done.resume() } }
    #expect(store.tokens(language: "swift", code: atCap)?.isEmpty == false)
    #expect(store.highlightCount == 1)
  }

  /// A queued request whose only waiter's owner is gone is dropped before it reaches JavaScript.
  @Test func requestWithoutALiveOwnerIsNotHighlighted() async {
    let gate = DispatchSemaphore(value: 0)
    let store = HighlightStore(beforeHighlight: { _, code in if code == "// gate" { gate.wait() } })
    store.request(language: "swift", code: "// gate") {}
    var owner: HighlightOwner? = HighlightOwner()
    let dropped = Counter()
    store.request(language: "swift", code: "let a = 1", owner: owner) { _ = dropped.increment() }
    owner = nil
    gate.signal()
    await withCheckedContinuation { done in store.request(language: "swift", code: "let b = 2") { done.resume() } }
    #expect(store.tokens(language: "swift", code: "let a = 1") == nil)
    #expect(store.highlightCount == 2)
    #expect(dropped.value == 0)
  }

  /// A highlight that runs past the watchdog limit is abandoned with no tokens; later requests are served by a
  /// fresh highlighter.
  @Test(.timeLimit(.minutes(1))) func watchdogAbandonsASlowHighlight() async {
    let gate = DispatchSemaphore(value: 0)
    let store = HighlightStore(
      watchdogLimit: .milliseconds(200), beforeHighlight: { _, code in if code == "// slow" { gate.wait() } })
    // The gate opens only when the test ends, so without the watchdog the second request would never be served; the
    // time limit then fails the test instead of hanging the run.
    defer { gate.signal() }
    store.request(language: "swift", code: "// slow") {}
    let served = await OnceWaiter.wait { end in store.request(language: "swift", code: "let a = 1") { end() } }
    #expect(served, "the request behind the slow one was never served")
    #expect(store.tokens(language: "swift", code: "// slow") == [])
    #expect(store.tokens(language: "swift", code: "let a = 1")?.isEmpty == false)
  }

  /// Blocks are coloured as their own tokens arrive, even while an earlier block's tokens have not.
  @MainActor @Test func laterBlockIsColouredWhileAnEarlierOneWaits() async throws {
    let first = Semaphores()
    // A long watchdog limit, so the gated first block stays without tokens however busy the machine is.
    let store = HighlightStore(
      watchdogLimit: .seconds(600),
      beforeHighlight: { _, code in
        if code == "let b = 2" { first.later.wait() }
        if code == "let a = 1" { first.earlier.wait() }
      })
    defer { first.earlier.signal() }
    // The second block's code is already being highlighted when the page is built, so its tokens arrive first.
    store.request(language: "swift", code: "let b = 2") {}
    let p = Page(
      preview: parseMarkdown(Data("```swift\nlet a = 1\n```\n\nText.\n\n```swift\nlet b = 2\n```\n".utf8)),
      theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(),
      highlights: store)
    p.ensureLayout(throughY: .infinity)
    first.later.signal()
    await withCheckedContinuation { done in store.request(language: "swift", code: "let b = 2") { done.resume() } }
    #expect(store.tokens(language: "swift", code: "let a = 1") == nil)
    let rects = p.applyPendingHighlights()
    #expect(rects.count == 1)
    let rect = try #require(rects.first)
    let ctx = bitmap(width: Int(rect.width), height: Int(rect.height))
    p.draw(rect: rect, in: ctx)
    #expect(containsColor(ctx, Theme.fallbackDark.palette[5]))
  }

  @Test func embeddedScriptIsTheVendoredFile() throws {
    let pinned = "c4a399dd6f488bc97a3546e3476747b3e714c99c57b9473154c6fb8d259b9381"
    let embedded = try #require(Highlighter.embeddedScript)
    #expect(sha256(embedded) == pinned)
    let vendored = try Data(
      contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/RexmdLayout/Resources/highlight.min.js"))
    #expect(sha256(vendored) == pinned)
  }

  @Test func scriptThatFailsToLoadReportsAnErrorAndYieldsNoTokens() async {
    let store = HighlightStore(script: "")
    #expect(store.loadError == nil)
    await withCheckedContinuation { done in store.request(language: "swift", code: "let a = 1") { done.resume() } }
    #expect(store.tokens(language: "swift", code: "let a = 1") == [])
    #expect(store.loadError != nil)
  }

  /// The cache keeps the 500 most recently used pairs.
  @Test func cacheEvictsTheLeastRecentlyUsed() {
    #expect(HighlightStore.cacheCapacity == 500)
    let store = HighlightStore()
    // Over the line cap, so each is cached at once without JavaScript.
    let wide = String(repeating: "a", count: HighlightStore.maximumLineLength + 1)
    for n in 0..<HighlightStore.cacheCapacity { store.request(language: "swift", code: wide + "\(n)") {} }
    #expect(store.tokens(language: "swift", code: wide + "0") == [])
    store.request(language: "swift", code: wide + "new") {}
    #expect(store.tokens(language: "swift", code: wide + "0") == [])
    #expect(store.tokens(language: "swift", code: wide + "1") == nil)
    #expect(store.tokens(language: "swift", code: wide + "new") == [])
  }

  @Test func dottedScopesTakeTheirFirstKnownPart() {
    let theme = Theme.fallbackDark
    #expect(theme.color(forScope: "meta.string") == theme.palette[2])
    #expect(theme.color(forScope: "title.function") == theme.palette[4])
    #expect(theme.color(forScope: "params") == theme.foreground)
  }

  /// A code block in a batch built after the first, at a storage offset far above 0, is coloured late at its own
  /// characters.
  @MainActor @Test func lazilyBuiltBlockIsColouredLate() async throws {
    let filler = (1...2_100).map { "w\($0)" }.joined(separator: "\n")
    let store = HighlightStore()
    let p = Page(
      preview: parseMarkdown(Data("\(filler)\n\n```swift\nreturn 1\n```\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    #expect(!p.isLayoutComplete)
    p.ensureLayout(throughY: .infinity)
    await withCheckedContinuation { done in store.request(language: "swift", code: "return 1") { done.resume() } }
    let rects = p.applyPendingHighlights()
    let rect = try #require(rects.first)
    #expect(rects.count == 1)
    let ctx = bitmap(width: Int(rect.width), height: Int(rect.height.rounded(.up)))
    p.draw(rect: rect, in: ctx)
    let theme = Theme.fallbackDark
    #expect(containsColor(ctx, theme.palette[5]))
    #expect(containsColor(ctx, theme.palette[3]))
    #expect(!containsColor(ctx, theme.foreground))
  }

  /// Applying many tokens is spread over calls of about 1.5 ms; the page calls `onHighlightsReady` again while some
  /// are left.
  @MainActor @Test(.timeLimit(.minutes(1))) func applyingALargeBlockIsSpreadOverCalls() async {
    let code = (0..<3_900).map { "\($0 % 10)+1;" }.joined(separator: "\n")
    #expect((code as NSString).length < HighlightStore.maximumCodeLength)
    let store = HighlightStore()
    let p = Page(
      preview: parseMarkdown(Data("```swift\n\(code)\n```\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: store)
    p.ensureLayout(throughY: .infinity)
    await OnceWaiter.wait { end in store.request(language: "swift", code: code) { end() } }
    // The first call stops part-way and asks to be called again; waited for, not slept on.
    var callAgain: (@Sendable () -> Void)?
    var recalls = 0
    p.onHighlightsReady = {
      recalls += 1
      callAgain?()
    }
    var calls = 0
    while !p.applyPendingHighlights().isEmpty { calls += 1 }
    #expect(calls >= 2)
    if recalls == 0 { await OnceWaiter.wait { end in callAgain = end } }
    #expect(recalls >= 1)
    // The last lines are coloured too.
    let ctx = bitmap(width: 1200, height: 200)
    p.draw(rect: CGRect(x: 0, y: p.heightPx - 200, width: 1200, height: 200), in: ctx)
    #expect(containsColor(ctx, Theme.fallbackDark.palette[3]))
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
        #expect(Thread.isMainThread)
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

/// Two gates for highlights in a test.
private struct Semaphores: Sendable {
  let earlier = DispatchSemaphore(value: 0)
  let later = DispatchSemaphore(value: 0)
}

private func sha256(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A count shared between the test and the main queue.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func increment() -> Int { lock.withLock { count += 1; return count } }
  var value: Int { lock.withLock { count } }
}
