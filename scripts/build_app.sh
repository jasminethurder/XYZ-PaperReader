#!/bin/bash
# 构建 XYZ PaperReader.app
#   ./scripts/build_app.sh            # Release，本机架构
#   ./scripts/build_app.sh universal  # 同时包含 Apple Silicon 与 Intel
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
MODE="${1:-native}"
APP_NAME="XYZ PaperReader"
# 软件改过名，Bundle ID 不能改：设置、系统授权和一键更新都认它
BUNDLE_ID="app.paperreader.mac"
VERSION="1.3.0"
OUT="$ROOT/build"
APP="$OUT/$APP_NAME.app"

# 只装了 Command Line Tools（没有 Xcode）时，macOS 27 SDK 里的 SwiftUI 需要 Xcode 自带的宏插件，
# 这里自动改用 Command Line Tools 中较旧的 SDK（也可以自己设置 SDKROOT）
CLT=/Library/Developer/CommandLineTools
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null)" = "$CLT" ] \
   && [ ! -e "$CLT/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
  for sdk in $(ls -d "$CLT"/SDKs/MacOSX2[0-6]*.sdk 2>/dev/null | sort -V -r); do export SDKROOT="$sdk"; break; done
  [ -n "${SDKROOT:-}" ] && echo "▶︎ 未安装 Xcode，使用 $(basename "$SDKROOT")"
fi

echo "▶︎ 编译（release）…"
if [ "$MODE" = "universal" ]; then
  # 每个架构用单独的构建目录：新版 SwiftPM 会把不同 --triple 的产物放进同一个目录，后编译的会覆盖先编译的
  for arch in arm64 x86_64; do
    swift build -c release --product PaperReader --triple "$arch-apple-macosx14.0" --scratch-path "$ROOT/.build/$arch"
  done
  ARM_BIN="$(swift build -c release --product PaperReader --triple arm64-apple-macosx14.0 --scratch-path "$ROOT/.build/arm64" --show-bin-path)/PaperReader"
  X86_BIN="$(swift build -c release --product PaperReader --triple x86_64-apple-macosx14.0 --scratch-path "$ROOT/.build/x86_64" --show-bin-path)/PaperReader"
else
  swift build -c release --product PaperReader
  BIN="$(swift build -c release --product PaperReader --show-bin-path)/PaperReader"
fi

echo "▶︎ 生成图标…"
ICONSET="$OUT/AppIcon.iconset"
if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  swift "$ROOT/scripts/make_icon.swift" "$ICONSET" >/dev/null
  iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
  rm -rf "$ICONSET"
fi

echo "▶︎ 组装 .app …"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "$MODE" = "universal" ]; then
  lipo -create "$ARM_BIN" "$X86_BIN" -output "$APP/Contents/MacOS/PaperReader"
else
  cp "$BIN" "$APP/Contents/MacOS/PaperReader"
fi
cp -R "$ROOT/Resources/web" "$APP/Contents/Resources/web"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.education</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>PDF Document</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# 调试符号里带着编译这台机器上的源码路径（用户名、文件夹名），发给别人之前去掉
strip -S "$APP/Contents/MacOS/PaperReader" 2>/dev/null || echo "  （去调试符号失败，包里会带着本机路径）"

echo "▶︎ 签名（ad-hoc）…"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "  （签名失败，可忽略）"

echo "✅ 完成：$APP"
du -sh "$APP" | awk '{print "   大小：" $1}'
