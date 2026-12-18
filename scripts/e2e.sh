#!/bin/bash
# Drives the real viewer in Rex panes and checks what it reports through --debug-state, then measures its performance
# on Tests/Fixtures/large.md against fixed limits. Exits non-zero on the first failed check, printing the expected and
# actual values.
#
# Run it from a Rex pane with the Rex window visible: a pane Rex.app is not showing never gets its real size, so the
# viewer never paints. Each check opens one viewer pane to the right of the pane this runs in, sends keys only to that
# pane, and closes it. Temporary files live in a directory from mktemp -d, removed on exit.
set -u
cd "$(dirname "$0")/.."
root=$PWD
bin="$root/.build/release/rexmd"
large="$root/Tests/Fixtures/large.md"

echo "Keep the Rex window visible while this runs."

tmp=$(mktemp -d)
block=""      # the viewer pane this script opened, "" when none is open
pid=""        # the viewer's process id
state=""      # the viewer's --debug-state file
anchor=""     # the pane the viewer pane splits from
opened_at=""  # when the viewer pane was opened, in seconds
opened=0      # viewers opened so far, to name their state files
passed=0

cleanup() {
  close_viewer
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

now() { date +%s.%N; }

# Milliseconds from $1 (a `now` value) to now.
ms_since() { awk -v a="$1" -v b="$(now)" 'BEGIN { printf "%.0f", (b - a) * 1000 }'; }

# Whether the time `now` is past $1.
past() { awk -v d="$1" -v n="$(now)" 'BEGIN { exit !(n > d) }'; }

deadline() { awk -v s="$1" -v n="$(now)" 'BEGIN { printf "%.3f", n + s }'; }

# The value of jq filter $1 in the viewer's state, compact; "" before the first write.
st() { jq -c "$1" "$state" 2>/dev/null; }

fail() {
  echo "FAIL $1: expected $2, got $3"
  exit 1
}

ok() {
  echo "ok   $*"
  passed=$((passed + 1))
}

# Waits up to $2 seconds for jq condition $1 to hold in the viewer's state.
wait_until() {
  local until
  until=$(deadline "$2")
  while ! jq -e "$1" "$state" >/dev/null 2>&1; do
    past "$until" && return 1
    sleep 0.05
  done
}

# Fails check $1 unless jq condition $2 holds now; $3 is the expected value in words, $4 the jq filter to show.
expect() {
  jq -e "$2" "$state" >/dev/null 2>&1 || fail "$1" "$3" "$(st "$4")"
}

# Fails check $1 unless jq condition $2 holds within $3 seconds; $4 and $5 as for `expect`.
expect_within() {
  wait_until "$2" "$3" || fail "$1" "$4 within $3 s" "$(st "$5")"
}

# Waits up to 5 s for the viewer's first paint; otherwise fails check $1 with everything that explains why: the
# viewer's whole state file (or that it never wrote one), the pane's size as Rex has it, and the processes naming the
# state file. A pane too small to draw in is reported as that, not as a missing paint.
wait_for_first_paint() {
  wait_until '.firstPaintMs != null' 5 && return 0
  local size session processes
  session=$(rex block inspect "$block" --json | jq -r '.session_id')
  size=$(rex api call com.superlogical.terminal.size \
    "$(jq -nc --arg s "$session" --arg b "$block" '{session_id: $s, block_id: $b, args: {}}')" 2>&1 \
    | jq -c '{columns, rows, cell_width_px, cell_height_px, owner}' 2>/dev/null)
  processes=$(pgrep -fl -- "$state" | sed "s|$tmp/||g")
  echo "     state: $(cat "$state" 2>/dev/null || echo "none written")"
  echo "     pane size from Rex: ${size:-unknown}"
  echo "     processes naming the state file: ${processes:-none}"
  if jq -e '.tooSmall' "$state" >/dev/null 2>&1; then
    fail "$1" "a pane large enough to draw in (close some panes in this window)" "tooSmall true"
  fi
  # Rex sizes a block only once Rex.app lays it out; until then it is 80x24 with no owner, and the viewer rightly waits.
  if printf '%s' "$size" | jq -e '.owner == null and .columns == 80 and .rows == 24' >/dev/null 2>&1; then
    fail "$1" "Rex.app to show the new pane (keep the window of session $(session_label "$session") on screen)" \
      "the pane still at Rex's 80x24 default with no owner"
  fi
  fail "$1" "a first paint within 5 s" "firstPaintMs null"
}

# The label of session $1.
session_label() { rex ls --json | jq -r --arg s "$1" '.sessions[] | select(.session_id == $s) | .label'; }

# Rex.app sizes new blocks only in the windows it shows. Warns when the session it last focused (its own preference,
# read only) is not the session the viewer panes open in, since their panes would then never get a size.
warn_if_session_hidden() {
  local anchor_session shown
  anchor_session=$(rex block inspect ${REX_BLOCK:+"$REX_BLOCK"} --json 2>/dev/null | jq -r '.session_id')
  shown=$(defaults export com.superlogical.rex - 2>/dev/null \
    | plutil -extract 'Workspace\.lastFocusedSession' raw -o - - 2>/dev/null | base64 -D 2>/dev/null \
    | jq -r '.sessionID' 2>/dev/null)
  [ -n "$shown" ] && [ -n "$anchor_session" ] && [ "$shown" != "$anchor_session" ] || return 0
  echo "warning: Rex.app is showing session $(session_label "$shown"), but viewer panes open in session" \
    "$(session_label "$anchor_session"); Rex will not size them until that session's window is on screen."
}

# Opens a viewer pane on file $1 for check $2 and waits for its first paint.
open_viewer() {
  opened=$((opened + 1))
  state="$tmp/state-$opened.json"
  local out anchor_args=()
  [ -n "${REX_BLOCK:-}" ] && anchor_args=(-b "$REX_BLOCK")
  # The odd expansion keeps bash 3.2 from calling an empty array unbound.
  out=$(rex run --split right ${anchor_args[@]+"${anchor_args[@]}"} --focus=false --label rexmd-e2e --json -c "$root" \
    -- "$bin" view "$1" --debug-state "$state") || fail "$2" "rex run to open a pane" "an error"
  opened_at=$(now)
  block=$(printf '%s' "$out" | jq -r '.block_ids[0]')
  anchor=$(printf '%s' "$out" | jq -r '.anchor_id')
  local until
  until=$(deadline 3)
  pid=""
  while [ -z "$pid" ]; do
    pid=$(pgrep -f -- "$state" | head -n 1)
    [ -n "$pid" ] && break
    past "$until" && fail "$2" "a running viewer process" "none"
    sleep 0.05
  done
  wait_for_first_paint "$2"
}

# Opens a pane that waits until Rex gives it its real size and keeps it for 0.3 s, then starts the viewer on file $1
# for check $2 as a new process, and waits for its first paint. The viewer's firstPaintMs then counts from its own
# start in a pane that already has its size, as the 150 ms budget is meant.
open_viewer_in_sized_pane() {
  opened=$((opened + 1))
  state="$tmp/state-$opened.json"
  local out anchor_args=() waiter="$tmp/wait-for-size.sh"
  [ -n "${REX_BLOCK:-}" ] && anchor_args=(-b "$REX_BLOCK")
  printf '%s\n' \
    'last=""; steady=0' \
    'while [ "$steady" -lt 6 ]; do' \
    '  size=$(stty size)' \
    '  if [ "$size" != "24 80" ] && [ "$size" = "$last" ]; then steady=$((steady + 1)); else steady=0; fi' \
    '  last=$size; sleep 0.05' \
    'done' \
    '"$@"' >"$waiter"
  out=$(rex run --split right ${anchor_args[@]+"${anchor_args[@]}"} --focus=false --label rexmd-e2e --json -c "$root" \
    --shell none -- /bin/sh "$waiter" "$bin" view "$1" --debug-state "$state") \
    || fail "$2" "rex run to open a pane" "an error"
  opened_at=$(now)
  block=$(printf '%s' "$out" | jq -r '.block_ids[0]')
  anchor=$(printf '%s' "$out" | jq -r '.anchor_id')
  local until
  until=$(deadline 5)
  pid=""
  while [ -z "$pid" ]; do
    # The viewer's own process, not the waiting shell whose arguments name the same state file.
    pid=$(pgrep -f -- "^$bin view .*$state" | head -n 1)
    [ -n "$pid" ] && break
    past "$until" && fail "$2" "a viewer started once the pane had its size, within 5 s" "none"
    sleep 0.05
  done
  wait_for_first_paint "$2"
}

# Closes the viewer pane, waits for its process to end, and stops the process if it outlives its pane.
close_viewer() {
  [ -n "$block" ] || return 0
  rex block close "$block" >/dev/null 2>&1
  block=""
  [ -n "$pid" ] || return 0
  local until
  until=$(deadline 3)
  while kill -0 "$pid" 2>/dev/null; do
    if past "$until"; then
      kill -TERM "$pid" 2>/dev/null
      break
    fi
    sleep 0.05
  done
  pid=""
}

# Whether the viewer pane still exists in Rex.
pane_exists() {
  rex block ls --json | jq -e --arg b "$1" 'any(.blocks[]; .block_id == $b)' >/dev/null
}

# Sets `graphics_lines` to the number of lines of pane $1 that show kitty graphics commands as text.
count_graphics_text() {
  local screen
  screen=$(rex capture -b "$1") || fail "$check" "rex capture of the neighbouring pane to succeed" "an error"
  graphics_lines=$(printf '%s\n' "$screen" | grep -c -E $'\e_G|_G[a-zA-Z]=[^[:space:]]*[,;]')
}

# The process's CPU time in seconds, from ps's [[h:]m:]s.cc.
cpu_seconds() { ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'; }

# --- Setup ----------------------------------------------------------------------------------------------------------

warn_if_session_hidden

echo "Building a release..."
swift build -c release >"$tmp/build.log" 2>&1 || { cat "$tmp/build.log"; exit 1; }
[ -f "$large" ] || scripts/make-large-fixture.sh

# A 2,000-line document: headings, paragraphs, lists and code blocks.
two_thousand="$tmp/two-thousand-lines.md"
awk 'BEGIN {
  for (n = 1; n <= 200; n++) {
    print "## Section " n
    print ""
    print "Paragraph " n " has *emphasis*, **strong text** and `inline code` across the column."
    print ""
    print "- First item in list " n
    print "- Second item, the last one"
    print ""
    print "```swift"
    print "let section = " n
    print "```"
  }
}' >"$two_thousand"

# Lines of kitty graphics text already in the neighbouring pane before any viewer paints ("" until counted), so text
# that the pane shows for other reasons, such as this script's source, does not count against the viewer.
check="setup"
graphics_lines=""
[ -n "${REX_BLOCK:-}" ] && count_graphics_text "$REX_BLOCK"
graphics_before=$graphics_lines

# --- Checks ---------------------------------------------------------------------------------------------------------

check="open"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
if [ -z "$graphics_before" ]; then
  count_graphics_text "$anchor"
  graphics_before=$graphics_lines
fi
expect "$check" '.tooSmall == false and .tiles >= 1 and .mode == "preview"' \
  'tooSmall false, tiles >= 1, mode "preview"' '{tooSmall, tiles, mode}'
ok "$check: $(st '{tooSmall, tiles, mode}')"
close_viewer

# The 150 ms budget is for a pane that already has its size. A new Rex pane reports a default size first and its real
# size later, and the viewer waits for the real one, so the budget applies from the real size to the first paint.
check="first paint"
open_viewer "$two_thousand" "$check"
expect "$check" '.firstPaintAfterSizeMs != null and .firstPaintAfterSizeMs < 150' \
  'firstPaintAfterSizeMs < 150' '.firstPaintAfterSizeMs'
ok "$check: $(st '.firstPaintAfterSizeMs | round') ms after the real size (budget 150 ms);" \
  "$(st '.firstPaintMs | round') ms after the process started, including the new pane's wait for its size"
close_viewer

# The stricter reading: 150 ms from the process starting, in a pane that already has its size, so reading and parsing
# the file count too.
check="first paint from start"
open_viewer_in_sized_pane "$two_thousand" "$check"
expect "$check" '.firstPaintMs != null and .firstPaintMs < 150' 'firstPaintMs < 150' '.firstPaintMs'
ok "$check: $(st '.firstPaintMs | round') ms from the process starting in a pane that had its size (budget 150 ms)"
close_viewer

check="large file"
open_viewer "$large" "$check"
expect "$check" '.firstPaintAfterSizeMs != null and .firstPaintAfterSizeMs < 150' \
  'firstPaintAfterSizeMs < 150' '.firstPaintAfterSizeMs'
height_at_paint=$(st '.pageHeightPx')
sleep 3
# Until layout completes, pageHeightPx is the laid-out part plus an estimate for the rest, and the estimate can shrink
# as layout measures more text. So background layout shows as a changed height, not always a larger one.
expect "$check" ".pageHeightPx != $height_at_paint and .layoutComplete == false" \
  "pageHeightPx no longer $height_at_paint 3 s after the first paint, with layout still under way" \
  '{pageHeightPx, layoutComplete}'
ok "$check: first paint $(st '.firstPaintAfterSizeMs | round') ms after the real size" \
  "($(st '.firstPaintMs | round') ms after start); pageHeightPx $height_at_paint at first paint, $(st '.pageHeightPx') 3 s later"
close_viewer

check="scroll"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
for _ in 1 2 3 4 5; do rex send -b "$block" ' '; done
expect_within "$check" '.offset > 0' 1 'offset > 0' '.offset'
sleep 0.5
scrolled_to=$(st '.offset | round')
rex send -b "$block" g
expect_within "$check" '.offset == 0' 1 'offset 0 after g' '.offset'
ok "$check: 5 spaces to offset $scrolled_to, g back to 0"
close_viewer

check="toggle"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
rex send -b "$block" r
expect_within "$check" '.mode == "raw"' 1 'mode "raw" after r' '.mode'
rex send -b "$block" r
expect_within "$check" '.mode == "preview"' 1 'mode "preview" after a second r' '.mode'
ok "$check: r to raw, r back to preview"
close_viewer

check="toggle keeps the place"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
rex send -b "$block" G
expect_within "$check" '.lastEndFollowMs != null and .offset > 0' 5 'G resting at the end' '{offset, lastEndFollowMs}'
end_offset=$(st '.offset')
rex send -b "$block" r
expect_within "$check" '.mode == "raw"' 1 'mode "raw" after r' '.mode'
sleep 0.3
expect "$check" '.offset > 0' 'offset > 0 in raw after G' '.offset'
ok "$check: G to offset $end_offset, r to raw at offset $(st '.offset')"
close_viewer

check="resize"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
width_before=$(st '.widthPx')
session=$(rex whoami --json | jq -r '.session_id')
rex api call session.resize_pane "$(jq -nc --arg s "$session" --arg a "$anchor" --arg b "$block" \
  '{session_id: $s, direction: "horizontal", before_block_id: $a, after_block_id: $b, ratio: 0.7}')" >/dev/null \
  || fail "$check" "rex api call session.resize_pane to succeed" "an error"
expect_within "$check" ".widthPx < $width_before and .tiles >= 1" 3 "widthPx below $width_before and tiles >= 1" \
  '{widthPx, tiles}'
ok "$check: widthPx $width_before to $(st '.widthPx'), tiles $(st '.tiles')"
close_viewer

check="reload"
reload_file="$tmp/reload.md"
cp "$two_thousand" "$reload_file"
open_viewer "$reload_file" "$check"
# A new pane can still change width just after its first paint, while Rex settles the layout after the previous
# check's pane closed, and a new width changes the height. So the height is taken once the width has held for 1 s.
until=$(deadline 6)
while :; do
  width_before=$(st '.widthPx')
  sleep 1
  jq -e ".layoutComplete and .widthPx == $width_before" "$state" >/dev/null 2>&1 && break
  past "$until" && fail "$check" "a laid-out page at a steady width within 6 s" "$(st '{widthPx, layoutComplete}')"
done
height_before=$(st '.pageHeightPx')
for n in $(seq 1 100); do echo "Appended paragraph $n."; echo; done >>"$reload_file"
expect_within "$check" ".pageHeightPx > $height_before and .widthPx == $width_before" 5 \
  "pageHeightPx above $height_before at widthPx $width_before after appending 200 lines" '{pageHeightPx, widthPx}'
# The new page can be shown while its last part is still laid out; its height is exact once that is done.
expect_within "$check" ".layoutComplete and .replacing == false and .pageHeightPx > $height_before" 5 \
  "the reloaded page laid out whole, taller than $height_before" '{pageHeightPx, layoutComplete, replacing}'
ok "$check: pageHeightPx $height_before to $(st '.pageHeightPx') at widthPx $width_before"
close_viewer

check="empty file"
empty_file="$tmp/empty.md"
: >"$empty_file"
open_viewer "$empty_file" "$check"
sleep 0.5
expect "$check" '.tooSmall == false' 'tooSmall false' '.tooSmall'
kill -0 "$pid" 2>/dev/null || fail "$check" "the viewer process still running" "it exited"
ok "$check: tooSmall false, the viewer still running"
close_viewer

check="quit"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
quit_block=$block
# `q` does nothing: the viewer keeps running.
rex send -b "$block" q
sleep 0.5
kill -0 "$pid" 2>/dev/null || fail "$check" "the viewer still running 0.5 s after q" "it exited"
rex send-key -b "$block" ctrl+c
until=$(deadline 3)
while kill -0 "$pid" 2>/dev/null || pane_exists "$quit_block"; do
  past "$until" && fail "$check" "the viewer to exit and its pane to close within 3 s after Ctrl-C" \
    "process running: $(kill -0 "$pid" 2>/dev/null && echo yes || echo no), pane open: $(pane_exists "$quit_block" && echo yes || echo no)"
  sleep 0.05
done
block=""
pid=""
count_graphics_text "$anchor"
[ "$graphics_lines" -le "$graphics_before" ] \
  || fail "$check" "no new kitty graphics text in the neighbouring pane (lines before the run: $graphics_before)" \
    "$graphics_lines lines"
ok "$check: q did nothing, Ctrl-C closed the pane; no kitty graphics text in the neighbouring pane"

echo "$passed checks passed"

# --- Performance on Tests/Fixtures/large.md -------------------------------------------------------------------------

held=0

# A small document left alone: the loop rests (or only watches a pointer resting over the pane) and costs next to
# nothing.
echo "Performance at rest on Tests/Fixtures/sample.md:"
check="idle loop"
open_viewer "$root/Tests/Fixtures/sample.md" "$check"
expect_within "$check" '.layoutComplete' 10 'layoutComplete' '.layoutComplete'
expect_within "$check" '.loopRate == "rest" or .loopRate == "watch"' 5 'loopRate "rest" or "watch"' '.loopRate'
cpu_start=$(cpu_seconds "$pid")
sleep 10
cpu_end=$(cpu_seconds "$pid")
idle_percent=$(awk -v a="$cpu_start" -v b="$cpu_end" 'BEGIN { printf "%.2f", (b - a) * 10 }')
awk -v p="$idle_percent" 'BEGIN { exit !(p < 1) }' || fail "$check" "under 1 % over 10 s" "$idle_percent %"
echo "ok   idle CPU over 10 s on a small document: $idle_percent % (limit 1 %), loop rate $(st '.loopRate')"
held=$((held + 1))
close_viewer

echo "Performance on Tests/Fixtures/large.md:"

# G one second after the first paint, while the page is still being laid out: the view must rest at the true end
# within 6 s, without the main thread stalling a frame for 60 ms or more.
check="G to the end"
open_viewer "$large" "$check"
sleep 1
rex send -b "$block" G
expect_within "$check" '.lastEndFollowMs != null' 15 'G to come to rest at the true end' \
  '{lastEndFollowMs, followingEnd}'
expect "$check" '.lastEndFollowMs < 6000' 'lastEndFollowMs < 6000' '.lastEndFollowMs'
expect "$check" '.longestFrameGapMs < 60' 'longestFrameGapMs < 60' '.longestFrameGapMs'
echo "ok   G to resting at the true end: $(st '.lastEndFollowMs') ms (limit 6000 ms); longest frame gap since the" \
  "first paint, which covers it: $(st '.longestFrameGapMs') ms (limit 60 ms)"
held=$((held + 2))
close_viewer

check="background layout"
open_viewer "$large" "$check"
wait_until '.layoutComplete' 120 || fail "$check" "layoutComplete within 120 s" "$(st '.layoutComplete')"
echo "info background layout complete $(awk -v ms="$(ms_since "$opened_at")" 'BEGIN { printf "%.1f", ms / 1000 }') s" \
  "after the pane opened (not limited)"

check="idle CPU"
cpu_start=$(cpu_seconds "$pid")
sleep 10
cpu_end=$(cpu_seconds "$pid")
idle_percent=$(awk -v a="$cpu_start" -v b="$cpu_end" 'BEGIN { printf "%.1f", (b - a) * 10 }')
awk -v p="$idle_percent" 'BEGIN { exit !(p < 5) }' || fail "$check" "under 5 % over 10 s" "$idle_percent %"
echo "ok   idle CPU over 10 s after layout completes: $idle_percent % (limit 5 %)"
held=$((held + 1))

# Pages down from the top to the end, 20 presses at a time, until the offset stops moving.
check="RSS"
spaces="                    "
previous=""
until=$(deadline 180)
while :; do
  rex send -b "$block" "$spaces"
  sleep 0.2
  offset=$(st '.offset')
  [ "$offset" = "$previous" ] && break
  previous=$offset
  past "$until" && fail "$check" "the end of the page within 180 s of paging down" "offset $offset"
done
end_height=$(st '.pageHeightPx')
sleep 0.5
rss_mb=$(ps -o rss= -p "$pid" | awk '{ printf "%.0f", $1 / 1024 }')
[ "$rss_mb" -lt 400 ] || fail "$check" "RSS under 400 MB after scrolling end to end" "$rss_mb MB"
echo "ok   RSS after scrolling end to end (offset $offset of page $end_height): $rss_mb MB (limit 400 MB)"
held=$((held + 1))

# Frame work, over the frames of that paging that moved the view on the laid-out page (frames that ran a layout step are
# left out): frame-path work, from a frame's start to the end of its write, including any tile it made.
check="frame work"
expect "$check" '.frameWork.frames >= 100' 'at least 100 measured frames' '.frameWork'
expect "$check" '.frameWork.medianMs < 2' 'median frame work under 2 ms' '.frameWork'
expect "$check" '.frameWork.p99Ms < 4' 'p99 frame work under 4 ms' '.frameWork'
echo "ok   frame work over $(st '.frameWork.frames') frames that moved the view: median $(st '.frameWork.medianMs') ms" \
  "(limit 2 ms), p99 $(st '.frameWork.p99Ms') ms (limit 4 ms), longest $(st '.frameWork.maxMs') ms (not limited)"
held=$((held + 2))
close_viewer

echo "performance: $held limits held"
