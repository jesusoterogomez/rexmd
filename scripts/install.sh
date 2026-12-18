#!/bin/sh
# Builds rexmd from source and copies it, with rexmd-handler.app, into ~/.local/bin. It changes nothing else: run
# "rexmd setup" afterwards to make rexmd open Markdown files. The third-party notices travel inside the app, at
# ~/.local/bin/rexmd-handler.app/Contents/Resources/THIRD_PARTY_NOTICES.md.
set -eu
cd "$(dirname "$0")/.."

swift build -c release
scripts/build-app.sh
bin=$(swift build -c release --show-bin-path)
target="$HOME/.local/bin"

mkdir -p "$target"
cp "$bin/rexmd" "$target/rexmd.new"
# Local symbols go (global ones stay, so a crash report still names most functions); the copy is signed again after.
strip -x "$target/rexmd.new"
codesign --force --sign - --identifier rexmd --timestamp=none "$target/rexmd.new"
codesign --verify --strict "$target/rexmd.new"
mv -f "$target/rexmd.new" "$target/rexmd"
rm -rf "$target/rexmd-handler.app"
cp -R "$bin/rexmd-handler.app" "$target/rexmd-handler.app"

echo "Installed $target/rexmd and $target/rexmd-handler.app."
echo "Third-party notices: $target/rexmd-handler.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
case ":${PATH:-}:" in
  *":$target:"*) ;;
  *) echo "$target is not on your PATH. Add it, for example in ~/.zshrc: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
esac
echo "Next: run \"rexmd setup\" from a Rex pane to make rexmd open Markdown files."
