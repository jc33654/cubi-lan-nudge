#!/bin/zsh
# Builds and tests the helper. The helper compiles five of LAN Nudge's own files (Protocol, Identity,
# PeerNetwork, ReceiveGate, WindowShaker) from the upstream submodule through the symlinks in
# helper/Sources/LanNudgeHelper, and its tests compare NudgeViewShim.swift with upstream's NudgeView.
# Run it after moving upstream to another tag: change upstream_tag and upstream_commit below, check
# the submodule out at that tag, stage it, then run this.
set -euo pipefail
cd "$(dirname "$0")/.."

upstream_tag=v0.6.0
upstream_commit=b5fb3fa4ab93c993c30bd3954f69fd544b4a8cd3

[[ -e upstream/.git ]] || { echo "✘ upstream/ is not checked out: git submodule update --init"; exit 1; }
recorded=$(git ls-files -s upstream | awk '$1 == "160000" { print $2 }')
[[ $recorded == $upstream_commit ]] || { echo "✘ this repo records upstream at ${recorded:-nothing}, not $upstream_tag ($upstream_commit)"; exit 1; }
checked_out=$(git -C upstream rev-parse HEAD)
[[ $checked_out == $upstream_commit ]] || { echo "✘ upstream/ is at $checked_out, not $upstream_tag ($upstream_commit): git submodule update"; exit 1; }
# The helper compiles upstream's files as they are on disk, so a local edit there would be built
# and still be called by the tag above.
[[ -z $(git -C upstream status --porcelain) ]] || { echo "✘ upstream/ has local changes:"; git -C upstream status --short; exit 1; }
# The tag is there in a full clone (a shallow CI checkout may not have it); when it is, it must agree.
if tagged=$(git -C upstream rev-parse -q --verify "refs/tags/$upstream_tag^{commit}"); then
  [[ $tagged == $upstream_commit ]] || { echo "✘ upstream's $upstream_tag is now $tagged, not $upstream_commit"; exit 1; }
fi

cd helper
for f in Sources/LanNudgeHelper/*.swift(@); do
  [[ -e $f ]] || { echo "✘ $f points at a file that is gone"; exit 1; }
done

flags=()
# Command Line Tools keep swift-testing outside the default search paths; Xcode does not need this.
if [[ $(xcode-select -p) == */CommandLineTools ]]; then
  fw=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  lib=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
  flags=(-Xswiftc -F$fw -Xlinker -F$fw -Xlinker -rpath -Xlinker $fw -Xlinker -rpath -Xlinker $lib)
fi

# Package.resolved is committed: building must not resolve anything else.
swift build --disable-automatic-resolution
# That flag holds Package.resolved to Package.swift's versions only; it builds whatever revision a pin
# names (seen: a pin saying 1.7.4 with another commit built). Each pin must be its version's tag.
python3 -c 'import json, sys
for p in json.load(open(sys.argv[1]))["pins"]: print(p["identity"], p["state"]["version"], p["state"]["revision"])' \
  Package.resolved | while read identity version revision; do
  tagged=$(git -C .build/checkouts/$identity rev-parse -q --verify "refs/tags/$version^{commit}") \
    || { echo "✘ $identity has no tag $version"; exit 1; }
  [[ $tagged == $revision ]] || { echo "✘ Package.resolved pins $identity $version at $revision, but $version is $tagged"; exit 1; }
done
swift test --disable-automatic-resolution $flags
echo "✔ upstream at $upstream_tag; helper builds and its tests pass"
