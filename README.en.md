<sub>[← Back to XYZ Suite](https://github.com/jasminethurder/XYZ-Suite)</sub>

<div align="center">

<img src="docs/media/icon.png" width="116" alt="XYZ PaperReader icon">

# XYZ PaperReader

A native macOS paper reader: paste an arXiv link, get a Chinese PDF that keeps the original layout, read the two side by side, and ask questions as you go.

[简体中文](README.md) · **English**

[**Download**](https://github.com/jasminethurder/XYZ-PaperReader/releases/latest) · [Install](#install) · [Basic use](#basic-use) · [Demo](#demo) · [Build from source](#build-from-source)

</div>

<p>
<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/home.webp">
  <source type="image/avif" srcset="docs/media/en/home.avif">
  <img src="docs/media/en/home.webp" alt="Animation: the mountains on the desk go from dawn to night; the shelf shows a cover for every paper; clicking one opens the book for reading">
</picture>
</p>

> The app's interface is in Simplified Chinese, and it translates papers from English into Chinese. Menu and button names below are given in Chinese with an English gloss.

Written in SwiftUI and PDFKit. Translation, close reading and chat call models through the Codex installed on your Mac, using your own ChatGPT / Codex subscription. Papers, translations, notes and annotations live in a folder you choose, one subfolder per paper.

> This app used to be called Paper Reader, and versions up to 1.3.0 carry the old name. The new name does not affect existing libraries or settings.

## Features

- **Import**: arXiv links, paper pages, technical reports, blog posts, local PDFs and LaTeX projects.
- **Translation**: translates the LaTeX source and recompiles it, so the Chinese PDF keeps the layout, math and figures. PDFs without source, including scans, also get a Chinese PDF, with the translation set in the original positions. Supplementary material is translated too.
- **Reading**: original, Chinese, side by side and paragraph-by-paragraph bilingual modes, with paragraphs aligned side by side; selection translation, citation cards, tabs, highlights and notes.
- **Close reading and chat**: one page on the problem, method and limitations; key facts in chat answers carry their source, and a click jumps to it. Add other papers or a whole folder to ask about them together.
- **Automatic filing**: new papers go into the folder that fits; once enough papers share a direction, they get a new folder of their own. Every step can be undone.
- **Find papers online**: describe what you want in one sentence; Codex searches the web, each result is checked against arXiv, and you pick what to add.
- **Research radar** (领域追踪): right-click a folder to follow that field and get new papers like the ones in it, or describe a direction in one sentence. Sources are arXiv, Hugging Face and official blogs.
- **Library**: folders, tags and ⌘K search over everything; venue, CCF rank and citation counts; citations in GB/T 7714, APA and BibTeX.
- **Sync between Macs**: entries, notes, annotations, chats and translation text through iCloud Drive. Off by default.

## Install

1. Download the zip from [Releases](https://github.com/jasminethurder/XYZ-PaperReader/releases/latest), unzip it and drag the app into Applications. It runs on Apple Silicon and Intel and needs macOS 14 or later.
2. The app is not notarized by Apple, so macOS blocks it on first launch: double-click it once, then click "Open Anyway" at the bottom of System Settings → Privacy & Security. Or run `xattr -dr com.apple.quarantine "/Applications/XYZ PaperReader.app"` in Terminal (if you upgraded from 1.3.0 or earlier, the file may still be called `Paper Reader.app`).
3. Install and log in to Codex: `npm install -g @openai/codex && codex login`. The ChatGPT desktop app's own codex works too. Without Codex you can still import, read and organize papers. Settings → Codex → 一键检查 (Check) tells you what is missing.
4. (Recommended) Install TeX for Chinese PDFs: `brew install --cask mactex-no-gui`, or install Tectonic with one click in Settings → 排版 (Typesetting). Without TeX, papers with LaTeX source only have the bilingual view; PDFs without source are not affected.

When a new version is out, 更新 (Update) appears at the bottom of the sidebar; one click installs it.

## Basic use

1. Click + at the top right and paste an arXiv link. The PDF and source are downloaded, then translated and summarized by default.
2. Open the paper and switch between original, Chinese, side by side and bilingual with ⌘1 – ⌘4.
3. Select text for a toolbar that highlights, translates, explains or asks.
4. Right-click a folder and choose 追踪这个领域的新论文 (Follow this field) to start looking right away. Or click + next to 领域追踪 (Research radar) in the sidebar to add a direction, then 搜索近期精选 (Find recent picks).
5. To fill out a field, press ⌥⌘N to have Codex find papers, or right-click a folder to search for more papers like the ones in it.
6. If automatic filing gets something wrong, right-click the folder, choose 编辑 (Edit) and say what belongs in it and what does not; later papers follow that. You can also drag a paper to another folder.

| Action | Shortcut |
| --- | --- |
| Quick search: papers, folders, commands, full text | ⌘K |
| Have Codex find papers online | ⌥⌘N |
| Switch reading mode | ⌘1 – ⌘4 |
| Peek at a paragraph in the other language | ⌥-click the paragraph |
| Back / forward (after following a link or a TOC entry) | ⌘[ / ⌘] |
| Focus reading | ⇧⌘F |
| Copy citation (GB/T 7714) | ⇧⌘C |
| Full list of shortcuts | ⌘/ |

## Data and privacy

- The library lives in `~/PaperReader Library` by default; you can change it in Settings. Sync is not a backup, so back up a library that matters, and do not place the whole library in a cloud folder.
- For translation, close reading and chat, the paper's content is sent to the model through Codex. Automatic filing sends titles, abstracts and folder names; you can turn it off in Settings → 通用 (General).
- When Codex searches for papers online, it is given your sentence, the folder's name and description, and the titles of the public papers in it. Titles of locally imported papers, which may be unpublished, are left out. The results are then matched against your existing folders; that step does not search the web and sends the same data as automatic filing.
- When you follow a folder, the titles and abstracts of the public papers in it are sent to the model through Codex, and their arXiv numbers are sent to [Semantic Scholar](https://www.semanticscholar.org) to find similar papers. The numbers of papers you marked as not interesting are sent too, as counterexamples. Locally imported papers are not used when looking for new ones. You can turn off the similar-paper search when editing the direction.
- To look up publication details, the arXiv number is sent to [OpenAlex](https://openalex.org); without a result, the title and first author are sent to [Crossref](https://www.crossref.org) and [OpenReview](https://openreview.net). No account or email is sent, and it can be turned off in Settings → 通用 (General). Local papers without an arXiv number or DOI are only looked up one by one, after you confirm. Results can be wrong; check the official site before relying on them.

## Demo

> The animations are real screen recordings with the waiting cut out; the sample library contains only public papers. They are recorded and edited by the scripts in [scripts/demo](scripts/demo).

### One-click import

Paste an arXiv link; the PDF and LaTeX source are downloaded, the venue is recognized, and you can start reading as soon as they arrive. Technical reports, blog posts and local PDFs can be imported too.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/import.webp">
  <source type="image/avif" srcset="docs/media/en/import.avif">
  <img src="docs/media/en/import.webp" alt="Animation: paste an arXiv link and click Add; the PDF and source download, NeurIPS 2017 shows up in the list, and translation runs in the background">
</picture>

### One-click translation

Codex translates the LaTeX source and XeLaTeX recompiles it into a Chinese PDF that keeps the original layout, math and figures. This 15-page paper has 88 paragraphs; translating and typesetting it took about a minute.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/translate.webp">
  <source type="image/avif" srcset="docs/media/en/translate.avif">
  <img src="docs/media/en/translate.webp" alt="Animation: 88 paragraphs are translated and recompiled into a Chinese PDF, followed by a scroll through its layout and citations">
</picture>

### Side-by-side reading

对照 (Side by side) puts the original and Chinese PDFs next to each other, scrolls them paragraph by paragraph, and marks the paragraph under the pointer on both sides; 双语 (Bilingual) shows English and Chinese paragraph by paragraph.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/compare.webp">
  <source type="image/avif" srcset="docs/media/en/compare.avif">
  <img src="docs/media/en/compare.webp" alt="Animation: original and Chinese PDF side by side, with matching paragraphs marked on hover and kept aligned while scrolling, then the bilingual view">
</picture>

### Looking things up while you read

Select text and a toolbar appears, with single-key shortcuts to highlight, translate, explain or ask. ⌥-click a paragraph to see the original next to it; hover over a citation to see which paper it is, and open it if it is already in your library.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/read.webp">
  <source type="image/avif" srcset="docs/media/en/read.avif">
  <img src="docs/media/en/read.webp" alt="Animation: a toolbar appears over selected text and highlights it; Option-clicking a paragraph shows the original; hovering over a citation shows the reference">
</picture>

### Paper chat

Ask about the paper you are reading. Key facts carry their source, and a click jumps to that paragraph. Quotes that cannot be found in the original are marked so you can check them.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/chat.webp">
  <source type="image/avif" srcset="docs/media/en/chat.avif">
  <img src="docs/media/en/chat.webp" alt="Animation: asking why the dot products are divided by the square root of d_k; the answer cites pages, and clicking one jumps to that paragraph in the PDF">
</picture>

### Close reading and publication details

The close-reading page covers the problem, method, contributions, results and limitations; the info panel shows the venue, CCF rank, pages and citation count.

<p align="center"><img src="docs/media/panels.webp" width="700" alt="Left: the close-reading panel with a one-line summary, problem, method, contributions, key results and limitations. Right: the info panel with NeurIPS 2017, CCF A, page numbers and citation count"></p>

### Quick search

⌘K finds papers by title, author or pinyin initials, and also a sentence in the text; press Return to jump right there.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/find.webp">
  <source type="image/avif" srcset="docs/media/en/find.avif">
  <img src="docs/media/en/find.webp" alt="Animation: pressing Command-K and typing zyl finds the Transformer paper by its Chinese title; typing action chunking searches the full text of the library, and Return jumps to the place">
</picture>

### Star map and shelf

The star map draws who cites whom in your library, plus shared authors and similar content. Everything is computed on your Mac.

<p>
<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/stars.webp">
  <source type="image/avif" srcset="docs/media/en/stars.avif">
  <img src="docs/media/en/stars.webp" alt="Animation: in the dark star map, hovering over a star shows only its connections, and clicking lists its references and citations">
</picture>
</p>

The shelf and the list can be grouped by folder, venue, year and more, and each cover carries the stamp of its conference.

<img src="docs/media/venues.webp" alt="The shelf grouped by conference: six RSS papers and five NeurIPS papers, each cover stamped with the venue and year">

### Research radar

For each research topic you follow, it finds recent papers, official blog posts and new models, and Codex picks the ones worth reading, with a Chinese title, a one-line summary and why it is recommended.

Following a folder needs no keywords from you. It searches in three ways at once: Codex reads the papers in the folder and works out keywords to match; Codex searches the web by meaning; and similar papers are found by content and citations. The picks are then judged by what the folder says it does and does not collect.

The direction and the folder stay in sync. As the folder grows, keywords are added; renaming either one renames the other; papers you add from the radar go straight into the folder.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/radar.webp">
  <source type="image/avif" srcset="docs/media/en/radar.avif">
  <img src="docs/media/en/radar.webp" alt="Animation: choose a topic, click Find recent picks, and browse the selected papers and why each is recommended">
</picture>

### Time of day and dark mode

The mountains on the desk follow the clock, and dark mode uses the same paper-and-ink palette.

<img src="docs/media/hours.webp" alt="The desk at four times of day: dawn, day, dusk and night">

<img src="docs/media/dark.webp" alt="The shelf in light and dark mode, joined along a diagonal">

## Build from source

```bash
./scripts/build_app.sh            # produces build/XYZ PaperReader.app
./scripts/build_app.sh universal  # Apple Silicon + Intel
```

Requires the Xcode Command Line Tools (Swift 5.10+) and macOS 14 or later.

To run the tests, use `swift test` if you have Xcode. With only the Command Line Tools, pass the SDK and the plugin path:

```bash
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

To release a version, run `./scripts/release.sh 1.4.0 "notes"`: it runs the tests, packages the app, pushes, and publishes to GitHub Releases. With `--check` it only checks and packages.

`swift build --product prtool` builds a command-line debugging tool; its usage is at the top of [main.swift](Sources/prtool/main.swift).

## License

[MIT](LICENSE). The bundled KaTeX (`Resources/web/vendor/katex`) is under its own MIT license.
