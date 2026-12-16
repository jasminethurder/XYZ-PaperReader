<div align="center">

<img src="docs/media/icon.png" width="116" alt="Paper Reader 图标">

# Paper Reader

macOS 原生论文阅读器：粘贴 arXiv 链接，得到保留原版式的中文 PDF，对照着读，边读边问。

**简体中文** · [English](README.en.md)

[**下载 1.3.0**](https://github.com/jasminethurder/paper-reader/releases/latest) · [更新内容](#130-更新内容) · [演示](#演示) · [安装](#安装) · [主要功能](#主要功能) · [快捷键](#快捷键) · [从源码构建](#从源码构建)

</div>

<p>
<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/home.webp">
  <source type="image/avif" srcset="docs/media/zh/home.avif">
  <img src="docs/media/zh/home.webp" alt="动图：案头的远山从早晨变到夜晚；切到书架，每篇论文有自己的封面；点一本，书翻开就能读">
</picture>
</p>

用 SwiftUI 和 PDFKit 写成。翻译、精读和对话通过本机的 Codex 调用模型，用的是你自己的 ChatGPT / Codex 订阅；论文、译文、笔记和标注都存在你选的文件夹里，每篇一个子文件夹。

## 1.3.0 更新内容

- **一键更新**：每天自动看一次有没有新版本，有的话点一下就下载、替换、重新打开。从 1.3.0 开始有这个功能，更早的版本要手动换上这一版。
- **多台 Mac 同步**：经 iCloud 云盘或别的同步文件夹，同步论文条目、文件夹、标签、阅读位置、笔记、标注、对话、总结和译文文字。默认关闭，在设置 → 同步里打开。
- **一句话建追踪方向**：写一句你关心什么、不关心什么，Codex 填好关键词、arXiv 分类和来源；已有的方向也能用一句话修改。确认后才保存。
- **一键检索会议和期刊**：给整个文献库查发表信息，查过的有标记，默认跳过。新加的 arXiv 论文会自动把几个来源都查一遍。
- **一键检查 Codex**：找出这台 Mac 上的 Codex，说明缺什么、怎么补；装了但没登录时会直接提示。

还修复了一些论文「重新编译」失败、中文 PDF 里多出「px」小字、Codex 更新后看不到新模型等问题。完整列表和升级注意见 [Release 1.3.0](https://github.com/jasminethurder/paper-reader/releases/tag/v1.3.0)，更早的版本见 [Releases](https://github.com/jasminethurder/paper-reader/releases)。

## 演示

> 动图都是 App 的真实录屏：剪掉了等待下载、翻译和回答的部分，光标、镜头和字幕是剪辑时加的。示例文献库里都是公开论文。录制和合成由 [scripts/demo](scripts/demo) 里的脚本完成。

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

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/zh/radar.webp">
  <source type="image/avif" srcset="docs/media/zh/radar.avif">
  <img src="docs/media/zh/radar.webp" alt="动图：选一个研究方向，点「搜索近期精选」，列出挑选出的论文和推荐理由">
</picture>

### 四时与深色

案头的远山跟着时间走，深色外观用的是同一套纸墨配色。

<img src="docs/media/hours.webp" alt="案头的四个时辰：晨、昼、暮、夜">

<img src="docs/media/dark.webp" alt="书架的浅色和深色外观，斜着拼在一起">

## 安装

1. 从 [Releases](https://github.com/jasminethurder/paper-reader/releases/latest) 下载 `PaperReader-1.3.0-macOS-universal.zip`，解压后把 `Paper Reader.app` 拖进「应用程序」。支持 Apple 芯片和 Intel，需要 macOS 14 及以上。
2. 这个 App 没有经过 Apple 公证，第一次打开会被系统拦截。在终端运行 `xattr -dr com.apple.quarantine "/Applications/Paper Reader.app"`，或先双击一次，再到「系统设置 → 隐私与安全性」底部点「仍要打开」。
3. 安装并登录 Codex：`npm install -g @openai/codex && codex login`。装了自带 Codex 的 ChatGPT 桌面版也可以。没有 Codex 时仍然可以导入、阅读和管理论文，只是不能翻译、精读和对话。
4. （推荐）安装 TeX 用来生成中文 PDF：`brew install --cask mactex-no-gui`，或在 App 的设置 → 排版里一键安装 Tectonic。没有 TeX 时只生成逐段双语的网页视图。

之后有新版本时，侧边栏底部会出现「更新」，点一下即可；也可以用菜单栏「Paper Reader → 检查更新…」。只查询 GitHub 的发布页，可以在设置 → 通用里关掉自动检查。

App 会从登录 shell 读取 PATH 和 HTTPS_PROXY，所以通过 nvm 安装的 codex、终端里配置的代理都能用。

## 主要功能

点开看每一类的详细说明。

<details>
<summary><b>案头、书架、星图</b>：远山、书衣、引用关系，两种外观</summary>

没有打开论文时，右侧是三个页面，也可以按 ⌥⌘1 – ⌥⌘3 随时切换：

- 案头：远山随时辰变化（晨、昼、暮、夜），下面是「继续阅读」和添加论文的输入框
- 书架：每篇论文一张自动生成的书衣（按论文固定，也可以改用论文首页），封面角上是会议或期刊的印章；点开时书会翻开。大小可调，可以按文件夹、会议 / 期刊等分组
- 星图：文献库里的论文之间的联系。引用关系来自 LaTeX 源码或 PDF 里的参考文献，另有共同作者和内容相近；停在一颗星上看它和谁有关，点一下列出来，双击打开。全部在本机计算，提取结果缓存在 app 自己的目录
- 外观（设置 → 外观）：「纸墨」或「系统原色」两种风格；动效分完整、简洁、关闭，跟随系统的「减弱动态效果」，窗口看不见时环境动画自动暂停；远山和书衣都可以关掉或换掉

</details>

<details>
<summary><b>阅读</b>：四种模式、段落对齐、看译文和原文、选中工具条、标签页、引用卡片、页面颜色</summary>

- 四种阅读模式：原文 / 中文 PDF / 左右对照 / 逐段双语（网页渲染，支持公式、图、交叉引用）。每篇论文记住上次用的模式和缩放
- 左右对照按段落对齐：用翻译单元在两份 PDF 中定位段落，滚动时在段落之间插值（双栏排版也可用）。鼠标停在一段上，两侧对应的段落同时标出；点击一侧的段落，另一侧对应段落会闪一下
- 看译文 / 看原文：读中文时想核对原句、读原文时卡住了，选中后按 V，或按住 ⌥ 点段落，旁边弹出这一段的另一种语言。内容取自已有的译文，公式照常排版，不调用模型
- 选中工具条：选中文字后出现，五种颜色高亮、下划线、翻译、解释、提问、加入笔记、复制（自动合并断行），都有单键快捷键
- 标签页：在列表里点开的论文先占一个预览标签，真的读了才留下；切换标签时各自的位置、模式和缩放都在，重启后恢复
- 引用卡片：鼠标停在引用上，直接显示那条参考文献；库里已有的可以打开（带一句话总结），有 arXiv 编号的一键加入文献库，没有的按标题去 arXiv 找
- PDF 阅读：目录与缩略图侧栏、跳到指定页、点链接后一键返回、鼠标停在图表 / 公式链接上弹出目标位置预览、查找（计数、上一个 / 下一个，换行断开的词句也能找到）
- 页面颜色：原色、米黄、豆沙绿、浅灰、夜间；专注阅读（⇧⌘F）收起侧边栏和列表
- 划词翻译浮窗跟随选中位置，可开启「选中即翻译」；批注在标注旁弹出小窗编辑
- 自动保存阅读位置（精确到页内位置，双语视图也会记住），列表中显示阅读进度；启动页的「继续阅读」列出最近在读的论文
- 可在新窗口中打开论文（双击列表行或右键），两篇对着看

</details>

<details>
<summary><b>标注与笔记</b>：高亮、批注、导出，笔记里的页码能点回 PDF</summary>

- 标注：高亮 / 下划线 / 批注（存为 JSON，不修改 PDF），可撤销和重做，按颜色、文字、有无批注筛选；可导出到笔记、Markdown，或另存一份带标注的 PDF（用预览、Acrobat 都能看到）
- 笔记：编辑 / 分屏 / 预览，预览中的「第 N 页」可点击跳回 PDF

</details>

<details>
<summary><b>导入与翻译</b>：arXiv、网页、本地 PDF，翻译流水线和队列</summary>

- 网页导入：粘贴技术报告、博客等网页链接，提取正文（标题、作者、日期、章节、图片、视频与交互图表链接、表格、BibTeX），排成原文 PDF；翻译后生成同样版式的中文 PDF 与逐段双语对照，对照模式同样按段落对齐。链接本身是 PDF、或网页提供了论文 PDF / arXiv 版本时，直接用论文本身
- 网页导入的论文多两种阅读模式：「网页」在 app 内打开原网站（交互图表、视频都能用，需要联网）；「网页翻译」在原网页每段下面插入译文，可切换中英对照 / 仅中文
- 翻译流水线：展开 `\input` → 按段落切分 → 公式/引用/标签用 `[[Mn]]` 占位符保护 → 术语表 → 并发批量翻译 → 校验与重试 → 编译；编译出错时自动把出错段落回退为原文再编译
- 翻译队列：限制同时翻译的篇数（设置 → 翻译），其余排队；任务中心可暂停 / 继续、调整顺序，失败的任务可一键重试
- arXiv 接口被拒（HTTP 403 / 429）时：停 30 分钟不再请求，期间领域追踪改用 [OpenAlex](https://openalex.org) 和 arXiv 官方 RSS，搜索框改用 OpenAlex，添加论文改从摘要页取元数据；到时间自动恢复。平时所有接口请求排队进行、间隔 3 秒以上。只有用到备用来源时才会把检索词发给 OpenAlex，不带账号和邮箱（查发表信息会另外发送 arXiv 编号，见「文献管理」）

</details>

<details>
<summary><b>AI</b>：精读、论文对话、领域追踪</summary>

- AI 精读（创新点、方法、实验、局限、术语、阅读建议），流式输出
- 论文对话：模型与思考强度来自 Codex 的模型列表，可联网搜索；在 PDF 里选中文字按 A，或右键「问 Codex」。回答里的关键事实带出处，点一下跳到 PDF 里的原句（读中文 PDF 时跳到对应的译文段落）；在原文里找不到的引文会标出来，提醒你核对。每篇论文可以开多个对话，问题可以改了重发（原来的对话会保留），回答可以换模型重来，并显示每次的用量
- 领域追踪：侧边栏「领域追踪」里放你关注的研究方向（默认三个：具身智能 Agent、VLA / 世界动作模型、大模型前沿，可增删改关键词、arXiv 分类、订阅源）。新建或修改方向时可以只写一句话，由 Codex 填好各项，新来源会逐个核对能不能打开，确认后才保存。点「搜索近期精选」从 arXiv、Hugging Face 每日论文（带点赞数）、官方博客 RSS、HF 机构新模型（DeepSeek、Kimi、Qwen 等）、没有 RSS 的新闻页（如 Anthropic，用 sitemap 取日期）找最近的内容，由 Codex 挑出值得读的并写中文标题、一句话和推荐理由（可联网补充新模型发布）；没有 Codex 时按关键词、热度、新鲜度排序。每条可「加入文献库」「加入并翻译」「稍后读」「不感兴趣」（之后不再推荐）。「领域综述」根据文献库里这个方向的论文和近期精选，梳理技术路线、最新进展、你的阅读覆盖情况和接下来值得读的工作

</details>

<details>
<summary><b>文献管理</b>：快速查找、文件夹、自动归类、发表信息、复制引用、筛选</summary>

- 快速查找（⌘K）：按标题、作者、拼音（全拼或首字母）找论文，也能找文件夹、执行操作（切换模式、打开笔记面板、重新编译中文 PDF 等）；同时在整个文献库的正文、译文、精读、笔记、标注和对话里查找，点结果直接跳到那句话。粘贴链接可以直接添加论文
- 文件夹：可以嵌套；「全部论文」按文件夹分段显示（也可按会议 / 期刊、年份、阅读状态、arXiv 分类分组），点标题收起。把论文拖到文件夹就是移动，按住 ⌥ 则同时放入；移动和删除文件夹都可撤销，删除文件夹不会删论文
- 自动归类：Codex 根据标题和摘要给未归类（或选中）的论文建议文件夹，优先用已有的；可以先写要求（如「按方法分」），预览、修改后点「应用」才生效，可整体撤销
- 文献管理：标签、阅读状态、收藏、评分、搜索、arXiv 搜索、本地 PDF 导入、剪贴板检测；上次没下载完的论文启动时会提示继续
- 发表信息：标出每篇论文发表的会议或期刊、年份和 CCF 等级（2026 年第七版目录，正会长文以外的 Findings、Workshop、短文不标），信息面板里还有全称、卷期页码、被引次数和发表页面；可以手动改。预印本照常显示年份
  - 先在本机从 arXiv 备注和论文首页识别，再用 arXiv 编号查 [OpenAlex](https://openalex.org)；新加的 arXiv 论文没有结果时，用标题和第一作者查 [Crossref](https://www.crossref.org) 和 [OpenReview](https://openreview.net)。不带账号和邮箱，可以在设置 → 通用里关掉
  - 一键检索：给还没检索过的、还没有出处的或全部论文查一遍，在右键菜单「会议 / 期刊」、菜单栏「论文」、⌘K 或设置 → 通用里。查过的记为「已检索」，手动填过的出处不会被覆盖
  - 没有 arXiv 编号或 DOI 的本地论文不会自动联网查，也不在一键检索里；逐篇点「重新查询」并确认后，才把标题和第一作者发给 Crossref 和 OpenReview
  - 查到的信息可能不全或有误，投稿、评奖前请以会议或期刊官网为准
- 复制引用：GB/T 7714、APA、BibTeX，可以多选一起复制；已正式发表的按会议 / 期刊引用，也可以选 arXiv 版
- 列表筛选（年份、会议 / 期刊、CCF 等级、是否已发表、阅读状态、是否已翻译、评分、收藏），搜索词 + 筛选可存为侧边栏中的智能分类
- 多台 Mac 同步（设置 → 同步，默认关闭）：每台 Mac 各有一份完整的文献库，同步文件夹（默认在 iCloud 云盘）里只放交换用的小文件
  - 同步条目、文件夹、标签、评分、阅读状态和位置、笔记、标注、对话、总结、术语表、译文文字。在另一台 Mac 上打开 arXiv 论文时，自动下载同一版本的原文；中文 PDF 可以用同步来的译文在本机重新排版，不用重新翻译
  - 本地导入的 PDF、翻译出的中文 PDF、设置和 Codex 登录不同步
  - 两台 Mac 都改过同一篇笔记时，较新的生效，另一份存到论文文件夹的「冲突副本」里。删除会同步，另一台上是移到废纸篓。同步不是备份，也不要把整个文献库直接放进云盘

</details>

## 快捷键

在 app 里按 ⌘/ 看完整的快捷键表。

| 操作 | 快捷键 |
| --- | --- |
| 快速查找：论文、文件夹、操作、全文 | ⌘K |
| 案头、书架、星图 | ⌥⌘1 – ⌥⌘3 |
| 切换阅读模式（原文 / 中文 / 对照 / 双语；网页导入的论文还有 网页 / 网页翻译） | ⌘1 – ⌘4（⌘5、⌘6） |
| 下一个 / 上一个标签；关闭标签 / 关闭窗口 | ⌃⇥、⌃⇧⇥；⌘W、⇧⌘W |
| 跳到指定页 | ⌘L |
| 返回 / 前进（点链接、目录跳转之后） | ⌘[ / ⌘] |
| 目录与缩略图、专注阅读 | ⌥⌘T、⇧⌘F |
| 翻页 / 小步滚动（PDF 获得焦点时） | 空格、⇧空格 / J、K |
| 查找、下一个、上一个 | ⌘F、⌘G、⇧⌘G |
| 选中文字后：高亮、下划线、翻译、解释、提问、加入笔记、复制、看译文 / 原文 | 1 – 5、U、T、E、A、N、C、V |
| 看一段的译文或原文 | ⌥ 点击段落 |
| 高亮、划词翻译（随时可用）；撤销 / 重做标注 | ⇧⌘H、⇧⌘Y；⌘Z、⇧⌘Z |
| 复制引用（GB/T 7714） | ⇧⌘C |
| 在新窗口中打开 | ⌥⌘O |

文献库默认在 `~/PaperReader Library`（可在设置里更改），每篇论文一个文件夹。

## 从源码构建

```bash
./scripts/build_app.sh            # 生成 build/Paper Reader.app
./scripts/build_app.sh universal  # 同时支持 Apple Silicon 与 Intel
```

需要 Xcode Command Line Tools（Swift 5.10+），macOS 14 及以上。只装了 Command Line Tools 时，脚本会自动改用其中较旧的 macOS SDK（macOS 27 SDK 的 SwiftUI 需要 Xcode 自带的宏插件）。

运行测试：

```bash
# 只装了 Command Line Tools 时需要指定 SDK 与 Swift Testing 插件路径；装了 Xcode 直接 swift test 即可
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

## 调试工具

```bash
swift build --product prtool
.build/debug/prtool fetch https://arxiv.org/abs/1706.03762 /tmp/p
.build/debug/prtool segment /tmp/p
.build/debug/prtool build /tmp/p --fake      # 不调用模型，只测排版
.build/debug/prtool rebuild /tmp/p           # 只重新编译中文 PDF（不重新翻译）
.build/debug/prtool translate /tmp/p --effort low
.build/debug/prtool align /tmp/p             # 对照模式的段落对齐（需要 original.pdf 与 translated.pdf）
.build/debug/prtool paragraphs /tmp/p        # 段落地图：每一段在两份 PDF 里的位置（悬停对应、看译文用的就是它）
.build/debug/prtool refs /tmp/p/original.pdf # 引用链接对应的参考文献条目
.build/debug/prtool chat /tmp/p "问题"         # 论文对话：检查回答里的引文能不能在原文 PDF 里找到（会调用 Codex，不保存对话）
.build/debug/prtool find <文献库目录> <要找的话>    # ⌘K 的全文查找
.build/debug/prtool venue 1706.03762         # 查出处：arXiv 备注 / 期刊引用、OpenAlex、Crossref（--openreview 再查 OpenReview）
.build/debug/prtool graph <文献库目录>          # 星图的数据：参考文献里认出的编号、论文之间的联系（只读，不联网）
.build/debug/prtool radar vla --days 14      # 领域追踪：抓取并按规则排序（vla / llm / agentic，--posts 只看文章与新模型，--prompt 打印 AI 精选提示词）
.build/debug/prtool organize <文献库目录>       # 自动归类试运行：只打印 Codex 给未归类论文的方案，不改动文献库（--prompt 只看提示词）
scripts/demo/make_demo.sh                    # 重新录制、合成 README 里的动图和截图（说明见 scripts/demo/README.md）
```

## 许可证

[MIT](LICENSE)。内置的 KaTeX（`Resources/web/vendor/katex`）使用其自带的 MIT 许可证。
