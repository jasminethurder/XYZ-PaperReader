#!/bin/bash
# 发布新版本到 GitHub Releases：装了 XYZ PaperReader 的人在应用里点“更新”就能升级。
#
#   ./scripts/release.sh --check 1.4.0              只检查、跑测试、打包，不提交也不发布
#   ./scripts/release.sh 1.4.0                      发布，更新说明按提交记录自动生成
#   ./scripts/release.sh 1.4.0 "修复了…"             发布，自己写更新说明（支持 Markdown）
#   ./scripts/release.sh 1.4.0 docs/notes-1.4.0.md  发布，更新说明从文件里读
#
# 依次做的事：检查 → 跑测试 → 打包 → 改版本号并提交 → 推送 → 在 GitHub 上建草稿、传安装包、核对校验值 → 转为正式发布。
# 先打包后提交：中途出错时，本地和 GitHub 都不会留下半成品。
# 下载与安装说明、SHA-256 会自动接在更新说明后面。
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="jasminethurder/XYZ-PaperReader"
BUILD_SCRIPT="scripts/build_app.sh"
APP="build/XYZ PaperReader.app"

die() { echo "✗ $*" >&2; exit 1; }
version() { sed -n 's/^VERSION="\(.*\)"$/\1/p' "$BUILD_SCRIPT"; }
# 用 gh 的登录凭据访问 GitHub，不需要改全局 git 设置。
# 先清空其他凭据助手，免得 git 把令牌另存进钥匙串
gitgh() { git -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"; }

CHECK=0
if [ "${1:-}" = "--check" ]; then CHECK=1; shift; fi
VERSION="${1:-}"
NOTES="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "用法：./scripts/release.sh [--check] 版本号 [更新说明]，版本号写三段，例如 1.4.0"
TAG="v$VERSION"
# 应用里的更新认这个文件名的结尾，不能改
NAME="XYZ-PaperReader-$VERSION-macOS-universal.zip"
ZIP="build/$NAME"
if [ -n "$NOTES" ] && [[ "$NOTES" == *.md ]]; then
    [ -f "$NOTES" ] || die "找不到更新说明文件 $NOTES"
    NOTES="$(cat "$NOTES")"
fi

# ---------- 检查 ----------
CURRENT="$(version)"
[ -n "$CURRENT" ] || die "$BUILD_SCRIPT 里没有找到 VERSION"
if [ "$CURRENT" != "$VERSION" ] && [ "$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -V | tail -1)" != "$VERSION" ]; then
    die "新版本号 $VERSION 不比现在的 $CURRENT 大"
fi
gh auth status >/dev/null 2>&1 || die "GitHub 命令行没有登录，先运行 gh auth login"
gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 && die "$TAG 已经发布过了"
if [ $CHECK = 0 ]; then
    [ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || die "请在 main 分支上发布"
    [ -z "$(git status --porcelain)" ] || die "还有没提交的改动或新文件，请先提交"
    gitgh fetch -q origin main || die "连不上 GitHub 仓库"
    git merge-base --is-ancestor origin/main HEAD || die "GitHub 上的 main 有本地没有的提交，先运行 git pull"
    gitgh push -q --dry-run origin main || die "没有权限推送到 GitHub，先运行 gh auth login"
fi

mkdir -p build
echo "▸ 运行测试"
if ! swift test > build/test.log 2>&1; then
    tail -30 build/test.log
    die "测试没有通过，先修好再发布（完整记录在 build/test.log）"
fi
tail -1 build/test.log

# ---------- 打包 ----------
echo "▸ 打包（Apple 芯片和 Intel）"
# 先用新版本号打包，出错或只是检查时改回来
RESTORE=1
cleanup() { if [ $RESTORE = 1 ] && [ "$(version)" != "$CURRENT" ]; then sed -i '' "s/^VERSION=\".*\"\$/VERSION=\"$CURRENT\"/" "$BUILD_SCRIPT"; fi; }
trap cleanup EXIT
sed -i '' "s/^VERSION=\".*\"\$/VERSION=\"$VERSION\"/" "$BUILD_SCRIPT"
"./$BUILD_SCRIPT" universal > build/package.log 2>&1 || { tail -30 build/package.log; die "打包失败（完整记录在 build/package.log）"; }
BUILT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[ "$BUILT" = "$VERSION" ] || die "打包出来的版本号是 $BUILT，不是 $VERSION"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" = "app.paperreader.mac" ] || die "Bundle ID 变了，已安装的版本会收不到更新"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/PaperReader")"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || die "安装包只有 $ARCHS，应该同时支持 Apple 芯片和 Intel"
codesign --verify --deep --strict "$APP" || die "签名校验没有通过"
# 发出去的包里不能带着这台电脑的用户名和文件夹
if grep -rqaF "$HOME/" "$APP"; then die "安装包里带着本机路径（$HOME），先查清楚是哪里带进去的"; fi
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "  $ZIP（$(du -h "$ZIP" | cut -f1 | tr -d ' ')）"
echo "  SHA-256 $SHA"

if [ $CHECK = 1 ]; then
    echo "✓ 检查通过，没有提交也没有发布。正式发布去掉 --check 再运行一次"
    exit 0
fi

# ---------- 提交、推送 ----------
if [ "$CURRENT" != "$VERSION" ]; then
    git add "$BUILD_SCRIPT"
    # RELEASE_COMMIT_TRAILER：需要时给提交说明加一行署名
    git commit -q -m "Version $VERSION${RELEASE_COMMIT_TRAILER:+

$RELEASE_COMMIT_TRAILER}"
    echo "▸ 版本号改成 $VERSION，已提交"
fi
RESTORE=0
echo "▸ 推送到 GitHub"
gitgh push -q origin main

# ---------- 发布 ----------
echo "▸ 在 GitHub 上发布 $TAG"
if [ -z "$NOTES" ]; then
    LAST="$(gh release view --repo "$REPO" --json tagName --jq .tagName 2>/dev/null || true)"
    [ -n "$LAST" ] && gitgh fetch -q origin "refs/tags/$LAST:refs/tags/$LAST" 2>/dev/null || true
    NOTES="## 更新内容

$(git log --no-merges --format='- %s' ${LAST:+"$LAST"..HEAD} | grep -v '^- Version ' || true)"
fi
BODY="$(mktemp)"
cat > "$BODY" <<NOTE
$NOTES

## 下载与安装

1. 装着 1.3.0 或更新的版本：在应用里点「更新」即可。
2. 第一次安装：下载 \`$NAME\`，解压后把 \`XYZ PaperReader.app\` 拖进「应用程序」。支持 Apple 芯片和 Intel，需要 macOS 14 及以上。
3. 这个版本没有经过 Apple 公证，第一次打开会被系统拦截。任选一种方法：
   - 在终端运行 \`xattr -dr com.apple.quarantine "/Applications/XYZ PaperReader.app"\`，再正常打开；
   - 或先双击一次，再到「系统设置 → 隐私与安全性」底部点「仍要打开」。
4. 安装并登录 Codex：\`npm install -g @openai/codex && codex login\`。装了自带 Codex 的 ChatGPT 桌面版也可以。
5. （推荐）安装 TeX 用来编译 arXiv 论文的中文 PDF：\`brew install --cask mactex-no-gui\`，或在应用设置 → 排版 中一键安装 Tectonic。

## 校验

\`$NAME\` 的 SHA-256：

\`\`\`
$SHA
\`\`\`
NOTE

DRAFT=0
trap 'rm -f "$BODY"; if [ $DRAFT = 1 ]; then gh release delete "$TAG" --repo "$REPO" --yes >/dev/null 2>&1; echo "已删除没发布完的草稿 $TAG（提交已经推送，修好后再运行一次即可）" >&2; fi' EXIT
DRAFT=1
gh release create "$TAG" "$ZIP" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "XYZ PaperReader $VERSION" --notes-file "$BODY" --draft >/dev/null
# 应用更新时按 GitHub 给出的校验值核对，传坏了的包不能放出去
REMOTE="$(gh release view "$TAG" --repo "$REPO" --json assets --jq ".assets[] | select(.name == \"$NAME\") | .digest")"
[ "$REMOTE" = "sha256:$SHA" ] || die "上传后的校验值不一致（$REMOTE）"
gh release edit "$TAG" --repo "$REPO" --draft=false --latest >/dev/null
DRAFT=0

echo "✓ 已发布 XYZ PaperReader $VERSION：https://github.com/$REPO/releases/tag/$TAG"
