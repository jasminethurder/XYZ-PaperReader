#!/bin/bash
# 同步功能的实机检查：两份隔离的 HOME 各开一个调试版应用（当作两台 Mac），共用一个临时文件夹当“云盘”。
# 不碰平常的文献库、设置和 iCloud 云盘；应用窗口是透明的，不挡屏幕，也不抢键盘。
#
#   scripts/sync-check.sh <一个空的临时目录> [放了公开论文的文献库]
#
# 第二个参数默认用做 README 演示时的那份（build/demo/home/PaperReader Library，都是公开的经典论文）。
# 其中会从 arXiv 下载一篇论文的原文和源码（检查“另一台 Mac 上打开时自动下载”）。
# 结果在 <临时目录>/out：每个角色一份 .log（PASS / FAIL 逐条列出）和一些界面截图。
# 步骤本身写在 Sources/PaperReader/App/SyncProbe.swift 里。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:?用法：sync-check.sh <一个空的临时目录> [公开论文的文献库]}"
SEED="${2:-$ROOT/build/demo/home/PaperReader Library}"
PAPERS=(arxiv-1706.03762 arxiv-1512.03385 arxiv-1810.04805)
BUNDLE_ID="app.paperreader.synccheck"

if [ -e "$WORK" ] && [ -n "$(ls -A "$WORK" 2>/dev/null)" ]; then echo "✘ $WORK 不是空的，换一个目录"; exit 1; fi
for p in "${PAPERS[@]}"; do
  [ -f "$SEED/papers/$p/paper.json" ] || { echo "✘ 找不到 $SEED/papers/$p"; exit 1; }
done
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd -P)"
OUT="$WORK/out"
mkdir -p "$OUT" "$WORK/cloud" "$WORK/homeA/PaperReader Library/papers" "$WORK/homeB"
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

# 单独的应用包：自己的偏好设置域（不和平常的 App 混在一起），不在程序坞里出现，启动时不抢到前台
APP="$WORK/app/XYZ PaperReader Sync Check.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PaperReader"
cp -R "$ROOT/Resources/web" "$APP/Contents/Resources/web"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>XYZ PaperReader Sync Check</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

echo "▶︎ 准备 A 的文献库（${#PAPERS[@]} 篇公开论文），B 是空的…"
for p in "${PAPERS[@]}"; do cp -R "$SEED/papers/$p" "$WORK/homeA/PaperReader Library/papers/$p"; done
cp "$SEED/library.json" "$WORK/homeA/PaperReader Library/library.json"

# 检查用的应用有自己的偏好设置域（系统自动记的窗口位置之类）。偏好设置不跟着 HOME 走，会落在真正的
# ~/Library/Preferences 里，所以用完要删：先清空这个域，再删掉系统留下的空文件。
forget_prefs() {
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "$(eval echo "~$(id -un)")/Library/Preferences/$BUNDLE_ID.plist"
}

PIDS=()
cleanup() {
  for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill "$pid" 2>/dev/null; done
  forget_prefs
}
trap cleanup EXIT

launch() {   # 角色  HOME
  CFFIXED_USER_HOME="$2" HOME="$2" PR_SYNC_PROBE="$1" PR_SYNC_PROBE_DIR="$OUT" PR_SYNC_PROBE_ROOT="$WORK" \
    PR_SYNC_PROBE_LIBRARY="$2/PaperReader Library" PR_SYNC_PROBE_FOLDER="$WORK/cloud/Paper Reader" \
    "$APP/Contents/MacOS/PaperReader" > "$OUT/$1.stdout" 2>&1 &
  PIDS+=($!)
}

await() {    # 秒数  角色…
  local limit="$1"; shift
  local t=0
  while [ "$t" -lt "$limit" ]; do
    local all=1
    for r in "$@"; do [ -e "$OUT/$r-done" ] || all=0; done
    [ "$all" = 1 ] && break
    sleep 2; t=$((t + 2))
  done
  # 给它一点时间自己退出（退出时还要把最后的改动写出去），还在就结束掉
  sleep 6
  for pid in "${PIDS[@]:-}"; do
    if kill -0 "$pid" 2>/dev/null; then echo "  （进程 $pid 没有自己退出，已结束）"; kill "$pid" 2>/dev/null; fi
  done
  PIDS=()
  for r in "$@"; do [ -e "$OUT/$r-done" ] || echo "✘ $r 在 $limit 秒内没有走完"; done
}

echo "▶︎ 第 1 轮：A 打开同步，做一些改动，退出"
launch a1 "$WORK/homeA"; await 300 a1
echo "▶︎ 第 2 轮：B（空文献库）第一次同步，打开论文，自己也改一些，退出"
launch b1 "$WORK/homeB"; await 480 b1
echo "▶︎ 第 3 轮：A 和 B 同时开着"
launch a2 "$WORK/homeA"; launch b2 "$WORK/homeB"; await 1200 a2 b2

echo
echo "── 结果 ──"
for r in a1 b1 a2 b2; do
  [ -f "$OUT/$r.log" ] || { echo "$r：没有日志"; continue; }
  echo "$r：通过 $(grep -c ' PASS ' "$OUT/$r.log")，没通过 $(grep -c ' FAIL ' "$OUT/$r.log")，$(grep ' DONE ' "$OUT/$r.log" | sed 's/.* DONE //' || echo 没走完)"
done
grep -h " FAIL " "$OUT"/*.log 2>/dev/null
if [ -f "$OUT/a2-final.json" ] && [ -f "$OUT/b2-final.json" ]; then
  if diff -q "$OUT/a2-final.json" "$OUT/b2-final.json" >/dev/null; then echo "两台设备最后的内容一致"; else echo "✘ 两台设备最后的内容不一样："; diff "$OUT/a2-final.json" "$OUT/b2-final.json" | head -40; fi
else
  echo "✘ 没有拿到两台设备最后的内容"
fi
echo "同步文件夹：$(find "$WORK/cloud" -type f | wc -l | tr -d ' ') 个文件，$(du -sh "$WORK/cloud" | cut -f1)；A 的文献库 $(du -sh "$WORK/homeA/PaperReader Library" | cut -f1)"
forget_prefs
for h in A B; do
  n=$(ls -d "$WORK/home$h/Library/Application Support/PaperReader/sync"/state-* 2>/dev/null | wc -l | tr -d ' ')
  [ "$n" = 1 ] && echo "$h 的同步状态：1 份" || echo "✘ $h 的同步状态有 $n 份（应该只有 1 份）"
done
if pgrep -f "$APP/Contents/MacOS/PaperReader" >/dev/null; then echo "✘ 还有检查用的应用在运行"; else echo "没有留下运行中的应用"; fi
