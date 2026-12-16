#!/usr/bin/env bash
set -euo pipefail

# One-click macOS .app & .dmg packager for 点点与悠悠 (PetDuo)
# Usage:
#   ./scripts/build-app.sh              # Build for current Mac architecture (Apple Silicon or Intel)
#   ./scripts/build-app.sh --universal  # Build Universal binary (arm64 + x86_64) for any Mac
# Optional signing:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" ./scripts/build-app.sh --universal

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "❌ 请在 macOS 电脑上运行此打包脚本（需要 Xcode Command Line Tools）。"
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="点点与悠悠"
BUNDLE_ID="com.petduo.macos"
VERSION="${APP_VERSION:-1.3.1}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "APP_VERSION 需要三个数字，例如 1.3.0" >&2; exit 1; }
UNIVERSAL=false

for arg in "$@"; do
  if [[ "$arg" == "--universal" ]]; then
    UNIVERSAL=true
  fi
done

echo "🐾 [1/5] 正在编译原生 macOS Swift 客户端..."
# Compile against the resources inside the app. SwiftPM's generated accessor
# contains the developer's absolute build path and is unnecessary for distribution.
BUILD_DIR="$ROOT_DIR/.build/standalone"
mkdir -p "$BUILD_DIR"
compile_app() {
  local arch="$1"
  swiftc -j 4 -module-name PetDuo -swift-version 5 -parse-as-library \
    -O -whole-module-optimization -target "$arch-apple-macosx13.0" \
    -file-prefix-map "$ROOT_DIR"=. -debug-prefix-map "$ROOT_DIR"=. \
    Sources/PetDuo/PetDuoApp.swift Sources/PetDuo/{Engine,Models,Windows}/*.swift \
    -o "$BUILD_DIR/PetDuo-$arch"
}
if [[ "$UNIVERSAL" == "true" ]]; then
  compile_app arm64
  compile_app x86_64
  BIN_PATH="$BUILD_DIR/PetDuo"
  lipo -create "$BUILD_DIR/PetDuo-arm64" "$BUILD_DIR/PetDuo-x86_64" -output "$BIN_PATH"
  lipo "$BIN_PATH" -verify_arch arm64 x86_64
else
  compile_app "$(uname -m)"
  BIN_PATH="$BUILD_DIR/PetDuo-$(uname -m)"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "❌ 未找到编译产物：$BIN_PATH"
  exit 1
fi

DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR" "$DIST_DIR/${APP_NAME}.dmg"
mkdir -p "$MACOS_DIR" "$RES_DIR"

echo "📦 [2/5] 组装 ${APP_NAME}.app 结构与精灵图资源..."
cp "$BIN_PATH" "$MACOS_DIR/PetDuo"
chmod +x "$MACOS_DIR/PetDuo"
cp -R "$ROOT_DIR/Sources/PetDuo/Resources/Sprites" "$RES_DIR/Sprites"

# Generate .icns with native resizing and a standard-library PNG container packer.
ICON_SRC="$ROOT_DIR/Sources/PetDuo/Resources/Sprites/cat_idle_1.png"
if [[ -f "$ICON_SRC" ]] && command -v sips >/dev/null 2>&1; then
  ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
  rm -rf "$ICONSET_DIR"
  mkdir -p "$ICONSET_DIR"
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  python3 scripts/make-icon.py "$ICONSET_DIR" "$RES_DIR/AppIcon.icns"
  rm -rf "$ICONSET_DIR"
fi

cat << PLIST > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>PetDuo</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>PetDuoPhotoVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "🔏 [3/5] 对应用进行签名..."
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --force --deep --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP_DIR"
  echo "✓ 已使用 Developer ID 签名：$DEVELOPER_ID"
else
  codesign --force --deep --sign - "$APP_DIR"
  echo "✓ 本地 Ad-hoc 签名，未进行 Apple 公证；首次打开可能需要在系统设置中允许。"
fi
codesign --verify --deep --strict "$APP_DIR"

echo "💿 [4/5] 打包安装文件..."
STAGE_DIR="$DIST_DIR/.dmg-stage"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
cp -R "$APP_DIR" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"

HAS_DMG=false
if hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DIST_DIR/${APP_NAME}.dmg" >/dev/null; then
  HAS_DMG=true
else
  rm -f "$DIST_DIR/${APP_NAME}.dmg"
  echo "当前环境无法创建磁盘镜像；仍生成完整 ZIP 安装包，命令行安装不受影响。"
fi

rm -rf "$STAGE_DIR"

ZIP_NAME="PetDuo-macOS-$(uname -m).zip"
if [[ "$UNIVERSAL" == "true" ]]; then ZIP_NAME="PetDuo-macOS-universal.zip"; fi
rm -f "$DIST_DIR/$ZIP_NAME"
ditto -c -k --norsrc --keepParent "$APP_DIR" "$DIST_DIR/$ZIP_NAME"
cp "$ROOT_DIR/scripts/install.sh" "$DIST_DIR/install.sh"
(
  cd "$DIST_DIR"
  shasum -a 256 "$ZIP_NAME" install.sh > SHA256SUMS.txt
  if [[ "$HAS_DMG" == true ]]; then
    shasum -a 256 "${APP_NAME}.dmg" >> SHA256SUMS.txt
  fi
)

echo "✅ [5/5] 打包完成！"
echo "   • App 应用包：$APP_DIR"
echo "   • ZIP 安装包：$DIST_DIR/$ZIP_NAME"
if [[ "$HAS_DMG" == true ]]; then echo "   • 安装镜像：$DIST_DIR/${APP_NAME}.dmg"; fi
