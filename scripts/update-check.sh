#!/bin/bash
# 一键更新的实机检查：隔离的 HOME 里开一个调试版应用，让它真的更新自己一次。
# “发布页”和“新版本”都是本机的假文件（新版本是一个只会写一行记录的空壳应用），不联网，也不碰平常的应用、文献库和设置。
#
#   scripts/update-check.sh <一个空的临时目录>
#
# 结果在 <临时目录>/out：u1.log 和几张界面截图。步骤写在 Sources/PaperReader/App/SyncProbe+Update.swift 里。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:?用法：update-check.sh <一个空的临时目录>}"
ROLE=u1
BUNDLE_ID="app.paperreader.synccheck"

if [ -e "$WORK" ] && [ -n "$(ls -A "$WORK" 2>/dev/null)" ]; then echo "✘ $WORK 不是空的，换一个目录"; exit 1; fi
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd -P)"
OUT="$WORK/out"
mkdir -p "$OUT" "$WORK/cloud" "$WORK/home/PaperReader Library/papers"
touch "$WORK/.paper-reader-sync-check"

CLT=/Library/Developer/CommandLineTools
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null)" = "$CLT" ] && [ ! -e "$CLT/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
  for sdk in $(ls -d "$CLT"/SDKs/MacOSX2[0-6]*.sdk 2>/dev/null | sort -V -r); do export SDKROOT="$sdk"; break; done
fi

echo "▶︎ 编译调试版…"
cd "$ROOT"
swift build --product PaperReader 2>&1 | grep -E "error|Build complete" || true
BIN="$(swift build --product PaperReader --show-bin-path)/PaperReader"
[ -x "$BIN" ] || { echo "✘ 没有编译出 $BIN"; exit 1; }

APP="$WORK/app/Paper Reader Update Check.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PaperReader"
cp -R "$ROOT/Resources/web" "$APP/Contents/Resources/web"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Paper Reader Update Check</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1

# 假的新版本：打开后在应用旁边写一行 opened.txt 就退出
FEED="$WORK/feed"
NEW="$FEED/src/XYZ PaperReader Update Check.app"   # 和现在的应用文件名不同：软件改过名，旧文件名的也要能更新
mkdir -p "$NEW/Contents/MacOS"
sed -e 's|<string>0.0.0</string>|<string>9.9.9</string>|' -e 's|Paper Reader Update Check|XYZ PaperReader Update Check|' "$APP/Contents/Info.plist" > "$NEW/Contents/Info.plist"
cat > "$FEED/stub.c" <<C
#include <stdio.h>
int main(void) { FILE *f = fopen("$OUT/opened.txt", "a"); if (f) { fputs("9.9.9\\n", f); fclose(f); } return 0; }
C
cc -o "$NEW/Contents/MacOS/PaperReader" "$FEED/stub.c" || { echo "✘ 空壳应用编译失败"; exit 1; }
codesign --force --deep --sign - "$NEW" >/dev/null 2>&1
ZIP="$FEED/PaperReader-9.9.9-macOS-universal.zip"
ditto -c -k --sequesterRsrc --keepParent "$NEW" "$ZIP"
cat > "$FEED/latest.json" <<JSON
{"tag_name": "v9.9.9", "draft": false, "prerelease": false, "published_at": "2026-12-16T00:00:00Z",
 "html_url": "https://github.com/jasminethurder/XYZ-PaperReader/releases/tag/v9.9.9",
 "body": "## 新功能\n\n- **一键更新**：有新版本时点一下就能换上，不用再去下载。\n- 另一条说明，写得长一点，看看换行之后左边是不是对齐的，所以这里要多写几个字才够两行。\n\n## 修复\n\n- 修了一个问题",
 "assets": [{"name": "$(basename "$ZIP")", "state": "uploaded", "size": $(stat -f %z "$ZIP"),
   "digest": "sha256:$(shasum -a 256 "$ZIP" | cut -d' ' -f1)", "browser_download_url": "file://$ZIP"}]}
JSON

forget_prefs() {
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "$(eval echo "~$(id -un)")/Library/Preferences/$BUNDLE_ID.plist"
}
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null; forget_prefs; }
trap cleanup EXIT

echo "▶︎ 检查…"
H="$WORK/home"
PR_UPDATE_FEED="$FEED/latest.json" CFFIXED_USER_HOME="$H" HOME="$H" PR_SYNC_PROBE="$ROLE" PR_SYNC_PROBE_DIR="$OUT" PR_SYNC_PROBE_ROOT="$WORK" \
  PR_SYNC_PROBE_LIBRARY="$H/PaperReader Library" PR_SYNC_PROBE_FOLDER="$WORK/cloud/Paper Reader" \
  "$APP/Contents/MacOS/PaperReader" > "$OUT/$ROLE.stdout" 2>&1 &
PID=$!
t=0
while [ "$t" -lt 180 ] && [ ! -e "$OUT/$ROLE-done" ] && kill -0 "$PID" 2>/dev/null; do sleep 2; t=$((t + 2)); done
sleep 3
if kill -0 "$PID" 2>/dev/null; then echo "  （应用没有自己退出，已结束）"; kill "$PID" 2>/dev/null; fi
PID=""

echo
echo "── 结果 ──"
if [ -f "$OUT/$ROLE.log" ]; then
  grep -h " INFO " "$OUT/$ROLE.log" | sed 's/^[^ ]* INFO /  /'
  echo "通过 $(grep -c ' PASS ' "$OUT/$ROLE.log")，没通过 $(grep -c ' FAIL ' "$OUT/$ROLE.log")，应用在更新时退出"
  grep -h " FAIL " "$OUT/$ROLE.log"
else
  echo "✘ 没有日志"
fi
v="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null)"
[ -e "$OUT/installing" ] || echo "✘ 没有走到更新那一步"
[ "$v" = "9.9.9" ] && echo "PASS 应用已经换成新版本" || echo "✘ 应用没有换成新版本（$v）"
[ "$(cat "$OUT/opened.txt" 2>/dev/null)" = "9.9.9" ] && echo "PASS 新版本自动打开了一次" || echo "✘ 新版本没有打开：$(cat "$OUT/opened.txt" 2>/dev/null)"
codesign --verify --deep --strict "$APP" && echo "PASS 换上的应用签名完好"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" >/dev/null 2>&1
forget_prefs
if pgrep -f "$APP/Contents/MacOS/PaperReader" >/dev/null; then echo "✘ 还有检查用的应用在运行"; else echo "没有留下运行中的应用"; fi
