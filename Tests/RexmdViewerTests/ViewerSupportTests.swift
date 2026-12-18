import AppKit
import Foundation
import RexmdScroll
import RexmdViewer
import Testing

@Suite struct ViewerSupportTests {
  private func state(offset: Double) -> DebugState {
    DebugState(
      mode: "preview", offset: offset, pageHeightPx: 4000, widthPx: 1200, tiles: 3, tooSmall: false, firstPaintMs: nil)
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

  /// A change held back by the interval keeps the loop running frames until it is written.
  @Test func debugStateSaysWhenAChangeIsHeldBack() {
    var writer = DebugStateWriter { _ in }
    writer.update(state(offset: 0), at: 10)
    #expect(!writer.isBehind)
    writer.update(state(offset: 5), at: 10.05)
    #expect(writer.isBehind)
    writer.update(state(offset: 5), at: 10.15)
    #expect(!writer.isBehind)
  }

  @Test func debugStateJSON() throws {
    let data = try JSONEncoder().encode(state(offset: 12.5))
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("\"tooSmall\":false") && text.contains("\"tiles\":3") && !text.contains("firstPaintMs"))
  }

  @Test func sharedTileHoldsWhatFillWrote() throws {
    let name = try #require(
      makeSharedTile(widthPx: 2, heightPx: 3) { buffer in
        for i in 0..<24 { buffer.storeBytes(of: UInt8(i), toByteOffset: i, as: UInt8.self) }
      })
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
    let next = try #require(makeSharedTile(widthPx: 1, heightPx: 1) { _ in })
    unlinkSharedTile(next)
    #expect(next != name)
  }

  @Test func frameWorkSummaryGivesMedianP99AndMax() {
    var stats = FrameWorkStats()
    #expect(stats.summary == FrameWorkSummary())
    // 98 frames of 1 ms, one of 3 ms and one of 25 ms (past the last bucket).
    for _ in 0..<98 { stats.record(seconds: 0.001) }
    stats.record(seconds: 0.003)
    stats.record(seconds: 0.025)
    let summary = stats.summary
    #expect(summary.frames == 100)
    #expect(abs(summary.medianMs - 1.01) < 0.011)
    #expect(abs(summary.p99Ms - 3.01) < 0.011)
    #expect(summary.maxMs == 25)
  }

  @Test func displayScaleUnknownWithoutARexWindowKeepsTheScaleInUse() {
    #expect(DisplayScale.measure(windowBounds: { nil }, displayAt: { _ in 2 }) == nil)
    #expect(
      DisplayScale.measure(windowBounds: { CGRect(x: 0, y: 0, width: 100, height: 100) }, displayAt: { _ in Double?.none })
        == nil)
    let window = CGRect(x: 2000, y: 100, width: 800, height: 600)
    var askedAt: CGPoint?
    let reading = DisplayReading(scale: 1, display: 3)
    #expect(DisplayScale.measure(windowBounds: { window }, displayAt: { askedAt = $0; return reading }) == reading)
    #expect(askedAt == CGPoint(x: 2400, y: 400))
    // A periodic check that finds no Rex window keeps a 1x scale instead of falling back to 2.
    #expect(DisplayScale.afterCheck(current: 1, measured: nil) == 1)
    #expect(DisplayScale.afterCheck(current: 1, measured: 2) == 2)
  }

  @Test func ledgerHandsBackNamesTheTerminalNeverRead() {
    var ledger = SharedMemoryLedger(keepFor: 10)
    #expect(ledger.record("/a", at: 0) == [])
    #expect(ledger.record("/b", at: 5) == [])
    #expect(ledger.record("/c", at: 10.5) == ["/a"])
    #expect(ledger.takeAll() == ["/b", "/c"])
    #expect(ledger.count == 0)
  }

  @Test func thePointerStaysOverThePaneUntilItMovesWithNoReport() {
    #expect(!pointerStayed(at: CGPoint(x: 10, y: 10), since: nil))
    #expect(pointerStayed(at: CGPoint(x: 10, y: 10), since: CGPoint(x: 11.5, y: 8.5)))
    #expect(!pointerStayed(at: CGPoint(x: 10, y: 10), since: CGPoint(x: 13, y: 10)))
    #expect(sidewaysTickPx(cellWidthPx: 16) == 48)
    #expect(sidewaysTickPx(cellWidthPx: 0) == 3)
  }

  /// The hover flicker fix: a pointer that moved ahead of the terminal's reports but is still over the pane counts as
  /// inside; only leaving the pane's rectangle counts as gone.
  @Test func thePointerIsOverThePaneUntilItLeavesItsRectangle() {
    // Reported at pane pixel (200, 100) with the system pointer at (500, 400); scale 2, so the pane's top-left
    // corner is at (400, 450) on screen and the 800 x 600 px pane spans x 400..<800, y 150..<450 (y up).
    func inside(_ x: Double, _ y: Double) -> Bool {
      pointerInsidePane(
        at: CGPoint(x: x, y: y), reportedScreen: CGPoint(x: 500, y: 400), reportedPane: (200, 100), paneWidthPx: 800,
        paneHeightPx: 600, scale: 2)
    }
    #expect(inside(500, 400))
    #expect(inside(540, 380))  // 40 pt ahead of the report: still over the pane.
    #expect(inside(401, 449))
    #expect(!inside(399, 400))  // past the left edge
    #expect(!inside(500, 451))  // above the top
    #expect(!inside(801, 300))  // past the right edge
    #expect(!inside(500, 149))  // below the bottom
    #expect(
      !pointerInsidePane(
        at: .zero, reportedScreen: nil, reportedPane: nil, paneWidthPx: 800, paneHeightPx: 600, scale: 2))
  }

  @Test func nativeEventsBecomeDevicePixelsAndGesturePhases() {
    let event = NativeScrollEvent(scrollingDeltaY: 3, hasPreciseDeltas: true, phase: .changed, momentumPhase: [], scale: 2)
    #expect(event == NativeScrollEvent(deltaPx: -6, phase: .changed, momentum: .none))
    // Fingers moving left (negative points) show more of the right side.
    let sideways = NativeScrollEvent(
      scrollingDeltaY: 0, scrollingDeltaX: -4, hasPreciseDeltas: true, phase: .changed, momentumPhase: [], scale: 2)
    #expect(sideways?.deltaXPx == 8)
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
