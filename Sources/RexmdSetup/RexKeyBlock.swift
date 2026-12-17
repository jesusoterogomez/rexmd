import Foundation

/// The block `rexmd setup` keeps in Rex's init.lua so that Cmd-A, Cmd-=, Cmd-- and Cmd-0 reach the viewer in a rexmd
/// pane, and Cmd-[ and Cmd-] (back and forward). Rex keeps the first four for its own Select All and font size, and a
/// program cannot ask for them; in any other pane the block runs Rex's own action, so a block left behind (a viewer
/// that crashed, rexmd deleted) changes nothing there. Back and forward have no Rex action of their own to fall back
/// to, so outside a rexmd pane those two keys do nothing. The block sits between two marker lines and is replaced whole; `rexmd uninstall` removes it.
public enum RexKeyBlock {
  static let begin = "-- >>> rexmd: Cmd-A and Cmd-=/-/0 in rexmd panes (managed by rexmd setup; edits are replaced) >>>"
  static let end = "-- <<< rexmd <<<"

  /// The Lua between the markers: one action per key, writing the key's kitty keyboard sequence into a rexmd pane,
  /// otherwise queueing Rex's own action.
  static let body = #"""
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
          if fallback ~= nil then rex.client.queue(fallback) end
          return { target = "rex" }
        end,
      }
    end

    rexmd_key("rexmd_select_all", "Select All (rexmd aware)", "\27[97;9u", "pane.select_all")
    rexmd_key("rexmd_zoom_in", "Zoom In (rexmd aware)", "\27[61;9u", "client.font.increase")
    rexmd_key("rexmd_zoom_out", "Zoom Out (rexmd aware)", "\27[45;9u", "client.font.decrease")
    rexmd_key("rexmd_zoom_reset", "Actual Size (rexmd aware)", "\27[48;9u", "client.font.reset")
    rexmd_key("rexmd_back", "Back (rexmd aware)", "\27[91;9u", nil)
    rexmd_key("rexmd_forward", "Forward (rexmd aware)", "\27[93;9u", nil)
    rex.bind("cmd+a", "rexmd_select_all")
    rex.bind("cmd+=", "rexmd_zoom_in")
    rex.bind("cmd+-", "rexmd_zoom_out")
    rex.bind("cmd+0", "rexmd_zoom_reset")
    rex.bind("cmd+[", "rexmd_back")
    rex.bind("cmd+]", "rexmd_forward")
    """#

  /// The whole block, markers included, ending with a newline.
  static var block: String { "\(begin)\n\(body)\n\(end)\n" }

  /// Rex's init.lua: `REX_CONFIG`, else `rex/init.lua` under `XDG_CONFIG_HOME`, else `~/.config/rex/init.lua`.
  public static func configFile(home: URL, environment: [String: String]) -> URL {
    if let path = environment["REX_CONFIG"], !path.isEmpty { return URL(fileURLWithPath: path) }
    let base =
      environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent(".config")
    return base.appendingPathComponent("rex/init.lua")
  }

  /// `text` with the block in it: in place of an earlier one, or added at the end.
  static func installed(in text: String) -> String {
    let without = removed(from: text)
    let separator = without.isEmpty || without.hasSuffix("\n\n") ? "" : without.hasSuffix("\n") ? "\n" : "\n\n"
    return without + separator + block
  }

  /// `text` without the block (and the blank line before it, when it was added at the end); unchanged when there is
  /// none or only a marker without its partner.
  static func removed(from text: String) -> String {
    guard let start = text.range(of: begin), let finish = text.range(of: end, range: start.upperBound..<text.endIndex)
    else { return text }
    var after = finish.upperBound
    if after < text.endIndex, text[after] == "\n" { after = text.index(after: after) }
    var before = text[..<start.lowerBound]
    let rest = text[after...]
    if rest.isEmpty, before.hasSuffix("\n\n") { before = before.dropLast() }
    return String(before) + String(rest)
  }

  /// Puts the block in `file`, creating the file (and its folder) when missing. Returns whether the file changed.
  @discardableResult static func install(in file: URL) throws -> Bool {
    let manager = FileManager.default
    let old = manager.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
    let new = installed(in: old)
    guard new != old else { return false }
    try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try new.write(to: file, atomically: true, encoding: .utf8)
    return true
  }

  /// Takes the block out of `file`. Returns whether the file changed.
  @discardableResult static func uninstall(from file: URL) throws -> Bool {
    guard FileManager.default.fileExists(atPath: file.path) else { return false }
    let old = try String(contentsOf: file, encoding: .utf8)
    let new = removed(from: old)
    guard new != old else { return false }
    try new.write(to: file, atomically: true, encoding: .utf8)
    return true
  }
}
