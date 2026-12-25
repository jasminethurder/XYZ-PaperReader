<sub>[← 返回 XYZ 全家桶](https://github.com/jasminethurder/XYZ-Suite)</sub>

<div align="center">

<img src="docs/media/icon.png" width="116" alt="XYZ PaperReader 图标">

# XYZ PaperReader

macOS 原生论文阅读器：粘贴 arXiv 链接，得到保留原版式的中文 PDF，对照着读，边读边问。

**简体中文** · [English](README.en.md)

[**下载**](https://github.com/jasminethurder/XYZ-PaperReader/releases/latest) · [安装](#安装) · [基本用法](#基本用法) · [演示](#演示) · [从源码构建](#从源码构建)

</div>

<p>
<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/home.webp">
  <source type="image/avif" srcset="docs/media/zh/home.avif">
  <img src="docs/media/zh/home.webp" alt="动图：案头的远山从早晨变到夜晚；切到书架，每篇论文有自己的封面；点一本，书翻开就能读">
</picture>
</p>

用 SwiftUI 和 PDFKit 写成。翻译、精读和对话通过本机的 Codex 调用模型，用的是你自己的 ChatGPT / Codex 订阅；论文、译文、笔记和标注都存在你选的文件夹里，每篇一个子文件夹。

> 这个软件原来叫 Paper Reader，1.3.0 及以前的版本用的是旧名字。改名不影响已有的文献库和设置。

## 主要功能

- **导入**：arXiv 链接、论文网页、技术报告、博客、本地 PDF 和 LaTeX 工程。
- **翻译**：翻译 LaTeX 源码再重新编译，中文 PDF 保留原来的版式、公式和图表。没有源码的 PDF 和扫描版也能生成中文 PDF，译文排在原来的位置上。补充材料一起翻译。
- **阅读**：原文、中文、左右对照、逐段双语四种模式，对照时按段落对齐；划词翻译、引用卡片、标签页、高亮和批注。
- **AI 精读和对话**：一页讲清问题、方法和局限；对话里的关键事实带出处，点一下跳到原文。可以把几篇论文或整个文件夹加进来一起问。
- **自动归类**：新论文自动放进合适的文件夹；同一路线的论文攒够了，就单独分出一个新领域。每一步都能撤销。
- **联网找论文**：用一句话说想找哪一类，Codex 联网搜索，逐篇到 arXiv 核对后再由你挑选加入。
- **领域追踪**：右键一个文件夹就能追踪这个领域，照着里面的论文找最近的新论文；也可以写一句话新建一个方向。来源有 arXiv、Hugging Face 和官方博客。
- **文献管理**：文件夹、标签、⌘K 全库查找；标出会议或期刊、CCF 等级和被引次数；复制 GB/T 7714、APA、BibTeX 引用。
- **多台 Mac 同步**：经 iCloud 云盘同步条目、笔记、标注、对话和译文文字，默认关闭。

## 安装

1. 从 [Releases](https://github.com/jasminethurder/XYZ-PaperReader/releases/latest) 下载 zip，解压后把应用拖进「应用程序」。支持 Apple 芯片和 Intel，需要 macOS 14 及以上。
2. 应用没有经过 Apple 公证，第一次打开会被拦截：先双击一次，再到「系统设置 → 隐私与安全性」底部点「仍要打开」。也可以在终端运行 `xattr -dr com.apple.quarantine "/Applications/XYZ PaperReader.app"`（从 1.3.0 及更早版本升级上来的，文件名可能还是 `Paper Reader.app`）。
3. 安装并登录 Codex：`npm install -g @openai/codex && codex login`，装了自带 Codex 的 ChatGPT 桌面版也可以。没有 Codex 时仍然可以导入、阅读和管理论文。「设置 → Codex → 一键检查」会说明缺什么。
4. （推荐）安装 TeX 用来生成中文 PDF：`brew install --cask mactex-no-gui`，或在「设置 → 排版」里一键安装 Tectonic。没有 TeX 时，有 LaTeX 源码的论文只有逐段双语的视图；没有源码的 PDF 不受影响。

之后有新版本时，侧边栏底部会出现「更新」，点一下即可。

## 基本用法

1. 点右上角的 +，粘贴 arXiv 链接。PDF 和源码会自动下载，默认接着翻译和生成精读。
2. 点开论文，用 ⌘1 – ⌘4 切换原文、中文、对照、双语。
3. 选中文字会弹出工具条，可以高亮、翻译、解释、提问。
4. 右键一个文件夹选「追踪这个领域的新论文」，马上开始找；也可以在侧边栏「领域追踪」点 + 新建方向，再点「搜索近期精选」。
5. 要补齐一个领域的论文，按 ⌥⌘N「让 Codex 找论文」，或右键一个文件夹让 Codex 照着里面的论文去找。
6. 自动归类不合意时，右键文件夹选「编辑」，写明这个领域收什么、不收什么，之后就按它来；论文也可以直接拖到别的文件夹。

| 操作 | 快捷键 |
| --- | --- |
| 快速查找：论文、文件夹、操作、全文 | ⌘K |
| 让 Codex 联网找论文 | ⌥⌘N |
| 切换阅读模式 | ⌘1 – ⌘4 |
| 看一段的译文或原文 | ⌥ 点击段落 |
| 返回 / 前进（点链接、目录跳转之后） | ⌘[ / ⌘] |
| 专注阅读 | ⇧⌘F |
| 复制引用（GB/T 7714） | ⇧⌘C |
| 完整的快捷键表 | ⌘/ |

## 数据和隐私

- 文献库默认在 `~/PaperReader Library`，可以在设置里更改。同步不是备份，重要的文献库请另外备份；也不要把整个文献库直接放进云盘。
- 翻译、精读、对话时，论文内容经 Codex 发给模型。自动归类时发的是论文标题、摘要和文件夹名称，可以在「设置 → 通用」里关掉。
- 让 Codex 联网找论文时，发出去的是你写的那句话、文件夹的名称和说明，以及里面公开论文的标题；本地导入的论文可能还没发表，标题不会带上。找完之后会对照已有的文件夹，这一步不联网，发的内容和自动归类一样。
- 追踪一个文件夹时，里面公开论文的标题和摘要经 Codex 发给模型，arXiv 编号发给 [Semantic Scholar](https://www.semanticscholar.org) 用来找相似的论文；标过“不感兴趣”的论文编号也会发过去，当作反例。找新论文时不会用到本地导入的论文。找相似论文可以在编辑方向时关掉。
- 查发表信息时，arXiv 论文的编号会发给 [OpenAlex](https://openalex.org)，没有结果时把标题和第一作者发给 [Crossref](https://www.crossref.org) 和 [OpenReview](https://openreview.net)，不带账号和邮箱，可以在「设置 → 通用」里关掉。没有 arXiv 编号或 DOI 的本地论文，逐篇确认后才会查。查到的信息可能有误，投稿、评奖前请以官网为准。

## 演示

> 动图都是应用的真实录屏，剪掉了等待的部分；示例文献库里都是公开论文。由 [scripts/demo](scripts/demo) 里的脚本录制和合成。

### 一键导入

粘贴 arXiv 链接，自动下载 PDF 和 LaTeX 源码，认出发表的会议，下载完就能读。技术报告、博客网页和本地 PDF 也可以导入。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/import.webp">
  <source type="image/avif" srcset="docs/media/zh/import.avif">
  <img src="docs/media/zh/import.webp" alt="动图：粘贴 arXiv 链接，点「添加」，PDF 和源码下载完成，列表里标出 NeurIPS 2017，翻译在后台进行">
</picture>

### 一键翻译

Codex 翻译 LaTeX 源码，XeLaTeX 重新编译，得到保留原版式、公式和图表的中文 PDF。这篇 15 页的论文共 88 段，从开始翻译到 PDF 排好约一分钟。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/translate.webp">
  <source type="image/avif" srcset="docs/media/zh/translate.avif">
  <img src="docs/media/zh/translate.webp" alt="动图：88 段翻译完成，重新编译成中文 PDF，滚动查看版式和引用">
</picture>

### 对照阅读

「对照」把原文和中文 PDF 左右并排，按段落对齐滚动，鼠标停在一段上，两边同时标出；「双语」逐段中英对照。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/compare.webp">
  <source type="image/avif" srcset="docs/media/zh/compare.avif">
  <img src="docs/media/zh/compare.webp" alt="动图：原文和中文 PDF 左右并排，悬停时两侧对应段落同时标出，滚动时按段落对齐，再切到逐段双语视图">
</picture>

### 边读边查

选中文字弹出工具条，高亮、翻译、解释、提问都有单键。按住 ⌥ 点一段，旁边显示这一段的原文；鼠标停在引用上，显示是哪一篇，库里已有的直接打开。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/read.webp">
  <source type="image/avif" srcset="docs/media/zh/read.avif">
  <img src="docs/media/zh/read.webp" alt="动图：选中文字后弹出工具条并高亮；按住 Option 点段落显示原文；鼠标停在引用上显示参考文献">
</picture>

### 论文对话

对着论文提问，关键事实带出处，点一下跳到论文里的那一段。在原文里找不到的引文会标出来，提醒你核对。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/chat.webp">
  <source type="image/avif" srcset="docs/media/zh/chat.avif">
  <img src="docs/media/zh/chat.webp" alt="动图：问为什么点积要除以根号 d_k，回答里带页码出处，点出处后 PDF 跳到对应段落">
</picture>

### 精读和发表信息

精读用一页讲清问题、方法、创新点、结果和局限；信息面板里有会议或期刊、CCF 等级、页码和被引次数。

<p align="center"><img src="docs/media/panels.webp" width="700" alt="左：AI 精读面板，列出一句话总结、问题、方法、创新点、关键结果和局限；右：信息面板，显示 NeurIPS 2017、CCF A 类、页码和被引次数"></p>

### 快速查找

⌘K 按标题、作者或拼音首字母找论文，也找得到正文里的一句话，回车直接翻到那一处。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/find.webp">
  <source type="image/avif" srcset="docs/media/zh/find.avif">
  <img src="docs/media/zh/find.webp" alt="动图：按 ⌘K，输入 zyl 找到《注意力就是你所需要的一切》；输入 action chunking 搜全库正文，回车翻到那一处">
</picture>

### 星图和书架

星图画出库里的论文谁引用了谁，还有共同作者和内容相近的关系。全部在本机计算。

<p>
<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/stars.webp">
  <source type="image/avif" srcset="docs/media/zh/stars.avif">
  <img src="docs/media/zh/stars.webp" alt="动图：深色星图里，停在一颗星上只显示它的引用关系，点一下列出引用和被引">
</picture>
</p>

书架和列表可以按文件夹、会议或期刊、年份等分组，封面角上盖着会议的印。

<img src="docs/media/venues.webp" alt="书架按会议分组：RSS 六篇，NeurIPS 五篇，每本封面右上角有会议和年份的朱印">

### 领域追踪

为你关注的研究方向搜索最近的论文、官方博客和新模型，由 Codex 挑出值得读的，写好中文标题、一句话总结和推荐理由。

追踪一个文件夹时不用填关键词。三种办法同时找：Codex 读里面的论文，归纳出关键词去匹配；Codex 按意思联网搜索；按内容和引用关系找相似的论文。最后按文件夹写明的“收什么、不收什么”来挑。

方向和文件夹保持同步：文件夹里的论文多了，关键词跟着补充；在哪边改名，另一边都跟着改；从追踪里加入的论文直接放进这个文件夹。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/radar.webp">
  <source type="image/avif" srcset="docs/media/zh/radar.avif">
  <img src="docs/media/zh/radar.webp" alt="动图：选一个研究方向，点「搜索近期精选」，列出挑选出的论文和推荐理由">
</picture>

### 四时与深色

案头的远山跟着时间走，深色外观用的是同一套纸墨配色。

<img src="docs/media/hours.webp" alt="案头的四个时辰：晨、昼、暮、夜">

<img src="docs/media/dark.webp" alt="书架的浅色和深色外观，斜着拼在一起">

## 从源码构建

```bash
./scripts/build_app.sh            # 生成 build/XYZ PaperReader.app
./scripts/build_app.sh universal  # 同时支持 Apple 芯片与 Intel
```

需要 Xcode Command Line Tools（Swift 5.10+），macOS 14 及以上。

运行测试：装了 Xcode 时用 `swift test`；只装了 Command Line Tools 时要指定 SDK 和插件路径：

```bash
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

发布新版本：`./scripts/release.sh 1.4.0 "更新说明"`，会依次跑测试、打包、推送并发布到 GitHub Releases；先加 `--check` 可以只检查、不发布。

`swift build --product prtool` 会编译一个命令行调试工具，用法写在 [main.swift](Sources/prtool/main.swift) 开头。

## 许可证

[MIT](LICENSE)。内置的 KaTeX（`Resources/web/vendor/katex`）使用其自带的 MIT 许可证。
