import Foundation

/// The block `rexmd setup` keeps in Rex's init.lua so that Cmd-A, Cmd-F, Cmd-=, Cmd-- and Cmd-0 reach the viewer in a
/// rexmd pane. It also defines two actions, bound to no key, that pause and restore Rex's sidebar swipe
/// (`RexSidebarSwipe.pauseAction` and `restoreAction`); the swipe guard no longer runs them (see `RexSidebarSwipe`),
/// and they stay in Rex's command palette. Rex keeps those keys for its
/// own Select All, Find and font size, and a program cannot ask for them; in
/// any other pane the block runs Rex's own action, so a block left behind (a viewer that crashed, rexmd deleted)
/// changes nothing there. Cmd-F falls back to the `md_viewer_find` action when md-viewer's own
/// block defines it (it opens md-viewer's find in an md-viewer pane and Rex's Find elsewhere), else to Rex's
/// `client.find.open`; this block is written after md-viewer's, so its Cmd-F binding replaces md-viewer's and must keep
/// md-viewer working. The block sits between two marker lines and is replaced whole; `rexmd uninstall` removes it.
///
/// The begin line no longer changes with the keys. Every block whose begin line starts with `beginPrefix` is rexmd's,
/// including those of earlier versions, which named the keys there: setup replaces them all with one current block, and
/// uninstall removes them all. Since revision 1 the begin line carries the block's stamp (`Stamp`, KeyBlockUpdate.swift),
/// so a viewer can tell an earlier block from a later one and refresh it.
public enum RexKeyBlock {
  static let begin = "-- >>> rexmd \(stamp.text) (managed by rexmd setup; edits are replaced) >>>"
  static let end = "-- <<< rexmd <<<"
  /// The start of the begin line of any rexmd block, this version's or an earlier one's.
  static let beginPrefix = "-- >>> rexmd"

  /// The Lua between the markers: one action per key, writing the key's kitty keyboard sequence into a rexmd pane,
  /// otherwise queueing Rex's own action (for Cmd-F, md-viewer's when it has one).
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

    rex.action{
      name = "rexmd_find",
      title = "Find (rexmd aware)",
      description = "Opens rexmd's find in a rexmd pane and the pane's usual find everywhere else.",
      run = function(ctx, args)
        if rexmd_pane(ctx.block_id) then
          local _, err = rex.block.call(
            "com.superlogical.terminal", "write", { block_id = ctx.block_id, data = "\27[102;9u" })
          if err == nil then return { target = "rexmd" } end
        end
        local ok, result, err = pcall(rex.invoke, "md_viewer_find")
        if ok and err == nil and result ~= nil then return result end
        rex.client.queue("client.find.open")
        return { target = "rex" }
      end,
    }

    -- The viewer pauses Rex's sidebar swipe while the pointer is over a diagram or a code block that scrolls sideways,
    -- and restores it after, running these
    -- through AppleScript: from inside Rex the change shows no notice. No key runs them.
    local function rexmd_sidebar_swipe(name, title, value)
      rex.action{
        name = name,
        title = title,
        description = "Used by rexmd while the pointer is over a diagram or wide code, so sideways swipes scroll it.",
        run = function(ctx, args)
          rex.client.queue("client.setting.interface.window.sidebar_swipe", { value = value })
          return {}
        end,
      }
    end

    rexmd_sidebar_swipe("rexmd_sidebar_swipe_off", "Pause Sidebar Swipe (rexmd)", "off")
    rexmd_sidebar_swipe("rexmd_sidebar_swipe_on", "Restore Sidebar Swipe (rexmd)", "swipe")

    rex.bind("cmd+a", "rexmd_select_all")
    rex.bind("cmd+f", "rexmd_find")
    rex.bind("cmd+=", "rexmd_zoom_in")
    rex.bind("cmd+-", "rexmd_zoom_out")
    rex.bind("cmd+0", "rexmd_zoom_reset")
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

  /// Whether `text` holds rexmd's block as setup writes it now.
  enum State: Equatable {
    /// No rexmd block.
    case missing
    /// Exactly one block, the current one.
    case current
    /// A block of an earlier version, an edited block, or more than one block.
    case outdated
  }

  static func state(of text: String) -> State {
    let ranges = blockRanges(in: text)
    if ranges.isEmpty { return .missing }
    return ranges.count == 1 && text[ranges[0]] == block ? .current : .outdated
  }

  /// `text` with the block in it: in place of the earlier ones, or added at the end.
  static func installed(in text: String) -> String {
    if state(of: text) == .current { return text }
    let without = removed(from: text)
    let separator = without.isEmpty || without.hasSuffix("\n\n") ? "" : without.hasSuffix("\n") ? "\n" : "\n\n"
    return without + separator + block
  }

  /// Every rexmd block in `text`: from a line starting with `beginPrefix` through the next line that is `end`, with
  /// that line's newline. A begin line without an end line after it is not a block.
  static func blockRanges(in text: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var open: String.Index?
    var index = text.startIndex
    while index < text.endIndex {
      let lineEnd = text[index...].firstIndex(of: "\n") ?? text.endIndex
      let next = lineEnd < text.endIndex ? text.index(after: lineEnd) : lineEnd
      let line = text[index..<lineEnd]
      if open == nil, line.hasPrefix(beginPrefix) {
        open = index
      } else if let start = open, line.trimmingCharacters(in: .whitespaces) == end {
        ranges.append(start..<next)
        open = nil
      }
      index = next
    }
    return ranges
  }

  /// `text` without any rexmd block, and without the blank lines setup added around them; unchanged when there is none
  /// or only a marker without its partner.
  static func removed(from text: String) -> String {
    let ranges = blockRanges(in: text)
    guard !ranges.isEmpty else { return text }
    var kept = String(text[..<ranges[0].lowerBound])
    for (number, range) in ranges.enumerated() {
      var after = text[range.upperBound..<(number + 1 < ranges.count ? ranges[number + 1].lowerBound : text.endIndex)]
      while kept.hasSuffix("\n\n"), after.hasPrefix("\n") { after = after.dropFirst() }
      kept += after
    }
    // A block that ended the file was added after a blank line, which goes with it.
    if text[ranges[ranges.count - 1].upperBound...].allSatisfy({ $0 == "\n" }) {
      while kept.hasSuffix("\n\n") { kept.removeLast() }
    }
    return kept
  }

  /// Puts the block in `file`, creating the file (and its folder) when missing. Returns whether the file changed.
  /// Written as `ConfigFileWrite` does: through a symlink, with a backup.
  @discardableResult static func install(in file: URL) throws -> Bool {
    let data = try ConfigFileWrite.read(file)
    let old = try data.map { try text(of: $0, in: file) } ?? ""
    let new = installed(in: old)
    guard new != old else { return false }
    try ConfigFileWrite.replace(file, expecting: data, with: Data(new.utf8))
    return true
  }

  /// Takes the block out of `file`. Returns whether the file changed.
  @discardableResult static func uninstall(from file: URL) throws -> Bool {
    guard let data = try ConfigFileWrite.read(file) else { return false }
    let old = try text(of: data, in: file)
    let new = removed(from: old)
    guard new != old else { return false }
    try ConfigFileWrite.replace(file, expecting: data, with: Data(new.utf8))
    return true
  }

  /// `data`, read from `file`, as UTF-8 text; throws when it is not.
  private static func text(of data: Data, in file: URL) throws -> String {
    guard let text = String(data: data, encoding: .utf8) else { throw SetupError("\(file.path) is not UTF-8 text") }
    return text
  }
}
