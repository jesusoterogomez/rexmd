import RexmdLayout
import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ThemeWatcherTests {
  @Test func themeCompletesOnlyWithAllColours() {
    var w = ThemeWatcher()
    #expect(w.receive(.foreground, RGB(r: 255, g: 255, b: 255)) == nil)
    #expect(w.receive(.background, RGB(r: 0, g: 0, b: 0)) == nil)
    var theme: Theme?
    for i in 0..<16 { theme = w.receive(.palette(i), RGB(r: UInt8(i), g: 0, b: 0)) }
    #expect(theme?.isDark == true)
    #expect(w.receive(.background, RGB(r: 255, g: 255, b: 255))?.isDark == false)
    #expect(w.receive(.background, RGB(r: 255, g: 255, b: 255)) == nil)   // unchanged
  }

  @Test func queryAsksForEveryColourTheThemeNeeds() {
    let query = ThemeWatcher.query
    #expect(query.hasPrefix("\u{1b}]10;?\u{1b}\\\u{1b}]11;?\u{1b}\\\u{1b}]4;0;?\u{1b}\\"))
    #expect(query.hasSuffix("\u{1b}]4;15;?\u{1b}\\"))
    #expect(query.components(separatedBy: "\u{1b}]4;").count - 1 == 16)
  }

  /// One theme change answers 18 colours; applying the theme before the last of them would show a mix of two themes.
  @Test func answersOfAQueryAreAppliedTogether() {
    var answers = ThemePoll()
    answers.queried(at: 1.0)
    answers.received(.foreground, at: 1.0)
    #expect(!answers.settled(at: 1.01))
    answers.received(.background, at: 1.01)
    for i in 0..<15 { answers.received(.palette(i), at: 1.01) }
    #expect(!answers.settled(at: 1.02))
    answers.received(.palette(15), at: 1.02)
    #expect(answers.settled(at: 1.02))   // all 18: at once
    answers.queried(at: 2.0)
    answers.received(.background, at: 2.0)
    #expect(!answers.settled(at: 2.04))
    #expect(answers.settled(at: 2.06))   // the rest never came: after a 50 ms pause
  }

  /// Once a second while the terminal answers; every 10 s after 3 unanswered queries; once a second again after any
  /// answer. A light/dark report asks for a query, but never sooner than a second after the last.
  @Test func pollingBacksOffWhenNothingAnswers() {
    var poll = ThemePoll()
    #expect(poll.isDue(at: 0))
    poll.queried(at: 0)
    poll.received(.foreground, at: 0)
    #expect(!poll.isDue(at: 0.9))
    #expect(poll.isDue(at: 1.0))
    poll.queried(at: 1)
    poll.queried(at: 2)
    poll.queried(at: 3)                     // three unanswered
    #expect(!poll.isDue(at: 12.9))
    #expect(poll.isDue(at: 13))
    poll.request()                          // a light/dark report
    #expect(!poll.isDue(at: 3.5))
    #expect(poll.isDue(at: 4))
    poll.queried(at: 4)
    poll.received(.foreground, at: 4)
    #expect(poll.isDue(at: 5))
  }

  @Test func firstPaintWaitsAtMost80msForTheColours() {
    #expect(waitsForTheme(isComplete: false, queriedAt: 1.0, at: 1.079))
    #expect(!waitsForTheme(isComplete: false, queriedAt: 1.0, at: 1.08))
    #expect(!waitsForTheme(isComplete: true, queriedAt: 1.0, at: 1.01))
  }
}
