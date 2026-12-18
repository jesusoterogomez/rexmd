#!/bin/sh
# Builds rexmd-handler.app beside the release rexmd binary (in "swift build -c release --show-bin-path"), where
# "rexmd setup" looks for it. Only the repository's build directory is written: the app is not opened, registered or installed.
# The handler's local symbols are stripped (global ones stay, so a crash report still names most functions), and the
# bundle is then signed ad hoc so LaunchServices accepts it when setup registers the installed copy.
#
# Options are passed to swift build, as scripts/release.sh does with "--arch arm64 --arch x86_64": build rexmd with
# the same ones, since both builds share one output directory.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product RexmdHandler "$@"
bin=$(swift build -c release "$@" --show-bin-path)
app="$bin/rexmd-handler.app"
staging="$bin/rexmd-handler.app.partial"

rm -rf "$staging"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
cp Support/Info.plist "$staging/Contents/Info.plist"
cp "$bin/RexmdHandler" "$staging/Contents/MacOS/RexmdHandler"
strip -x "$staging/Contents/MacOS/RexmdHandler"
cp THIRD_PARTY_NOTICES.md "$staging/Contents/Resources/THIRD_PARTY_NOTICES.md"
# Mermaid is not compiled into rexmd: the viewer reads it from here, only when a document has a diagram.
cp Sources/RexmdLayout/Resources/mermaid.min.js "$staging/Contents/Resources/mermaid.min.js"
plutil -lint -s "$staging/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$staging"

rm -rf "$app"
mv "$staging" "$app"
codesign --verify --strict "$app"
echo "Built $app"
