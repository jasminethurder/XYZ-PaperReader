#!/bin/bash
# 一键检查 Codex 的实机检查：一份隔离的 HOME 里开一个调试版应用，文献库是空的，HOME 里也没有 Codex 的登录信息，
# 也就是别人第一次打开应用时的样子。看启动后的界面、设置里“一键检查”的结果、路径填错时的表现。
# 不碰平常的文献库和设置，不拷贝 Codex 的登录信息；应用窗口是透明的，不挡屏幕，也不抢键盘。
#
#   scripts/codex-check.sh <一个空的临时目录> [c1|t1]
#
# 第二个参数是 t1 时改做“一句话新建追踪方向”的检查：要用真的 Codex 生成一次，
# 所以那一项用本机已有的 Codex 登录（不拷贝，只是把 CODEX_HOME 指过去），会用掉一点额度。文献库仍然是隔离的空库。
#
# 结果在 <临时目录>/out：c1.log 或 t1.log（PASS / FAIL 逐条列出）和几张界面截图。
# 步骤本身写在 Sources/PaperReader/App/SyncProbe+Codex.swift 里。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:?用法：codex-check.sh <一个空的临时目录> [c1|t1]}"
ROLE="${2:-c1}"
case "$ROLE" in c1|t1) ;; *) echo "✘ 不认识的检查：$ROLE"; exit 1 ;; esac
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

APP="$WORK/app/XYZ PaperReader Codex Check.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PaperReader"
cp -R "$ROOT/Resources/web" "$APP/Contents/Resources/web"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>XYZ PaperReader Codex Check</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

forget_prefs() {
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "$(eval echo "~$(id -un)")/Library/Preferences/$BUNDLE_ID.plist"
}
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null; forget_prefs; }
trap cleanup EXIT

echo "▶︎ 检查…"
H="$WORK/home"
if [ "$ROLE" = "t1" ]; then export CODEX_HOME="${CODEX_HOME:-$(eval echo "~$(id -un)")/.codex}"; fi
CFFIXED_USER_HOME="$H" HOME="$H" PR_SYNC_PROBE="$ROLE" PR_SYNC_PROBE_DIR="$OUT" PR_SYNC_PROBE_ROOT="$WORK" \
  PR_SYNC_PROBE_LIBRARY="$H/PaperReader Library" PR_SYNC_PROBE_FOLDER="$WORK/cloud/Paper Reader" \
  "$APP/Contents/MacOS/PaperReader" > "$OUT/$ROLE.stdout" 2>&1 &
PID=$!
t=0
while [ "$t" -lt 420 ] && [ ! -e "$OUT/$ROLE-done" ] && kill -0 "$PID" 2>/dev/null; do sleep 2; t=$((t + 2)); done
sleep 3
if kill -0 "$PID" 2>/dev/null; then echo "  （应用没有自己退出，已结束）"; kill "$PID" 2>/dev/null; fi
PID=""

echo
echo "── 结果 ──"
if [ -f "$OUT/$ROLE.log" ]; then
  grep -h " INFO " "$OUT/$ROLE.log" | sed 's/^[^ ]* INFO /  /'
  echo "通过 $(grep -c ' PASS ' "$OUT/$ROLE.log")，没通过 $(grep -c ' FAIL ' "$OUT/$ROLE.log")，$(grep ' DONE ' "$OUT/$ROLE.log" | sed 's/.* DONE //' || echo 没走完)"
  grep -h " FAIL " "$OUT/$ROLE.log"
else
  echo "✘ 没有日志"
fi
[ -e "$OUT/$ROLE-done" ] || echo "✘ 没有走完"
forget_prefs
if pgrep -f "$APP/Contents/MacOS/PaperReader" >/dev/null; then echo "✘ 还有检查用的应用在运行"; else echo "没有留下运行中的应用"; fi
