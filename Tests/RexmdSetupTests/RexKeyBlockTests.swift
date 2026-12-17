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

  /// Back and forward go to rexmd panes; elsewhere they are Rex's own pane focus keys again.
  @Test func cmdBracketsGoToRexmdPanesAndFocusPanesElsewhere() {
    let block = RexKeyBlock.block
    #expect(block.contains("rex.bind(\"cmd+[\", \"rexmd_back\")") && block.contains("rex.bind(\"cmd+]\", \"rexmd_forward\")"))
    // Cmd-[ and Cmd-] in the kitty keyboard protocol: key codes 91 and 93 with the super modifier (8, sent as 9).
    #expect(block.contains("\"\\27[91;9u\", \"pane.focus_previous\")"))
    #expect(block.contains("\"\\27[93;9u\", \"pane.focus_next\")"))
    #expect(block.contains("if fallback ~= nil then rex.client.queue(fallback) end"))
  }

  /// Cmd-F goes to rexmd panes as the kitty sequence for Cmd-F (102 with the super modifier); elsewhere it runs
  /// md-viewer's find action when that exists, which covers md-viewer's panes and falls back to Rex's Find itself, and
  /// Rex's Find when it does not. The block never defines or edits md-viewer's action.
  @Test func cmdFGoesToRexmdPanesAndFallsBackToMdViewerThenRex() {
    let block = RexKeyBlock.block
    #expect(block.contains("name = \"rexmd_find\""))
    #expect(block.contains("rex.bind(\"cmd+f\", \"rexmd_find\")"))
    #expect(block.contains("data = \"\\27[102;9u\""))
    // The order of the fallbacks: rexmd's pane, then md-viewer's action, then Rex's own Find.
    let ranges = [
      "if rexmd_pane(ctx.block_id) then", "pcall(rex.invoke, \"md_viewer_find\")", "rex.client.queue(\"client.find.open\")",
    ].compactMap { part in block.range(of: part, range: block.range(of: "name = \"rexmd_find\"")!.upperBound..<block.endIndex) }
    #expect(ranges.count == 3 && ranges[0].lowerBound < ranges[1].lowerBound && ranges[1].lowerBound < ranges[2].lowerBound)
    // md-viewer's action is only called by name: nothing here defines it or binds it.
    #expect(!block.contains("name = \"md_viewer_find\"") && !block.contains("rex.bind(\"cmd+f\", \"md_viewer_find\")"))
  }

  /// With md-viewer's block in the file the rexmd block is added after it, and uninstall leaves md-viewer's as it was.
  @Test func mdViewersBlockIsLeftAlone() throws {
    let mdViewer = "-- >>> md-viewer: Cmd-F binding (managed by md-viewer setup; edits are replaced) >>>\n"
      + "rex.bind(\"cmd+f\", \"md_viewer_find\")\n-- <<< md-viewer <<<\n"
    let file = try temporaryConfig(mdViewer)
    try RexKeyBlock.install(in: file)
    let installed = try String(contentsOf: file, encoding: .utf8)
    #expect(installed.hasPrefix(mdViewer))
    #expect(installed.range(of: "rex.bind(\"cmd+f\", \"rexmd_find\")")!.lowerBound > installed.range(of: "md_viewer_find")!.lowerBound)
    try RexKeyBlock.uninstall(from: file)
    #expect(try String(contentsOf: file, encoding: .utf8) == mdViewer)
  }

  /// Doctor wants Cmd-A and Cmd-F both bound to rexmd's actions in the running Rex's keymap.
  @Test func theKeymapCheckNeedsBothKeys() {
    let both = "KEY    ACTION            ARGS  SOURCE\ncmd+a  rexmd_select_all  -     init.lua:40\ncmd+f  rexmd_find  -  init.lua:41\n"
    #expect(RexKeyBlock.keymapMissingBindings(both).isEmpty)
    #expect(RexKeyBlock.keymapMissingBindings("cmd+a  rexmd_select_all\ncmd+f  md_viewer_find\n") == ["cmd+f"])
    #expect(RexKeyBlock.keymapMissingBindings("cmd+f  rexmd_find\n") == ["cmd+a"])
    #expect(RexKeyBlock.keymapMissingBindings("") == ["cmd+a", "cmd+f"])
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
