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
