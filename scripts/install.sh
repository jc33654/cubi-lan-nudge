#!/bin/bash
# Install or update the LAN Nudge plugin for Cubi from GitHub Releases.
#
#   curl -fsSL https://raw.githubusercontent.com/jc33654/cubi-lan-nudge/main/scripts/install.sh | bash
#   LAN_NUDGE_VERSION=v0.1.0 bash install.sh          a specific release instead of the latest
#   LAN_NUDGE_LOCAL_ZIP=dist/lan-nudge.zip bash install.sh   a zip from scripts/build.sh, no download
#     (checked the same way; its .sha256 is the one build.sh wrote next to it, when there)
#
# Everything runs inside main() so a half-downloaded script does nothing. Nothing in the plugin
# folder changes until the new copy has been unpacked and checked somewhere else.
set -euo pipefail

REPO="jc33654/cubi-lan-nudge"
DEST="$HOME/Library/Application Support/cubi/plugins/lan-nudge"
# What a genuine helper must satisfy, both parts:
#   identifier "cc.dotdot.cubi-lan-nudge" and certificate leaf = H"<SHA-1 of the cubi-lan-nudge certificate>"
# Regenerating the certificate means changing this line too. If it is empty, nothing is installed.
REQUIREMENT='identifier "cc.dotdot.cubi-lan-nudge" and certificate leaf = H"f77dbe27f701b63ec9378b7139ee68d720b26fc4"'
# Exactly what scripts/build.sh packs.
FILES='lan-nudge/Licenses.txt
lan-nudge/bin/lan-nudge-helper
lan-nudge/index.html
lan-nudge/manifest.json'

main() {
  if [ "$(uname -s)" != "Darwin" ]; then
    echo "LAN Nudge 套件只能裝在 macOS" >&2
    exit 1
  fi
  if [ -z "$REQUIREMENT" ]; then
    echo "還沒有簽章憑證：這一版的 install.sh 認不出正版的輔助程式，沒有安裝" >&2
    exit 1
  fi

  local work zip base plugin helper found
  work="$(mktemp -d -t lan-nudge-install)"
  zip="$work/lan-nudge.zip"

  if [ -n "${LAN_NUDGE_LOCAL_ZIP:-}" ]; then
    zip="$LAN_NUDGE_LOCAL_ZIP"
  else
    if [ -n "${LAN_NUDGE_VERSION:-}" ]; then
      base="https://github.com/$REPO/releases/download/$LAN_NUDGE_VERSION"
    else
      base="https://github.com/$REPO/releases/latest/download"
    fi
    echo "下載 $base/lan-nudge.zip"
    curl -fsSL --retry 3 -o "$zip" "$base/lan-nudge.zip"
    curl -fsSL --retry 3 -o "$zip.sha256" "$base/lan-nudge.zip.sha256"
  fi

  # Integrity only: the checksum comes from the same release as the zip, so it catches a damaged
  # download, not a replaced release. Origin is checked by the signature below.
  if [ -f "$zip.sha256" ]; then
    if [ "$(shasum -a 256 "$zip" | cut -d' ' -f1)" != "$(cut -d' ' -f1 "$zip.sha256")" ]; then
      echo "完整性校驗失敗：lan-nudge.zip 跟 lan-nudge.zip.sha256 對不上，沒有安裝" >&2
      exit 1
    fi
  fi

  # Before unpacking: no entry may leave the folder it is unpacked into.
  if zipinfo -1 "$zip" | grep -E -q '(^/|(^|/)\.\.(/|$))'; then
    echo "zip 裡有指向外面的路徑，沒有安裝" >&2
    exit 1
  fi
  ditto -x -k "$zip" "$work/unpacked"
  found="$(cd "$work/unpacked" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort)"
  if [ "$found" != "$FILES" ]; then
    echo "zip 的內容不是這個套件該有的四個檔，沒有安裝。裡面是：" >&2
    echo "$found" >&2
    exit 1
  fi
  plugin="$work/unpacked/lan-nudge"
  helper="$plugin/bin/lan-nudge-helper"

  if ! codesign --verify --strict -R="$REQUIREMENT" "$helper"; then
    echo "簽章不符：輔助程式不是用這個套件的憑證簽的。沒有安裝。" >&2
    echo "解開的檔案留在 ${plugin}，可以自己檢查。" >&2
    exit 1
  fi
  # Not notarized by Apple. The signature check above is what we trust instead; a zip saved by a
  # browser would otherwise carry the quarantine flag into the plugin folder.
  xattr -dr com.apple.quarantine "$plugin" 2>/dev/null || true

  # The checked copy takes the folder's place whole; the old one goes to $work, and comes back if
  # the move fails. A running helper keeps its own copy until Cubi starts the service again.
  if [ -d "$DEST" ]; then echo "更新 LAN Nudge 套件"; else echo "安裝 LAN Nudge 套件"; fi
  mkdir -p "$(dirname "$DEST")"
  if [ -e "$DEST" ]; then mv "$DEST" "$work/previous"; fi
  if ! mv "$plugin" "$DEST"; then
    if [ -e "$work/previous" ]; then mv "$work/previous" "$DEST"; fi
    echo "放進 plugins 資料夾失敗，原本的套件已放回" >&2
    exit 1
  fi
  # $work (with the previous copy) stays in the per-user temp folder: mktemp -t uses
  # _CS_DARWIN_USER_TEMP_DIR, not $TMPDIR.

  cat <<EOF
LAN Nudge 套件已放進 ${DEST}。接下來：
  1. Cubi 開著的話，重開 Cubi（「重開 Cubi」，或結束後再打開），讓它載入新版
  2. Cubi 設定頁找到 LAN Nudge 卡片：打開卡片右上角的開關，再打開「背景服務」
  3. 從選單列或設定頁打開 LAN Nudge 面板，先取一個名字
  4. 第一次會問「區域網路」；要讓震動晃到視窗，面板會提示開「輔助使用」
需要 Cubi 0.3.0 以上。
EOF
}

main "$@"
