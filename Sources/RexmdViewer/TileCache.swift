/// The most tiles to keep uploaded: as many as `budgetBytes` holds at `tileBytes` each, but never fewer than a view
/// `viewHeightPx` tall shows at once (one more where it straddles a tile edge), one ready beyond it each way, and two to
/// spare. Otherwise, in a wide pane whose tiles are large, the tile prepared below the view would evict the one
/// prepared above it and the other way round, every frame, each time uploaded again.
public func tileCacheCapacity(budgetBytes: Int, tileBytes: Int, viewHeightPx: Int, tileHeightPx: Int) -> Int {
  let fitting = tileBytes > 0 ? max(budgetBytes / tileBytes, 0) : Int.max
  guard viewHeightPx > 0, tileHeightPx > 0 else { return fitting }
  let shown = (viewHeightPx + tileHeightPx - 1) / tileHeightPx + 1
  return max(fitting, shown + 2 + 2)
}

/// A tile of a page: tile `index` of page `page`.
public struct TileKey: Hashable, Sendable {
  public var page: Int
  public var index: Int

  public init(page: Int, index: Int) {
    self.page = page
    self.index = index
  }
}

/// The tiles uploaded to the terminal, with the image id each one lives under, kept within a byte budget by evicting
/// the least recently used tile.
///
/// Recency is the `time` given to `insert` and `touch`. Tiles with equal times evict in the order they were given
/// that time: the earlier call goes first. Tiles are kept in a list ordered by time, so with times that never go
/// backwards every operation is O(1) apart from the dictionary work and eviction, which walks past protected tiles.
public struct TileCache {
  private struct Node {
    var key: TileKey
    var imageID: UInt32
    var time: Double
    var older: Int
    var newer: Int
  }

  private static let none = -1

  /// The most tiles kept: those that fit the budget, or what `tileCacheCapacity` sets. Lowering it evicts at the next
  /// `insert`.
  public var capacity: Int
  /// Node storage; slots of removed tiles are reused through `freeSlots`.
  private var nodes: [Node] = []
  private var freeSlots: [Int] = []
  private var slotByKey: [TileKey: Int] = [:]
  private var slotByImageID: [UInt32: Int] = [:]
  /// The least and most recently used tiles, the ends of the list linked through `older` and `newer`.
  private var oldest = TileCache.none
  private var newest = TileCache.none

  public init(budgetBytes: Int, tileBytes: Int) {
    capacity = tileBytes > 0 ? max(budgetBytes / tileBytes, 0) : Int.max
  }

  public var count: Int { slotByKey.count }

  public func imageID(for key: TileKey) -> UInt32? {
    slotByKey[key].map { nodes[$0].imageID }
  }

  /// Marks a tile as used at `time`. Does nothing for a tile that is not in the cache.
  public mutating func touch(_ key: TileKey, at time: Double) {
    guard let slot = slotByKey[key] else { return }
    unlink(slot)
    nodes[slot].time = time
    link(slot)
  }

  /// Records an uploaded tile. Returns image ids to delete so the cache fits its budget; never evicts `protected`.
  ///
  /// The tile just inserted is never evicted either, so a budget smaller than one tile still holds it. When the
  /// protected tiles alone exceed the budget, the cache stays over budget until they stop being protected. Inserting a
  /// key that is already cached replaces its image and returns the old image id first. An image id already cached
  /// under another key now belongs to this key (the terminal replaced that image), so the other key is dropped.
  public mutating func insert(_ key: TileKey, imageID: UInt32, protected: Set<TileKey>, at time: Double) -> [UInt32] {
    var deleted: [UInt32] = []
    if let reusedSlot = slotByImageID[imageID], nodes[reusedSlot].key != key {
      remove(reusedSlot)
    }
    if let slot = slotByKey[key] {
      let old = nodes[slot].imageID
      if old != imageID {
        deleted.append(old)
        slotByImageID[old] = nil
        slotByImageID[imageID] = slot
        nodes[slot].imageID = imageID
      }
      unlink(slot)
      nodes[slot].time = time
      link(slot)
    } else {
      let node = Node(key: key, imageID: imageID, time: time, older: Self.none, newer: Self.none)
      let slot: Int
      if let free = freeSlots.popLast() {
        nodes[free] = node
        slot = free
      } else {
        nodes.append(node)
        slot = nodes.count - 1
      }
      slotByKey[key] = slot
      slotByImageID[imageID] = slot
      link(slot)
    }

    // One walk from the oldest tile, skipping the ones that must stay.
    var candidate = oldest
    while count > capacity, candidate != Self.none {
      let next = nodes[candidate].newer
      let candidateKey = nodes[candidate].key
      if candidateKey != key, !protected.contains(candidateKey) {
        deleted.append(nodes[candidate].imageID)
        remove(candidate)
      }
      candidate = next
    }
    return deleted
  }

  /// The terminal reported this image gone. Returns the key that must be made again.
  public mutating func forget(imageID: UInt32) -> TileKey? {
    guard let slot = slotByImageID[imageID] else { return nil }
    let key = nodes[slot].key
    remove(slot)
    return key
  }

  /// Empties the cache. Returns every image id it held, least recently used first.
  public mutating func removeAll() -> [UInt32] {
    var ids: [UInt32] = []
    ids.reserveCapacity(count)
    var slot = oldest
    while slot != Self.none {
      ids.append(nodes[slot].imageID)
      slot = nodes[slot].newer
    }
    nodes.removeAll(keepingCapacity: true)
    freeSlots.removeAll(keepingCapacity: true)
    slotByKey.removeAll(keepingCapacity: true)
    slotByImageID.removeAll(keepingCapacity: true)
    oldest = Self.none
    newest = Self.none
    return ids
  }

  private mutating func remove(_ slot: Int) {
    unlink(slot)
    slotByKey[nodes[slot].key] = nil
    slotByImageID[nodes[slot].imageID] = nil
    freeSlots.append(slot)
  }

  /// Puts an unlinked node in the list after every node whose time is at most its own, walking from the newest end.
  private mutating func link(_ slot: Int) {
    let time = nodes[slot].time
    var before = newest
    while before != Self.none, nodes[before].time > time {
      before = nodes[before].older
    }
    let after = before == Self.none ? oldest : nodes[before].newer
    nodes[slot].older = before
    nodes[slot].newer = after
    if before == Self.none { oldest = slot } else { nodes[before].newer = slot }
    if after == Self.none { newest = slot } else { nodes[after].older = slot }
  }

  private mutating func unlink(_ slot: Int) {
    let older = nodes[slot].older
    let newer = nodes[slot].newer
    if older == Self.none { oldest = newer } else { nodes[older].newer = newer }
    if newer == Self.none { newest = older } else { nodes[newer].older = older }
    nodes[slot].older = Self.none
    nodes[slot].newer = Self.none
  }
}
