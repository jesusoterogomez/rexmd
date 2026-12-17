import Foundation
import RexmdLayout
import RexmdScroll
import RexmdTerminal
@testable import RexmdViewer
import Testing

@Suite struct LinkResolutionTests {
  let file = URL(fileURLWithPath: "/docs/guide/intro.md")

  /// Files that exist, as `fileExists` answers.
  func resolve(_ destination: String, existing: [String] = []) -> LinkTarget {
    let present = Set(existing)
    return resolveLink(destination, relativeTo: file) { present.contains($0.path) }
  }

  @Test func anAnchorIsAnAnchorOfThisFileDecoded() {
    #expect(resolve("#usage") == .anchor("usage"))
    #expect(resolve("#caf%C3%A9-menu") == .anchor("café-menu"))
    #expect(resolve("#") == .nothing)
    #expect(resolve("") == .nothing)
    #expect(resolve("  ") == .nothing)
  }

  @Test func aRelativeMarkdownFileIsResolvedAgainstTheCurrentFilesFolder() {
    #expect(
      resolve("second.md", existing: ["/docs/guide/second.md"]) == .markdown(file: URL(fileURLWithPath: "/docs/guide/second.md"), anchor: nil))
    #expect(
      resolve("notes/deep.md", existing: ["/docs/guide/notes/deep.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/notes/deep.md"), anchor: nil))
    #expect(
      resolve("./a.markdown#part", existing: ["/docs/guide/a.markdown"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/a.markdown"), anchor: "part"))
  }

  @Test func dotDotLeavesTheFolder() {
    #expect(
      resolve("../README.md", existing: ["/docs/README.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/README.md"), anchor: nil))
    #expect(
      resolve("../../top.MD#x", existing: ["/top.MD"]) == .markdown(file: URL(fileURLWithPath: "/top.MD"), anchor: "x"))
  }

  @Test func pathsAreDecodedAndQueriesDropped() {
    #expect(
      resolve("my%20page.md#a%20b", existing: ["/docs/guide/my page.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/my page.md"), anchor: "a b"))
    #expect(
      resolve("a.md?plain=1", existing: ["/docs/guide/a.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/a.md"), anchor: nil))
  }

  @Test func theSameFileWithAnAnchorStaysOnThePage() {
    #expect(linkAction(for: resolve("intro.md#top", existing: ["/docs/guide/intro.md"]), shownFile: file) == .scrollToAnchor("top"))
    #expect(linkAction(for: resolve("intro.md", existing: ["/docs/guide/intro.md"]), shownFile: file) == .scrollToTop)
    #expect(linkAction(for: resolve("?x=1#top"), shownFile: file) == .scrollToAnchor("top"))
  }

  @Test func absolutePathsAndFileURLs() {
    #expect(
      resolve("/other/x.md", existing: ["/other/x.md"]) == .markdown(file: URL(fileURLWithPath: "/other/x.md"), anchor: nil))
    #expect(
      resolve("file:///other/x.md#y", existing: ["/other/x.md"])
        == .markdown(file: URL(fileURLWithPath: "/other/x.md"), anchor: "y"))
  }

  @Test func aMissingFileIsMissing() {
    #expect(resolve("gone.md") == .missing(URL(fileURLWithPath: "/docs/guide/gone.md")))
    #expect(resolve("../img/gone.png") == .missing(URL(fileURLWithPath: "/docs/img/gone.png")))
    guard case .refuse = linkAction(for: resolve("gone.md"), shownFile: file) else {
      Issue.record("a missing file should be refused")
      return
    }
  }

  @Test func schemesAreExternal() {
    for text in ["https://example.com/a?b#c", "http://x.org", "mailto:a@b.c", "tel:+123", "obsidian://open?vault=x"] {
      #expect(resolve(text) == .external(text), "\(text)")
      #expect(linkAction(for: resolve(text), shownFile: file) == .openExternally(text))
    }
  }

  @Test func otherFilesThatExistAreOpenedByTheirPath() {
    #expect(resolve("../report.pdf", existing: ["/docs/report.pdf"]) == .external("/docs/report.pdf"))
    #expect(
      linkAction(for: resolve("report.pdf", existing: ["/docs/guide/report.pdf"]), shownFile: file)
        == .openExternally("/docs/guide/report.pdf"))
  }

  @Test func filesThatWouldRunAreNotOpened() {
    for name in ["setup.command", "tool.sh", "Thing.app", "x.pkg"] {
      let target = resolve(name, existing: ["/docs/guide/\(name)"])
      guard case .refuse = linkAction(for: target, shownFile: file) else {
        Issue.record("\(name) should be refused")
        continue
      }
    }
  }

  @Test func theBarShowsWhereALinkLeads() {
    func status(_ destination: String, existing: [String] = []) -> String {
      linkStatusText(for: resolve(destination, existing: existing), destination: destination, home: "/Users/someone")
    }
    #expect(status("#usage") == "#usage")
    #expect(status("https://example.com/x") == "https://example.com/x")
    #expect(status("../a.md#b", existing: ["/docs/a.md"]) == "/docs/a.md#b")
    let home = URL(fileURLWithPath: "/Users/someone/notes/page.md")
    #expect(
      linkStatusText(for: .markdown(file: home, anchor: nil), destination: "page.md", home: "/Users/someone")
        == "~/notes/page.md")
  }

  @Test func theSystemOpensAURLOrAFile() {
    #expect(systemURL(forTarget: "https://example.com/a")?.absoluteString == "https://example.com/a")
    #expect(systemURL(forTarget: "/docs/a b.pdf")?.path == "/docs/a b.pdf")
  }

  /// The opener is injected, so following links in a test never opens anything.
  @Test func anInjectedOpenerReceivesWhatTheActionOpens() {
    final class Recorder: @unchecked Sendable {
      var opened: [String] = []
    }
    let recorder = Recorder()
    let opener = LinkOpener { recorder.opened.append($0) }
    for destination in ["https://example.com", "gone.md", "#x", "../a.pdf"] {
      let target = resolve(destination, existing: ["/docs/a.pdf"])
      if case .openExternally(let text) = linkAction(for: target, shownFile: file) { opener.open(text) }
    }
    #expect(recorder.opened == ["https://example.com", "/docs/a.pdf"])
  }
}

@Suite struct LinkClickTests {
  let link = PageLink(characters: NSRange(location: 10, length: 6), destination: "a.md")
  let other = PageLink(characters: NSRange(location: 40, length: 6), destination: "b.md")

  @Test func aReleaseOnTheSameLinkNearThePressIsAClick() {
    let press = LinkPress(link: link, x: 100, y: 200)
    #expect(isLinkClick(press: press, releaseX: 100, releaseY: 200, releasedOn: link, slopPx: 6))
    #expect(isLinkClick(press: press, releaseX: 104, releaseY: 198, releasedOn: link, slopPx: 6))
  }

  @Test func aDragIsNotAClick() {
    let press = LinkPress(link: link, x: 100, y: 200)
    // Moved far, even if the button comes up on the same link.
    #expect(!isLinkClick(press: press, releaseX: 140, releaseY: 200, releasedOn: link, slopPx: 6))
    #expect(!isLinkClick(press: press, releaseX: 100, releaseY: 230, releasedOn: link, slopPx: 6))
  }

  @Test func aReleaseElsewhereOrWithoutAPressIsNotAClick() {
    let press = LinkPress(link: link, x: 100, y: 200)
    #expect(!isLinkClick(press: press, releaseX: 101, releaseY: 200, releasedOn: other, slopPx: 6))
    #expect(!isLinkClick(press: press, releaseX: 101, releaseY: 200, releasedOn: nil, slopPx: 6))
    #expect(!isLinkClick(press: nil, releaseX: 101, releaseY: 200, releasedOn: link, slopPx: 6))
  }
}

@Suite struct NavigationHistoryTests {
  func entry(_ name: String, line: Int = 1, mode: ViewMode = .preview) -> HistoryEntry {
    HistoryEntry(file: URL(fileURLWithPath: "/docs/\(name).md"), mode: mode, place: SourceAnchor(line: line, fraction: 0.25))
  }

  @Test func backReturnsToWhereTheLinkWasFollowedFrom() {
    var history = NavigationHistory()
    #expect(!history.canGoBack && !history.canGoForward)
    history.visit(leaving: entry("a", line: 40))
    // Now on b.
    let back = history.goBack(leaving: entry("b", line: 3))
    #expect(back == entry("a", line: 40))
    #expect(history.canGoForward && !history.canGoBack)
    // Forward returns to b where the reader was.
    #expect(history.goForward(leaving: entry("a", line: 41)) == entry("b", line: 3))
    #expect(history.canGoBack && !history.canGoForward)
  }

  @Test func eachEntryKeepsItsModeAndPlace() {
    var history = NavigationHistory()
    history.visit(leaving: entry("a", line: 7, mode: .raw))
    history.visit(leaving: entry("b", line: 99, mode: .preview))
    let first = history.goBack(leaving: entry("c"))
    #expect(first?.place == SourceAnchor(line: 99, fraction: 0.25) && first?.mode == .preview)
    let second = history.goBack(leaving: entry("b", line: 99))
    #expect(second?.place == SourceAnchor(line: 7, fraction: 0.25) && second?.mode == .raw)
    #expect(history.goBack(leaving: entry("a")) == nil)
  }

  @Test func aNewVisitForgetsWhatWasForward() {
    var history = NavigationHistory()
    history.visit(leaving: entry("a"))
    history.visit(leaving: entry("b"))
    _ = history.goBack(leaving: entry("c"))
    #expect(history.canGoForward)
    history.visit(leaving: entry("b"))
    #expect(!history.canGoForward)
    #expect(history.back.count == 2)
  }

  @Test func theOldestPlacesAreDroppedBeyondTheLimit() {
    var history = NavigationHistory()
    for index in 0..<(NavigationHistory.limit + 5) { history.visit(leaving: entry("p\(index)")) }
    #expect(history.back.count == NavigationHistory.limit)
    #expect(history.back.first == entry("p5"))
  }

  @Test func movingWithNowhereToGoChangesNothing() {
    var history = NavigationHistory()
    let before = history
    #expect(history.goBack(leaving: entry("a")) == nil)
    #expect(history.goForward(leaving: entry("a")) == nil)
    #expect(history == before)
  }
}

@Suite struct LinkKeysTests {
  @Test func squareBracketsAndCmdBracketsGoBackAndForward() {
    for key in [Key.char("["), .command("[")] {
      #expect(keyAction(key, rowHeightPx: 30, viewHeightPx: 900) == .historyBack)
    }
    for key in [Key.char("]"), .command("]")] {
      #expect(keyAction(key, rowHeightPx: 30, viewHeightPx: 900) == .historyForward)
    }
  }
}
