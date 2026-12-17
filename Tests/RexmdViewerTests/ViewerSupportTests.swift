import AppKit
import Foundation
import RexmdScroll
import RexmdViewer
import Testing

@Suite struct ViewerSupportTests {
  private func state(offset: Double) -> DebugState {
    DebugState(
      mode: "preview", offset: offset, pageHeightPx: 4000, widthPx: 1200, tiles: 3, nativeEvents: 0, tooSmall: false,
      firstPaintMs: nil)
  }

  @Test func debugStateIsWrittenOnChangeAtMostEvery100Ms() {
    var written: [Double] = []
    var writer = DebugStateWriter { written.append($0.offset) }
    writer.update(state(offset: 0), at: 10)
    writer.update(state(offset: 0), at: 10.5)      // unchanged
    writer.update(state(offset: 5), at: 10.55)
    writer.update(state(offset: 6), at: 10.58)     // within 100 ms of the last write
    writer.update(state(offset: 6), at: 10.62)     // still within 100 ms
    writer.update(state(offset: 6), at: 10.66)     // the change is written by the first update after it
    #expect(written == [0, 5, 6])
  }

  @Test func debugStateJSON() throws {
    let data = try JSONEncoder().encode(state(offset: 12.5))
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("\"tooSmall\":false") && text.contains("\"tiles\":3") && !text.contains("firstPaintMs"))
  }

  @Test func sharedTileHoldsWhatFillWrote() throws {
    let name = makeSharedTile(widthPx: 2, heightPx: 3) { buffer in
      for i in 0..<24 { buffer.storeBytes(of: UInt8(i), toByteOffset: i, as: UInt8.self) }
    }
    defer { unlinkSharedTile(name) }
    #expect(name.hasPrefix("/rexmd-\(getpid())-") && name.count <= 31)
    // Open it as the terminal would.
    let fd = name.withCString { shm_open_readonly($0) }
    try #require(fd >= 0)
    defer { close(fd) }
    // Shared memory objects are read by mapping them.
    let memory = try #require(mmap(nil, 24, PROT_READ, MAP_SHARED, fd, 0))
    try #require(memory != MAP_FAILED)
    defer { munmap(memory, 24) }
    let bytes = Array(UnsafeRawBufferPointer(start: memory, count: 24))
    #expect(bytes == (0..<24).map { UInt8($0) })
    #expect(makeSharedTile(widthPx: 1, heightPx: 1) { _ in } != name)
  }

  @Test func ledgerHandsBackNamesTheTerminalNeverRead() {
    var ledger = SharedMemoryLedger(keepFor: 10)
    #expect(ledger.record("/a", at: 0) == [])
    #expect(ledger.record("/b", at: 5) == [])
    #expect(ledger.record("/c", at: 10.5) == ["/a"])
    #expect(ledger.takeAll() == ["/b", "/c"])
    #expect(ledger.count == 0)
  }

  @Test func nativeEventsBecomeDevicePixelsAndGesturePhases() {
    let event = NativeScrollEvent(scrollingDeltaY: 3, hasPreciseDeltas: true, phase: .changed, momentumPhase: [], scale: 2)
    #expect(event == NativeScrollEvent(deltaPx: -6, phase: .changed, momentum: .none))
    #expect(NativeScrollEvent(scrollingDeltaY: 3, hasPreciseDeltas: false, phase: [], momentumPhase: [], scale: 2) == nil)
    #expect(NativeScrollEvent.gesturePhase(.began) == .began)
    #expect(NativeScrollEvent.gesturePhase(.stationary) == .changed)
    #expect(NativeScrollEvent.gesturePhase(.ended) == .ended)
    #expect(NativeScrollEvent.gesturePhase(.cancelled) == .ended)
    #expect(NativeScrollEvent.gesturePhase(.mayBegin) == .none)
    #expect(NativeScrollEvent.gesturePhase([]) == .none)
  }
}

/// Opens an existing shared memory object read-only, as the terminal does. `shm_open` is variadic, which Swift cannot
/// call; without `O_CREAT` it reads only its two fixed arguments, so it is called through a two-argument C type.
private func shm_open_readonly(_ name: UnsafePointer<CChar>) -> Int32 {
  typealias Open = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
  guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open") else { return -1 }
  return unsafeBitCast(symbol, to: Open.self)(name, O_RDONLY)
}
