#!/bin/sh
# Builds rexmd VERSION for the Homebrew tap: a universal (arm64 and x86_64) rexmd and rexmd-handler.app, stripped,
# signed ad hoc and verified, packed into .build/dist/rexmd-VERSION-macos.tar.gz, and the tap's formula filled in with
# its sha256 at .build/dist/rexmd.rb. It tags, pushes and uploads nothing: it prints the commands that publish it.
#
# usage: scripts/release.sh [--local | --tag] VERSION
#
# VERSION is like 1.2.3, without a "v", and must be the version compiled in (RexmdVersion.current) and the handler
# app's CFBundleShortVersionString. With no option it runs on main, at origin/main, before the tag is made.
#
# --local is for trying the formula on this Mac: it skips the checks that the tree is clean and on main, and points the
# formula at the tarball with a file:// URL instead of the GitHub release.
#
# --tag is for the release workflow, which checks out the pushed tag vVERSION: instead of main, it checks that HEAD is
# the tag's commit and that the commit is on origin/main, so only a commit merged to main is released.
#
# The tarball holds one directory, rexmd-VERSION, laid out as the keg: bin/rexmd (a link to ../libexec/rexmd),
# libexec/rexmd and libexec/rexmd-handler.app beside it, LICENSE, README.md and THIRD_PARTY_NOTICES.md.
set -eu
cd "$(dirname "$0")/.."

github=jesusoterogomez/rexmd
arch="--arch arm64 --arch x86_64"
# The oldest macOS the binaries run on: Package.swift's platforms (.macOS(.v14)) and the formula's
# "depends_on macos: :sonoma". Each slice of each binary must say so in its LC_BUILD_VERSION.
minimum_macos=14.0

fail() {
  echo "release: $*" >&2
  exit 1
}

mode=main
case "${1:-}" in
  --local) mode=local && shift ;;
  --tag) mode=tag && shift ;;
esac
[ $# -eq 1 ] || {
  echo "usage: scripts/release.sh [--local | --tag] VERSION" >&2
  exit 2
}
version=$1
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || fail "VERSION must look like 1.2.3: $version"
tag="v$version"

# The tree and the version.
case $mode in
  main)
    [ -z "$(git status --porcelain)" ] || fail "the working tree has changes: commit them first"
    [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || fail "not on main"
    if git rev-parse -q --verify refs/remotes/origin/main >/dev/null; then
      [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] ||
        fail "main is not origin/main (as last fetched): push or pull first, so the tag names a published commit"
    fi
    ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null || fail "tag $tag exists already"
    ;;
  tag)
    [ -z "$(git status --porcelain)" ] || fail "the working tree has changes"
    tagged=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || fail "there is no tag $tag"
    [ "$(git rev-parse HEAD)" = "$tagged" ] || fail "HEAD is not the commit tagged $tag ($tagged)"
    git rev-parse -q --verify refs/remotes/origin/main >/dev/null || fail "origin/main is not fetched"
    git merge-base --is-ancestor "$tagged" refs/remotes/origin/main ||
      fail "the commit tagged $tag is not on origin/main: tag a commit merged to main"
    ;;
esac
grep -q "current = \"$version\"" Sources/RexmdSetup/RexmdVersion.swift ||
  fail "RexmdVersion.current in Sources/RexmdSetup/RexmdVersion.swift is not $version: change it and commit"
[ "$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)" = "$version" ] ||
  fail "CFBundleShortVersionString in Support/Info.plist is not $version: change it and commit"

# The universal build. A plain "swift build -c release" writes to the same directory, so the build runs every time.
# shellcheck disable=SC2086
swift build -c release $arch
# shellcheck disable=SC2086
scripts/build-app.sh $arch
# shellcheck disable=SC2086
bin=$(swift build -c release $arch --show-bin-path)

# The staged keg.
dist=.build/dist
name="rexmd-$version"
stage="$dist/$name"
rm -rf "$stage"
mkdir -p "$stage/bin" "$stage/libexec"
cp "$bin/rexmd" "$stage/libexec/rexmd"
# Local symbols go (global ones stay, so a crash report still names most functions); the copy is signed again after.
strip -x "$stage/libexec/rexmd"
codesign --force --sign - --identifier rexmd --timestamp=none "$stage/libexec/rexmd"
codesign --verify --strict "$stage/libexec/rexmd"
cp -R "$bin/rexmd-handler.app" "$stage/libexec/rexmd-handler.app"
codesign --verify --strict --deep "$stage/libexec/rexmd-handler.app"
ln -s ../libexec/rexmd "$stage/bin/rexmd"
cp LICENSE README.md THIRD_PARTY_NOTICES.md "$stage/"

handler="$stage/libexec/rexmd-handler.app/Contents/MacOS/RexmdHandler"
for binary in "$stage/libexec/rexmd" "$handler"; do
  archs=" $(lipo -archs "$binary") "
  for wanted in arm64 x86_64; do
    case $archs in
      *" $wanted "*) ;;
      *) fail "$binary has no $wanted slice:$archs" ;;
    esac
    minos=$(vtool -arch "$wanted" -show-build "$binary" | awk '$1 == "minos" { print $2 }')
    [ "$minos" = "$minimum_macos" ] ||
      fail "the $wanted slice of $binary is built for macOS ${minos:-(none found)}, not $minimum_macos"
  done
  # No path of the machine it was built on.
  if strings -a "$binary" | grep -q -e /Users/ -e "$(pwd)"; then
    fail "$binary contains a build machine path: $(strings -a "$binary" | grep -m 1 -e /Users/ -e "$(pwd)")"
  fi
done
[ "$("$stage/bin/rexmd" --version)" = "rexmd $version" ] || fail "$stage/bin/rexmd --version does not say $version"

# The tarball, without macOS metadata or the builder's user name.
tarball="$dist/$name-macos.tar.gz"
rm -f "$tarball"
COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --uid 0 --gid 0 --uname root --gname wheel -czf "$tarball" \
  -C "$dist" "$name"
sha256=$(shasum -a 256 "$tarball" | cut -d ' ' -f 1)

if [ "$mode" = local ]; then
  url="file://$(cd "$dist" && pwd)/$name-macos.tar.gz"
else
  url="https://github.com/$github/releases/download/$tag/$name-macos.tar.gz"
fi
formula="$dist/rexmd.rb"
cat >"$formula" <<EOF
class Rexmd < Formula
  desc "Fast Markdown viewer for Rex terminal panes"
  homepage "https://github.com/$github"
  url "$url"
  sha256 "$sha256"
  license "MIT"

  depends_on macos: :sonoma

  def install
    # The handler app must sit beside the real rexmd, which bin/rexmd links to.
    libexec.install "libexec/rexmd", "libexec/rexmd-handler.app"
    bin.install_symlink libexec/"rexmd"
    prefix.install "THIRD_PARTY_NOTICES.md"
  end

  def caveats
    <<~EOS
      Run \`rexmd setup\` once from a Rex pane. It makes Cmd-click on a Markdown path open rexmd, and adds
      rexmd's key block (Cmd-A, Cmd-F, zoom keys, silent sidebar swipe) to Rex's init.lua.

      Upgrades refresh that block automatically the first time a viewer opens, unless a release
      changes its keys. Then the viewer's bar asks you to run \`rexmd setup\` again.
      \`rexmd doctor\` checks the installation.
    EOS
  end

  test do
    assert_equal "rexmd #{version}", shell_output("#{bin}/rexmd --version").strip
    # The test's home has no setup, so doctor fails, but finds the files installed beside rexmd.
    output = shell_output("#{bin}/rexmd doctor", 1)
    assert_match "ok   rexmd-handler.app beside rexmd at #{libexec}/rexmd-handler.app", output
    assert_match "ok   Mermaid library at #{libexec}/rexmd-handler.app/Contents/Resources/mermaid.min.js", output
  end
end
EOF

size=$(du -h "$tarball" | cut -f 1 | tr -d ' ')
echo
echo "Built $tarball ($size)"
echo "sha256 $sha256"
echo "Formula: $formula"
echo
case $mode in
  local)
    echo "The formula points at the local tarball. To try it: copy it into a local tap and brew install it there."
    exit 0
    ;;
  tag)
    echo "The release workflow attaches the tarball to the $tag release and commits the formula to the tap."
    exit 0
    ;;
esac
cat <<EOF
Nothing was tagged, pushed or uploaded. To publish $tag, tag this commit and push the tag:

  git tag -s $tag -m "rexmd $version"
  git push origin $tag

The Release workflow then builds it again from the tag, attaches the tarball to the $tag release and commits the
formula to github.com/jesusoterogomez/homebrew-tap. See "Releasing" in docs/development.md.

Users install with: brew install jesusoterogomez/tap/rexmd
EOF
