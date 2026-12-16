#!/bin/bash
# 重新生成 README 里的演示动图和截图（docs/media）。说明见 scripts/demo/README.md
#   scripts/demo/make_demo.sh                 全部：构建演示版 → 准备示例文献库 → 录制 → 合成
#   scripts/demo/make_demo.sh build           只构建演示版 App 和工具
#   scripts/demo/make_demo.sh seed            只准备示例文献库（从 arXiv 下载约 20 篇公开论文，不翻译）
#   scripts/demo/make_demo.sh record <场景…>  只录这些场景
#   scripts/demo/make_demo.sh render [动图…]  用已有录像重新合成（改了字幕、剪辑、镜头之后）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
DEMO="$ROOT/scripts/demo"
OUT="$ROOT/build/demo"                 # build/ 已在 .gitignore 里
APP="$OUT/app/XYZ PaperReader.app"
BIN="$OUT/bin"
HOME_DIR="$OUT/home"                    # 演示版用的独立主目录（设置、文献库都在这里）
# import 同时录下导入和翻译，合成时剪成两段；它要在其他用到中文 PDF 的场景之前录
SCENES=(import home stars compare read chat find radar stills)
DARK_SCENES=" stars "

# 和 build_app.sh 一样：只装了 Command Line Tools 时改用其中较旧的 SDK
CLT=/Library/Developer/CommandLineTools
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null)" = "$CLT" ] \
   && [ ! -e "$CLT/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
  for sdk in $(ls -d "$CLT"/SDKs/MacOSX2[0-6]*.sdk 2>/dev/null | sort -V -r); do export SDKROOT="$sdk"; break; done
fi

# 写 AVIF 动图要用 Pillow 11.3 以上：系统的 python3 没有时，用 Codex 自带的那份
find_python() {
  local p
  for p in "${PYTHON:-}" python3 "$HOME"/.cache/codex-runtimes/*/dependencies/python/bin/python3; do
    [ -n "$p" ] && "$p" -I -c 'from PIL import features; assert features.check("avif") and features.check("webp")' 2>/dev/null && { echo "$p"; return; }
  done
  echo "找不到带 AVIF 的 Pillow：运行 python3 -m pip install 'pillow>=11.3'，或用 PYTHON= 指定" >&2
  exit 1
}

app() {
  echo "▶︎ 构建演示版 App（DEMO 编译开关）…"
  swift build -c release --product PaperReader -Xswiftc -DDEMO --scratch-path .build/demo
  local bin; bin="$(swift build -c release --product PaperReader -Xswiftc -DDEMO --scratch-path .build/demo --show-bin-path)/PaperReader"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$bin" "$APP/Contents/MacOS/PaperReader"
  rsync -a --delete Resources/web/ "$APP/Contents/Resources/web/"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  # 独立的 Bundle ID，不影响平常用的 XYZ PaperReader
  cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>XYZ PaperReader</string>
  <key>CFBundleIdentifier</key><string>app.paperreader.demo</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>demo</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
}

tools() {
  echo "▶︎ 编译录制与合成工具…"
  mkdir -p "$BIN"
  swiftc -O "$DEMO/tools/recorder.swift" -o "$BIN/recorder"
  swiftc -O "$DEMO/tools/compose.swift" -o "$BIN/compose"
}

build() { app; tools; }

# 运行一个场景：启动演示版 → 等它布置好 → （可选）开始录制 → 发出开始信号 → 等脚本结束
run_scene() {
  local scene=$1 record=${2:-}
  local dir="$OUT/scenes/$scene"
  mkdir -p "$dir" "$HOME_DIR"
  # 演示版用你已登录的 Codex（不复制任何凭据，只是链接过去）
  [ -e "$HOME_DIR/.codex" ] || { [ -d "$HOME/.codex" ] && ln -s "$HOME/.codex" "$HOME_DIR/.codex"; } || true
  local f
  for f in ready go done events.jsonl pointer.jsonl app.log recorder.log rec.mp4 rec.mp4.json rec.mp4.stop; do rm -f "${dir:?}/$f"; done
  pkill -f "$APP/Contents/MacOS/PaperReader" 2>/dev/null || true; sleep 1
  # 导入场景从没有那篇论文开始
  [ "$scene" = import ] && rm -rf "${HOME_DIR:?}/PaperReader Library/papers/arxiv-1706.03762"
  local dark=(); [[ "$DARK_SCENES" == *" $scene "* ]] && dark=(PR_DEMO_DARK=1)
  env ${dark[@]+"${dark[@]}"} PR_DEMO=$scene PR_DEMO_DIR="$dir" PR_DEMO_LIBRARY="$HOME_DIR/PaperReader Library" CFFIXED_USER_HOME="$HOME_DIR" \
    "$APP/Contents/MacOS/PaperReader" -AppleShowScrollBars WhenScrolling -NSInitialToolTipDelay 100000 > "$dir/app.log" 2>&1 &
  local apid=$!
  for _ in $(seq 1 480); do [ -f "$dir/ready" ] && break; kill -0 $apid 2>/dev/null || break; sleep 0.5; done
  [ -f "$dir/ready" ] || { echo "演示版没有就绪，见 $dir/app.log"; kill $apid 2>/dev/null; exit 1; }
  local rpid=""
  if [ "$record" = "record" ]; then
    "$BIN/recorder" $apid "$dir/rec.mp4" > "$dir/recorder.log" 2>&1 &
    rpid=$!
    for _ in $(seq 1 60); do grep -q recording "$dir/recorder.log" 2>/dev/null && break; sleep 0.25; done
    grep -q recording "$dir/recorder.log" || { echo "录制没有开始（是否已给终端「屏幕录制」权限？），见 $dir/recorder.log"; kill $apid $rpid 2>/dev/null; exit 1; }
    sleep 0.6
  fi
  echo "▶︎ 场景 $scene${record:+（录制中）}…"
  touch "$dir/go"
  while [ ! -f "$dir/done" ]; do kill -0 $apid 2>/dev/null || { echo "演示版意外退出，见 $dir/app.log"; exit 1; }; sleep 0.5; done
  if [ -n "$rpid" ]; then sleep 0.4; touch "$dir/rec.mp4.stop"; wait $rpid; fi
  kill $apid 2>/dev/null || true; sleep 1
}

# 合成 scenes/*.json：动图出中英文两份（各带一张静态封面，给不支持 AVIF 或开了「减弱动态效果」的浏览器），截图只有一份
render() {
  local py; py="$(find_python)"
  local list=("$@") f name lang map
  [ ${#list[@]} -eq 0 ] && for f in "$DEMO"/scenes/*.json; do name="$(basename "$f" .json)"; [[ "$name" == captions* ]] || list+=("$name"); done
  for name in "${list[@]}"; do
    f="$DEMO/scenes/$name.json"
    echo "▶︎ 合成 $name…"
    if [ "$name" = stills ]; then
      "$BIN/compose" stills "$f" "$OUT/stills"
      for f in "$OUT"/stills/*.png; do "$py" -I "$DEMO/tools/encode.py" still "$f" "docs/media/$(basename "$f" .png).webp"; done
      continue
    fi
    for lang in zh en; do
      map=(); [ $lang = en ] && map=(--map "$DEMO/scenes/captions.en.json")
      "$BIN/compose" render "$f" ${map[@]+"${map[@]}"} --poster "$OUT/posters/$lang/$name.png" | "$py" -I "$DEMO/tools/encode.py" anim "docs/media/$lang/$name.avif"
      "$py" -I "$DEMO/tools/encode.py" still "$OUT/posters/$lang/$name.png" "docs/media/$lang/$name.webp" --width 1280 --quality 82
    done
  done
}

case "${1:-all}" in
  build) build ;;
  app) app ;;
  tools) tools ;;
  seed) [ -x "$BIN/recorder" ] || build; run_scene seed ;;
  record) shift; [ $# -gt 0 ] || { echo "用法：$0 record <${SCENES[*]}>"; exit 2; }; for s in "$@"; do run_scene "$s" record; done ;;
  render) shift; render "$@" ;;
  all)
    [ -e "$HOME_DIR" ] && { echo "先把 $HOME_DIR 移走或删掉，再从头生成（导入场景要从没有那篇论文开始）"; exit 1; }
    build
    run_scene seed
    for s in "${SCENES[@]}"; do run_scene "$s" record; done
    render
    echo "✅ 完成：docs/media"
    ;;
  *) echo "用法：$0 [all | build | seed | record <场景…> | render [动图…]]"; exit 2 ;;
esac
