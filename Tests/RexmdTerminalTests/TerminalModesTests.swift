import Testing
@testable import RexmdTerminal

@Suite struct TerminalModesTests {
  /// 1006 and 1016 are rival mouse encodings and the one enabled last wins: with 1016 first, Rex reports cells.
  @Test func pixelMouseReportsAreEnabledAfterSGR() throws {
    let sgr = try #require(TerminalModes.enter.range(of: "\u{1b}[?1006h"))
    let pixels = try #require(TerminalModes.enter.range(of: "\u{1b}[?1016h"))
    #expect(sgr.upperBound <= pixels.lowerBound)
  }

  @Test func shiftClickReachesTheViewerAndThePointerIsResetOnLeaving() {
    #expect(TerminalModes.enter.contains("\u{1b}[>1s"))
    #expect(TerminalModes.leave.contains("\u{1b}[>0s"))
    #expect(TerminalModes.pointerShape(.text) == "\u{1b}]22;text\u{1b}\\")
    #expect(TerminalModes.leave.contains(TerminalModes.pointerShape(.default)))
  }

  @Test func keyboardFlagsComeFromTheEnvironmentAndDefaultToDisambiguate() {
    #expect(TerminalModes.keyFlags(environment: [:]) == 1)
    #expect(TerminalModes.keyFlags(environment: ["REXMD_KEY_FLAGS": "9"]) == 9)
    #expect(TerminalModes.keyFlags(environment: ["REXMD_KEY_FLAGS": "8"]) == 9)
    #expect(TerminalModes.keyFlags(environment: ["REXMD_KEY_FLAGS": "40"]) == 1)
    #expect(TerminalModes.keyFlags(environment: ["REXMD_KEY_FLAGS": "x"]) == 1)
    #expect(TerminalModes.enter(keyFlags: 13).contains("\u{1b}[>13u"))
    #expect(TerminalModes.enter == TerminalModes.enter(keyFlags: 1))
    #expect(TerminalModes.leave.contains("\u{1b}[<u"))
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

  @Test func aPasteWithNoEndStopsSwallowingAfterASecond() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[200~hello".utf8), at: 10) == [])
    #expect(p.feed(Array("q".utf8), at: 10.9) == [])                 // still inside the paste
    #expect(p.feed(Array("q".utf8), at: 12) == [.key(.char("q"))])    // over a second after its last byte
    #expect(p.feed([0x03], at: 12.1) == [.key(.control("c"))])
  }

  @Test func aLongPasteStillArrivingStaysAPaste() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[200~part one ".utf8), at: 10) == [])
    // Each piece comes within a second of the one before, though long after the paste began.
    #expect(p.feed(Array("q r G ".utf8), at: 10.8) == [])
    #expect(p.feed(Array("more q ".utf8), at: 11.6) == [])
    #expect(p.feed(Array("end\u{1b}[201~j".utf8), at: 12.4) == [.key(.char("j"))])
  }

  @Test func aPasteWithNoEndStopsSwallowingAfter1MB() {
    var p = InputParser()
    let paste = Array("\u{1b}[200~".utf8) + Array(repeating: UInt8(ascii: "x"), count: 1 << 20)
    #expect(p.feed(paste + Array("q".utf8)) == [.key(.char("q"))])
    // Fed in pieces, the limit counts across them: 700,000 + 348,576 bytes is 1 MB.
    var q = InputParser()
    #expect(q.feed(Array("\u{1b}[200~".utf8) + Array(repeating: UInt8(ascii: "x"), count: 700_000)) == [])
    #expect(q.feed(Array(repeating: UInt8(ascii: "x"), count: 348_576) + Array("j".utf8)) == [.key(.char("j"))])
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
