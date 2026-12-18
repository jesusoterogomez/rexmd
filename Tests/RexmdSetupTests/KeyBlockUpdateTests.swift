import Foundation
@testable import RexmdSetup
import Testing

/// The block's stamp, its key bindings, and what a viewer may do with an installed block that is not the current one.
@Suite struct KeyBlockUpdateTests {
  /// The begin line today's users have: the block of 3b13156, before blocks were stamped.
  static let unstampedBegin = "-- >>> rexmd (managed by rexmd setup; edits are replaced) >>>"

  /// The current block's body under the begin line of an earlier rexmd: what an upgraded user has in init.lua.
  static var unstampedCurrentBody: String { "\(unstampedBegin)\n\(RexKeyBlock.body)\n\(RexKeyBlock.end)\n" }

  /// A block of `body` whose begin line carries `stamp`.
  static func stamped(_ stamp: String, body: String = RexKeyBlock.body) -> String {
    "-- >>> rexmd \(stamp) (managed by rexmd setup; edits are replaced) >>>\n\(body)\n\(RexKeyBlock.end)\n"
  }

  @Test func theBeginLineCarriesTheRevisionAndAHashOfTheBody() {
    let stamp = RexKeyBlock.Stamp(revision: RexKeyBlock.revision, hash: RexKeyBlock.hash(of: RexKeyBlock.body))
    #expect(RexKeyBlock.Stamp(beginLine: RexKeyBlock.begin) == stamp)
    #expect(RexKeyBlock.begin.hasPrefix(RexKeyBlock.beginPrefix))
    #expect(RexKeyBlock.begin.contains("managed by rexmd setup; edits are replaced"))
    #expect(stamp.hash.count == 12 && stamp.hash.allSatisfy(\.isHexDigit))
    #expect(RexKeyBlock.Stamp(beginLine: "-- >>> rexmd v7-0123456789ab (x) >>>") == .init(revision: 7, hash: "0123456789ab"))
  }

  /// Changing the block changes this hash. When it does, raise `RexKeyBlock.revision` by one and put the new stamp
  /// here: a viewer then refreshes the blocks of earlier revisions and leaves those of later ones alone.
  @Test func theStampIsPinnedSoAChangedBlockGetsANewRevision() {
    #expect(RexKeyBlock.stamp.text == "v1-\(RexKeyBlock.hash(of: RexKeyBlock.body))")
    #expect(RexKeyBlock.stamp.text == "v1-16d157d87f3e")
  }

  @Test func blocksWrittenBeforeStampsHaveNone() {
    #expect(RexKeyBlock.Stamp(beginLine: Self.unstampedBegin) == nil)
    #expect(RexKeyBlock.Stamp(beginLine: "-- >>> rexmd: Cmd-A and Cmd-=/-/0 in rexmd panes (managed) >>>") == nil)
    #expect(RexKeyBlock.Stamp(beginLine: "-- >>> rexmd vX-0123456789ab (x) >>>") == nil)
    #expect(RexKeyBlock.Stamp(beginLine: "-- >>> rexmd v1-xyz (x) >>>") == nil)
  }

  @Test func theBindingsAreTheBlocksFiveKeysInOrder() {
    #expect(
      RexKeyBlock.bindings(in: RexKeyBlock.body) == [
        #"rex.bind("cmd+a","rexmd_select_all")"#, #"rex.bind("cmd+f","rexmd_find")"#,
        #"rex.bind("cmd+=","rexmd_zoom_in")"#, #"rex.bind("cmd+-","rexmd_zoom_out")"#,
        #"rex.bind("cmd+0","rexmd_zoom_reset")"#,
      ])
  }

  /// Spacing and line breaks inside a call do not count; comments are not bindings; `rex.unbind` is one.
  @Test func bindingsIgnoreSpacingAndComments() {
    let lua = """
      rex.bind( "cmd+a",
        "rexmd_select_all" )
      -- rex.bind("cmd+x", "commented_out")
      local s = "-- rex.bind(\\"cmd+y\\", \\"in a string\\")" -- rex.bind("cmd+z", "trailing comment")
      rex.unbind("cmd+k")
      """
    #expect(RexKeyBlock.bindings(in: lua) == [#"rex.bind("cmd+a","rexmd_select_all")"#, #"rex.unbind("cmd+k")"#])
  }

  @Test func noBlockIsLeftWithoutOne() {
    #expect(RexKeyBlock.update(for: "rex.bind(\"cmd+n\", \"new_session_here\")\n") == .missing)
    // A begin line without its end is no block.
    #expect(RexKeyBlock.update(for: "x\n\(RexKeyBlock.begin)\ny\n") == .missing)
  }

  @Test func theCurrentBlockNeedsNothing() {
    #expect(RexKeyBlock.update(for: "a\n\n" + RexKeyBlock.block + "b\n") == .current)
  }

  /// The block of an earlier rexmd that binds the same keys differs only in its actions: a viewer may refresh it.
  @Test func anEarlierBlockWithTheSameKeysIsRefreshed() {
    #expect(RexKeyBlock.update(for: Self.unstampedCurrentBody) == .refresh)
    let actionsChanged = Self.unstampedCurrentBody.replacingOccurrences(
      of: "rexmd_sidebar_swipe(\"rexmd_sidebar_swipe_on\"", with: "rexmd_sidebar_swipe(\"rexmd_swipe_back_on\"")
    #expect(RexKeyBlock.update(for: actionsChanged) == .refresh)
    // An earlier revision's stamp, same keys.
    #expect(RexKeyBlock.update(for: Self.stamped("v0-0123456789ab")) == .refresh)
  }

  /// A key added, removed or bound to another action is the user's to accept: `rexmd setup`.
  @Test func anEarlierBlockWithOtherKeysNeedsSetup() {
    let withoutFind = Self.unstampedCurrentBody.replacingOccurrences(of: "rex.bind(\"cmd+f\", \"rexmd_find\")\n", with: "")
    #expect(RexKeyBlock.update(for: withoutFind) == .needsSetup(.keysChanged))
    let other = Self.unstampedCurrentBody.replacingOccurrences(
      of: "rex.bind(\"cmd+0\", \"rexmd_zoom_reset\")", with: "rex.bind(\"cmd+9\", \"rexmd_zoom_reset\")")
    #expect(RexKeyBlock.update(for: other) == .needsSetup(.keysChanged))
    let extra = Self.unstampedCurrentBody.replacingOccurrences(
      of: RexKeyBlock.end, with: "rex.bind(\"cmd+[\", \"rexmd_back\")\n\(RexKeyBlock.end)")
    #expect(RexKeyBlock.update(for: extra) == .needsSetup(.keysChanged))
  }

  @Test func twoBlocksNeedSetup() {
    #expect(RexKeyBlock.update(for: Self.unstampedCurrentBody + "\n" + RexKeyBlock.block) == .needsSetup(.several))
  }

  /// A later revision's block was written by a newer rexmd: an older one leaves it alone.
  @Test func aNewerRevisionIsLeftAlone() {
    let body = RexKeyBlock.body + "\n-- later"
    let newer = Self.stamped("v\(RexKeyBlock.revision + 1)-\(RexKeyBlock.hash(of: body))", body: body)
    #expect(RexKeyBlock.update(for: newer) == .newer)
  }

  /// Everything outside the block is kept byte for byte, a byte order mark and odd spacing included.
  @Test func refreshingChangesOnlyTheBlock() throws {
    let before = Data([0xEF, 0xBB, 0xBF]) + Data("-- mine  \n\n\n".utf8)
    let after = Data("\n  rex.bind(\"cmd+n\", \"new_session_here\")\t\n-- ünïcödé\n".utf8)
    let data = before + Data(Self.unstampedCurrentBody.utf8) + after
    let refreshed = try #require(RexKeyBlock.refreshed(data))
    #expect(refreshed == before + Data(RexKeyBlock.block.utf8) + after)
    #expect(RexKeyBlock.refreshed(Data([0xFF, 0xFE, 0x00])) == nil)
    #expect(RexKeyBlock.refreshed(Data("no block\n".utf8)) == nil)
  }
}
