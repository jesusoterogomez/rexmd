import CShm
import Darwin
import Dispatch
import os

/// Numbers the shared memory objects this process makes, so each name is new.
private let sharedTileCounter = OSAllocatedUnfairLock(initialState: UInt64(0))

/// Makes a POSIX shared memory object of `widthPx * heightPx * 4` bytes, has `fill` write its pixels, and returns its
/// name, for `Kitty.transmitShared`. The terminal unlinks the object once it has read it.
///
/// Names are `/rexmd-<pid>-<n>`, well under macOS's 31-character limit. Each name is noted for the crash handler
/// (`rexmd_crash_note_shm`) as soon as the object exists, so a crash while `fill` runs still unlinks it. A failure is
/// logged to `ViewerLog` and returns nil, with nothing left behind.
public func makeSharedTile(widthPx: Int, heightPx: Int, fill: (UnsafeMutableRawPointer) -> Void) -> String? {
  guard let object = makeSharedObject(bytes: max(1, widthPx * heightPx * 4)) else { return nil }
  fill(object.memory)
  munmap(object.memory, object.bytes)
  return object.name
}

/// A shared memory object made and mapped, not yet handed to the terminal: its name, its mapping and its size.
struct SharedObject: @unchecked Sendable {
  let name: String
  let memory: UnsafeMutableRawPointer
  let bytes: Int
}

/// Unmaps `object` in the background, off the frame path. Its name is left alone: the terminal unlinks it once read.
func releaseSharedObject(_ object: SharedObject) {
  unmapQueue.async { munmap(object.memory, object.bytes) }
}

private let unmapQueue = DispatchQueue(label: "rexmd.unmap", qos: .utility)

/// Makes a shared memory object of `bytes` bytes, named and noted for the crash handler as `makeSharedTile` says, and
/// maps it for writing. A failure is logged to `ViewerLog` and returns nil, with nothing left behind.
func makeSharedObject(bytes: Int) -> SharedObject? {
  let number = sharedTileCounter.withLock { counter -> UInt64 in
    counter += 1
    return counter
  }
  let name = "/rexmd-\(getpid())-\(number)"
  var fd = rexmd_shm_create(name)
  if fd < 0, errno == EEXIST {
    // Left behind by an earlier process that had this pid.
    _ = rexmd_shm_unlink(name)
    fd = rexmd_shm_create(name)
  }
  guard fd >= 0 else {
    ViewerLog.write("shm_open \(name) failed: \(String(cString: strerror(errno)))")
    return nil
  }
  rexmd_crash_note_shm(name)
  defer { close(fd) }
  guard ftruncate(fd, off_t(bytes)) == 0 else {
    ViewerLog.write("ftruncate \(name) failed: \(String(cString: strerror(errno)))")
    unlinkSharedTile(name)
    return nil
  }
  guard let memory = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), memory != MAP_FAILED else {
    ViewerLog.write("mmap \(name) failed: \(String(cString: strerror(errno)))")
    unlinkSharedTile(name)
    return nil
  }
  return SharedObject(name: name, memory: memory, bytes: bytes)
}

/// Removes a shared memory object's name and forgets it for the crash handler; a name already removed (the terminal
/// read it) is not an error.
public func unlinkSharedTile(_ name: String) {
  _ = rexmd_shm_unlink(name)
  rexmd_crash_forget_shm(name)
}

/// The shared memory objects handed to the terminal that it may not have read yet.
///
/// The terminal unlinks an object once it reads it, within milliseconds. Names older than `keepFor` seconds are
/// returned by `record` for unlinking, as a terminal that has not read one by then never will; `takeAll` returns the
/// rest for unlinking on exit. Unlinking a name the terminal already removed does nothing.
public struct SharedMemoryLedger: Sendable {
  private let keepFor: Double
  private var names: [(name: String, time: Double)] = []

  public init(keepFor: Double = 10) {
    self.keepFor = keepFor
  }

  public var count: Int { names.count }

  /// Records `name`, made at `t`. Returns the recorded names older than `keepFor`, which it forgets.
  public mutating func record(_ name: String, at t: Double) -> [String] {
    var expired: [String] = []
    while let first = names.first, t - first.time > keepFor {
      expired.append(first.name)
      names.removeFirst()
    }
    names.append((name, t))
    return expired
  }

  /// Every recorded name, oldest first; forgets them.
  public mutating func takeAll() -> [String] {
    defer { names.removeAll() }
    return names.map(\.name)
  }
}
