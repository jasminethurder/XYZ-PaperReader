#!/bin/bash
# 一键检索会议和期刊的实机检查：一份隔离的 HOME 里开一个调试版应用，文献库是几篇公开的经典论文
# （先去掉它们已有的发表信息，只留本机能识别出来的），真的去问 OpenAlex、Crossref、OpenReview 各一遍。请求量很小，几分钟跑完。
# 不碰平常的文献库和设置；应用窗口是透明的，不挡屏幕，也不抢键盘。
#
#   scripts/venue-check.sh <一个空的临时目录> [放了公开论文的文献库]
#
# 结果在 <临时目录>/out：v1.log（PASS / FAIL 逐条列出，每篇查到了什么）和几张界面截图。
# 步骤本身写在 Sources/PaperReader/App/SyncProbe+Venue.swift 里。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:?用法：venue-check.sh <一个空的临时目录> [公开论文的文献库]}"
SEED="${2:-$ROOT/build/demo/home/PaperReader Library}"
PAPERS=(arxiv-1706.03762 arxiv-1512.03385 arxiv-1810.04805 arxiv-2010.11929 arxiv-2303.04137 arxiv-2304.13705 arxiv-2406.09246 arxiv-2410.24164)
BUNDLE_ID="app.paperreader.synccheck"

if [ -e "$WORK" ] && [ -n "$(ls -A "$WORK" 2>/dev/null)" ]; then echo "✘ $WORK 不是空的，换一个目录"; exit 1; fi
for p in "${PAPERS[@]}"; do
  [ -f "$SEED/papers/$p/paper.json" ] || { echo "✘ 找不到 $SEED/papers/$p"; exit 1; }
done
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

APP="$WORK/app/XYZ PaperReader Venue Check.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PaperReader"
cp -R "$ROOT/Resources/web" "$APP/Contents/Resources/web"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>XYZ PaperReader Venue Check</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

echo "▶︎ 准备文献库（${#PAPERS[@]} 篇公开论文；已有的发表信息由应用在开始时去掉）…"
for p in "${PAPERS[@]}"; do
  cp -R "$SEED/papers/$p" "$WORK/home/PaperReader Library/papers/$p"
done
cp "$SEED/library.json" "$WORK/home/PaperReader Library/library.json"

forget_prefs() {
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "$(eval echo "~$(id -un)")/Library/Preferences/$BUNDLE_ID.plist"
}
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null; forget_prefs; }
trap cleanup EXIT

echo "▶︎ 检索…"
H="$WORK/home"
CFFIXED_USER_HOME="$H" HOME="$H" PR_SYNC_PROBE=v1 PR_SYNC_PROBE_DIR="$OUT" PR_SYNC_PROBE_ROOT="$WORK" \
  PR_SYNC_PROBE_LIBRARY="$H/PaperReader Library" PR_SYNC_PROBE_FOLDER="$WORK/cloud/Paper Reader" \
  "$APP/Contents/MacOS/PaperReader" > "$OUT/v1.stdout" 2>&1 &
PID=$!
t=0
while [ "$t" -lt 900 ] && [ ! -e "$OUT/v1-done" ] && kill -0 "$PID" 2>/dev/null; do sleep 2; t=$((t + 2)); done
sleep 3
if kill -0 "$PID" 2>/dev/null; then echo "  （应用没有自己退出，已结束）"; kill "$PID" 2>/dev/null; fi
PID=""

echo
echo "── 结果 ──"
if [ -f "$OUT/v1.log" ]; then
  grep -h " INFO arxiv-\| INFO 用了\| INFO 结束时\| INFO 出处来自" "$OUT/v1.log" | sed 's/^[^ ]* INFO /  /'
  echo "通过 $(grep -c ' PASS ' "$OUT/v1.log")，没通过 $(grep -c ' FAIL ' "$OUT/v1.log")，$(grep ' DONE ' "$OUT/v1.log" | sed 's/.* DONE //' || echo 没走完)"
  grep -h " FAIL " "$OUT/v1.log"
else
  echo "✘ 没有日志"
fi
[ -e "$OUT/v1-done" ] || echo "✘ 没有走完"
forget_prefs
if pgrep -f "$APP/Contents/MacOS/PaperReader" >/dev/null; then echo "✘ 还有检查用的应用在运行"; else echo "没有留下运行中的应用"; fi
