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
    var answers = ThemeAnswers()
    answers.queried()
    answers.received(.foreground, at: 1.0)
    #expect(!answers.settled(at: 1.01))
    answers.received(.background, at: 1.01)
    for i in 0..<15 { answers.received(.palette(i), at: 1.01) }
    #expect(!answers.settled(at: 1.02))
    answers.received(.palette(15), at: 1.02)
    #expect(answers.settled(at: 1.02))   // all 18: at once
    answers.queried()
    answers.received(.background, at: 2.0)
    #expect(!answers.settled(at: 2.04))
    #expect(answers.settled(at: 2.06))   // the rest never came: after a 50 ms pause
  }

  @Test func firstPaintWaitsAtMost80msForTheColours() {
    #expect(waitsForTheme(isComplete: false, queriedAt: 1.0, at: 1.079))
    #expect(!waitsForTheme(isComplete: false, queriedAt: 1.0, at: 1.08))
    #expect(!waitsForTheme(isComplete: true, queriedAt: 1.0, at: 1.01))
  }
}
