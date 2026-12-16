#!/usr/bin/env bash
set -euo pipefail

# Public releases: only macOS built-in tools are needed; no GitHub login or token.
REPO="NataliaLiao/diandian-youyou"
APP_NAME="点点与悠悠"
ASSET_NAME="PetDuo-macOS-universal.zip"
CONFIG_DIR="${PETDUO_CONFIG_DIR:-$HOME/.config/petduo}"
BIN_DIR="${PETDUO_BIN_DIR:-$HOME/.local/bin}"
TMP_DIR=""
STAGE_DIR=""
ROLLBACK=0

fail() { printf '错误：%s\n' "$*" >&2; exit 1; }
cleanup() {
  local result=$?
  if [[ "$ROLLBACK" == 1 && -d "$STAGE_DIR/previous.app" ]]; then
    if [[ ! -e "$APP_DEST" ]]; then
      if ! mv "$STAGE_DIR/previous.app" "$APP_DEST"; then
        printf '旧版保留在：%s/previous.app，请勿删除。\n' "$STAGE_DIR" >&2
        STAGE_DIR=""
      fi
    else
      printf '旧版保留在：%s/previous.app，请勿删除。\n' "$STAGE_DIR" >&2
      STAGE_DIR=""
    fi
  fi
  [[ -z "$TMP_DIR" ]] || rm -rf "$TMP_DIR"
  [[ -z "$STAGE_DIR" ]] || rm -rf "$STAGE_DIR"
  return "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

[[ "$(uname -s)" == Darwin ]] || fail "仅支持 macOS。"
OS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[[ "$OS_MAJOR" -ge 13 ]] || fail "需要 macOS 13 或更新版本。"

if [[ -n "${PETDUO_APP_DIR:-}" ]]; then
  APP_PARENT="$PETDUO_APP_DIR"
elif [[ -f "$CONFIG_DIR/app-dir" ]]; then
  APP_PARENT="$(cat "$CONFIG_DIR/app-dir")"
elif [[ -d "/Applications/$APP_NAME.app" ]]; then
  APP_PARENT="/Applications"
else
  APP_PARENT="$HOME/Applications"
fi
[[ "$APP_PARENT" == /* && "$APP_PARENT" != / ]] || fail "安装目录必须是非根目录的绝对路径。"
APP_DEST="$APP_PARENT/$APP_NAME.app"
local_version() {
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DEST/Contents/Info.plist" 2>/dev/null || printf '未安装\n'
}

MODE="${1:-install}"
case "$MODE" in
  version) local_version; exit 0 ;;
  install|update|upgrade) ;;
  *) fail "用法：petduo [install|update|version]" ;;
esac
command -v curl >/dev/null || fail "未找到系统 curl。"
download() {
  # -q must be first: ignore user curlrc so credentials aren't implicitly attached.
  curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 15 --max-time 180 "$@"
}

printf '正在检查 %s 的发布版本…\n' "$REPO"
LATEST_URL="$(download --output /dev/null --write-out '%{url_effective}' "https://github.com/$REPO/releases/latest")" || fail "无法读取公开发布，请检查网络后重试。"
TAG_PREFIX="https://github.com/$REPO/releases/tag/"
[[ "$LATEST_URL" == "$TAG_PREFIX"* ]] || fail "发布地址不符合预期，已停止安装。"
TAG="${LATEST_URL#"$TAG_PREFIX"}"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "不支持的版本号：$TAG"
VERSION="${TAG#v}"
if [[ "$MODE" != install && "$(local_version)" == "$VERSION" ]]; then
  printf '已是最新版本 %s。\n' "$TAG"
  exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/petduo-download.XXXXXX")"
for asset in "$ASSET_NAME" SHA256SUMS.txt install.sh; do
  download --output "$TMP_DIR/$asset" "https://github.com/$REPO/releases/download/$TAG/$asset"
done
for asset in "$ASSET_NAME" install.sh; do
  expected="$(awk -v asset="$asset" '$2 == asset {print $1}' "$TMP_DIR/SHA256SUMS.txt")"
  [[ "$expected" =~ ^[a-fA-F0-9]{64}$ ]] || fail "缺少 $asset 的唯一校验值。"
  actual="$(shasum -a 256 "$TMP_DIR/$asset" | awk '{print $1}')"
  [[ "$actual" == "$expected" ]] || fail "$asset 校验失败；旧版未修改。"
done
bash -n "$TMP_DIR/install.sh"
ditto -xk "$TMP_DIR/$ASSET_NAME" "$TMP_DIR/extract"
EXTRACTED_APP="$TMP_DIR/extract/$APP_NAME.app"
[[ -d "$EXTRACTED_APP" && ! -L "$EXTRACTED_APP" ]] || fail "安装包缺少应用。"
INFO="$EXTRACTED_APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" == com.petduo.macos ]] || fail "应用标识不匹配。"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "$VERSION" ]] || fail "应用版本与发布标签不匹配。"
codesign --verify --deep --strict "$EXTRACTED_APP" || fail "应用签名校验失败；旧版未修改。"
# Do not remove quarantine or silently bypass Gatekeeper. See README for first launch.

mkdir -p "$APP_PARENT" "$CONFIG_DIR" "$BIN_DIR"
chmod 700 "$CONFIG_DIR"
[[ -w "$APP_PARENT" ]] || fail "安装目录不可写，可设置 PETDUO_APP_DIR=\"\$HOME/Applications\"。"
[[ ! -L "$APP_DEST" ]] || fail "拒绝覆盖符号链接应用。"
if [[ -e "$APP_DEST" ]]; then
  [[ -d "$APP_DEST" ]] || fail "安装路径被其他文件占用。"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_DEST/Contents/Info.plist")" == com.petduo.macos ]] || fail "拒绝覆盖其他应用。"
fi
# Prepare updater before replacing the app, so unwritable CLI paths leave the app intact.
install -m 755 "$TMP_DIR/install.sh" "$CONFIG_DIR/install.sh.new"
{
  printf '#!/usr/bin/env bash\nset -euo pipefail\n'
  printf 'export PETDUO_CONFIG_DIR=%q\n' "$CONFIG_DIR"
  printf 'export PETDUO_BIN_DIR=%q\n' "$BIN_DIR"
  printf 'exec %q "${1:-update}"\n' "$CONFIG_DIR/install.sh"
} > "$BIN_DIR/petduo.new"
chmod 755 "$BIN_DIR/petduo.new"

STAGE_DIR="$(mktemp -d "$APP_PARENT/.petduo-update.XXXXXX")"
ditto "$EXTRACTED_APP" "$STAGE_DIR/next.app"
codesign --verify --deep --strict "$STAGE_DIR/next.app"
# Quit only this installed copy, not unrelated development processes.
while IFS= read -r pid; do
  [[ -n "$pid" ]] || continue
  command_line="$(ps -p "$pid" -o comm= 2>/dev/null || true)"
  if [[ "$command_line" == "$APP_DEST/Contents/MacOS/PetDuo" ]]; then
    kill -TERM "$pid"
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then
      fail "请先从菜单栏退出桌宠，再更新。"
    fi
  fi
done < <(pgrep -x PetDuo || true)

if [[ -d "$APP_DEST" ]]; then
  ROLLBACK=1
  mv "$APP_DEST" "$STAGE_DIR/previous.app"
fi
mv "$STAGE_DIR/next.app" "$APP_DEST"
ROLLBACK=0
mv "$CONFIG_DIR/install.sh.new" "$CONFIG_DIR/install.sh"
mv "$BIN_DIR/petduo.new" "$BIN_DIR/petduo"
printf '%s\n' "$APP_PARENT" > "$CONFIG_DIR/app-dir"
printf '已安装 %s %s，配对设置保留。\n' "$APP_NAME" "$TAG"
printf '以后更新：%s/petduo update\n' "$BIN_DIR"
if [[ "${PETDUO_NO_OPEN:-0}" != 1 ]]; then
  open "$APP_DEST" || printf '安装已完成，请在访达中打开应用。\n'
fi
