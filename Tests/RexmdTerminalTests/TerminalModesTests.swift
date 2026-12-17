import Testing
@testable import RexmdTerminal

@Suite struct TerminalModesTests {
  /// 1006 and 1016 are rival mouse encodings and the one enabled last wins: with 1016 first, Rex reports cells.
  @Test func pixelMouseReportsAreEnabledAfterSGR() throws {
    let sgr = try #require(TerminalModes.enter.range(of: "\u{1b}[?1006h"))
    let pixels = try #require(TerminalModes.enter.range(of: "\u{1b}[?1016h"))
    #expect(sgr.upperBound <= pixels.lowerBound)
  }

  @Test func bracketedPasteIsOnWhileTheViewerRuns() {
    #expect(TerminalModes.enter.contains("\u{1b}[?2004h"))
    #expect(TerminalModes.leave.contains("\u{1b}[?2004l"))
  }

  @Test func pastedTextIsNeverTakenForKeys() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[200~q r G\u{1b}[A\u{1b}[201~j".utf8)) == [.key(.char("j"))])
    // Markers and text split across reads.
    #expect(p.feed(Array("\u{1b}[20".utf8)) == [])
    #expect(p.feed(Array("0~qqq".utf8)) == [])
    #expect(p.feed(Array("rr\u{1b}[2".utf8)) == [])
    #expect(p.feed(Array("01~k".utf8)) == [.key(.char("k"))])
    // A long paste keeps no more than the start of an end marker.
    #expect(p.feed(Array("\u{1b}[200~".utf8) + Array(repeating: UInt8(ascii: "q"), count: 100_000)) == [])
    #expect(p.pendingCount < 6)
    #expect(p.feed(Array("\u{1b}[201~".utf8)) == [])
    #expect(p.feed(Array("q".utf8)) == [.key(.char("q"))])
  }

  @Test func onlyTheLeftButtonPresses() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<1;10;20M\u{1b}[<2;10;20M\u{1b}[<128;10;20M\u{1b}[<129;10;20M".utf8)) == [])
    #expect(p.feed(Array("\u{1b}[<128;10;20m\u{1b}[<160;10;20M".utf8)) == [])
    #expect(p.feed(Array("\u{1b}[<0;10;20M".utf8)) == [.mouse(.init(kind: .press, xPx: 9, yPx: 19))])
  }

  @Test func ctrlCIsAKeyInBothEncodings() {
    var p = InputParser()
    #expect(p.feed([0x03]) == [.key(.control("c"))])
    #expect(p.feed(Array("\u{1b}[99;5u".utf8)) == [.key(.control("c"))])
    // Other legacy control bytes stay dropped.
    #expect(p.feed([0x01, 0x02]) == [])
  }
}
