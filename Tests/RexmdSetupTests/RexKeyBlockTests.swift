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

  /// Cmd-[ and Cmd-] are Rex's own pane focus keys: the block leaves them alone. An earlier block that bound them is
  /// out of date and is replaced whole.
  @Test func cmdBracketsAreLeftToRex() throws {
    let block = RexKeyBlock.block
    #expect(!block.contains("cmd+[") && !block.contains("cmd+]") && !block.contains("rexmd_back"))
    #expect(!block.contains("\\27[91;9u") && !block.contains("\\27[93;9u"))
    #expect(block.contains("if fallback ~= nil then rex.client.queue(fallback) end"))
    let earlier = "\(RexKeyBlock.begin)\nrex.bind(\"cmd+[\", \"rexmd_back\")\n\(RexKeyBlock.end)\n"
    #expect(RexKeyBlock.state(of: earlier) == .outdated)
    #expect(RexKeyBlock.installed(in: earlier) == RexKeyBlock.block)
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

  /// The two actions the swipe guard runs through AppleScript: each queues Rex's sidebar swipe setting from inside Rex,
  /// one to `off` and one back to `swipe`, and no key runs them.
  @Test func theSidebarSwipeActionsAreThereWithNoKey() {
    let block = RexKeyBlock.block
    for (name, title, value) in [
      (RexSidebarSwipe.pauseAction, "Pause Sidebar Swipe (rexmd)", "off"),
      (RexSidebarSwipe.restoreAction, "Restore Sidebar Swipe (rexmd)", "swipe"),
    ] {
      #expect(block.contains("rexmd_sidebar_swipe(\"\(name)\", \"\(title)\", \"\(value)\")"))
    }
    #expect(block.contains("rex.client.queue(\"\(RexSidebarSwipe.action)\", { value = value })"))
    // Only the five keys are bound.
    #expect(bindings(in: block).count == 5)
    #expect(!bindings(in: block).contains { $0.hasPrefix("rexmd_sidebar_swipe") })
  }

  /// The actions `rex.bind` lines name in `block`.
  private func bindings(in block: String) -> [String] {
    block.split(separator: "\n").compactMap { line in
      guard line.contains("rex.bind("), let last = line.split(separator: "\"").dropLast().last else { return nil }
      return String(last)
    }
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
    let old = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "rexmd_zoom_in", with: "rexmd_old")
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

  /// The block an earlier setup wrote (a98ba1b), whose begin line named the keys.
  private static let firstBlock = """
    -- >>> rexmd: Cmd-A and Cmd-=/-/0 in rexmd panes (managed by rexmd setup; edits are replaced) >>>
    local function rexmd_pane(block)
      if block == nil then return false end
      local process = rex.block.call("com.superlogical.terminal", "process", { block_id = block })
      return process ~= nil and process.foreground ~= nil and process.foreground.name == "rexmd"
    end

    local function rexmd_key(name, title, sequence, fallback)
      rex.action{
        name = name,
        title = title,
        description = "Sends the key to rexmd in a rexmd pane and runs Rex's own action everywhere else.",
        run = function(ctx, args)
          if rexmd_pane(ctx.block_id) then
            local _, err = rex.block.call(
              "com.superlogical.terminal", "write", { block_id = ctx.block_id, data = sequence })
            if err == nil then return { target = "rexmd" } end
          end
          rex.client.queue(fallback)
          return { target = "rex" }
        end,
      }
    end

    rexmd_key("rexmd_select_all", "Select All (rexmd aware)", "\\27[97;9u", "pane.select_all")
    rexmd_key("rexmd_zoom_in", "Zoom In (rexmd aware)", "\\27[61;9u", "client.font.increase")
    rexmd_key("rexmd_zoom_out", "Zoom Out (rexmd aware)", "\\27[45;9u", "client.font.decrease")
    rexmd_key("rexmd_zoom_reset", "Actual Size (rexmd aware)", "\\27[48;9u", "client.font.reset")
    rex.bind("cmd+a", "rexmd_select_all")
    rex.bind("cmd+=", "rexmd_zoom_in")
    rex.bind("cmd+-", "rexmd_zoom_out")
    rex.bind("cmd+0", "rexmd_zoom_reset")
    -- <<< rexmd <<<

    """

  /// The begin line the block had before this one (45397eb to c2058b6).
  private static let secondBegin =
    "-- >>> rexmd: Cmd-A, Cmd-F, Cmd-=/-/0 and Cmd-[/] in rexmd panes (managed by rexmd setup; edits are replaced) >>>"

  private func blockCount(_ text: String) -> Int { RexKeyBlock.blockRanges(in: text).count }

  /// Setup over the block an earlier version wrote replaces it: one block afterwards, the current one, and doctor
  /// calls the old one out of date. Uninstall removes it, leaving the rest of the file as it was.
  @Test func setupReplacesTheBlockOfAnEarlierVersion() throws {
    let user = "rex.bind(\"cmd+n\", \"new_session_here\")\n"
    let file = try temporaryConfig(user + "\n" + Self.firstBlock + "rex.bind(\"cmd+t\", \"tab_new\")\n")
    #expect(RexKeyBlock.state(of: file) == .outdated && !RexKeyBlock.isInstalled(in: file))
    #expect(try RexKeyBlock.install(in: file))
    let installed = try String(contentsOf: file, encoding: .utf8)
    #expect(blockCount(installed) == 1 && RexKeyBlock.isInstalled(in: file))
    #expect(!installed.contains("Cmd-A and Cmd-=/-/0"))
    #expect(installed.hasPrefix(user) && installed.contains("rex.bind(\"cmd+t\", \"tab_new\")\n"))
    // Installing again changes nothing.
    #expect(try !RexKeyBlock.install(in: file))
    #expect(try String(contentsOf: file, encoding: .utf8) == installed)
    #expect(try RexKeyBlock.uninstall(from: file))
    #expect(try String(contentsOf: file, encoding: .utf8) == user + "\nrex.bind(\"cmd+t\", \"tab_new\")\n")
  }

  /// A file holding two blocks (an old one and the current one, as setup on 45397eb left it) has one after setup and
  /// none after uninstall; doctor calls two blocks out of date even when one is current.
  @Test func twoBlocksBecomeOneAndUninstallRemovesBoth() throws {
    let user = "rex.bind(\"cmd+n\", \"new_session_here\")\n"
    let second = RexKeyBlock.block.replacingOccurrences(of: RexKeyBlock.begin, with: Self.secondBegin)
    for text in [user + "\n" + Self.firstBlock + "\n" + RexKeyBlock.block, user + "\n" + Self.firstBlock + "\n" + second] {
      let file = try temporaryConfig(text)
      #expect(RexKeyBlock.state(of: file) == .outdated)
      #expect(try RexKeyBlock.install(in: file))
      let installed = try String(contentsOf: file, encoding: .utf8)
      #expect(blockCount(installed) == 1 && RexKeyBlock.isInstalled(in: file))
      #expect(installed == user + "\n" + RexKeyBlock.block)
      // Uninstall from the file with both blocks removes both.
      try text.write(to: file, atomically: true, encoding: .utf8)
      #expect(try RexKeyBlock.uninstall(from: file))
      #expect(try String(contentsOf: file, encoding: .utf8) == user)
    }
  }

  @Test func theBlocksStateIsMissingCurrentOrOutdated() {
    #expect(RexKeyBlock.state(of: "rex.bind(\"cmd+n\", \"new_session_here\")\n") == .missing)
    #expect(RexKeyBlock.state(of: "x\n\n" + RexKeyBlock.block) == .current)
    #expect(RexKeyBlock.state(of: RexKeyBlock.block + "\n" + RexKeyBlock.block) == .outdated)
    // md-viewer's block is not rexmd's.
    let mdViewer = "-- >>> md-viewer: Cmd-F binding (managed by md-viewer setup; edits are replaced) >>>\nx\n-- <<< md-viewer <<<\n"
    #expect(RexKeyBlock.state(of: mdViewer) == .missing)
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
