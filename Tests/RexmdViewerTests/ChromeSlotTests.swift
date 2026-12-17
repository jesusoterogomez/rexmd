import RexmdLayout
import RexmdScroll
import RexmdViewer
import Testing

@Suite struct ChromeSlotTests {
  /// A slot and the ids it is given, with `show`'s result as [upload, delete], 0 for none.
  private struct Harness<Spec: Equatable> {
    var slot = ChromeSlot<Spec>()
    var next: UInt32

    mutating func show(_ spec: Spec?) -> [UInt32] {
      var next = self.next
      let result = slot.show(spec) {
        next += 1
        return next
      }
      self.next = next
      return [result.upload ?? 0, result.delete ?? 0]
    }
  }

  @Test func uploadsOnlyWhenWhatItShowsChanges() {
    var h = Harness<BarSpec>(next: 10)
    let bar = BarSpec(widthPx: 1200, heightPx: 30, path: "~/a.md", mode: .preview, theme: .fallbackDark, scale: 2)
    var raw = bar
    raw.mode = .raw
    var light = raw
    light.theme = .fallbackLight
    var wider = light
    wider.widthPx = 1300
    let results = [h.show(bar), h.show(bar), h.show(raw), h.show(light), h.show(wider), h.show(nil)]
    // A change gets a new id and deletes the old image; no change does nothing.
    #expect(results == [[11, 0], [0, 0], [12, 11], [13, 12], [14, 13], [0, 14]])
    #expect(h.slot.imageID == nil)
  }

  @Test func aLostImageIsUploadedAgain() {
    var h = Harness<ProgressSpec>(next: 0)
    let strip = ProgressSpec(widthPx: 1200, heightPx: 4, theme: .fallbackDark)
    _ = h.show(strip)
    let other = h.slot.forget(imageID: 99), own = h.slot.forget(imageID: 1)
    #expect(!other && own)
    let again = h.show(strip)
    #expect(again == [2, 0])
  }

  @Test func noThumbWithoutLengthOrOpacity() {
    #expect(ThumbSpec(lengthPx: 0, opacityStep: 3, theme: .fallbackDark, scale: 2) == nil)
    #expect(ThumbSpec(lengthPx: 100, opacityStep: 0, theme: .fallbackDark, scale: 2) == nil)
    let solid = ThumbSpec(lengthPx: 100, opacityStep: 3, theme: .fallbackDark, scale: 2)
    let fading = ThumbSpec(lengthPx: 100, opacityStep: 2, theme: .fallbackDark, scale: 2)
    #expect(solid != nil && solid != fading)
  }
}
