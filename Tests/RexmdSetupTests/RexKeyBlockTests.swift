import Foundation
@testable import RexmdSetup
import Testing

@Suite struct RexKeyBlockTests {
  /// A temporary init.lua, never the real one.
  private func temporaryConfig(_ contents: String?) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-keyblock-\(UUID().uuidString)")
    let file = directory.appendingPathComponent("rex/init.lua")
    if let contents {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try contents.write(to: file, atomically: true, encoding: .utf8)
    }
    return file
  }

  @Test func setupAddsTheBlockOnceAndUninstallLeavesTheRestAsItWas() throws {
    let original = "rex.bind(\"cmd+n\", \"new_session_here\")\n"
    let file = try temporaryConfig(original)
    #expect(try RexKeyBlock.install(in: file))
    let installed = try String(contentsOf: file, encoding: .utf8)
    #expect(installed.hasPrefix(original))
    #expect(installed.contains("rex.bind(\"cmd+a\", \"rexmd_select_all\")"))
    #expect(installed.contains("\"pane.select_all\"") && installed.contains("\"client.font.increase\""))
    // A second setup changes nothing.
    #expect(try !RexKeyBlock.install(in: file))
    #expect(try String(contentsOf: file, encoding: .utf8) == installed)
    #expect(try RexKeyBlock.uninstall(from: file))
    #expect(try String(contentsOf: file, encoding: .utf8) == original)
    #expect(try !RexKeyBlock.uninstall(from: file))
  }

  /// Back and forward come with no action of Rex's to fall back to: outside a rexmd pane those two keys do nothing.
  @Test func cmdBracketsGoToRexmdPanesAndDoNothingElsewhere() {
    let block = RexKeyBlock.block
    #expect(block.contains("rex.bind(\"cmd+[\", \"rexmd_back\")") && block.contains("rex.bind(\"cmd+]\", \"rexmd_forward\")"))
    // Cmd-[ and Cmd-] in the kitty keyboard protocol: key codes 91 and 93 with the super modifier (8, sent as 9).
    #expect(block.contains("\"\\27[91;9u\", nil)") && block.contains("\"\\27[93;9u\", nil)"))
    #expect(block.contains("if fallback ~= nil then rex.client.queue(fallback) end"))
  }

  /// A block from before a key was added is out of date: doctor says so, and setup writes the current one.
  @Test func anOlderBlockIsNotTheInstalledOne() throws {
    let file = try temporaryConfig("rex.bind(\"cmd+n\", \"new_session_here\")\n")
    #expect(!RexKeyBlock.isInstalled(in: file))
    try RexKeyBlock.install(in: file)
    #expect(RexKeyBlock.isInstalled(in: file))
    let old = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "rexmd_back", with: "rexmd_old")
    try old.write(to: file, atomically: true, encoding: .utf8)
    #expect(!RexKeyBlock.isInstalled(in: file))
    #expect(try RexKeyBlock.install(in: file))
    #expect(RexKeyBlock.isInstalled(in: file))
  }

  @Test func anEditedBlockIsReplacedInPlace() {
    let text = "a\n\(RexKeyBlock.begin)\nold edits\n\(RexKeyBlock.end)\nb\n"
    let installed = RexKeyBlock.installed(in: text)
    #expect(installed.hasPrefix("a\n") && installed.contains("b\n"))
    #expect(!installed.contains("old edits"))
    #expect(installed.components(separatedBy: RexKeyBlock.begin).count == 2)
    // A lone marker is left alone rather than cutting the file.
    let broken = "x\n\(RexKeyBlock.begin)\ny\n"
    #expect(RexKeyBlock.removed(from: broken) == broken)
  }

  @Test func aMissingConfigIsCreated() throws {
    let file = try temporaryConfig(nil)
    #expect(try RexKeyBlock.install(in: file))
    #expect(try String(contentsOf: file, encoding: .utf8) == RexKeyBlock.block)
  }

  @Test func theConfigFileFollowsRexsRules() {
    let home = URL(fileURLWithPath: "/Users/someone")
    #expect(RexKeyBlock.configFile(home: home, environment: [:]).path == "/Users/someone/.config/rex/init.lua")
    #expect(RexKeyBlock.configFile(home: home, environment: ["XDG_CONFIG_HOME": "/x"]).path == "/x/rex/init.lua")
    #expect(RexKeyBlock.configFile(home: home, environment: ["REX_CONFIG": "/y/c.lua"]).path == "/y/c.lua")
  }
}
