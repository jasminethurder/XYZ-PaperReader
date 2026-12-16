<div align="center">

<img src="docs/media/icon.png" width="116" alt="Paper Reader icon">

# Paper Reader

A native macOS paper reader: paste an arXiv link, get a Chinese PDF that keeps the original layout, read the two side by side, and ask questions as you go.

[简体中文](README.md) · **English**

[**Download 1.3.0**](https://github.com/jasminethurder/paper-reader/releases/latest) · [What's new](#whats-new-in-130) · [Demo](#demo) · [Install](#install) · [Features](#features) · [Shortcuts](#keyboard-shortcuts) · [Build from source](#build-from-source)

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

## What's new in 1.3.0

- **One-click updates**: the app checks for a new version once a day; one click downloads it, replaces the app and reopens it. This starts with 1.3.0, so older versions need to be replaced by hand one last time.
- **Sync between Macs**: papers, folders, tags, reading positions, notes, annotations, chats, summaries and translation text sync through iCloud Drive or any other synced folder. Off by default; turn it on in Settings → 同步 (Sync).
- **Research directions from one sentence**: write what you care about and what you don't, and Codex fills in the keywords, arXiv categories and sources. Existing directions can be changed the same way. Nothing is saved until you confirm.
- **One-click venue lookup** for the whole library. Papers already looked up are marked and skipped by default, and newly added arXiv papers go through all sources automatically.
- **One-click Codex check**: finds the Codex installations on this Mac and says what is missing and how to fix it, including when Codex is installed but not logged in.

It also fixes papers that failed to recompile, stray "px" text in Chinese PDFs, and new models not showing up after a Codex update. The full list and upgrade notes are in [Release 1.3.0](https://github.com/jasminethurder/paper-reader/releases/tag/v1.3.0) (in Chinese); earlier versions are under [Releases](https://github.com/jasminethurder/paper-reader/releases).

## Demo

> These are real screen recordings of the app. The waits for downloads, translation and answers are cut out, and the cursor, camera moves and captions are added in editing. The sample library contains only public papers. Everything is recorded and edited by the scripts in [scripts/demo](scripts/demo).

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

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/en/radar.webp">
  <source type="image/avif" srcset="docs/media/en/radar.avif">
  <img src="docs/media/en/radar.webp" alt="Animation: choose a topic, click Find recent picks, and browse the selected papers and why each is recommended">
</picture>

### Time of day and dark mode

The mountains on the desk follow the clock, and dark mode uses the same paper-and-ink palette.

<img src="docs/media/hours.webp" alt="The desk at four times of day: dawn, day, dusk and night">

<img src="docs/media/dark.webp" alt="The shelf in light and dark mode, joined along a diagonal">

## Install

1. Download `PaperReader-1.3.0-macOS-universal.zip` from [Releases](https://github.com/jasminethurder/paper-reader/releases/latest), unzip it and drag `Paper Reader.app` into Applications. It runs on Apple Silicon and Intel and needs macOS 14 or later.
2. The app is not notarized by Apple, so macOS blocks it on first launch. Run `xattr -dr com.apple.quarantine "/Applications/Paper Reader.app"` in Terminal, or double-click the app once and then click "Open Anyway" at the bottom of System Settings → Privacy & Security.
3. Install and log in to Codex: `npm install -g @openai/codex && codex login`. The ChatGPT desktop app's own codex works too. Without Codex you can still import, read and organize papers, but not translate, summarize or chat.
4. (Recommended) Install TeX for Chinese PDFs: `brew install --cask mactex-no-gui`, or install Tectonic with one click in the app under Settings → 排版 (Typesetting). Without TeX, only the paragraph-by-paragraph bilingual web view is generated.

When a new version is out, 更新 (Update) appears at the bottom of the sidebar; one click installs it. You can also use Paper Reader → 检查更新… (Check for updates) in the menu bar. Only the GitHub release page is queried, and the daily check can be turned off in Settings → 通用 (General).

The app reads `PATH` and `HTTPS_PROXY` from your login shell, so a codex installed through nvm and a proxy configured in your terminal both work.

## Features

Open a section for the details.

<details>
<summary><b>Desk, shelf and star map</b>: the landscape, book jackets, citation links and two looks</summary>

When no paper is open, the right side shows one of three pages; ⌥⌘1 – ⌥⌘3 switches between them at any time:

- Desk (案头): distant mountains that follow the time of day (dawn, day, dusk, night), with 继续阅读 (Continue reading) and a field for adding papers
- Shelf (书架): every paper gets a generated book jacket (always the same one for a given paper; the first page can be used instead), with its conference or journal stamped in the corner. Opening a paper opens the book. Size is adjustable, and the shelf can be grouped by folder, venue and so on
- Star map (星图): how the papers in your library relate. Citations come from the references in the LaTeX source or the PDF, plus shared authors and similar content. Hover over a star to see what it is connected to, click for a list, double-click to open. Everything is computed locally and cached in the app's own folder
- Appearance (Settings → 外观): 纸墨 (Paper and ink) or 系统原色 (System colors). Motion can be full, minimal or off, follows the system's Reduce Motion setting, and ambient animation pauses while the window is not visible. The landscape and the jackets can be changed or turned off

</details>

<details>
<summary><b>Reading</b>: four modes, paragraph alignment, peeking at the other language, selection toolbar, tabs, citation cards, page colors</summary>

- Four reading modes: original / Chinese PDF / side by side / paragraph-by-paragraph bilingual (rendered as a web page, with math, figures and cross-references). Each paper remembers the mode and zoom you last used
- Side-by-side mode aligns paragraphs: translation units locate each paragraph in both PDFs, and scrolling interpolates between paragraphs (works with two-column layouts too). Hovering over a paragraph marks its counterpart on the other side; clicking one flashes the matching paragraph
- Peek at the other language (看译文 / 看原文): to check the original wording while reading Chinese, or when the English gets hard, select text and press V, or ⌥-click a paragraph; the same paragraph pops up in the other language. It comes from the existing translation, with math typeset as usual, and no model is called
- Selection toolbar: appears when you select text, with five highlight colors, underline, translate, explain, ask, add to notes and copy (line breaks joined automatically), each with a single-key shortcut
- Tabs: a paper opened from the list first takes a preview tab, which stays only if you actually read it. Switching tabs keeps each paper's position, mode and zoom, and tabs are restored after a restart
- Citation card: hover over a citation to see the reference itself. If the paper is already in your library you can open it (its one-line summary is shown); one with an arXiv number can be added in one click; otherwise search arXiv by its title
- PDF reading: table of contents and thumbnail sidebar, go to page, one-click back after following a link, hover previews for figure and equation links, find (match count, next / previous, also matches text broken across lines)
- Page colors: original, sepia, green, gray and night; focus reading (专注阅读, ⇧⌘F) hides the sidebar and the list
- Selection translation in a popover that follows the selection, with an optional "translate on select"; annotations are edited in a small popover next to the mark
- Reading position is saved automatically (down to the position within a page, including the bilingual view), and reading progress shows in the list; 继续阅读 (Continue reading) on the start page lists the papers you are in the middle of
- Open a paper in a new window (double-click a row or use the context menu) to read two papers side by side

</details>

<details>
<summary><b>Annotations and notes</b>: highlights, notes, export, and page references that link back to the PDF</summary>

- Annotations: highlight / underline / note (stored as JSON; the PDF is not modified), with undo and redo, filtered by color, text or whether they have a note. Export them to your notes, to Markdown, or to a separate annotated PDF that Preview and Acrobat can read
- Notes: edit / split / preview; "第 N 页" (page N) references in the preview link back to the PDF

</details>

<details>
<summary><b>Import and translation</b>: arXiv, web pages and local PDFs, the translation pipeline and queue</summary>

- Web import: paste a link to a technical report, blog post or other web page; the article (title, authors, date, sections, images, links to videos and interactive charts, tables, BibTeX) is extracted and typeset as the original PDF. After translation you get a Chinese PDF in the same layout plus the bilingual view, and side-by-side mode aligns paragraphs here too. If the link is itself a PDF, or the page links to the paper's PDF / arXiv version, the paper itself is used
- Web-imported papers get two more reading modes: 网页 (Web) opens the original site inside the app (interactive charts and videos work; needs a network connection), and 网页翻译 (Web translation) inserts the translation under each paragraph of the original page, switchable between bilingual and Chinese only
- Translation pipeline: expand `\input` → split into paragraphs → protect math / citations / labels with `[[Mn]]` placeholders → glossary → concurrent batch translation → validation and retries → compile; if compilation fails, the paragraphs causing errors are reverted to the original text and it compiles again
- Translation queue: limit how many papers translate at once (Settings → 翻译 / Translation); the rest wait in line. The task center can pause / resume and reorder tasks, and retry failed ones with one click
- When the arXiv API refuses requests (HTTP 403 / 429), the app pauses it for 30 minutes and meanwhile uses [OpenAlex](https://openalex.org) and arXiv's official RSS for the research radar, OpenAlex for the search box, and the abstract page for metadata when adding a paper, then switches back automatically. API requests are always queued, one at a time and at least 3 seconds apart. Search terms are sent to OpenAlex only when a fallback is used, without any account or email (looking up publication details sends arXiv numbers separately; see Library)

</details>

<details>
<summary><b>AI</b>: close reading, paper chat and research radar</summary>

- AI close reading (contributions, method, experiments, limitations, terminology, reading tips), streamed as it is written
- Paper chat: models and reasoning effort come from Codex's model list, and web search is available; select text in the PDF and press A, or right-click and choose "Ask Codex". Key facts in an answer carry their source: click one to jump to the sentence in the PDF (or to the matching translated paragraph when you are reading the Chinese PDF). Quotes that cannot be found in the original are marked so you can check them. Each paper can have several conversations, questions can be edited and sent again (the original conversation is kept), answers can be regenerated with another model, and the usage of each turn is shown
- Research radar (领域追踪): keep the research directions you follow in the sidebar (three by default: embodied / agentic robotics, VLA / world action models, frontier LLMs; keywords, arXiv categories and feeds are all editable). To add or change a direction you can write just one sentence: Codex fills in the fields, new sources are checked, and nothing is saved until you confirm. 搜索近期精选 (Find recent picks) collects recent work from arXiv, Hugging Face daily papers (with upvotes), official blog RSS feeds, new models from HF organizations (DeepSeek, Kimi, Qwen, …) and news pages without RSS (such as Anthropic's, dated via the sitemap); Codex picks what is worth reading and writes a Chinese title, a one-line summary and why it is recommended (optionally searching the web for new model releases). Without Codex, items are ranked by keywords, popularity and recency. Each item can be added to the library, added and translated, saved for later, or dismissed (never recommended again). A topic overview (领域综述) uses the papers on that topic in your library plus the recent picks to map out the main approaches, latest progress, your reading coverage and what to read next

</details>

<details>
<summary><b>Library</b>: quick search, folders, auto-organize, publication details, citations and filters</summary>

- Quick search (⌘K): find papers by title, author or pinyin (full or initials), jump to folders and run commands (switch mode, open the notes panel, recompile the Chinese PDF and so on). It also searches the text, translations, summaries, notes, annotations and chats of the whole library, and opening a result jumps to that sentence. Paste a link to add a paper
- Folders: nestable; All Papers is split into sections by folder (or by venue, year, reading status or arXiv category), and section headers collapse. Drag a paper onto a folder to move it, or hold ⌥ to add it there as well; moves and folder deletions can be undone, and deleting a folder never deletes papers
- Auto-organize (自动归类): Codex suggests a folder for each unfiled (or selected) paper from its title and abstract, preferring existing folders. You can state how you want them split, then preview and edit the plan; nothing changes until you click 应用 (Apply), and it can be undone in one step
- Library management: tags, reading status, stars, ratings, search, arXiv search, local PDF import, clipboard detection; papers whose download did not finish last time can be resumed at launch
- Publication details: shows the conference or journal each paper appeared in, the year and its CCF rank (the 7th edition of 2026; Findings, workshop and short papers outside the main track are not ranked). The info panel adds the full name, volume / issue / pages, citation count and the publication page, and everything can be edited by hand. Preprints show the year as before
  - The app first looks at the arXiv comments and the paper's first page, on your Mac; then it asks [OpenAlex](https://openalex.org) by arXiv number, and for newly added arXiv papers without a result asks [Crossref](https://www.crossref.org) and [OpenReview](https://openreview.net) by title and first author. No account or email is sent, and it can be turned off in Settings → 通用 (General)
  - One-click lookup covers papers not looked up yet, papers still without a venue, or all of them. It is in the context menu, the 论文 (Paper) menu, ⌘K and Settings → 通用. Venues you set by hand are never overwritten
  - Local papers without an arXiv number or DOI are never looked up automatically and are left out of the one-click lookup: only after you click 重新查询 (Look up again) on a paper and confirm are its title and first author sent to Crossref and OpenReview
  - The result can be incomplete or wrong; check the conference or journal site before relying on it for submissions or evaluations
- Copy citations: GB/T 7714, APA and BibTeX, for one or several papers at once; published papers are cited by venue, and the arXiv version is available too
- List filters (year, venue, CCF rank, published or not, reading status, translated or not, rating, starred); a search plus filters can be saved as a smart collection in the sidebar
- Sync between Macs (Settings → 同步, off by default): every Mac keeps its own full library, and the sync folder (iCloud Drive by default) holds only small exchange files
  - Synced: entries, folders, tags, ratings, reading state and position, notes, annotations, chats, summaries, glossary and translation text. Opening an arXiv paper on another Mac downloads the same version of the original, and the Chinese PDF can be typeset there from the synced text without translating again
  - Not synced: local PDFs you imported, translated Chinese PDFs, settings and the Codex login
  - If the same note was edited on two Macs, the newer one wins and the other is kept in the paper's 冲突副本 folder. Deletions sync too, and go to the Trash on the other Mac. Sync is not a backup, and the library itself should not be placed in a cloud folder

</details>

## Keyboard shortcuts

Press ⌘/ in the app for the full list.

| Action | Shortcut |
| --- | --- |
| Quick search: papers, folders, commands, full text | ⌘K |
| Desk, shelf, star map | ⌥⌘1 – ⌥⌘3 |
| Switch reading mode (original / Chinese / side by side / bilingual; web-imported papers also have Web / Web translation) | ⌘1 – ⌘4 (⌘5, ⌘6) |
| Next / previous tab; close tab / close window | ⌃⇥, ⌃⇧⇥; ⌘W, ⇧⌘W |
| Go to page | ⌘L |
| Back / forward (after following a link or a TOC entry) | ⌘[ / ⌘] |
| Table of contents and thumbnails, focus reading | ⌥⌘T, ⇧⌘F |
| Page down / up, small scroll steps (when the PDF has focus) | Space, ⇧Space / J, K |
| Find, next, previous | ⌘F, ⌘G, ⇧⌘G |
| With text selected: highlight, underline, translate, explain, ask, add to notes, copy, peek at the other language | 1 – 5, U, T, E, A, N, C, V |
| Peek at a paragraph in the other language | ⌥-click the paragraph |
| Highlight, translate selection (any time); undo / redo annotations | ⇧⌘H, ⇧⌘Y; ⌘Z, ⇧⌘Z |
| Copy citation (GB/T 7714) | ⇧⌘C |
| Open in new window | ⌥⌘O |

The library lives in `~/PaperReader Library` by default (you can change it in Settings), one folder per paper.

## Build from source

```bash
./scripts/build_app.sh            # produces build/Paper Reader.app
./scripts/build_app.sh universal  # Apple Silicon + Intel
```

Requires the Xcode Command Line Tools (Swift 5.10+) and macOS 14 or later. If only the Command Line Tools are installed, the script automatically uses an older macOS SDK from them (SwiftUI in the macOS 27 SDK needs the macro plugins that ship with Xcode).

Run the tests:

```bash
# With only the Command Line Tools, pass the SDK and the Swift Testing plugin path; with Xcode, plain `swift test` works
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

## Debugging tools

```bash
swift build --product prtool
.build/debug/prtool fetch https://arxiv.org/abs/1706.03762 /tmp/p
.build/debug/prtool segment /tmp/p
.build/debug/prtool build /tmp/p --fake      # no model calls, typesetting only
.build/debug/prtool rebuild /tmp/p           # recompile the Chinese PDF only (no retranslation)
.build/debug/prtool translate /tmp/p --effort low
.build/debug/prtool align /tmp/p             # paragraph alignment for side-by-side mode (needs original.pdf and translated.pdf)
.build/debug/prtool paragraphs /tmp/p        # paragraph map: where each paragraph sits in both PDFs (used for hover linking and peeking)
.build/debug/prtool refs /tmp/p/original.pdf # the reference entry behind each citation link
.build/debug/prtool chat /tmp/p "question"   # paper chat: checks whether the quotes in the answer can be found in the original PDF (calls Codex, saves nothing)
.build/debug/prtool find <library dir> <phrase>   # the full-text search behind ⌘K
.build/debug/prtool venue 1706.03762         # publication details: arXiv comments / journal reference, OpenAlex, Crossref (--openreview also asks OpenReview)
.build/debug/prtool graph <library dir>      # the data behind the star map: numbers found in the references and the links between papers (read-only, offline)
.build/debug/prtool radar vla --days 14      # research radar: collect and rank by rules (vla / llm / agentic; --posts shows only posts and new models, --prompt prints the AI curation prompt)
.build/debug/prtool organize <library dir>   # dry run of auto-organize: prints Codex's plan for unfiled papers, changes nothing (--prompt prints the prompt only)
scripts/demo/make_demo.sh                    # re-record and re-edit the animations and screenshots in this README (see scripts/demo/README.md, in Chinese)
```

## License

[MIT](LICENSE). The bundled KaTeX (`Resources/web/vendor/katex`) is under its own MIT license.
