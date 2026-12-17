import Darwin
import Foundation
import RexmdRender
import os

/// Shared memory objects for tiles, made, mapped and filled with the page's background ahead of time on a background
/// queue, so the frame that draws a tile neither makes its object, nor takes the page faults of its fresh memory, nor
/// fills it.
///
/// Each tile goes to the terminal in a new object, which the terminal unlinks once read, so every tile's memory is
/// fresh: first writes to it fault in every page. On large.md at 1200 px, those faults took about 40 % of a tile's time
/// on the frame path (about 0.4 ms of 1.1 ms), and filling the background another 0.15-0.2 ms.
///
/// The pool keeps up to `capacity` objects of the size and background last asked for; `take` hands one over and asks
/// for another. Objects made for another size or background are discarded when those change. After a failure to make
/// one, nothing more is made for `retrySeconds`; `take` returns nil meanwhile, and the caller makes its object itself.
///
/// Every object is noted for the crash handler as it is made (`makeSharedObject`). `close` stops the pool, waits for an
/// object being made, and returns the names of those not taken, for unlinking on exit.
final class SharedTilePool: Sendable {
  /// What the objects are made for: their size in bytes, and the four-byte pixel every one of them is filled with.
  struct Kind: Equatable, Sendable {
    var bytes: Int
    var pattern: UInt32
  }

  private struct State: Sendable {
    /// What the objects are wanted for: that of the last `take`.
    var kind = Kind(bytes: 0, pattern: 0)
    var ready: [SharedObject] = []
    var isFilling = false
    var isClosed = false
    /// No object is made before this time, on the monotonic clock, after a failure.
    var retryAt = -Double.infinity
  }

  let capacity: Int
  static let retrySeconds = 2.0
  private let state = OSAllocatedUnfairLock(initialState: State())
  /// Held while an object is made and put in the pool, so `close` can wait for that to finish.
  private let making = NSLock()
  private let queue = DispatchQueue(label: "rexmd.shared-tiles", qos: .userInitiated)

  init(capacity: Int = 4) {
    self.capacity = capacity
  }

  /// Objects ready to be taken, for tests.
  var readyCount: Int { state.withLock { $0.ready.count } }

  /// A ready object of `kind.bytes` bytes, every pixel `kind.pattern` (`TileRasterizer.fill`), or nil when none is
  /// ready. Either way the pool is refilled with objects of that kind in the background.
  func take(_ kind: Kind) -> SharedObject? {
    let now = monotonicSeconds()
    let (object, startFilling, stale) = state.withLock { state -> (SharedObject?, Bool, [SharedObject]) in
      guard !state.isClosed else { return (nil, false, []) }
      var stale: [SharedObject] = []
      if state.kind != kind {
        stale = state.ready
        state.ready = []
        state.kind = kind
      }
      let object = state.ready.isEmpty ? nil : state.ready.removeFirst()
      let startFilling = !state.isFilling && now >= state.retryAt
      if startFilling { state.isFilling = true }
      return (object, startFilling, stale)
    }
    if !stale.isEmpty { queue.async { for object in stale { Self.discard(object) } } }
    if startFilling { queue.async { self.fill() } }
    return object
  }

  /// Stops the pool: nothing more is made or handed over. Waits up to `wait` seconds for an object being made, and
  /// returns the names of the objects not taken, which the caller unlinks. Their memory stays mapped, as this is for
  /// exiting.
  func close(wait: Double) -> [String] {
    state.withLock { $0.isClosed = true }
    let hasLock = making.lock(before: Date(timeIntervalSinceNow: wait))
    defer { if hasLock { making.unlock() } }
    return state.withLock { state in
      defer { state.ready.removeAll() }
      return state.ready.map(\.name)
    }
  }

  /// Makes objects until the pool holds `capacity` of the wanted kind, it is closed, or making one fails.
  private func fill() {
    while makeOne() {}
  }

  /// Makes one object and puts it in the pool. False, with filling over, when there was nothing to do or it failed.
  private func makeOne() -> Bool {
    making.lock()
    defer { making.unlock() }
    let wanted = state.withLock { state -> Kind? in
      guard !state.isClosed, state.ready.count < capacity else {
        state.isFilling = false
        return nil
      }
      return state.kind
    }
    guard let wanted else { return false }
    guard let object = makeSharedObject(bytes: wanted.bytes) else {
      state.withLock { state in
        state.retryAt = monotonicSeconds() + Self.retrySeconds
        state.isFilling = false
      }
      return false
    }
    // Writing every byte also faults in every page.
    TileRasterizer.fill(object.memory, with: wanted.pattern, bytes: object.bytes)
    // Closed, or another kind wanted, while it was made: not wanted.
    let kept = state.withLock { state -> Bool in
      guard !state.isClosed, state.kind == wanted else { return false }
      state.ready.append(object)
      return true
    }
    if !kept { Self.discard(object) }
    return true
  }

  private static func discard(_ object: SharedObject) {
    munmap(object.memory, object.bytes)
    unlinkSharedTile(object.name)
  }
}
