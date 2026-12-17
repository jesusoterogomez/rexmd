import Testing
@testable import RexmdTerminal

@Suite struct InputParserTests {
  @Test func wheelAndPixelMouse() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<65;120;300M".utf8)) == [.mouse(.init(kind: .wheelDown, xPx: 119, yPx: 299))])
    #expect(p.feed(Array("\u{1b}[<0;10;20M\u{1b}[<0;10;20m".utf8))
      == [.mouse(.init(kind: .press, xPx: 9, yPx: 19)), .mouse(.init(kind: .release, xPx: 9, yPx: 19))])
    #expect(p.feed(Array("\u{1b}[<35;5;6M".utf8)) == [.mouse(.init(kind: .move, xPx: 4, yPx: 5))])
  }

  @Test func sidewaysWheelAndShiftedWheel() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<66;10;20M".utf8)) == [.mouse(.init(kind: .wheelLeft, xPx: 9, yPx: 19))])
    #expect(p.feed(Array("\u{1b}[<67;10;20M".utf8)) == [.mouse(.init(kind: .wheelRight, xPx: 9, yPx: 19))])
    // Shift is bit 4, for wheel ticks as for clicks.
    #expect(p.feed(Array("\u{1b}[<68;10;20M".utf8)) == [.mouse(.init(kind: .wheelUp, xPx: 9, yPx: 19, shift: true))])
    #expect(p.feed(Array("\u{1b}[<71;10;20M".utf8)) == [.mouse(.init(kind: .wheelRight, xPx: 9, yPx: 19, shift: true))])
  }

  @Test func splitAcrossFeeds() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<64;1".utf8)) == [])
    #expect(p.feed(Array(";1M".utf8)) == [.mouse(.init(kind: .wheelUp, xPx: 0, yPx: 0))])
  }

  @Test func utf8SplitAcrossFeeds() {
    var p = InputParser()
    #expect(p.feed([0xC3]) == [])
    #expect(p.feed([0xA6]) == [.key(.char("æ"))])
  }

  @Test func graphicsReplies() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}_Gi=1004,p=1;ENOENT: image not found\u{1b}\\".utf8))
      == [.graphicsReply(id: 1004, ok: false, message: "ENOENT: image not found")])
  }

  @Test func colorsAndAppearance() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}]11;rgb:1717/1919/1e1e\u{1b}\\".utf8)) == [.color(.background, RGB(r: 0x17, g: 0x19, b: 0x1e))])
    #expect(p.feed(Array("\u{1b}]4;3;rgb:ffff/0000/8080\u{7}".utf8)) == [.color(.palette(3), RGB(r: 0xff, g: 0, b: 0x80))])
    #expect(p.feed(Array("\u{1b}[?997;1n".utf8)) == [.appearanceChanged(dark: true)])
  }

  @Test func keys() {
    var p = InputParser()
    #expect(p.feed(Array("jq\u{1b}[5~\u{1b}[A".utf8)) == [.key(.char("j")), .key(.char("q")), .key(.pageUp), .key(.up)])
    #expect(p.feed(Array("\u{1b}[99;9u".utf8)) == [.key(.command("c"))])
  }

  /// The sequences Rex sent for these keys under the kitty keyboard protocol (mode 1), recorded in a real pane.
  @Test func selectionKeysAsRexSendsThem() {
    var p = InputParser()
    let cases: [(String, Key)] = [
      ("\u{1b}[D", .left), ("\u{1b}[C", .right),
      ("\u{1b}[1;2D", .modifiedArrow(.left, shift: true, option: false, command: false)),
      ("\u{1b}[1;2A", .modifiedArrow(.up, shift: true, option: false, command: false)),
      ("\u{1b}[1;4C", .modifiedArrow(.right, shift: true, option: true, command: false)),
      ("\u{1b}[1;10B", .modifiedArrow(.down, shift: true, option: false, command: true)),
      ("\u{1b}[97;9u", .command("a")),
    ]
    for (bytes, key) in cases { #expect(p.feed(Array(bytes.utf8)) == [.key(key)], "\(bytes.debugDescription)") }
    // Ctrl with an arrow is not a selection key.
    #expect(p.feed(Array("\u{1b}[1;5D".utf8)) == [])
  }

  /// Every key the viewer uses, as kitty sends it with "report all keys as escape codes" (flag 8), with and without
  /// alternate keys (flag 4) and event types (flag 2).
  @Test func allKeysAsEscapeCodes() {
    var p = InputParser()
    let cases: [(String, Key)] = [
      ("\u{1b}[106u", .char("j")), ("\u{1b}[107u", .char("k")), ("\u{1b}[98u", .char("b")),
      ("\u{1b}[103u", .char("g")), ("\u{1b}[114u", .char("r")), ("\u{1b}[32u", .char(" ")),
      ("\u{1b}[103;2u", .char("G")), ("\u{1b}[103:71;2u", .char("G")), ("\u{1b}[61:43;2u", .char("+")),
      ("\u{1b}[27u", .escape), ("\u{1b}[13u", .enter), ("\u{1b}[99;5u", .control("c")),
      ("\u{1b}[97;9u", .command("a")), ("\u{1b}[99;9u", .command("c")),
      ("\u{1b}[61;9u", .command("=")), ("\u{1b}[45;9u", .command("-")), ("\u{1b}[48;9u", .command("0")),
      ("\u{1b}[A", .up), ("\u{1b}[1;2B", .modifiedArrow(.down, shift: true, option: false, command: false)),
      ("\u{1b}[5~", .pageUp), ("\u{1b}[H", .home),
      // Event types: a press (1) and a repeat (2) count, a release (3) does not.
      ("\u{1b}[106;1:1u", .char("j")), ("\u{1b}[106;1:2u", .char("j")),
    ]
    for (bytes, key) in cases { #expect(p.feed(Array(bytes.utf8)) == [.key(key)], "\(bytes.debugDescription)") }
    for released in ["\u{1b}[106;1:3u", "\u{1b}[A\u{1b}[1;1:3A", "\u{1b}[6;1:3~"] {
      let events = p.feed(Array(released.utf8))
      #expect(events.count <= 1 && !events.contains(.key(.pageDown)), "\(released.debugDescription)")
    }
    // Modifier keys pressed alone (left shift) mean nothing to the viewer.
    #expect(p.feed(Array("\u{1b}[57441;2u".utf8)) == [])
    // Tab and Backspace are the find field's: Tab commits it, Backspace edits it.
    #expect(p.feed(Array("\u{1b}[9u\u{1b}[127u".utf8)) == [.key(.tab), .key(.backspace(.character))])
  }

  /// The keys that edit and drive the find field: Backspace with its modifiers, Ctrl-U and Ctrl-W, Tab, Shift-Enter.
  @Test func findFieldKeys() {
    var p = InputParser()
    let legacy: [([UInt8], Key)] = [
      ([0x7F], .backspace(.character)), ([0x08], .backspace(.character)),
      // Option-Backspace is ESC DEL; the keys after it are read as usual.
      ([0x1B, 0x7F], .backspace(.word)), ([0x15], .control("u")), ([0x17], .control("w")), ([0x09], .tab),
    ]
    for (bytes, key) in legacy { #expect(p.feed(bytes) == [.key(key)], "\(bytes)") }
    #expect(p.feed([0x1B, 0x7F, 0x61]) == [.key(.backspace(.word)), .key(.char("a"))])
    let kitty: [(String, Key)] = [
      ("\u{1b}[127;3u", .backspace(.word)), ("\u{1b}[127;5u", .backspace(.word)),
      ("\u{1b}[127;9u", .backspace(.line)), ("\u{1b}[13;2u", .shiftEnter), ("\u{1b}[117;5u", .control("u")),
      ("\u{1b}[102;9u", .command("f")), ("\u{1b}[118;9u", .command("v")),
    ]
    for (bytes, key) in kitty { #expect(p.feed(Array(bytes.utf8)) == [.key(key)], "\(bytes.debugDescription)") }
  }

  @Test func shiftClickIsReported() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<4;11;21M".utf8)) == [.mouse(MouseEvent(kind: .press, xPx: 10, yPx: 20, shift: true))])
    #expect(p.feed(Array("\u{1b}[<36;12;21M".utf8)) == [.mouse(MouseEvent(kind: .move, xPx: 11, yPx: 20, shift: true))])
    #expect(p.feed(Array("\u{1b}[<0;11;21M".utf8)) == [.mouse(MouseEvent(kind: .press, xPx: 10, yPx: 20))])
  }

  @Test func loneEscapeWaitsForNextByteOrFlush() {
    var p = InputParser()
    #expect(p.feed([0x1b]) == [])
    #expect(p.feed(Array("j".utf8)) == [.key(.escape), .key(.char("j"))])
    #expect(p.feed([0x1b]) == [])
    #expect(p.flush() == [.key(.escape)])
    #expect(p.feed(Array("\u{1b}[27u".utf8)) == [.key(.escape)])
  }

  @Test func unrecognisedSequenceIsDropped() {
    var p = InputParser()
    // Ctrl-Enter (13 with modifier 4) is no key the viewer has.
    #expect(p.feed(Array("\u{1b}[13;5uj".utf8)) == [.key(.char("j"))])
  }

  @Test func enter() {
    var p = InputParser()
    #expect(p.feed([0x0D] + Array("\u{1b}[13u".utf8)) == [.key(.enter), .key(.enter)])
  }

  @Test func motionWithButtonHeld() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<32;512;470M".utf8)) == [.mouse(.init(kind: .move, xPx: 511, yPx: 469))])
  }

  @Test func flushKeepsIncompleteSequence() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}[<0;1".utf8)) == [])
    #expect(p.flush() == [])
    #expect(p.feed(Array(";1M".utf8)) == [.mouse(.init(kind: .press, xPx: 0, yPx: 0))])
  }

  @Test func strayEscapeCancelsStringSequence() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}]11;rgb:\u{1b}[A".utf8)) == [.key(.up)])
  }

  @Test func unterminatedSequenceIsBounded() {
    var p = InputParser()
    #expect(p.feed(Array("\u{1b}]".utf8) + Array(repeating: 0x01, count: 4000)) == [])
    #expect(p.pendingCount <= InputParser.sequenceLimit)
    #expect(p.feed(Array(repeating: 0x01, count: 6000)) == [])
    #expect(p.pendingCount <= InputParser.sequenceLimit)
    #expect(p.feed(Array("j".utf8)) == [.key(.char("j"))])
  }

  @Test func rexDefaultSize() {
    #expect(PaneSize(columns: 80, rows: 24, widthPx: 640, heightPx: 384).isRexDefault)
    #expect(!PaneSize(columns: 80, rows: 24, widthPx: 1280, heightPx: 720).isRexDefault)
  }
}
