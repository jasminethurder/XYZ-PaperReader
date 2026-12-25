#!/bin/bash
# 自动归类、发现新领域、联网找论文、补充材料、跨论文对话的实机检查：一份隔离的 HOME 里开一个调试版应用，
# 文献库是给定文献库的副本（只复制 arXiv 和网页论文，本地导入的可能还没发表，不带上）。
# 不碰平常的文献库和设置；应用窗口是透明的，不挡屏幕，也不抢键盘。
#
#   scripts/filing-check.sh <一个空的临时目录> <文献库> <论文 ID,论文 ID…> [步骤]
#
# 第三个参数里的论文会先取消归类，当作刚加进来的，看它们被归到哪里；最后几篇一起问 AI。
# 步骤默认全做，也可以只做几样：file,discover,scout,editors,supplement,chat。
# track（从文件夹开始追踪新论文，用 PR_PROBE_FOLDER 指定文件夹的名字）和 retypeset（重排第三个参数里那几篇旧的中文 PDF）要点名才做。
# 查补充材料要用环境变量 PR_PROBE_SUPPLEMENT 指定一篇有补充材料的论文；PR_PROBE_QUERY 可以换掉找论文用的那句话。
# 要用真的 Codex，用的是本机已有的登录（不拷贝，只是把 CODEX_HOME 指过去），会用掉一点额度。
#
# 结果在 <临时目录>/out：f1.log（PASS / FAIL 逐条列出）和界面截图。
# 步骤本身写在 Sources/PaperReader/App/SyncProbe+Filing.swift 里。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
USAGE="用法：filing-check.sh <一个空的临时目录> <文献库> <论文 ID,论文 ID…> [步骤]"
WORK="${1:?$USAGE}"
SEED="${2:?$USAGE}"
export PR_PROBE_FRESH="${3:?$USAGE}"
[ -n "${4:-}" ] && export PR_PROBE_STEPS="$4"
ROLE=f1
BUNDLE_ID="app.paperreader.synccheck"
[ -f "$SEED/library.json" ] || { echo "✘ $SEED 不是文献库"; exit 1; }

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

APP="$WORK/app/XYZ PaperReader Filing Check.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PaperReader"
cp -R "$ROOT/Resources/web" "$APP/Contents/Resources/web"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>XYZ PaperReader Filing Check</string>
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

echo "▶︎ 复制文献库…"
for p in "$SEED"/papers/arxiv-* "$SEED"/papers/web-*; do
  [ -f "$p/paper.json" ] && cp -Rc "$p" "$WORK/home/PaperReader Library/papers/"
done
cp "$SEED/library.json" "$WORK/home/PaperReader Library/library.json"

echo "▶︎ 检查…"
H="$WORK/home"
export CODEX_HOME="${CODEX_HOME:-$(eval echo "~$(id -un)")/.codex}"
CFFIXED_USER_HOME="$H" HOME="$H" PR_SYNC_PROBE="$ROLE" PR_SYNC_PROBE_DIR="$OUT" PR_SYNC_PROBE_ROOT="$WORK" \
  PR_SYNC_PROBE_LIBRARY="$H/PaperReader Library" PR_SYNC_PROBE_FOLDER="$WORK/cloud/Paper Reader" \
  "$APP/Contents/MacOS/PaperReader" > "$OUT/$ROLE.stdout" 2>&1 &
PID=$!
t=0
while [ "$t" -lt 1800 ] && [ ! -e "$OUT/$ROLE-done" ] && kill -0 "$PID" 2>/dev/null; do sleep 2; t=$((t + 2)); done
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
