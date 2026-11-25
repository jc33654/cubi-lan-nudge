#!/bin/zsh
# Builds the release helper, signs it and packs the plugin folder as a release asset:
# dist/lan-nudge.zip (manifest.json, index.html, bin/lan-nudge-helper, Licenses.txt) and
# dist/lan-nudge.zip.sha256. The signing identity is a name or SHA-1 that
# `security find-identity -p codesigning` lists; "-" signs ad hoc (a local try, never a release).
# Usage: scripts/build.sh <signing identity>
set -euo pipefail
root=${0:A:h:h}
identity=${1:?usage: scripts/build.sh <signing identity>}
cd $root

# Only what is committed goes out. An ad-hoc try may build uncommitted work; it is never released.
if [[ -n $(git status --porcelain) ]]; then
  if [[ $identity == - ]]; then
    echo "⚠ uncommitted changes: an ad-hoc try only"
  else
    echo "✘ uncommitted changes; commit them or build ad hoc (-) to try:"; git status --short; exit 1
  fi
fi
# upstream at the pinned tag and unmodified, pins at their tags, tests passing.
zsh scripts/check.sh

bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' helper/Info.plist)
# BoringSSL's error macros keep __FILE__ and Swift keeps #filePath as string constants, which strip
# cannot remove: name every source by its place in this repo, not on the build machine.
remap=(-Xcc -fmacro-prefix-map=$root/=lan-nudge/ -Xcxx -fmacro-prefix-map=$root/=lan-nudge/
       -Xswiftc -file-prefix-map -Xswiftc $root/=lan-nudge/)
built=$(swift build -c release --package-path helper --show-bin-path $remap)/LanNudgeHelper
# Info.plist goes in through the linker (-sectcreate), which SwiftPM does not track: an edit to it
# alone would leave an earlier link in place. Always link afresh, then check what went in.
rm -f $built
swift build -c release --package-path helper --disable-automatic-resolution $remap

stage=$(mktemp -d)/lan-nudge
mkdir -p $stage/bin
segedit $built -extract __TEXT __info_plist $stage/../embedded.plist
cmp -s $stage/../embedded.plist helper/Info.plist || { echo "✘ the helper's embedded Info.plist is not helper/Info.plist"; exit 1; }
cp lan-nudge/manifest.json lan-nudge/index.html $stage/
cp $built $stage/bin/lan-nudge-helper
# The release build carries debug stabs naming every object file by absolute path. Strip them:
# nothing from the build machine belongs in the asset.
strip -S $stage/bin/lan-nudge-helper
codesign --force --timestamp=none --sign $identity --identifier $bundle_id $stage/bin/lan-nudge-helper
codesign --verify --strict $stage/bin/lan-nudge-helper
signed_id=$(codesign -d --verbose=2 $stage/bin/lan-nudge-helper 2>&1 | sed -n 's/^Identifier=//p')
[[ $signed_id == $bundle_id ]] || { echo "✘ signed as $signed_id, not $bundle_id"; exit 1; }
zsh scripts/licenses.sh $stage/Licenses.txt

# Gate: no path from the build machine may survive into anything shipped, wherever it was built.
# grep finding nothing (1) is fine; grep failing to read (2) stops the build.
found() { grep -a -o "$@" || (( $? == 1 )) }
for f in $stage/**/*(.); do
  leaked=$({ found '/Users/[^/"[:cntrl:]]*' $f && found -F -e $root -e $HOME $f } | sort -u) \
    || { echo "✘ could not read ${f#$stage/}"; exit 1; }
  [[ -z $leaked ]] || { echo "✘ ${f#$stage/} contains local paths:"; echo $leaked; exit 1; }
done

mkdir -p dist
rm -f dist/lan-nudge.zip dist/lan-nudge.zip.sha256
# Files only: no resource forks, extended attributes (com.apple.provenance would ride along as
# ._ entries), quarantine or ACLs from the build machine.
ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent $stage dist/lan-nudge.zip
(cd dist && shasum -a 256 lan-nudge.zip > lan-nudge.zip.sha256)
echo "✔ dist/lan-nudge.zip ($bundle_id, signed with: $identity)"
cat dist/lan-nudge.zip.sha256
