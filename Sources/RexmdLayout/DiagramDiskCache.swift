import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Drawn Mermaid diagrams kept on disk, so a document opened again shows its diagrams at once, with no web view.
///
/// One file per diagram in `directory` (`~/Library/Caches/rexmd/diagrams`), named by a hash of everything that changes
/// the drawing: the source, the theme colours and the configuration made of them, the scale, the drawing script and
/// its limits, and the Mermaid library itself (its size and modification time, `salt`). A file holds the PNG and the
/// diagram's natural size, or Mermaid's error message for a source it cannot read.
///
/// Every read and write runs on a queue of its own, never the caller's; results come back on the main queue. A read
/// marks the file used; a write that takes the files past `byteLimit` deletes the least recently used ones until they
/// fill three quarters of it. Several viewers may share the directory: files are written whole, under a temporary name
/// first, and a file that cannot be read is a miss.
final class DiagramDiskCache: @unchecked Sendable {
  /// The cache's place: `~/Library/Caches/rexmd/diagrams`.
  static var defaultDirectory: URL {
    let caches =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
    return caches.appendingPathComponent("rexmd/diagrams", isDirectory: true)
  }

  /// The most the files may take, in bytes.
  static let defaultByteLimit = 32 * 1024 * 1024
  /// The first bytes of every file, with the format's version.
  private static let magic = Data("RXMDDIA1".utf8)
  private static let fileExtension = "diagram"

  let directory: URL
  let byteLimit: Int
  private let queue = DispatchQueue(label: "rexmd.diagram-cache", qos: .userInitiated)
  /// What names the library, read on the queue the first time it is needed; nil when it is not installed, and then
  /// nothing is read or written.
  private let makeSalt: @Sendable () -> String?
  /// `makeSalt`'s answer once asked: only touched on `queue`.
  private var salt: String??

  init(directory: URL = defaultDirectory, byteLimit: Int = defaultByteLimit, salt: @escaping @Sendable () -> String?) {
    self.directory = directory
    self.byteLimit = byteLimit
    makeSalt = salt
  }

  // MARK: Names

  /// The file for `key`: the source's own hash (`sourcePrefix`), then the hash of the whole key.
  static func fileName(for key: DiagramKey, salt: String) -> String {
    var description = "\(salt)\n\(key.scale)\n\(WebDiagramRenderer.drawingDescription(key.colors))\n"
    description += key.source
    return sourcePrefix(for: key.source, salt: salt) + hex(SHA256.hash(data: Data(description.utf8)), bytes: 16) + "."
      + fileExtension
  }

  /// The start of the name of every file drawn from `source` with this library, in any theme or scale.
  static func sourcePrefix(for source: String, salt: String) -> String {
    hex(SHA256.hash(data: Data((salt + "\n" + source).utf8)), bytes: 8) + "-"
  }

  private static func hex(_ digest: SHA256.Digest, bytes: Int) -> String {
    digest.prefix(bytes).map { String(format: "%02x", $0) }.joined()
  }

  // MARK: Reading and writing

  /// Reads `key`'s result on the cache's queue and hands it to `completion` on the main queue; nil when it is not kept.
  func load(_ key: DiagramKey, completion: @escaping @MainActor (DiagramResult?) -> Void) {
    queue.async { [self] in
      let result = read(key)
      DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
    }
  }

  /// Writes `result` for `key` on the cache's queue, then trims the cache. A missing library is not written.
  func store(_ result: DiagramResult, for key: DiagramKey) {
    queue.async { [self] in write(result, for: key) }
  }

  /// Tells `completion`, on the main queue, whether every one of `sources` has a file, in any theme or scale.
  func knowsAll(sources: [String], completion: @escaping @MainActor (Bool) -> Void) {
    queue.async { [self] in
      var known = false
      if let salt = currentSalt(),
        let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
      {
        known = sources.allSatisfy { source in
          let prefix = Self.sourcePrefix(for: source, salt: salt)
          return names.contains { $0.hasPrefix(prefix) }
        }
      }
      DispatchQueue.main.async { MainActor.assumeIsolated { completion(known) } }
    }
  }

  /// Returns once every read and write asked for so far is done.
  func waitUntilIdle() {
    queue.sync {}
  }

  /// `load`, on the caller's thread: for tests.
  func loadNow(_ key: DiagramKey) -> DiagramResult? {
    queue.sync { read(key) }
  }

  /// `store`, finished before it returns: for tests.
  func storeNow(_ result: DiagramResult, for key: DiagramKey) {
    queue.sync { write(result, for: key) }
  }

  /// The bytes the cache's files take.
  func totalBytes() -> Int {
    queue.sync { entries().reduce(0) { $0 + $1.bytes } }
  }

  /// Sets when `key`'s file was last used: for tests.
  func setLastUse(_ date: Date, for key: DiagramKey) throws {
    try queue.sync {
      guard let url = url(for: key) else { return }
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
  }

  private func currentSalt() -> String? {
    if let salt { return salt }
    let made = makeSalt()
    salt = .some(made)
    return made
  }

  private func url(for key: DiagramKey) -> URL? {
    currentSalt().map { directory.appendingPathComponent(Self.fileName(for: key, salt: $0)) }
  }

  private func read(_ key: DiagramKey) -> DiagramResult? {
    guard let url = url(for: key), let data = try? Data(contentsOf: url), let result = Self.decode(data) else {
      return nil
    }
    // Used now: the trim keeps it longest.
    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    return result
  }

  private func write(_ result: DiagramResult, for key: DiagramKey) {
    guard let url = url(for: key), let data = Self.encode(result) else { return }
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    } catch {
      return
    }
    trim()
  }

  /// Deletes the least recently used files while they take more than `byteLimit`, down to three quarters of it.
  private func trim() {
    var files = entries()
    var total = files.reduce(0) { $0 + $1.bytes }
    guard total > byteLimit else { return }
    files.sort { $0.used < $1.used }
    for file in files {
      guard total > byteLimit * 3 / 4 else { break }
      if (try? FileManager.default.removeItem(at: file.url)) != nil { total -= file.bytes }
    }
  }

  /// The cache's files, with their sizes and when they were last used.
  private func entries() -> [(url: URL, bytes: Int, used: Date)] {
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    guard
      let urls = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
    else { return [] }
    return urls.compactMap { url in
      guard url.pathExtension == Self.fileExtension, let values = try? url.resourceValues(forKeys: Set(keys)) else {
        return nil
      }
      return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
    }
  }

  // MARK: The file format

  /// `magic`, then `1`, the natural width and height as two 64-bit floats and the PNG; or `2` and the error message in
  /// UTF-8. Nil for a missing library, which is never kept.
  static func encode(_ result: DiagramResult) -> Data? {
    var data = magic
    switch result {
    case .image(let image, let size):
      let png = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
        return nil
      }
      CGImageDestinationAddImage(destination, image, nil)
      guard CGImageDestinationFinalize(destination) else { return nil }
      data.append(1)
      for value in [Double(size.width), Double(size.height)] {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
      }
      data.append(png as Data)
    case .failed(let message):
      data.append(2)
      data.append(Data(message.utf8))
    case .unavailable:
      return nil
    }
    return data
  }

  static func decode(_ data: Data) -> DiagramResult? {
    guard data.count > magic.count, data.prefix(magic.count) == magic else { return nil }
    let body = data.dropFirst(magic.count)
    switch body.first {
    case 1:
      let numbers = body.dropFirst()
      guard numbers.count > 16 else { return nil }
      func double(at offset: Int) -> Double {
        var bits: UInt64 = 0
        for (index, byte) in numbers.dropFirst(offset).prefix(8).enumerated() { bits |= UInt64(byte) << (8 * index) }
        return Double(bitPattern: bits)
      }
      let size = CGSize(width: double(at: 0), height: double(at: 8))
      guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
        let source = CGImageSourceCreateWithData(Data(numbers.dropFirst(16)) as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(
          source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
      else { return nil }
      return .image(image, size: size)
    case 2:
      return String(data: Data(body.dropFirst()), encoding: .utf8).map { .failed($0) }
    default:
      return nil
    }
  }
}
