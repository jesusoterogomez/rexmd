import RexmdLayout
import RexmdTerminal

/// Follows the terminal's colours: collects the answers to `query` and makes a `Theme` of them.
public struct ThemeWatcher {
  /// Asks for the foreground (OSC 10), the background (OSC 11) and the 16 ANSI colours (OSC 4;0 to 4;15), each ended
  /// by ST.
  public static let query: String =
    "\u{1b}]10;?\u{1b}\\" + "\u{1b}]11;?\u{1b}\\" + (0..<16).map { "\u{1b}]4;\($0);?\u{1b}\\" }.joined()

  /// How long the first paint waits for the terminal's colours after `query` was sent; with no full answer by then it
  /// paints with `Theme.fallbackDark`.
  public static let firstPaintWait = 0.08
  /// `query` is sent again this often, in seconds. Mode 2031 reports only a change between light and dark, and the
  /// probe never saw Rex send it, so this catches a switch between two dark (or two light) themes too.
  public static let pollInterval = 1.0
  /// The answers to one query are applied together: at once when all have arrived, otherwise once none has arrived
  /// for this long, so one theme change is never shown colour by colour.
  public static let answerSettle = 0.05

  private var foreground: RGB?
  private var background: RGB?
  private var palette = [RGB?](repeating: nil, count: 16)
  private var last: Theme?

  public init() {}

  /// Returns a theme once foreground, background and all 16 palette colours are known, and again whenever one changes.
  public mutating func receive(_ slot: ColorSlot, _ color: RGB) -> Theme? {
    switch slot {
    case .foreground: foreground = color
    case .background: background = color
    case .palette(let index):
      guard palette.indices.contains(index) else { return nil }
      palette[index] = color
    }
    let colors = palette.compactMap { $0 }
    guard let foreground, let background, colors.count == 16 else { return nil }
    let theme = Theme(foreground: foreground, background: background, palette: colors)
    guard theme != last else { return nil }
    last = theme
    return theme
  }

  public var isComplete: Bool { last != nil }
}

/// Which colours of the latest `ThemeWatcher.query` have answered, and when the latest answer came.
public struct ThemeAnswers: Sendable {
  private var answered: Set<Int> = []
  public private(set) var lastAnswerAt = -Double.infinity

  public init() {}

  /// A query was sent: the answers start again.
  public mutating func queried() {
    answered = []
  }

  public mutating func received(_ slot: ColorSlot, at t: Double) {
    switch slot {
    case .foreground: answered.insert(-1)
    case .background: answered.insert(-2)
    case .palette(let index): answered.insert(index)
    }
    lastAnswerAt = t
  }

  /// Whether a theme waiting since an answer can be applied at `t`: every colour of the query has answered, or none
  /// has for `ThemeWatcher.answerSettle`.
  public func settled(at t: Double) -> Bool {
    answered.isSuperset(of: Set(-2..<16)) || t - lastAnswerAt >= ThemeWatcher.answerSettle
  }
}

/// Whether the first paint still waits for the terminal's colours at `t`, the query having been sent at `queriedAt`.
public func waitsForTheme(isComplete: Bool, queriedAt: Double, at t: Double) -> Bool {
  !isComplete && t - queriedAt < ThemeWatcher.firstPaintWait
}
