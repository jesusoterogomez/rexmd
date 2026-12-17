/// An 8-bit-per-channel colour.
public struct RGB: Equatable, Sendable {
  public var r, g, b: UInt8

  public init(r: UInt8, g: UInt8, b: UInt8) {
    self.r = r
    self.g = g
    self.b = b
  }
}

public enum Arrow: Equatable, Sendable { case up, down, left, right }

/// What a Backspace deletes: one character, a word (with Option or Ctrl), or everything before the caret (with Cmd).
public enum Deletion: Equatable, Sendable { case character, word, line }

public enum Key: Equatable, Sendable {
  case char(Character), up, down, left, right, pageUp, pageDown, home, end, escape, enter
  /// Enter pressed with Shift (under the kitty keyboard protocol), and Tab.
  case shiftEnter, tab
  /// Backspace, and what it deletes: plain, Option or Ctrl (a word), Cmd (the line).
  case backspace(Deletion)
  /// An arrow key pressed with Shift, Option or Cmd, or several of them, and not Ctrl.
  case modifiedArrow(Arrow, shift: Bool, option: Bool, command: Bool)
  /// A key pressed with Cmd and no other modifier.
  case command(Character)
  /// A letter pressed with Ctrl and no other modifier, as its lowercase letter. Under the kitty keyboard protocol any
  /// letter; in legacy bytes only Ctrl-C (0x03), Ctrl-U (0x15) and Ctrl-W (0x17), the other control bytes being dropped.
  case control(Character)
}

public enum MouseKind: Equatable, Sendable { case press, release, move, wheelUp, wheelDown, wheelLeft, wheelRight }

public struct MouseEvent: Equatable, Sendable {
  public var kind: MouseKind
  /// 0-based pixel position, never negative. During a drag it can go past the
  /// pane's right or bottom edge, so callers must bounds-check.
  public var xPx, yPx: Int
  /// Whether Shift was held, for a press, release, move or wheel tick.
  public var shift: Bool

  public init(kind: MouseKind, xPx: Int, yPx: Int, shift: Bool = false) {
    self.kind = kind
    self.xPx = xPx
    self.yPx = yPx
    self.shift = shift
  }
}

public enum ColorSlot: Equatable, Sendable { case foreground, background, palette(Int) }

public enum InputEvent: Equatable, Sendable {
  case key(Key), mouse(MouseEvent)
  /// A kitty graphics protocol reply; `ok` is true when the message is `OK`.
  case graphicsReply(id: UInt32, ok: Bool, message: String)
  case color(ColorSlot, RGB)
  case appearanceChanged(dark: Bool)
}

/// Turns the bytes the terminal sends into events.
///
/// Understands UTF-8 text, Enter, cursor and paging keys, kitty keyboard
/// protocol keys (mode 1), SGR mouse reports with pixel coordinates, kitty
/// graphics replies, OSC 4/10/11 colour replies and colour scheme reports.
/// Text pasted with bracketed paste (mode 2004) is dropped, markers included, up to 1 MB or (when `feed` is given
/// times) until 1 s passes with no pasted bytes, after which input is read as usual again.
/// An incomplete sequence is kept for the next `feed`; a complete sequence it
/// does not understand is dropped. A sequence that grows past its length limit
/// without ending (4 KiB, or 64 KiB for a graphics reply) is dropped, and
/// parsing resumes at the byte after the limit.
public struct InputParser {
  /// Bytes received but not yet turned into events: the start of a sequence or
  /// of a UTF-8 character.
  private var pending: [UInt8] = []

  /// Longest control sequence or string sequence kept, introducer included.
  static let sequenceLimit = 4096
  /// Longest APC (kitty graphics reply) kept, introducer included.
  static let graphicsReplyLimit = 65536

  /// Number of bytes held for the next `feed`.
  var pendingCount: Int { pending.count }

  public init() {}

  public mutating func feed(_ bytes: [UInt8]) -> [InputEvent] {
    feed(bytes, at: nil)
  }

  /// `feed(_:)` for bytes read at `time` (seconds, any clock that only moves forward). A paste that has had no bytes for
  /// `pasteTimeout`, with its end marker not come, ends here, and what it swallowed is dropped, so a lost end marker
  /// cannot hold every key back while a long paste still arriving stays a paste. Without a time only the size limit
  /// applies.
  public mutating func feed(_ bytes: [UInt8], at time: Double?) -> [InputEvent] {
    if isPasting, let time, let last = lastPastedAt, time - last >= Self.pasteTimeout {
      endPaste()
      pending.removeAll()
    }
    pending += bytes
    var events: [InputEvent] = []
    var i = 0
    while i < pending.count {
      if isPasting {
        if let time { lastPastedAt = time }
        if let end = Self.find(Self.pasteEnd, in: pending, from: i) {
          endPaste()
          i = end + Self.pasteEnd.count
          continue
        }
        // Past the size limit the paste ends there; the bytes after it are read as input.
        if pastedBytes + (pending.count - i) >= Self.pasteLimit {
          i += Self.pasteLimit - pastedBytes
          endPaste()
          continue
        }
        // Drop the pasted bytes, keeping any start of the end marker for the next `feed`.
        let kept = max(i, pending.count - (Self.pasteEnd.count - 1))
        pastedBytes += kept - i
        i = kept
        break
      }
      if pending.count - i >= Self.pasteStart.count, pending[i..<(i + Self.pasteStart.count)].elementsEqual(Self.pasteStart) {
        isPasting = true
        lastPastedAt = time
        i += Self.pasteStart.count
        continue
      }
      guard let (event, length) = Self.step(pending, at: i) else { break }
      if let event { events.append(event) }
      i += length
    }
    pending.removeFirst(i)
    return events
  }

  /// Bracketed paste (mode 2004) wraps pasted text in these markers. The text between them is dropped, so a paste
  /// is never taken for keys.
  private static let pasteStart = Array("\u{1b}[200~".utf8), pasteEnd = Array("\u{1b}[201~".utf8)
  /// A paste ends at its end marker, after this many bytes, or (with times given) this many seconds after its last byte.
  static let pasteLimit = 1 << 20
  static let pasteTimeout = 1.0
  private var isPasting = false
  /// When the open paste last had bytes (its start marker counts).
  private var lastPastedAt: Double?
  private var pastedBytes = 0

  private mutating func endPaste() {
    isPasting = false
    lastPastedAt = nil
    pastedBytes = 0
  }

  /// The index of the first occurrence of `needle` in `haystack` at or after `start`.
  private static func find(_ needle: [UInt8], in haystack: [UInt8], from start: Int) -> Int? {
    guard haystack.count - start >= needle.count else { return nil }
    for index in start...(haystack.count - needle.count)
    where haystack[index] == needle[0] && haystack[index..<(index + needle.count)].elementsEqual(needle) {
      return index
    }
    return nil
  }

  /// A lone ESC cannot be told apart from the start of a sequence until more
  /// bytes arrive. Call this once no more bytes have come for a while: a
  /// pending lone ESC becomes `.key(.escape)`. Other incomplete sequences are kept.
  public mutating func flush() -> [InputEvent] {
    guard pending == [esc] else { return [] }
    pending = []
    return [.key(.escape)]
  }

  /// An event (nil to drop the bytes) and how many bytes it used.
  private typealias Step = (event: InputEvent?, length: Int)

  /// Reads one event starting at `i`; nil when the bytes from `i` are incomplete.
  private static func step(_ buf: [UInt8], at i: Int) -> Step? {
    let byte = buf[i]
    switch byte {
    case esc: return escapeSequence(buf, at: i)
    case 0x0D: return (.key(.enter), 1)
    case 0x03: return (.key(.control("c")), 1)
    case 0x09: return (.key(.tab), 1)
    // Backspace sends DEL (or Ctrl-H); Ctrl-U (Cmd-Backspace in some terminals) and Ctrl-W are the line and word kills.
    case 0x7F, 0x08: return (.key(.backspace(.character)), 1)
    case 0x15: return (.key(.control("u")), 1)
    case 0x17: return (.key(.control("w")), 1)
    case 0x20...0x7E: return (.key(.char(Character(Unicode.Scalar(byte)))), 1)
    case 0x80...: return utf8Character(buf, at: i)
    default: return (nil, 1)
    }
  }

  private static func escapeSequence(_ buf: [UInt8], at i: Int) -> Step? {
    guard i + 1 < buf.count else { return nil }
    switch buf[i + 1] {
    case UInt8(ascii: "["):
      return controlSequence(buf, at: i)
    case UInt8(ascii: "O"):
      guard i + 2 < buf.count else { return nil }
      let final = buf[i + 2]
      guard (0x40...0x7E).contains(final) else { return (nil, 2) }
      return (cursorKey(final).map { .key($0) }, 3)
    case UInt8(ascii: "]"):
      return stringSequence(buf, at: i, belEnds: true, limit: sequenceLimit, event: osc)
    case UInt8(ascii: "_"):
      return stringSequence(buf, at: i, belEnds: false, limit: graphicsReplyLimit, event: apc)
    case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"):
      return stringSequence(buf, at: i, belEnds: false, limit: sequenceLimit) { _ in nil }
    // Option-Backspace in legacy bytes: ESC then DEL.
    case 0x7F:
      return (.key(.backspace(.word)), 2)
    default:
      return (.key(.escape), 1)
    }
  }

  /// `ESC [` parameters and a final byte. A byte that cannot belong to the
  /// sequence ends it early; the bytes before it are dropped. So are the first
  /// `sequenceLimit` bytes of a sequence that has not ended by then.
  private static func controlSequence(_ buf: [UInt8], at i: Int) -> Step? {
    var j = i + 2
    while j < buf.count {
      if j - i >= sequenceLimit { return (nil, j - i) }
      switch buf[j] {
      case 0x20...0x3F: j += 1
      case 0x40...0x7E: return (csi(buf[(i + 2)..<j], final: buf[j]), j + 1 - i)
      default: return (nil, j - i)
      }
    }
    return nil
  }

  /// A string sequence (OSC, APC, DCS, SOS, PM) ended by ST (`ESC \`), or by BEL
  /// when `belEnds`. An ESC followed by anything else cancels it, and parsing
  /// resumes at that ESC. The first `limit` bytes of a sequence that has not
  /// ended by then are dropped.
  private static func stringSequence(
    _ buf: [UInt8], at i: Int, belEnds: Bool, limit: Int, event: (ArraySlice<UInt8>) -> InputEvent?
  ) -> Step? {
    var j = i + 2
    while j < buf.count {
      if j - i >= limit { return (nil, j - i) }
      if buf[j] == 0x07 && belEnds { return (event(buf[(i + 2)..<j]), j + 1 - i) }
      if buf[j] == esc {
        guard j + 1 < buf.count else { return nil }
        guard buf[j + 1] == UInt8(ascii: "\\") else { return (nil, j - i) }
        return (event(buf[(i + 2)..<j]), j + 2 - i)
      }
      j += 1
    }
    return nil
  }

  private static func utf8Character(_ buf: [UInt8], at i: Int) -> Step? {
    let lead = buf[i]
    let length: Int, minimum: UInt32
    switch lead {
    case 0xC2...0xDF: (length, minimum) = (2, 0x80)
    case 0xE0...0xEF: (length, minimum) = (3, 0x800)
    case 0xF0...0xF4: (length, minimum) = (4, 0x10000)
    default: return (nil, 1)
    }
    var value = UInt32(lead & (0x7F >> length))
    for k in 1..<length {
      guard i + k < buf.count else { return nil }
      let byte = buf[i + k]
      guard byte & 0xC0 == 0x80 else { return (nil, k) }
      value = value << 6 | UInt32(byte & 0x3F)
    }
    guard value >= minimum, let scalar = Unicode.Scalar(value),
      scalar.properties.generalCategory != .control
    else { return (nil, length) }
    return (.key(.char(Character(scalar))), length)
  }

  private static func arrow(_ final: UInt8) -> Arrow? {
    switch final {
    case UInt8(ascii: "A"): .up
    case UInt8(ascii: "B"): .down
    case UInt8(ascii: "C"): .right
    case UInt8(ascii: "D"): .left
    default: nil
    }
  }

  private static func cursorKey(_ final: UInt8) -> Key? {
    switch final {
    case UInt8(ascii: "A"): .up
    case UInt8(ascii: "B"): .down
    case UInt8(ascii: "C"): .right
    case UInt8(ascii: "D"): .left
    case UInt8(ascii: "H"): .home
    case UInt8(ascii: "F"): .end
    default: nil
    }
  }

  // MARK: - Sequence contents

  private static func csi(_ params: ArraySlice<UInt8>, final: UInt8) -> InputEvent? {
    var text = Substring(String(decoding: params, as: UTF8.self))
    var prefix: Character?
    if let first = text.first, "<=>?".contains(first) {
      prefix = first
      text = text.dropFirst()
    }
    let fields = text.isEmpty ? [] : text.split(separator: ";", omittingEmptySubsequences: false)

    /// The first `:`-separated number of field `n`; `fallback` when the field is
    /// missing or empty, nil when it is not a non-negative number.
    func param(_ n: Int, _ fallback: Int? = nil) -> Int? {
      guard n < fields.count, let text = fields[n].split(separator: ":").first, !text.isEmpty else {
        return fallback
      }
      guard let value = Int(text), value >= 0 else { return nil }
      return value
    }
    /// Kitty keyboard modifier bits from field 1 (shift 1, alt 2, ctrl 4,
    /// super 8), ignoring caps lock and num lock.
    func modifiers() -> Int? {
      guard let encoded = param(1, 1), encoded >= 1 else { return nil }
      return (encoded - 1) & ~(64 | 128)
    }
    /// The `index`th `:`-separated number of field `n`, nil when missing or not a number.
    func subparam(_ n: Int, _ index: Int) -> Int? {
      guard n < fields.count else { return nil }
      let parts = fields[n].split(separator: ":", omittingEmptySubsequences: false)
      guard index < parts.count else { return nil }
      return Int(parts[index])
    }
    /// A key release (kitty event type 3, reported with progressive enhancement flag 2): not a key press.
    var isRelease: Bool { prefix == nil && subparam(1, 1) == 3 }

    switch (prefix, final) {
    case ("<", UInt8(ascii: "M")), ("<", UInt8(ascii: "m")):
      guard fields.count == 3, let button = param(0), let x = param(1), let y = param(2) else { return nil }
      return mouse(button: button, x: x, y: y, released: final == UInt8(ascii: "m")).map { .mouse($0) }
    case ("?", UInt8(ascii: "n")):
      guard param(0) == 997 else { return nil }
      switch param(1) {
      case 1: return .appearanceChanged(dark: true)
      case 2: return .appearanceChanged(dark: false)
      default: return nil
      }
    case (nil, UInt8(ascii: "u")):
      guard let code = param(0), let mods = modifiers(), !isRelease else { return nil }
      return kittyKey(code: code, shiftedCode: subparam(0, 1), modifiers: mods).map { .key($0) }
    case (nil, UInt8(ascii: "~")):
      guard modifiers() == 0, !isRelease else { return nil }
      switch param(0) {
      case 1, 7: return .key(.home)
      case 4, 8: return .key(.end)
      case 5: return .key(.pageUp)
      case 6: return .key(.pageDown)
      default: return nil
      }
    case (nil, _):
      guard param(0, 1) == 1, let mods = modifiers(), !isRelease else { return nil }
      if mods == 0 { return cursorKey(final).map { .key($0) } }
      // Shift 1, alt 2, ctrl 4, super 8: arrows with any of shift, alt and super, without ctrl.
      guard mods & 4 == 0, let arrow = arrow(final) else { return nil }
      return .key(.modifiedArrow(arrow, shift: mods & 1 != 0, option: mods & 2 != 0, command: mods & 8 != 0))
    default:
      return nil
    }
  }

  /// An SGR mouse report: button code bits are the button (low 2 bits), shift 4,
  /// alt 8, ctrl 16, motion 32 and wheel 64. Coordinates are 1-based pixels;
  /// a reported 0 is clamped to 0 after conversion to 0-based.
  /// Press and release are reported for the left button only. Wheel buttons 64 to 67 are up, down, left and right.
  private static func mouse(button: Int, x: Int, y: Int, released: Bool) -> MouseEvent? {
    let kind: MouseKind
    // Buttons 8 to 11 (back, forward and others) set bit 128; none of them is the left button.
    guard button & 128 == 0 else { return nil }
    if button & 64 != 0 {
      guard !released else { return nil }
      switch button & 3 {
      case 0: kind = .wheelUp
      case 1: kind = .wheelDown
      case 2: kind = .wheelLeft
      default: kind = .wheelRight
      }
    } else if button & 32 != 0 {
      kind = .move
    } else {
      guard button & 3 == 0 else { return nil }
      kind = released ? .release : .press
    }
    let shift = button & 4 != 0
    return MouseEvent(kind: kind, xPx: max(0, x - 1), yPx: max(0, y - 1), shift: shift)
  }

  /// A kitty keyboard protocol `CSI code ; modifiers u` key.
  ///
  /// Under flag 1 only Escape, Enter and keys with Ctrl or Cmd come this way. Under flag 8 ("report all keys as escape
  /// codes", tried with `REXMD_KEY_FLAGS`) every key does, text keys included: a key with no modifier or only Shift is
  /// its text, taken from the shifted key `shiftedCode` when flag 4 reports it, else a Shift-ed letter upper-cased.
  /// Modifier keys pressed alone (private-use codes) are dropped.
  private static func kittyKey(code: Int, shiftedCode: Int?, modifiers: Int) -> Key? {
    func printable(_ code: Int) -> Character? {
      guard let value = UInt32(exactly: code), let scalar = Unicode.Scalar(value),
        ![.control, .privateUse, .unassigned, .surrogate].contains(scalar.properties.generalCategory)
      else { return nil }
      return Character(scalar)
    }
    switch (code, modifiers) {
    case (27, 0): return .escape
    case (13, 0): return .enter
    case (13, 1): return .shiftEnter
    case (9, 0): return .tab
    case (127, 0): return .backspace(.character)
    // Option or Ctrl: a word; Cmd (super): everything before the caret.
    case (127, 2), (127, 4): return .backspace(.word)
    case (127, 8): return .backspace(.line)
    case (97...122, 4): return .control(Character(Unicode.Scalar(UInt8(code))))
    case (_, 8): return printable(code).map { .command($0) }
    // Cmd-Shift: the shifted key when flag 4 reports it (Cmd-+ is Cmd-Shift-= on a US keyboard), else the key itself.
    case (_, 9): return printable(shiftedCode ?? code).map { .command($0) }
    case (_, 0): return printable(code).map { .char($0) }
    case (_, 1):
      if let shiftedCode { return printable(shiftedCode).map { .char($0) } }
      guard let character = printable(code) else { return nil }
      return .char(Character(character.uppercased()))
    default:
      return nil
    }
  }

  /// OSC 10 (foreground), 11 (background) and 4 (palette, index 0 to 255) colour replies.
  private static func osc(_ content: ArraySlice<UInt8>) -> InputEvent? {
    let parts = String(decoding: content, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
    guard let code = parts.first else { return nil }
    switch (code, parts.count) {
    case ("10", 2): return rgb(parts[1]).map { .color(.foreground, $0) }
    case ("11", 2): return rgb(parts[1]).map { .color(.background, $0) }
    case ("4", 3):
      guard let index = Int(parts[1]), (0...255).contains(index) else { return nil }
      return rgb(parts[2]).map { .color(.palette(index), $0) }
    default: return nil
    }
  }

  /// `rgb:R/G/B` with 1 to 4 hex digits per channel, scaled to 8 bits.
  private static func rgb(_ text: Substring) -> RGB? {
    guard text.hasPrefix("rgb:") else { return nil }
    let channels = text.dropFirst(4).split(separator: "/", omittingEmptySubsequences: false)
    guard channels.count == 3 else { return nil }
    var values: [UInt8] = []
    for channel in channels {
      guard (1...4).contains(channel.count), channel.allSatisfy(\.isHexDigit),
        let value = UInt32(channel, radix: 16)
      else { return nil }
      let max = (UInt32(1) << (4 * channel.count)) - 1
      values.append(UInt8((value * 255 + max / 2) / max))
    }
    return RGB(r: values[0], g: values[1], b: values[2])
  }

  /// A kitty graphics reply: `G` control keys `;` message.
  private static func apc(_ content: ArraySlice<UInt8>) -> InputEvent? {
    let text = String(decoding: content, as: UTF8.self)
    guard text.hasPrefix("G") else { return nil }
    let body = text.dropFirst()
    let control: Substring, message: Substring
    if let semicolon = body.firstIndex(of: ";") {
      (control, message) = (body[..<semicolon], body[body.index(after: semicolon)...])
    } else {
      (control, message) = (body, "")
    }
    for pair in control.split(separator: ",") where pair.hasPrefix("i=") {
      guard let id = UInt32(pair.dropFirst(2)) else { return nil }
      return .graphicsReply(id: id, ok: message == "OK", message: String(message))
    }
    return nil
  }
}

private let esc: UInt8 = 0x1B
