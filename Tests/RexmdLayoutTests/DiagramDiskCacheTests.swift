import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// A new, empty directory for one test's cache.
private func cacheDirectory() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-diagram-cache-tests")
    .appendingPathComponent(UUID().uuidString)
}

private func picture(width: Int, height: Int) -> CGImage {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(RGB(r: 250, g: 20, b: 140).cgColor)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  // Noise, so the PNG is about as large as the bitmap and the trim test can count on sizes.
  var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
  for y in 0..<height {
    for x in stride(from: 0, to: width, by: 1) {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      context.setFillColor(
        CGColor(srgbRed: CGFloat(seed >> 56) / 255, green: CGFloat((seed >> 48) & 0xFF) / 255, blue: 0.5, alpha: 1))
      context.fill(CGRect(x: x, y: y, width: 1, height: 1))
    }
  }
  return context.makeImage()!
}

private func key(_ source: String, theme: Theme = .fallbackDark, scale: CGFloat = 2) -> DiagramKey {
  DiagramKey(source: source, colors: DiagramColors(theme), scale: scale)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiagramDiskCacheTests {
  // MARK: The key

  @Test func theFileNameDependsOnEverythingThatChangesTheDrawing() {
    let base = DiagramDiskCache.fileName(for: key("graph TD\n  A-->B"), salt: "lib 1")
    #expect(base == DiagramDiskCache.fileName(for: key("graph TD\n  A-->B"), salt: "lib 1"))
    #expect(base.hasSuffix(".diagram"))
    let others = [
      DiagramDiskCache.fileName(for: key("graph TD\n  A-->C"), salt: "lib 1"),
      DiagramDiskCache.fileName(for: key("graph TD\n  A-->B", theme: .fallbackLight), salt: "lib 1"),
      DiagramDiskCache.fileName(for: key("graph TD\n  A-->B", scale: 2.5), salt: "lib 1"),
      // Another Mermaid library.
      DiagramDiskCache.fileName(for: key("graph TD\n  A-->B"), salt: "lib 2"),
    ]
    #expect(Set(others + [base]).count == 5)
    // The source's own part of the name is the same in every theme and scale, so a source can be looked for alone.
    let prefix = DiagramDiskCache.sourcePrefix(for: "graph TD\n  A-->B", salt: "lib 1")
    #expect(base.hasPrefix(prefix) && others[1].hasPrefix(prefix) && others[2].hasPrefix(prefix))
    #expect(!others[0].hasPrefix(prefix) && !others[3].hasPrefix(prefix))
  }

  @Test func theLibrarysStampChangesWithItsFile() throws {
    let directory = cacheDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("mermaid.min.js")
    try Data("one".utf8).write(to: file)
    let first = try #require(MermaidLibrary.stamp(of: file))
    try Data("three".utf8).write(to: file)
    #expect(MermaidLibrary.stamp(of: file) != first)
    #expect(MermaidLibrary.stamp(of: directory.appendingPathComponent("missing.js")) == nil)
  }

  // MARK: Hits and misses

  @Test func aStoredPictureComesBackWithItsNaturalSize() throws {
    let cache = DiagramDiskCache(directory: cacheDirectory(), salt: { "lib" })
    #expect(cache.loadNow(key("graph TD")) == nil)
    cache.storeNow(.image(picture(width: 40, height: 20), size: CGSize(width: 20, height: 10.5)), for: key("graph TD"))
    guard case .image(let image, let size)? = cache.loadNow(key("graph TD")) else {
      Issue.record("not kept")
      return
    }
    #expect(image.width == 40 && image.height == 20 && size == CGSize(width: 20, height: 10.5))
    // Another theme, scale or source misses.
    #expect(cache.loadNow(key("graph TD", theme: .fallbackLight)) == nil)
    #expect(cache.loadNow(key("graph TD", scale: 3)) == nil)
    #expect(cache.loadNow(key("graph LR")) == nil)
    // So does another library.
    #expect(DiagramDiskCache(directory: cache.directory, salt: { "other" }).loadNow(key("graph TD")) == nil)
  }

  @Test func anErrorIsKeptButNotAMissingLibrary() {
    let cache = DiagramDiskCache(directory: cacheDirectory(), salt: { "lib" })
    cache.storeNow(.failed("Parse error on line 2:\n...A-->"), for: key("graph TD\n  A-->"))
    guard case .failed(let message)? = cache.loadNow(key("graph TD\n  A-->")) else {
      Issue.record("not kept")
      return
    }
    #expect(message == "Parse error on line 2:\n...A-->")
    cache.storeNow(.unavailable, for: key("graph LR"))
    #expect(cache.loadNow(key("graph LR")) == nil)
  }

  @Test func withoutTheLibraryNothingIsReadOrWritten() throws {
    let cache = DiagramDiskCache(directory: cacheDirectory(), salt: { nil })
    cache.storeNow(.image(picture(width: 4, height: 4), size: CGSize(width: 2, height: 2)), for: key("graph TD"))
    #expect(cache.loadNow(key("graph TD")) == nil)
    #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
  }

  @Test func aDamagedFileIsAMiss() throws {
    let cache = DiagramDiskCache(directory: cacheDirectory(), salt: { "lib" })
    cache.storeNow(.image(picture(width: 4, height: 4), size: CGSize(width: 2, height: 2)), for: key("graph TD"))
    let file = cache.directory.appendingPathComponent(DiagramDiskCache.fileName(for: key("graph TD"), salt: "lib"))
    try Data("RXMD".utf8).write(to: file)
    #expect(cache.loadNow(key("graph TD")) == nil)
  }

  @Test func sourcesAreKnownOnlyWhenEveryOneHasAnEntryInSomeThemeOrScale() async {
    let cache = DiagramDiskCache(directory: cacheDirectory(), salt: { "lib" })
    cache.storeNow(.image(picture(width: 4, height: 4), size: CGSize(width: 2, height: 2)), for: key("graph TD", scale: 3))
    func knows(_ sources: [String]) async -> Bool {
      var known = false
      await OnceWaiter.wait { resume in
        cache.knowsAll(sources: sources) { answer in
          known = answer
          resume()
        }
      }
      return known
    }
    #expect(await knows(["graph TD"]))
    #expect(await !knows(["graph TD", "graph LR"]))
    #expect(await !knows(["graph LR"]))
  }

  // MARK: Trimming

  @Test func theLeastRecentlyUsedFilesGoOnceTheCachePassesItsLimit() throws {
    // Each picture is about 27 kB as a PNG of noise; four fit in 120 kB, five do not.
    let cache = DiagramDiskCache(directory: cacheDirectory(), byteLimit: 120_000, salt: { "lib" })
    let image = picture(width: 100, height: 100)
    for (index, name) in ["a", "b", "c", "d"].enumerated() {
      cache.storeNow(.image(image, size: CGSize(width: 50, height: 50)), for: key("graph \(name)"))
      // Older and older use dates, without waiting: "a" is the oldest.
      try cache.setLastUse(Date(timeIntervalSinceNow: Double(index - 10) * 60), for: key("graph \(name)"))
    }
    #expect(cache.totalBytes() > 96_000 && cache.totalBytes() <= 120_000)
    // Reading "a" makes it the most recently used.
    #expect(cache.loadNow(key("graph a")) != nil)
    cache.storeNow(.image(image, size: CGSize(width: 50, height: 50)), for: key("graph e"))
    // Trimmed to three quarters of the limit, the oldest first: "b", then "c".
    #expect(cache.totalBytes() <= 120_000 * 3 / 4)
    #expect(cache.loadNow(key("graph b")) == nil && cache.loadNow(key("graph c")) == nil)
    #expect(cache.loadNow(key("graph a")) != nil && cache.loadNow(key("graph e")) != nil)
  }

  // MARK: The store

  @Test func aDiagramOnDiskIsShownWithoutARenderer() async {
    let directory = cacheDirectory()
    let renderer = DiskTestRenderer()
    var made = 0
    let first = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) {
      made += 1
      return renderer
    }
    await OnceWaiter.wait { resume in first.request(key("graph TD"), owner: nil) { resume() } }
    #expect(made == 1 && renderer.renders == 1)
    // Written off the main thread; a new process (a new store) reads it back.
    first.disk?.waitUntilIdle()
    let second = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) {
      made += 1
      return renderer
    }
    #expect(second.result(for: key("graph TD")) == nil)
    second.request(key("graph TD"), owner: nil) {}
    #expect(second.isReading(key("graph TD")))
    await OnceWaiter.wait { resume in second.request(key("graph TD"), owner: nil) { resume() } }
    guard case .image(_, let size)? = second.result(for: key("graph TD")) else {
      Issue.record("not read back")
      return
    }
    #expect(size == CGSize(width: 30, height: 20) && made == 1 && renderer.renders == 1 && !second.hasRenderer)
    #expect(second.naturalSize(of: "graph TD") == CGSize(width: 30, height: 20))
  }

  @Test func aPageKnowsWhetherADiagramInItsFirstScreenIsBeingReadFromDisk() async {
    let directory = cacheDirectory()
    let first = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) { DiskTestRenderer() }
    let markdown = "# Title\n\n" + String(repeating: "Some text.\n\n", count: 40) + "```mermaid\ngraph TD\n```\n"
    func page(_ store: DiagramStore) -> Page {
      Page(
        preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
        metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore(),
        diagrams: store)
    }
    let drawing = page(first)
    await OnceWaiter.wait { resume in drawing.onDiagramsReady = { resume() } }
    #expect(!drawing.isReadingDiagram(aboveY: 100_000))
    first.disk?.waitUntilIdle()
    let reading = page(DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) { DiskTestRenderer() })
    #expect(reading.isReadingDiagram(aboveY: 100_000))
    // Below the first screen it does not count.
    #expect(!reading.isReadingDiagram(aboveY: 200))
    await OnceWaiter.wait { resume in reading.onDiagramsReady = { resume() } }
    #expect(!reading.isReadingDiagram(aboveY: 100_000))
  }

  @Test func onlyAnErrorFromAWorkingRendererIsWrittenToDisk() async {
    let directory = cacheDirectory()
    let renderer = DiskTestRenderer()
    let store = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) { renderer }
    await OnceWaiter.wait { resume in store.request(key("fail here"), owner: nil) { resume() } }
    // A time-out spends the renderer: it may pass another time.
    renderer.spendsOnFailure = true
    await OnceWaiter.wait { resume in store.request(key("fail again"), owner: nil) { resume() } }
    store.disk?.waitUntilIdle()
    let disk = DiagramDiskCache(directory: directory, salt: { "lib" })
    #expect(disk.loadNow(key("fail here")) != nil && disk.loadNow(key("fail again")) == nil)
  }

  @Test func theViewersPicturesAreNotWrittenToDisk() async {
    let directory = cacheDirectory()
    let store = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) { DiskTestRenderer() }
    let owner = HighlightOwner()
    await OnceWaiter.wait { resume in
      store.requestPicture(source: "graph TD", theme: .fallbackDark, scale: 6, owner: owner) { resume() }
    }
    store.disk?.waitUntilIdle()
    #expect(DiagramDiskCache(directory: directory, salt: { "lib" }).loadNow(key("graph TD", scale: 6)) == nil)
  }

  @Test func aHeldStoreMakesNoRendererUntilLetGoButStillReadsFromDisk() async {
    let directory = cacheDirectory()
    var made = 0
    let first = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) { DiskTestRenderer() }
    await OnceWaiter.wait { resume in first.request(key("graph TD"), owner: nil) { resume() } }
    first.disk?.waitUntilIdle()
    let store = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) {
      made += 1
      return DiskTestRenderer()
    }
    store.holdsRenderer = true
    // On disk: read while held.
    await OnceWaiter.wait { resume in store.request(key("graph TD"), owner: nil) { resume() } }
    #expect(store.result(for: key("graph TD")) != nil && made == 0)
    // Not on disk: neither prepared nor drawn while held.
    var drawn = false
    store.request(key("graph LR"), owner: nil) { drawn = true }
    await OnceWaiter.wait { resume in store.prepare(sources: ["graph LR"]) { resume() } }
    store.disk?.waitUntilIdle()
    await OnceWaiter.wait { resume in DispatchQueue.main.async { resume() } }
    #expect(made == 0 && !drawn && !store.hasRenderer)
    // Let go: one renderer, which draws what waited.
    await OnceWaiter.wait { resume in
      store.request(key("graph LR"), owner: nil) { resume() }
      store.holdsRenderer = false
    }
    #expect(made == 1 && drawn)
  }

  @Test func aDocumentWhoseDiagramsAreNotOnDiskStartsTheRendererAtOnce() async {
    let directory = cacheDirectory()
    var made = 0
    let store = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) {
      made += 1
      return DiskTestRenderer()
    }
    await OnceWaiter.wait { resume in store.prepare(sources: ["graph TD"]) { resume() } }
    #expect(made == 1 && store.hasRenderer)
    // Drawn, then on disk: a new process's store does not start one for it.
    await OnceWaiter.wait { resume in store.request(key("graph TD"), owner: nil) { resume() } }
    store.disk?.waitUntilIdle()
    let next = DiagramStore(disk: DiagramDiskCache(directory: directory, salt: { "lib" })) {
      made += 1
      return DiskTestRenderer()
    }
    await OnceWaiter.wait { resume in next.prepare(sources: ["graph TD"]) { resume() } }
    #expect(made == 1 && !next.hasRenderer)
    // Nor does a document without diagrams.
    await OnceWaiter.wait { resume in next.prepare(sources: []) { resume() } }
    #expect(made == 1)
  }
}

/// Draws every diagram as a 60 x 40 pixel picture of 30 x 20 points; fails sources containing "fail", and is spent by a
/// failure when `spendsOnFailure`.
@MainActor private final class DiskTestRenderer: DiagramRendering {
  var isUsable = true
  var renders = 0
  var spendsOnFailure = false

  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void
  ) {
    renders += 1
    let result: DiagramResult
    if source.contains("fail") {
      if spendsOnFailure { isUsable = false }
      result = .failed("the diagram took too long to draw")
    } else {
      result = .image(picture(width: 60, height: 40), size: CGSize(width: 30, height: 20))
    }
    DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
  }
}
