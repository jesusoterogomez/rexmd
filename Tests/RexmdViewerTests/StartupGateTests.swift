import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct StartupGateTests {
  // MARK: the brief's tests

  @Test func gateWaitsForARealStableSize() {
    var g = StartupGate()
    let def = PaneSize(columns: 80, rows: 24, widthPx: 640, heightPx: 384)
    let real = PaneSize(columns: 75, rows: 59, widthPx: 1200, heightPx: 1770)
    #expect(g.observe(def, at: 0) == nil)
    #expect(g.observe(def, at: 5) == nil)          // a default-sized pane never opens the gate
    #expect(g.observe(real, at: 5.01) == nil)
    #expect(g.observe(real, at: 5.04) == nil)
    #expect(g.observe(real, at: 5.07) == real)
  }

  @Test func gateRestartsWhenTheSizeChanges() {
    var g = StartupGate()
    let a = PaneSize(columns: 75, rows: 59, widthPx: 1200, heightPx: 1770), b = PaneSize(columns: 76, rows: 59, widthPx: 1216, heightPx: 1770)
    _ = g.observe(a, at: 0)
    #expect(g.observe(b, at: 0.04) == nil)
    #expect(g.observe(b, at: 0.08) == nil)
    #expect(g.observe(b, at: 0.10) == b)
  }

  // MARK: more

  @Test func aMissingSizeRestartsTheWait() {
    var g = StartupGate()
    let real = PaneSize(columns: 75, rows: 59, widthPx: 1200, heightPx: 1770)
    _ = g.observe(real, at: 0)
    #expect(g.observe(nil, at: 0.03) == nil)
    #expect(g.observe(real, at: 0.06) == nil)
    #expect(g.observe(real, at: 0.12) == real)
  }

  @Test func theDefaultSizeInBetweenRestartsTheWait() {
    var g = StartupGate()
    let def = PaneSize(columns: 80, rows: 24, widthPx: 640, heightPx: 384)
    let real = PaneSize(columns: 75, rows: 59, widthPx: 1200, heightPx: 1770)
    _ = g.observe(real, at: 0)
    #expect(g.observe(def, at: 0.03) == nil)
    #expect(g.observe(real, at: 0.06) == nil)
    #expect(g.observe(real, at: 0.10) == nil)
    #expect(g.observe(real, at: 0.12) == real)
  }
}
