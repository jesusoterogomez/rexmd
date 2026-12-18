import Foundation
import RexmdSetup
import Testing

@Suite struct HandlerSupportTests {
  /// Runs `script` under /bin/sh through `TimedProcess` and waits for its result.
  private func run(_ script: String, timeout: Double) async -> TimedProcessResult {
    await withCheckedContinuation { done in
      TimedProcess.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: timeout) {
        done.resume(returning: $0)
      }
    }
  }

  @Test(.timeLimit(.minutes(1))) func aProcessThatHangsIsStoppedAtTheTimeLimit() async {
    let start = Date()
    let result = await run("echo started >&2; exec sleep 30", timeout: 0.3)
    #expect(result == .timedOut(standardError: "started"))
    #expect(Date().timeIntervalSince(start) < 5)
  }

  @Test(.timeLimit(.minutes(1))) func moreStandardErrorThanAPipeHoldsDoesNotBlock() async {
    // 200 KB, three times a pipe buffer, then a failing exit.
    let result = await run("head -c 200000 /dev/zero | tr '\\0' x >&2; exit 3", timeout: 20)
    guard case .finished(let status, let byExit, let errors) = result else {
      Issue.record("expected the process to finish, got \(result)")
      return
    }
    #expect(status == 3 && byExit && errors.count == 200_000)
  }

  @Test(.timeLimit(.minutes(1))) func aMissingProgramIsNotStarted() async {
    let result = await withCheckedContinuation { done in
      TimedProcess.run(executable: URL(fileURLWithPath: "/nonexistent/rexmd"), arguments: [], timeout: 5) {
        done.resume(returning: $0)
      }
    }
    guard case .notStarted = result else {
      Issue.record("expected notStarted, got \(result)")
      return
    }
  }

  @Test func theLogIsMovedAsideNotEmptiedWhenFull() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-log-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = directory.appendingPathComponent("viewer.log")
    appendLogLine("viewer line", to: log, maximumBytes: 25)
    appendLogLine("second viewer line", to: log, maximumBytes: 25)
    // 31 bytes, over 25 now: the next line moves the log to viewer.log.1, keeping the viewer's lines.
    appendLogLine("handler line", to: log, maximumBytes: 25)
    #expect(try String(contentsOf: log, encoding: .utf8) == "handler line\n")
    #expect(
      try String(contentsOf: directory.appendingPathComponent("viewer.log.1"), encoding: .utf8)
        == "viewer line\nsecond viewer line\n")
  }

  @Test func theHandlerAppHasRexmdsVersion() throws {
    let plist = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Support/Info.plist")
    let info = try #require(
      try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
    #expect(info["CFBundleShortVersionString"] as? String == RexmdVersion.current)
    #expect(RexmdVersion.current.split(separator: ".").count == 3)
  }

  @Test func aProcessRunsInTheFolderGiven() async {
    let result = await withCheckedContinuation { done in
      TimedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "pwd >&2"],
        directory: URL(fileURLWithPath: "/", isDirectory: true), timeout: 10
      ) { done.resume(returning: $0) }
    }
    #expect(result == .finished(status: 0, byExit: true, standardError: "/"))
  }

  /// What is logged comes from documents (link destinations, file names): a line break or a bidi override in it cannot
  /// forge a second line or hide text. The log is the user's alone.
  @Test func aLogLineStaysOneLineAndTheLogIsPrivate() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-log-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = directory.appendingPathComponent("viewer.log")
    appendLogLine("link to x\n2026-01-01T00:00:00Z [1] forged\r\u{202E}txt.exe\u{0007}\ttab café", to: log)
    #expect(
      try String(contentsOf: log, encoding: .utf8)
        == "link to x\\n2026-01-01T00:00:00Z [1] forged\\r\\u{202E}txt.exe\\u{07}\\ttab café\n")
    let permissions = try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    // A log written before, readable by others, is made private at the next line.
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: log.path)
    appendLogLine("next", to: log)
    #expect(try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int == 0o600)
  }

  @Test func theHandlerAppDeclaresTheMarkdownType() throws {
    let plist = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Support/Info.plist")
    let info = try #require(
      try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
    let imported = try #require(info["UTImportedTypeDeclarations"] as? [[String: Any]])
    let markdown = try #require(imported.first { $0["UTTypeIdentifier"] as? String == HandlerIdentity.markdownContentType })
    let tags = try #require(markdown["UTTypeTagSpecification"] as? [String: Any])
    #expect(tags["public.filename-extension"] as? [String] == ["md", "markdown"])
    #expect((markdown["UTTypeConformsTo"] as? [String])?.contains("public.plain-text") == true)
  }
}
