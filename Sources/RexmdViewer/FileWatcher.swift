import Darwin
import Foundation

/// Tells the viewer when its file changed on disk.
///
/// Watches the file's descriptor for writes, growth, deletion and renaming, and the parent directory for entries
/// changing, so a file replaced (an editor writing a new file and renaming it over the old one) or deleted and made
/// again is opened again and followed. All of its state lives on a private serial queue.
public final class FileWatcher: @unchecked Sendable {
  /// Changes this close together are reported once.
  public static let coalescing = DispatchTimeInterval.milliseconds(30)

  private let path: String
  private let directoryPath: String
  private let onChange: @MainActor () -> Void
  private let queue = DispatchQueue(label: "rexmd.file-watcher")

  // Used on `queue` only.
  private var fileSource: (any DispatchSourceFileSystemObject)?
  private var directorySource: (any DispatchSourceFileSystemObject)?
  /// The device and inode of the file being watched; nil while there is none.
  private var watched: FileIdentity?
  private var isReportScheduled = false
  private var isStopped = false

  /// Calls `onChange` on the main queue after the file at `url` is written, replaced or recreated. Coalesces bursts within 30 ms.
  public init(url: URL, onChange: @escaping @MainActor () -> Void) {
    path = url.standardizedFileURL.path
    directoryPath = url.standardizedFileURL.deletingLastPathComponent().path
    self.onChange = onChange
    queue.sync {
      watchDirectory()
      watchFile()
    }
  }

  /// Stops watching. A report already handed to the main queue still arrives.
  public func stop() {
    queue.sync {
      isStopped = true
      fileSource?.cancel()
      fileSource = nil
      directorySource?.cancel()
      directorySource = nil
    }
  }

  deinit {
    fileSource?.cancel()
    directorySource?.cancel()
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
      fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: queue)
    source.setEventHandler { [weak self, unowned source] in
      guard let self else { return }
      // Gone from this path: follow whatever is at the path now, if anything.
      if !source.data.isDisjoint(with: [.delete, .rename]) { watchFile() }
      scheduleReport()
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    fileSource = source
  }

  /// Watches the parent directory: a new entry at the file's path is a replaced or recreated file.
  private func watchDirectory() {
    let fd = open(directoryPath, O_EVTONLY)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
    source.setEventHandler { [weak self] in
      guard let self else { return }
      var info = stat()
      let current = stat(path, &info) == 0 ? FileIdentity(info) : nil
      guard current != watched else { return }
      watchFile()
      scheduleReport()
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    directorySource = source
  }

  /// Calls `onChange` on the main queue `coalescing` from now, once however many changes come before then.
  private func scheduleReport() {
    guard !isReportScheduled, !isStopped else { return }
    isReportScheduled = true
    queue.asyncAfter(deadline: .now() + Self.coalescing) { [weak self] in
      guard let self else { return }
      isReportScheduled = false
      guard !isStopped else { return }
      let onChange = onChange
      DispatchQueue.main.async { MainActor.assumeIsolated { onChange() } }
    }
  }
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
