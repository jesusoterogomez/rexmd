import Foundation
import RexmdScroll

/// Where the reader was on a page: the file, the mode, and the place in the text, kept as a source anchor (not raw
/// pixels) so it holds when the page is laid out again.
public struct HistoryEntry: Equatable, Sendable {
  public var file: URL
  public var mode: ViewMode
  public var place: SourceAnchor

  public init(file: URL, mode: ViewMode, place: SourceAnchor) {
    self.file = file
    self.mode = mode
    self.place = place
  }
}

/// Back and forward through the places the reader followed links from, as a browser's history does.
///
/// Each move says where the reader is leaving, so that place is there to come back to. Following a link while pages
/// are forward of the current one forgets them. The oldest places are dropped beyond `limit`.
public struct NavigationHistory: Equatable, Sendable {
  public static let limit = 100

  public private(set) var back: [HistoryEntry] = []
  public private(set) var forward: [HistoryEntry] = []

  public init() {}

  public var canGoBack: Bool { !back.isEmpty }
  public var canGoForward: Bool { !forward.isEmpty }

  /// A link was followed from `current`: it becomes the place to go back to, and the forward places are forgotten.
  public mutating func visit(leaving current: HistoryEntry) {
    back.append(current)
    if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
    forward.removeAll()
  }

  /// Goes back from `current`, which becomes the place to go forward to. Returns where to go; nil when there is none.
  public mutating func goBack(leaving current: HistoryEntry) -> HistoryEntry? {
    guard let target = back.popLast() else { return nil }
    forward.append(current)
    return target
  }

  /// Goes forward from `current`, which becomes the place to go back to. Returns where to go; nil when there is none.
  public mutating func goForward(leaving current: HistoryEntry) -> HistoryEntry? {
    guard let target = forward.popLast() else { return nil }
    back.append(current)
    return target
  }
}
