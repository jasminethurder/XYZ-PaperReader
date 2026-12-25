import SwiftUI
import AppKit
import PaperCore

// MARK: - 数据

/// ⌘K 里的一条结果
struct QuickItem: Identifiable {
    enum Section: Int, CaseIterable {
        case add, papers, places, commands, text
        func title(searching: Bool) -> String {
            switch self {
            case .add: return "添加"
            case .papers: return searching ? "论文" : "最近阅读"
            case .places: return "文件夹与标签"
            case .commands: return "操作"
            case .text: return "全文"
            }
        }
    }
    var id: String
    var section: Section
    var symbol: String
    var color: Color = .secondary
    var title: String
    var subtitle: String = ""
    var trailing: String = ""
    var score: Double = 0
    /// 参数：是否按住 ⌘（论文在新窗口中打开）
    var run: (Bool) -> Void
}

/// 查找文献库里的文字。没有全文缓存的论文先在后台提取一次（和 AI 对话用的是同一份 fulltext.txt）
actor LibraryTextIndex {
    static let shared = LibraryTextIndex()
    /// 提取不出文字的论文（扫描件），本次运行不再重试
    private var empty: Set<String> = []

    func search(_ phrase: String, papers: [(id: String, files: PaperFiles)], found: @escaping @MainActor ([LibraryTextHit]) -> Void) async {
        guard LibraryTextSearch.isSearchable(phrase) else { return }
        var missing: [(id: String, files: PaperFiles)] = []
        for p in papers {
            if Task.isCancelled { return }
            let hits = LibraryTextSearch.search(phrase, paperId: p.id, files: p.files)
            if !hits.isEmpty { await found(hits) }
            if !empty.contains(p.id), !FileManager.default.fileExists(atPath: p.files.fulltext.path) { missing.append(p) }
        }
        for p in missing {
            await Task.yield()
            if Task.isCancelled { return }
            guard LibraryTextSearch.isLocal(p.files.originalPDF) else { continue }
            if PaperText.fullText(files: p.files).isEmpty { empty.insert(p.id); continue }
            let hits = LibraryTextSearch.search(phrase, paperId: p.id, files: p.files).filter { $0.source == .body }
            if !hits.isEmpty { await found(hits) }
        }
    }
}

@Observable
@MainActor
final class QuickOpenState {
    var query = "" { didSet { if query != oldValue { refresh() } } }
    private(set) var items: [QuickItem] = []
    var selected = 0
    private(set) var searchingText = false
    /// 键盘移动时滚动到选中项；鼠标悬停改选中项时不滚动
    var scrollTick = 0

    @ObservationIgnored let model: AppModel
    @ObservationIgnored let reader: ReaderActions?
    @ObservationIgnored let openPaperWindow: (String) -> Void
    @ObservationIgnored let openMain: () -> Void
    @ObservationIgnored let openSettings: () -> Void
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored private var textTask: Task<Void, Never>?
    @ObservationIgnored private var textHits: [QuickItem] = []
    @ObservationIgnored private static var pinyinCache: [String: (full: String, initials: String)?] = [:]

    init(model: AppModel, reader: ReaderActions?, openPaperWindow: @escaping (String) -> Void, openMain: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.model = model
        self.reader = reader
        self.openPaperWindow = openPaperWindow
        self.openMain = openMain
        self.openSettings = openSettings
        refresh()
    }

    var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + delta + items.count) % items.count
        scrollTick += 1
    }

    func run(command: Bool = false) {
        guard items.indices.contains(selected) else { return }
        let item = items[selected]
        close()
        item.run(command)
    }

    // MARK: 生成结果

    private func refresh() {
        textTask?.cancel()
        textHits = []
        selected = 0
        rebuild()
        scrollTick += 1
        let q = q
        searchingText = LibraryTextSearch.isSearchable(q)
        guard searchingText else { return }
        let papers = model.papers.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }.map { (id: $0.id, files: model.files($0.id)) }
        textTask = Task { [weak self] in
            // 打字时不逐键查全文
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            await LibraryTextIndex.shared.search(q, papers: papers) { [weak self] hits in
                guard let self, self.q == q else { return }
                self.append(hits)
            }
            guard !Task.isCancelled, let self, self.q == q else { return }
            self.searchingText = false
        }
    }

    private func append(_ hits: [LibraryTextHit]) {
        guard textHits.count < 60 else { return }
        for h in hits.prefix(3) {
            guard let p = model.paper(h.paperId) else { continue }
            let query = q
            textHits.append(QuickItem(id: "text:" + h.id, section: .text, symbol: Self.symbol(h.source), title: h.snippet, subtitle: Self.name(p), trailing: h.source.label,
                                      run: { [model, openMain] _ in
                                          openMain()
                                          let session = model.readerSession(for: p.id)
                                          switch h.source {
                                          case .body: session.ask(.find(query, translated: false))
                                          case .translation: session.ask(.find(query, translated: true))
                                          case .summary: session.ask(.tab(.summary))
                                          case .notes: session.ask(.tab(.notes))
                                          case .chat: session.ask(.tab(.chat))
                                          case .annotation: session.ask(.annotation(doc: h.doc ?? "original", id: h.annotationId ?? ""))
                                          }
                                          model.activateTab(p.id)
                                      }))
        }
        rebuild()
    }

    static func symbol(_ s: LibraryTextHit.Source) -> String {
        switch s {
        case .body: return "doc.text"
        case .translation: return "character.book.closed.zh"
        case .summary: return "sparkles"
        case .notes: return "note.text"
        case .annotation: return "highlighter"
        case .chat: return "bubble.left.and.text.bubble.right"
        }
    }

    static func name(_ p: Paper) -> String { p.shownTitle }

    private func match(_ q: String, _ fields: [(text: String, weight: Double)]) -> Double? {
        // 输入的是字母时，汉字也按拼音匹配（权重低一些）
        var all = fields
        if q.allSatisfy({ $0.isASCII }) {
            for f in fields where f.weight >= 0.8 {
                let py: (full: String, initials: String)?
                if let c = Self.pinyinCache[f.text] { py = c } else { py = QuickMatch.pinyin(f.text); Self.pinyinCache[f.text] = .some(py) }
                if let py { all.append((py.full, f.weight * 0.8)); all.append((py.initials, f.weight * 0.7)) }
            }
        }
        return QuickMatch.score(q, in: all)
    }

    private func rebuild() {
        let keep = items.indices.contains(selected) && selected > 0 ? items[selected].id : nil
        let q = q
        var out: [QuickItem] = []
        if q.isEmpty {
            out = recentPapers() + commands().filter { ["add", "radar", "shortcuts", "settings"].contains($0.id) }
        } else {
            let known = paper(linked: q)
            if let known {
                out.append(paperItem(known))
            } else if AppModel.canAddLink(q) {
                out.append(QuickItem(id: "add-link", section: .add, symbol: "plus.circle.fill", color: Palette.accent, title: "添加 \(q)", subtitle: "下载并加入文献库",
                                     run: { [model, openMain] _ in openMain(); model.addLink(q) }))
            }
            out += papers(q).filter { $0.id != known.map { "paper:" + $0.id } } + places(q) + commands().compactMap { c in
                guard let s = match(q, [(c.title, 1), (c.subtitle, 0.6)]) else { return nil }
                var c = c
                c.score = s
                return c
            }.sorted { $0.score > $1.score }.prefix(6) + textHits
            if out.isEmpty || (out.allSatisfy { $0.section == .text }), !AppModel.canAddLink(q), q.count >= 3 {
                out.append(QuickItem(id: "search-arxiv", section: .add, symbol: "magnifyingglass", title: "在 arXiv 搜索“\(q)”", subtitle: "文献库里没有时用", run: { [model, openMain] _ in
                    openMain()
                    model.addSheetPrefill = q
                    model.showAddSheet = true
                }))
            }
        }
        items = out
        if let keep, let i = out.firstIndex(where: { $0.id == keep }) { selected = i } else if selected >= out.count { selected = 0 }
    }

    /// 贴进来的是文献库里已有论文的 arXiv 链接、编号或网页地址
    private func paper(linked q: String) -> Paper? {
        if let id = ArxivID.parse(q)?.base, let p = model.papers.first(where: { $0.arxivId == id }) { return p }
        return q.hasPrefix("http") ? model.papers.first { $0.sourceURL == q } : nil
    }

    private func paperItem(_ p: Paper, score: Double = 0) -> QuickItem {
        let folder = p.collections.first.map { model.index.folderPath($0) } ?? ""
        let who = p.authors.first.map { $0 + (p.authors.count > 1 ? " 等" : "") } ?? ""
        let detail = [p.titleZh?.isEmpty == false ? p.displayTitle : "", who, p.venue?.fullLabel ?? p.year.map(String.init) ?? "", folder].filter { !$0.isEmpty }.joined(separator: " · ")
        return QuickItem(id: "paper:" + p.id, section: .papers, symbol: p.translation.hasPDF ? "character.book.closed.zh" : "doc.richtext", color: Palette.accent,
                         title: Self.name(p), subtitle: detail, trailing: p.lastOpenedAt?.relativeString ?? "", score: score,
                         run: { [model, openMain, openPaperWindow] command in
                             if command { openPaperWindow(p.id); return }
                             openMain()
                             model.activateTab(p.id)
                         })
    }

    private func recentPapers() -> [QuickItem] {
        // 不含正在看的这篇：⌘K 然后回车就能回到上一篇
        let current = reader?.paperId ?? model.selectedPaper?.id
        return model.papers.filter { $0.lastOpenedAt != nil && $0.id != current }
            .sorted { $0.lastOpenedAt! > $1.lastOpenedAt! }.prefix(7).map { paperItem($0) }
    }

    private func papers(_ q: String) -> [QuickItem] {
        let now = Date()
        return model.papers.compactMap { p -> QuickItem? in
            guard var s = match(q, [(p.displayTitle, 1), (p.titleZh ?? "", 1), (p.arxivId ?? "", 0.9), (p.authors.joined(separator: ", "), 0.7),
                                    (p.tags.joined(separator: " "), 0.6), (p.year.map(String.init) ?? "", 0.5), (p.venue.map { [$0.label, $0.ccf.map { "CCF-" + $0 } ?? "", $0.name].joined(separator: " ") } ?? "", 0.6), (p.collections.map { model.index.folderPath($0) }.joined(separator: " "), 0.4)]) else { return nil }
            // 最近读过的靠前一点
            if let d = p.lastOpenedAt { s += 0.15 * exp(-now.timeIntervalSince(d) / 86400 / 14) }
            return paperItem(p, score: s)
        }
        .sorted { $0.score > $1.score }.prefix(8).map { $0 }
    }

    private func places(_ q: String) -> [QuickItem] {
        var out: [QuickItem] = []
        func add(_ item: SidebarItem, _ id: String, _ symbol: String, _ title: String, _ kind: String, color: Color = .secondary) {
            guard let s = match(q, [(title, 1)]) else { return }
            out.append(QuickItem(id: "place:" + id, section: .places, symbol: symbol, color: color, title: title, subtitle: kind, score: s,
                                 run: { [model, openMain] _ in openMain(); model.sidebar = item }))
        }
        for r in model.index.folderTree() { add(.collection(r.id), r.id, r.folder.icon, model.index.folderPath(r.id), "文件夹", color: Color(hex: r.folder.colorHex)) }
        for s in model.index.smartCollections { add(.smart(s.id), s.id, "sparkle.magnifyingglass", s.name, "智能分类") }
        for t in model.allTags { add(.tag(t), "tag-" + t, "tag", t, "标签", color: Palette.tagColor(t, custom: model.index.tagColors)) }
        for t in model.radar.topics { add(.topic(t.id), t.id, "dot.radiowaves.left.and.right", t.name, "领域追踪") }
        add(.all, "all", "books.vertical", "全部论文", "文献库")
        add(.recent, "recent", "clock", "最近阅读", "文献库")
        add(.starred, "starred", "star", "收藏", "文献库")
        add(.translated, "translated", "character.book.closed.zh", "已翻译", "文献库")
        add(.unfiled, "unfiled", "tray", "未归类", "文献库")
        for s in ReadingStatus.allCases { add(.status(s), "status-" + s.rawValue, s.symbol, s.label, "阅读状态") }
        return Array(out.sorted { $0.score > $1.score }.prefix(6))
    }

    private func commands() -> [QuickItem] {
        let model = model, reader = reader, openMain = openMain
        var out: [QuickItem] = []
        func add(_ id: String, _ symbol: String, _ title: String, _ shortcut: String = "", also: String = "", _ run: @escaping () -> Void) {
            out.append(QuickItem(id: id, section: .commands, symbol: symbol, title: title, subtitle: also, trailing: shortcut, run: { _ in run() }))
        }
        let current = reader.flatMap { model.paper($0.paperId) } ?? model.selectedPaper
        if let p = current {
            let name = String(Self.name(p).prefix(34))
            if let reader {
                for (k, m) in reader.modes.enumerated() where m != reader.mode { add("mode-" + m.rawValue, m.symbol, "阅读模式：\(m.label)", "⌘\(k + 1)") { reader.setMode(m) } }
                if reader.isPDF { add("goto", "number", "跳到指定页…", "⌘L") { reader.goToPage() } }
                add("nav", "sidebar.squares.left", reader.navVisible ? "隐藏目录与缩略图" : "显示目录与缩略图", "⌥⌘T") { reader.toggleNav() }
            }
            for t in InspectorTab.allCases {
                add("panel-" + t.rawValue, t.symbol, "打开\(t.label)面板", also: name) {
                    if let reader { reader.openInspector(t) } else { openMain(); model.readerSession(for: p.id).ask(.tab(t)); model.activateTab(p.id) }
                }
            }
            if p.translation.status != .done {
                add("translate", "character.bubble", "翻译为中文", "⇧⌘T", also: name) { model.translate(p.id) }
            } else if p.hasSource {
                add("recompile", "arrow.triangle.2.circlepath", "重新编译中文 PDF", also: name + "（不重新翻译）") { model.recompile(p.id) }
            } else {
                add("recompile", "doc.richtext", p.translation.hasPDF ? "重新排版中文 PDF" : "生成中文 PDF", also: name) { model.recompile(p.id) }
            }
            // 已经有精读了就不放在这里：误按一下回车会重新生成，把原来的覆盖掉
            if !FileManager.default.fileExists(atPath: model.files(p.id).summary.path) {
                add("summary", "sparkles", "生成 AI 精读总结", "⇧⌘S", also: name) { model.summarize(p.id) }
            }
            add("star", p.starred ? "star.slash" : "star", p.starred ? "取消收藏" : "收藏这篇论文", "⌘D", also: name) { model.update(p.id) { $0.starred.toggle() } }
            for s in CitationStyle.allCases { add("cite-" + s.rawValue, "quote.opening", "复制引用：\(s.label)", s == .gbt7714 ? "⇧⌘C" : "", also: name) { model.copyCitations([p.id], style: s) } }
            add("cite-bib", "curlybraces", "复制引用：BibTeX", also: name) { model.copyCitations([p.id], style: nil) }
            if p.origin != .web { add("venue", "checkmark.seal", "查询会议 / 期刊和被引次数", also: name) { openMain(); model.refreshVenue(p.id) } }
            add("venue-edit", "pencil", "手动填写会议 / 期刊…", also: name) { openMain(); model.venueEditing = p.id }
            let open = openPaperWindow
            add("window", "macwindow.on.rectangle", "在新窗口中打开", "⌥⌘O", also: name) { open(p.id) }
            add("finder", "folder", "在 Finder 中显示", "⇧⌘R", also: name) { model.revealInFinder(p.id) }
        }
        add("add", "plus", "添加论文…", "⌘N", also: "arXiv、网页或 PDF 链接") { openMain(); model.addSheetPrefill = ""; model.showAddSheet = true }
        add("import", "square.and.arrow.down", "导入本地文件…", "⌘O", also: "PDF 或 LaTeX 工程") { openMain(); importPDFPanel(model) }
        add("folder-new", "folder.badge.plus", "新建文件夹…") { openMain(); model.folderDraft = FolderDraft() }
        let unfiled = model.unfiledIds
        if !unfiled.isEmpty { add("organize", "wand.and.stars", "自动归类未归类的论文…", also: "\(unfiled.count) 篇，按标题和摘要建议文件夹") { openMain(); model.organize = OrganizeRequest(paperIds: unfiled) } }
        if model.papers.count >= 6 { add("discover", "sparkles", "发现新领域…", also: "通看全库，把自成一派的论文单独分出来") { openMain(); model.organize = .discover } }
        add("scout", "globe", "让 Codex 找论文…", also: "用一句话说明想找哪一类，联网搜索") { openMain(); model.openScout() }
        let old = model.outdatedPDFs.count
        if old > 0, model.retypesetting == nil { add("retypeset", "doc.richtext", "用新的排版重排旧的中文 PDF", also: "\(old) 篇，译文不变") { openMain(); model.retypesetAll() } }
        if model.venueSweep == nil {
            let fresh = model.venueSearchTargets(.unsearched).count
            if fresh > 0 { add("venue-sweep", "checkmark.seal", "检索会议和期刊：还没检索过的 \(fresh) 篇", also: "OpenAlex、Crossref、OpenReview 都查一遍") { openMain(); model.searchVenues(.unsearched) } }
            add("venue-sweep-all", "checkmark.seal", "检索会议和期刊：重新检索全部", also: "\(model.venueSearchTargets(.all).count) 篇公开论文") { openMain(); model.searchVenues(.all) }
        }
        for (i, t) in HomeTab.allCases.enumerated() { add("home-" + t.rawValue, t.symbol, "首页：\(t.label)", "⌥⌘\(i + 1)", also: t.about) { openMain(); model.goHome(t) } }
        if let t = model.radar.topics.first { add("radar", "dot.radiowaves.left.and.right", "领域追踪", also: "搜索近期精选") { openMain(); model.sidebar = .topic(t.id) } }
        for t in PDFTheme.allCases where t != model.settings.pdfTheme {
            add("theme-" + t.rawValue, "circle.lefthalf.filled", "页面颜色：\(t.label)") { model.settings.pdfTheme = t; model.settings.pdfDarkMode = t == .dark }
        }
        let settings = openSettings
        add("shortcuts", "keyboard", "快捷键一览", "⌘/") { ShortcutsPanel.show() }
        add("settings", "gearshape", "设置…", "⌘,") { settings() }
        return out
    }
}

// MARK: - 界面

struct QuickOpenView: View {
    @Bindable var state: QuickOpenState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(.secondary)
                CommandField(text: $state.query, placeholder: "找论文、文件夹、操作，或正文里的一句话",
                             onMove: { state.move($0) }, onSubmit: { state.run(command: $0) }, onCancel: { state.close() })
                    .frame(height: 24)
                if state.searchingText { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            Divider()
            if state.items.isEmpty {
                Text(state.q.isEmpty ? "还没有读过的论文" : (state.searchingText ? "正在查找全文…" : "没有找到"))
                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
            Divider()
            HStack(spacing: 14) {
                hint("↑↓", "选择")
                hint("↩", "打开")
                hint("⌘↩", "在新窗口中打开论文")
                Spacer()
                hint("esc", "关闭")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .frame(height: 30)
        }
        .frame(width: 640, height: 440)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .medium)).padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
            Text(text)
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(state.items.enumerated()), id: \.element.id) { i, item in
                        if i == 0 || state.items[i - 1].section != item.section {
                            Text(item.section.title(searching: !state.q.isEmpty))
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.leading, 10).padding(.top, i == 0 ? 4 : 10).padding(.bottom, 3)
                        }
                        QuickRow(item: item, query: state.q, selected: i == state.selected)
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture { state.selected = i; state.run(command: NSEvent.modifierFlags.contains(.command)) }
                            .onContinuousHover { phase in
                                // 只在鼠标真的移动时改选中项：滚动列表时鼠标下面的行变了不算
                                if case .active = phase, NSApp.currentEvent?.type == .mouseMoved, state.selected != i { state.selected = i }
                            }
                    }
                }
                .padding(8)
            }
            .onChange(of: state.scrollTick) { _, _ in
                if state.items.indices.contains(state.selected) { proxy.scrollTo(state.items[state.selected].id) }
            }
        }
    }
}

private struct QuickRow: View {
    let item: QuickItem
    let query: String
    let selected: Bool

    var body: some View {
        HStack(alignment: item.section == .text ? .top : .center, spacing: 10) {
            Image(systemName: item.symbol).font(.system(size: 13)).frame(width: 20)
                .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(item.color))
                .padding(.top, item.section == .text ? 1 : 0)
            VStack(alignment: .leading, spacing: 2) {
                if item.section == .text {
                    Text(marked).font(.system(size: 12.5)).lineLimit(2)
                } else {
                    Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 11)).lineLimit(1).foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                }
            }
            Spacer(minLength: 8)
            if !item.trailing.isEmpty {
                Text(item.trailing).font(.system(size: 11)).foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary)).lineLimit(1).fixedSize()
            }
        }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Palette.accent : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// 查找的词加粗
    private var marked: AttributedString {
        guard let r = LibraryTextSearch.range(of: query, in: item.title) else { return AttributedString(item.title) }
        var a = AttributedString(item.title[..<r.lowerBound])
        var m = AttributedString(item.title[r])
        m.font = .system(size: 12.5, weight: .bold)
        if !selected { m.backgroundColor = .yellow.opacity(0.35) }
        a += m
        a += AttributedString(item.title[r.upperBound...])
        return a
    }
}

/// 输入框：方向键、回车、Esc 交给结果列表。用 AppKit 的委托方法，中文输入法选词时不会误触发
private struct CommandField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMove: (Int) -> Void
    let onSubmit: (Bool) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = QuickTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 17)
        f.placeholderString = placeholder
        f.delegate = context.coordinator
        f.lineBreakMode = .byTruncatingTail
        f.cell?.isScrollable = true
        f.onCommandReturn = { context.coordinator.parent.onSubmit(true) }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandField
        init(_ p: CommandField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            parent.text = f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): parent.onMove(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit(false)
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}

private final class QuickTextField: NSTextField {
    var onCommandReturn: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36, event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) { onCommandReturn?(); return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 浮动面板

/// 没有标题栏、能接收键盘输入的面板；点到别处就关闭
final class FloatingPanel: NSPanel {
    var onClose: (() -> Void)?
    override var canBecomeKey: Bool { true }

    init(size: NSSize, content: NSView) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        animationBehavior = .utilityWindow
        contentView = content
    }

    override func resignKey() {
        super.resignKey()
        close()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        guard isVisible else { return }
        super.close()
        onClose?()
    }

    /// 放在当前窗口上方三分之一处
    func show(over window: NSWindow?) {
        let area = window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = NSPoint(x: area.midX - frame.width / 2, y: area.maxY - frame.height - max(60, area.height * 0.14))
        if let screen = (window?.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(screen.minX + 8, origin.x), screen.maxX - frame.width - 8)
            origin.y = min(max(screen.minY + 8, origin.y), screen.maxY - frame.height - 8)
        }
        setFrameOrigin(origin)
        makeKeyAndOrderFront(nil)
    }
}

@MainActor
enum QuickOpenPanel {
    private(set) static var panel: FloatingPanel?
    private(set) static var state: QuickOpenState?

    static func toggle(_ make: () -> QuickOpenState) {
        if let p = panel { p.close(); return }
        let host = NSApp.keyWindow ?? NSApp.mainWindow
        // 有对话框开着时不打开
        guard host?.attachedSheet == nil, host?.sheetParent == nil else { return }
        let state = make()
        let p = FloatingPanel(size: NSSize(width: 640, height: 440), content: NSHostingView(rootView: QuickOpenView(state: state)))
        state.close = { [weak p] in p?.close() }
        p.onClose = { panel = nil; Self.state = nil }
        panel = p
        self.state = state
        p.show(over: host)
    }
}
