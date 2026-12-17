import Testing
@testable import RexmdTerminal

@Suite struct TerminalModesTests {
  /// 1006 and 1016 are rival mouse encodings and the one enabled last wins: with 1016 first, Rex reports cells.
  @Test func pixelMouseReportsAreEnabledAfterSGR() throws {
    let sgr = try #require(TerminalModes.enter.range(of: "\u{1b}[?1006h"))
    let pixels = try #require(TerminalModes.enter.range(of: "\u{1b}[?1016h"))
    #expect(sgr.upperBound <= pixels.lowerBound)
  }

  @Test func ctrlCIsAKeyInBothEncodings() {
    var p = InputParser()
    #expect(p.feed([0x03]) == [.key(.control("c"))])
    #expect(p.feed(Array("\u{1b}[99;5u".utf8)) == [.key(.control("c"))])
    // Other legacy control bytes stay dropped.
    #expect(p.feed([0x01, 0x02]) == [])
  }
}
