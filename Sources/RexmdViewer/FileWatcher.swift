import Darwin
import Foundation
import RexmdDocument

/// Tells the viewer when its file changed on disk.
///
/// Watches the file's descriptor for writes, growth, truncation (an attribute change), deletion and renaming, and the
/// directory entries that lead to it, so a file replaced (an editor writing a new file and renaming it over the old
/// one) or deleted and made again is opened again and followed. For a path through a symbolic link that is both the
/// link's directory (the link can be pointed elsewhere) and the directory of the file it leads to, found again after
/// every change. All of its state lives on a private serial queue.
///
/// Watched directories are lost when they are removed (`git checkout` of a branch without the folder, `rm -rf docs`
/// and regenerate) and links can be re-pointed anywhere along a chain, neither of which a watched directory reports.
/// So the path is also checked once a second (`recheckSeconds`), as if a watched directory had changed: a stat, and
/// the directories watched again once they exist.
public final class FileWatcher: @unchecked Sendable {
  public static let recheckSeconds = 1.0
  private let path: String
  private let onChange: @MainActor () -> Void
  private let queue = DispatchQueue(label: "rexmd.file-watcher")

  // Used on `queue` only.
  private var recheck: (any DispatchSourceTimer)?
  private var fileSource: (any DispatchSourceFileSystemObject)?
  /// Directory sources by resolved path: the path's own directory, and the directory its links lead to.
  private var directorySources: [String: any DispatchSourceFileSystemObject] = [:]
  /// The device and inode of each watched directory, to tell a directory removed and made again from the one watched.
  private var directoryIdentities: [String: FileIdentity] = [:]
  /// The device and inode of the file being watched; nil while there is none.
  private var watched: FileIdentity?
  private var debounce = ChangeDebounce()
  private var isCheckScheduled = false
  private var isStopped = false

  /// Calls `onChange` on the main queue after the file at `url` is written, replaced or recreated: once a burst of
  /// changes has been quiet for 80 ms, and at least every 500 ms while one goes on (`ChangeDebounce`).
  public init(url: URL, onChange: @escaping @MainActor () -> Void) {
    path = url.standardizedFileURL.path
    self.onChange = onChange
    queue.sync {
      watchDirectories()
      watchFile()
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(
        deadline: .now() + Self.recheckSeconds, repeating: Self.recheckSeconds, leeway: .milliseconds(100))
      timer.setEventHandler { [weak self] in self?.directoryChanged() }
      timer.resume()
      recheck = timer
    }
  }

  /// Stops watching. A report already handed to the main queue still arrives.
  public func stop() {
    queue.sync {
      isStopped = true
      recheck?.cancel()
      recheck = nil
      fileSource?.cancel()
      fileSource = nil
      for source in directorySources.values { source.cancel() }
      directorySources = [:]
      directoryIdentities = [:]
    }
  }

  deinit {
    recheck?.cancel()
    fileSource?.cancel()
    for source in directorySources.values { source.cancel() }
  }

  /// Opens the file at `path`, if there is one, and watches it.
  private func watchFile() {
    fileSource?.cancel()
    fileSource = nil
    watched = nil
    let fd = open(path, O_EVTONLY)
    guard fd >= 0 else { return }
    var info = stat()
    guard fstat(fd, &info) == 0 else {
      close(fd)
      return
    }
    watched = FileIdentity(info)
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: queue)
    source.setEventHandler { [weak self, unowned source] in
      guard let self else { return }
      // Gone from this path: follow whatever is at the path now, if anything.
      if !source.data.isDisjoint(with: [.delete, .rename]) {
        watchDirectories()
        watchFile()
      }
      noteChange()
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    fileSource = source
  }

  /// Watches the path's directory and the directory its symbolic links lead to now; stops watching any other.
  private func watchDirectories() {
    let wanted = Set([Self.resolved((path as NSString).deletingLastPathComponent), Self.targetDirectory(of: path)])
    for (directory, source) in directorySources {
      // No longer wanted, or no longer the directory at that path (removed, or removed and made again).
      var info = stat()
      let current = stat(directory, &info) == 0 ? FileIdentity(info) : nil
      guard !wanted.contains(directory) || current != directoryIdentities[directory] else { continue }
      source.cancel()
      directorySources[directory] = nil
      directoryIdentities[directory] = nil
    }
    for directory in wanted where directorySources[directory] == nil {
      let fd = open(directory, O_EVTONLY)
      guard fd >= 0 else { continue }
      var info = stat()
      guard fstat(fd, &info) == 0 else {
        close(fd)
        continue
      }
      let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
      source.setEventHandler { [weak self] in self?.directoryChanged() }
      source.setCancelHandler { close(fd) }
      source.resume()
      directorySources[directory] = source
      directoryIdentities[directory] = FileIdentity(info)
    }
  }

  /// An entry changed in a watched directory, or the once-a-second check is due: the link may lead elsewhere now, and
  /// a different file (or none) at the path is a replaced, recreated or deleted file.
  private func directoryChanged() {
    guard !isStopped else { return }
    watchDirectories()
    var info = stat()
    let current = stat(path, &info) == 0 ? FileIdentity(info) : nil
    guard current != watched else { return }
    watchFile()
    noteChange()
  }

  /// Records a change and makes sure a check runs when the burst is due to be reported.
  private func noteChange() {
    guard !isStopped else { return }
    debounce.change(at: Self.now())
    scheduleCheck()
  }

  private func scheduleCheck() {
    guard !isCheckScheduled, let due = debounce.reportAt else { return }
    isCheckScheduled = true
    queue.asyncAfter(deadline: .now() + max(0, due - Self.now())) { [weak self] in
      guard let self else { return }
      isCheckScheduled = false
      guard !isStopped else { return }
      if debounce.isDue(at: Self.now()) {
        debounce.reported()
        let onChange = onChange
        DispatchQueue.main.async { MainActor.assumeIsolated { onChange() } }
      } else {
        scheduleCheck()
      }
    }
  }

  private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

  /// `path` with every symbolic link in it resolved, when it exists; otherwise as given.
  private static func resolved(_ path: String) -> String {
    guard let real = realpath(path, nil) else { return path }
    defer { free(real) }
    return String(cString: real)
  }

  /// The directory of the file `path` leads to through symbolic links, found whether or not that file exists now.
  static func targetDirectory(of path: String) -> String {
    var current = path
    // At most 32 links, as the system follows.
    for _ in 0..<32 {
      var info = stat()
      guard lstat(current, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { break }
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
      let count = readlink(current, &buffer, buffer.count - 1)
      guard count > 0 else { break }
      let destination = String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
      current =
        destination.hasPrefix("/") ? destination : ((current as NSString).deletingLastPathComponent as NSString)
        .appendingPathComponent(destination)
    }
    return resolved((current as NSString).deletingLastPathComponent)
  }
}

/// When a burst of file changes is reported: once it has been quiet for `quiet` seconds, but never later than
/// `longest` seconds after its first change, so a writer that pauses part-way is not reported mid-write unless it
/// keeps going, and a slow continuous stream is still followed.
public struct ChangeDebounce: Sendable {
  public static let quiet = 0.08
  public static let longest = 0.5

  private var burstStart: Double?
  private var lastChange = -Double.infinity

  public init() {}

  public mutating func change(at t: Double) {
    if burstStart == nil { burstStart = t }
    lastChange = max(lastChange, t)
  }

  /// When the open burst is due to be reported; nil when there is none.
  public var reportAt: Double? {
    burstStart.map { min(lastChange + Self.quiet, $0 + Self.longest) }
  }

  /// Whether the open burst is due at `t` (a hair early counts, for timer rounding).
  public func isDue(at t: Double) -> Bool {
    reportAt.map { t >= $0 - 0.001 } ?? false
  }

  /// The burst was reported; the next change starts a new one.
  public mutating func reported() {
    burstStart = nil
  }
}

/// The file at `url` as a document; nil when it cannot be read. An empty file is an empty document.
public func readDocument(at url: URL) -> Document? {
  (try? Data(contentsOf: url)).map { parseMarkdown($0) }
}

/// A file's device and inode: what tells a replaced file from the one before it.
private struct FileIdentity: Equatable {
  let device: dev_t
  let inode: ino_t

  init(_ info: stat) {
    device = info.st_dev
    inode = info.st_ino
  }
}
