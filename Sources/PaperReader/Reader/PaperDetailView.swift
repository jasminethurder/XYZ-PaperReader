import SwiftUI
import PaperCore

enum InspectorTab: String, CaseIterable, Identifiable {
    case summary, chat, notes, annotations, info
    var id: String { rawValue }
    var label: String {
        switch self {
        case .summary: return "精读"
        case .chat: return "对话"
        case .notes: return "笔记"
        case .annotations: return "标注"
        case .info: return "信息"
        }
    }
    var symbol: String {
        switch self {
        case .summary: return "sparkles"
        case .chat: return "bubble.left.and.text.bubble.right"
        case .notes: return "note.text"
        case .annotations: return "highlighter"
        case .info: return "info.circle"
        }
    }
}

/// 划词翻译 / 解释
@Observable
@MainActor
final class SelectionAssist {
    var text = ""
    var mode: SelectionAction = .translate
    var result = ""
    var running = false
    var visible = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func run(_ action: SelectionAction, text: String, ctx: PaperContext, model: String?) {
        task?.cancel()
        self.text = text
        mode = action
        result = ""
        running = true
        visible = true
        let prompt: String
        if case .explain = action { prompt = Prompts.explainSelection(text, ctx: ctx) } else { prompt = Prompts.translateSelection(text, ctx: ctx) }
        task = Task { [weak self] in
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.selectionBase, lean: true)
            opts.reasoningSummary = "none"
            let throttle = Throttle(interval: 0.05)
            do {
                let r = try await CodexService.shared.complete(prompt, options: opts, effort: "low", timeout: 300) { ev in
                    if case .text(let t) = ev, throttle.ready() { Task { @MainActor in self?.result = t } }
                }
                self?.result = r.text
            } catch {
                if !(error is CancellationError) { self?.result = "⚠️ " + error.localizedDescription }
            }
            self?.running = false
        }
    }

    func close() {
        task?.cancel()
        visible = false
    }
}

/// 阅读区用到的文件状态。只在文件变化时读取一次磁盘，而不是每次界面刷新都去 stat 文件
struct PaperFileStamps: Equatable {
    var originalExists = false
    var translatedExists = false
    var bilingualExists = false
    /// 文件身份 + 大小 + 修改时间 + 补充材料，变化时重新加载 PDF
    var originalToken = ""
    var translatedToken = ""

    static func read(_ files: PaperFiles) -> PaperFileStamps {
        let fm = FileManager.default
        let supplements = files.supplements
        func token(_ url: URL, translated: Bool) -> String {
            // 看中文时，译好的补充材料换成中文的那份：重新翻译后也要重新加载
            let supplementsToken = supplements.map { s in
                guard translated, s.isTranslated else { return s.id }
                let modified = (try? fm.attributesOfItem(atPath: s.translated.path))?[.modificationDate] as? Date
                return s.id + "@\(modified?.timeIntervalSince1970 ?? 0)"
            }.joined(separator: "/")
            let a = try? fm.attributesOfItem(atPath: url.path)
            let number = (a?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let size = (a?[.size] as? NSNumber)?.uint64Value ?? 0
            let modified = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(number)/\(size)/\(modified)/\(supplementsToken)"
        }
        var s = PaperFileStamps()
        s.originalExists = fm.fileExists(atPath: files.originalPDF.path)
        s.translatedExists = fm.fileExists(atPath: files.translatedPDF.path)
        s.bilingualExists = fm.fileExists(atPath: files.bilingual.path)
        if s.originalExists { s.originalToken = token(files.originalPDF, translated: false) }
        if s.translatedExists { s.translatedToken = token(files.translatedPDF, translated: true) }
        return s
    }
}

struct PaperDetailView: View {
    @Environment(AppModel.self) private var model
    /// 这篇论文的阅读状态（主窗口里切到别的论文再回来时还在）
    @Bindable var session: ReaderSession
    /// 在独立窗口中打开（没有侧边栏和列表）
    var standalone = false

    @State private var fileToken = UUID().uuidString
    @State private var stamps = PaperFileStamps()
    @FocusState private var searchFocused: Bool
    @AppStorage("reader.navTab") private var navTab = "outline"

    var paperId: String { session.paperId }
    var mode: ReadingMode { get { session.mode } nonmutating set { session.mode = newValue } }
    var originalCtl: PDFController { session.originalCtl }
    var translatedCtl: PDFController { session.translatedCtl }
    var assist: SelectionAssist { session.assist }
    var assistDoc: String? { get { session.assistDoc } nonmutating set { session.assistDoc = newValue } }
    var lastFocused: String { get { session.lastFocused } nonmutating set { session.lastFocused = newValue } }
    var showGoToPage: Bool { get { session.showGoToPage } nonmutating set { session.showGoToPage = newValue } }
    var showSearch: Bool { get { session.showSearch } nonmutating set { session.showSearch = newValue } }
    var searchText: String { get { session.searchText } nonmutating set { session.searchText = newValue } }
    var livePage: LivePageHolder { session.livePage }

    var paper: Paper? { model.paper(paperId) }
    var files: PaperFiles { model.files(paperId) }

    var body: some View {
        if let paper {
            observed(layout(paper), paper)
                // 段落地图：悬停联动、看某一段的译文、AI 出处换算到译文
                .task(id: paragraphKey(paper)) { await loadParagraphs(paper) }
                // 对照模式：后台计算段落对齐
                .task(id: alignmentKey(paper)) { await computeAlignment(paper) }
                .task(id: paperId) { await autosave() }
                .task(id: session.searchText) { await liveSearch() }
                .onChange(of: session.requestTick, initial: true) { performRequest() }
                .onReceive(NotificationCenter.default.publisher(for: .saveReaderState)) { _ in saveProgress(); saveWebPosition() }
                .focusedSceneValue(\.readerActions, readerActions)
                .onDisappear { saveProgress(); saveWebPosition() }
        }
    }

    private func layout(_ paper: Paper) -> some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            if !standalone, model.tabs.open.count > 1 {
                ReaderTabStrip(activeId: paperId)
                Divider()
            }
            HStack(spacing: 0) {
                if showsNavPanel(paper) {
                    PDFNavPanel(controller: activeController, tab: $navTab)
                        .frame(width: 220)
                        .transition(.move(edge: .leading))
                    Divider()
                }
                readerContent(paper)
            }
        }
        .splitGrip(.trailing, width: 8, enabled: model.settings.showInspector)
        .inspector(isPresented: $model.settings.showInspector) {
            InspectorView(paperId: paperId, tab: $session.tab, chatQuote: $session.chatQuote, onJump: jump, onJumpToPage: jumpToPage, onSource: showSource)
                .splitGrip(.leading, width: 5)
                .inspectorColumnWidth(min: 320, ideal: 400, max: 680)
        }
        .toolbar { toolbar(paper) }
        .navigationTitle(paper.displayTitle)
    }

    /// 文件、设置、阅读模式变化时的处理
    private func observed(_ content: some View, _ paper: Paper) -> some View {
        content
            .onAppear {
                refreshStamps()
                setup(paper)
                model.typesetSyncedSupplements(paperId)
            }
            // 从另一台 Mac 同步来、原文还不在这台 Mac 上的论文：停在这篇上一会儿就开始下载（只是在列表里划过不会）
            .task(id: paperId) {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if !Task.isCancelled { model.downloadSyncedOriginal(paperId) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .paperFilesChanged)) { n in
                if (n.object as? String) == paperId {
                    fileToken = UUID().uuidString
                    refreshStamps()
                    // 本机刚翻译完：按设置切到译文。别的 Mac 同步来的内容不打断正在读的模式
                    let synced = (n.userInfo?["sync"] as? Bool) == true
                    if !synced, mode == .original, paper.translation.hasPDF, model.settings.defaultReadingMode == .translated { mode = .translated }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .paperSupplementsChanged)) { notification in
                guard (notification.object as? String) == paperId else { return }
                fileToken = UUID().uuidString
                refreshStamps()
                if mode == .translated && !paper.translation.hasPDF { mode = .original }
            }
            // 兜底：下载 / 翻译任务结束、译文状态变化时重新检查文件
            .onChange(of: model.isRunning(paperId, .download)) { refreshStamps() }
            .onChange(of: paper.translation.hasPDF) { refreshStamps() }
            .onChange(of: paper.translation.hasBilingual) { refreshStamps() }
            .onChange(of: session.mode) { old, new in
                if !new.isPDF || assistDoc != nil { originalCtl.clearAssistAnchor(); translatedCtl.clearAssistAnchor(); assistDoc = nil }
                showGoToPage = false
                if old.isWeb && !new.isWeb { saveWebPosition() }
            }
            .onChange(of: assist.visible) { _, visible in
                if !visible { originalCtl.clearAssistAnchor(); translatedCtl.clearAssistAnchor() }
            }
            .onChange(of: model.settings.clickToLocate) { _, on in originalCtl.clickToLocate = on; translatedCtl.clickToLocate = on }
            .onChange(of: model.settings.hoverParagraph) { _, on in originalCtl.hoverParagraph = on; translatedCtl.hoverParagraph = on }
    }

    /// 定时保存阅读位置（以前只在离开时保存，崩溃或强制退出会丢失）
    private func autosave() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if Task.isCancelled { break }
            // 停留了 20 秒，算是在读了（双语、网页模式没有滚动记录，也靠它把预览标签留下来）
            if NSApp.isActive { model.tabs.pin(paperId) }
            saveProgress()
        }
    }

    /// 边输入边查找
    private func liveSearch() async {
        let text = session.searchText
        guard session.showSearch, text != activeController.searchText else { return }
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled, session.showSearch, text != activeController.searchText else { return }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { activeController.clearSearch() } else { activeController.search(text) }
    }

    /// 这篇论文可以用的阅读模式（网页导入的论文多“网页”“网页翻译”）
    var availableModes: [ReadingMode] {
        guard let p = paper, p.sourceKind == .webPage, p.sourceURL != nil else { return ReadingMode.standard }
        return ReadingMode.forWebPapers
    }

    /// 记下网页模式的滚动位置，下次打开时回到这里
    func saveWebPosition() {
        guard let page = livePage.current else { return }
        let pid = paperId
        Task {
            guard let f = await page.scrollFraction() else { return }
            model.update(pid) { $0.readingPosition["web"] = (f * 1000).rounded() / 1000 }
        }
    }

    func showsNavPanel(_ p: Paper) -> Bool {
        guard model.settings.showPDFNav else { return false }
        switch mode {
        case .original: return stamps.originalExists
        case .translated: return p.translation.hasPDF && stamps.translatedExists
        case .sideBySide: return p.translation.hasPDF && stamps.originalExists && stamps.translatedExists
        case .bilingual, .web, .webTranslated: return false
        }
    }

    var isPDFMode: Bool {
        guard let p = paper else { return false }
        switch mode {
        case .original: return stamps.originalExists
        case .translated: return p.translation.hasPDF && stamps.translatedExists
        case .sideBySide: return p.translation.hasPDF && stamps.originalExists && stamps.translatedExists
        case .bilingual, .web, .webTranslated: return false
        }
    }

    /// 菜单栏“阅读”菜单用到的操作（跟随当前窗口）
    var readerActions: ReaderActions {
        let ctl = activeController
        return ReaderActions(
            paperId: paperId, mode: mode, modes: availableModes, isPDF: isPDFMode,
            canGoBack: isPDFMode && ctl.canGoBack, canGoForward: isPDFMode && ctl.canGoForward,
            navVisible: model.settings.showPDFNav,
            setMode: { m in chooseMode(m) },
            goBack: { activeController.goBack() },
            goForward: { activeController.goForward() },
            goToPage: { openGoToPage() },
            toggleNav: { withAnimation(.snappy(duration: 0.2)) { model.settings.showPDFNav.toggle() } },
            openInspector: { openInspector($0) },
            standalone: standalone
        )
    }

    /// ⌘K 的全文结果、AI 回答里的出处等：等界面就绪后再执行
    func performRequest() {
        guard session.request != nil else { return }
        DispatchQueue.main.async {
            guard let request = session.takeRequest(), let p = paper else { return }
            switch request {
            case .find(let text, let translated):
                if translated, !(p.translation.hasPDF && stamps.translatedExists) {
                    if p.translation.hasBilingual { session.mode = .bilingual }
                    return
                }
                let target: ReadingMode = translated ? .translated : .original
                if mode != target && mode != .sideBySide { session.mode = target }
                lastFocused = translated ? "translated" : "original"
                session.searchText = text
                session.showSearch = true
                (translated ? translatedCtl : originalCtl).search(text)
            case .tab(let t): openInspector(t)
            case .annotation(let doc, let id):
                openInspector(.annotations)
                if let a = model.annotationStore(for: paperId, doc: doc).items.first(where: { $0.id == id }) { jump(doc, a) }
            case .source(let quote): showSource(quote)
            }
        }
    }

    func openInspector(_ t: InspectorTab) {
        session.tab = t
        if !model.settings.showInspector { withAnimation { model.settings.showInspector = true } }
    }

    /// 在 PDF 里找到 AI 引用的那句原文。正在看中文时，高亮译文里对应的那一段
    func showSource(_ quote: String) {
        let pid = paperId, url = files.originalPDF, token = stamps.originalToken, supplements = files.supplementaryPDFs
        guard stamps.originalExists else { model.toast("原文 PDF 不在本地，无法定位", error: true); return }
        Task {
            let pieces = await ParagraphMaps.shared.locate(quote, key: pid + "|" + token, pdf: url, appending: supplements)
            guard let pieces, let first = pieces.first else { model.toast("没有在原文里找到这句话（可能被改写过）", error: true); return }
            if mode == .translated, let unit = originalCtl.paragraphs?.unit(page: first.page, index: first.location + first.length / 2) ?? nil,
               let target = translatedCtl.paragraphs?.pieces[unit], !target.isEmpty {
                translatedCtl.reveal(target)
                return
            }
            if mode != .original && mode != .sideBySide { session.mode = .original }
            originalCtl.reveal(pieces)
        }
    }

    func openGoToPage() {
        guard isPDFMode, activeController.pageCount > 0 else { return }
        showGoToPage = true
    }

    // MARK: 阅读区

    @ViewBuilder
    func readerContent(_ p: Paper) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                switch mode {
                case .original:
                    if stamps.originalExists {
                        pdfPane(doc: "original", url: files.originalPDF, token: stamps.originalToken, ctl: originalCtl, paper: p)
                    } else {
                        TranslationStatusView(paperId: paperId, mode: modeBinding, originalExists: stamps.originalExists)
                    }
                case .translated:
                    if p.translation.hasPDF && stamps.translatedExists {
                        pdfPane(doc: "translated", url: files.translatedPDF, token: stamps.translatedToken, ctl: translatedCtl, paper: p)
                    } else {
                        TranslationStatusView(paperId: paperId, mode: modeBinding, originalExists: stamps.originalExists)
                    }
                case .sideBySide:
                    if p.translation.hasPDF && stamps.originalExists && stamps.translatedExists {
                        let syncScroll = model.settings.syncScroll
                        HSplitView {
                            pdfPane(doc: "original", url: files.originalPDF, token: stamps.originalToken, ctl: originalCtl, paper: p,
                                    scrollPeer: syncScroll ? translatedCtl : nil, counterpart: translatedCtl)
                                .frame(minWidth: 280)
                                .splitGrip(.trailing, width: 8)
                            pdfPane(doc: "translated", url: files.translatedPDF, token: stamps.translatedToken, ctl: translatedCtl, paper: p,
                                    scrollPeer: syncScroll ? originalCtl : nil, counterpart: originalCtl)
                                .frame(minWidth: 280)
                                .splitGrip(.leading, width: 5)
                        }
                    } else {
                        TranslationStatusView(paperId: paperId, mode: modeBinding, originalExists: stamps.originalExists)
                    }
                case .web, .webTranslated:
                    if let s = p.sourceURL, let url = URL(string: s) {
                        WebPageReader(paperId: paperId,
                                      page: livePage.controller(for: url, proxy: model.webProxy, restore: p.readingPosition["web"]),
                                      translated: mode == .webTranslated,
                                      onTranslate: { handle(.translate, text: $0, page: 0) },
                                      onAsk: { askAbout($0) })
                    } else {
                        TranslationStatusView(paperId: paperId, mode: modeBinding, originalExists: stamps.originalExists)
                    }
                case .bilingual:
                    if p.translation.hasBilingual && stamps.bilingualExists {
                        BilingualView(paperId: paperId, token: fileToken, jump: session.bilingualJump,
                                      onAsk: { askAbout($0) },
                                      onTranslate: { handle(.translate, text: $0, page: 0) })
                    } else {
                        TranslationStatusView(paperId: paperId, mode: modeBinding, originalExists: stamps.originalExists)
                    }
                }
            }

            if assist.visible && assistDoc == nil {
                SelectionAssistCard(assist: assist,
                                    onAsk: { askAbout(assist.text); assist.close() },
                                    onNote: { appendNote(assist.text, page: nil, extra: assist.result); assist.close() })
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // 切换阅读模式不做淡入淡出：两个 PDF 视图同时存在、叠加渲染会明显卡顿
        .animation(.snappy, value: assist.visible)
    }

    func refreshStamps() {
        let new = PaperFileStamps.read(files)
        if new != stamps { stamps = new }
    }

    func pdfPane(doc: String, url: URL, token: String, ctl: PDFController, paper: Paper, scrollPeer: PDFController? = nil, counterpart: PDFController? = nil) -> some View {
        let store = model.annotationStore(for: paperId, doc: doc)
        return PDFKitView(url: url, reloadToken: token,
                          controller: ctl, store: store, annotationRevision: store.revision,
                          initialPosition: Self.savedPosition(paper, doc: doc), theme: model.settings.pdfTheme,
                          scrollPeer: scrollPeer, counterpart: counterpart, supplementaryPDFs: files.supplementPDFs(translated: doc == "translated"), translated: doc == "translated")
            .overlay {
                if ctl.isLoading && ctl.pageCount == 0 {
                    ProgressView().controlSize(.small)
                }
            }
            // 页码、浮窗放在单独的子视图里：翻页、滚动时只刷新它们，不会让整个阅读区（工具栏、侧栏、两个 PDF）重新计算
            .overlay(alignment: .bottomLeading) {
                PageIndicator(ctl: ctl, isActive: ctl === activeController, showGoToPage: $session.showGoToPage) {
                    lastFocused = doc
                    openGoToPage()
                }
            }
            .overlay(alignment: .topLeading) {
                if assist.visible && assistDoc == doc {
                    AssistOverlay(ctl: ctl, assist: assist,
                                  onAsk: { askAbout(assist.text); assist.close() },
                                  onNote: { appendNote(assist.text, page: nil, extra: assist.result); assist.close() })
                } else if model.settings.selectionBar {
                    SelectionBarOverlay(ctl: ctl, translated: doc == "translated")
                }
            }
            .overlay(alignment: .top) { if doc == "translated", brokenTranslation { BrokenPDFNotice { model.recompile(paperId) } } }
            .onAppear {
                ctl.hoverParagraph = model.settings.hoverParagraph
                ctl.citations = citationActions
                ctl.onAnnotated = { model.tabs.pin(paperId) }
                ctl.onPeek = { unit, rect in peek(unit, rect: rect, ctl: ctl, doc: doc) }
                ctl.onAction = { action, text, page in handle(action, text: text, page: page, from: doc) }
                ctl.onSelectionFinished = { text, page in
                    lastFocused = doc
                    guard model.settings.translateOnSelect, text.count >= 2, text.count <= 2000 else { return }
                    handle(.translate, text: text, page: page, from: doc)
                }
                ctl.clickToLocate = model.settings.clickToLocate
            }
            .simultaneousGesture(TapGesture().onEnded { lastFocused = doc })
    }

    static func savedPosition(_ p: Paper, doc: String) -> PDFScrollPosition {
        if let v = p.readingPosition[doc], v.isFinite, v >= 0 {
            let page = Int(v)
            return PDFScrollPosition(page: page, offset: CGFloat(v - Double(page)))
        }
        return PDFScrollPosition(page: p.lastPage[doc] ?? 0, offset: 0)
    }

    // MARK: 工具栏

    @ToolbarContentBuilder
    func toolbar(_ p: Paper) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if !standalone {
                Button { model.goHome() } label: { Label("首页", systemImage: "house") }
                    .help("回到案头、书架或星图（⌥⌘1–3）")
                Button { model.focusReading.toggle() } label: {
                    Label("专注阅读", systemImage: model.focusReading ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .help(model.focusReading ? "显示侧边栏与列表（⇧⌘F）" : "专注阅读：隐藏侧边栏与列表（⇧⌘F）")
            }
            if mode.isPDF {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { model.settings.showPDFNav.toggle() }
                } label: {
                    Label("目录", systemImage: "sidebar.squares.left")
                }
                .help("目录与缩略图（⌥⌘T）")
            }
        }
        ToolbarItem(placement: .principal) {
            Picker("阅读模式", selection: modeBinding) {
                ForEach(availableModes) { m in
                    Label(m.label, systemImage: m.symbol).labelStyle(.titleOnly).tag(m).help(m.help)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: availableModes.count > 4 ? 400 : 260)
            .help("阅读模式")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if mode.isPDF {
                Menu {
                    ForEach(Array(zip(["黄色", "绿色", "蓝色", "粉色", "紫色"], HighlightColor.all)), id: \.1.hex) { name, c in
                        Button { activeController.apply(.highlight(c.hex)) } label: { Label(name, systemImage: "circle.fill") }
                    }
                    Divider()
                    Button("下划线") { activeController.apply(.underline("#E5609B")) }
                } label: {
                    Label("高亮", systemImage: "highlighter")
                } primaryAction: {
                    activeController.apply(.highlight(HighlightColor.yellow.hex))
                }
                .help("高亮选中的文字（右键可选择更多操作）")
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button { assistSelection(.translate) } label: { Label("划词翻译", systemImage: "character.bubble") }
                    .help("翻译选中的文字（⌘⇧Y）")
                    .keyboardShortcut("y", modifiers: [.command, .shift])

                if showSearch {
                    searchBar
                }
                // 查找按钮一直存在，⌘F 随时可用（以前打开查找栏后按钮消失，⌘F 就失效了）
                Button {
                    showSearch = true
                    searchFocused = true
                } label: { Label("查找", systemImage: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)
                    .help("在 PDF 中查找（⌘F，⌘G 下一个，⇧⌘G 上一个，Esc 关闭）")

                Menu {
                    Button("放大") { activeController.zoomIn() }.keyboardShortcut("+", modifiers: .command)
                    Button("缩小") { activeController.zoomOut() }.keyboardShortcut("-", modifiers: .command)
                    Button("适合宽度") { activeController.fitWidth() }.keyboardShortcut("0", modifiers: .command)
                    Divider()
                    Picker("页面颜色", selection: Binding(get: { model.settings.pdfTheme }, set: { model.settings.pdfTheme = $0; model.settings.pdfDarkMode = $0 == .dark })) {
                        ForEach(PDFTheme.allCases) { Text($0.label).tag($0) }
                    }
                    Divider()
                    Toggle("选中文字后显示工具条", isOn: Binding(get: { model.settings.selectionBar }, set: { model.settings.selectionBar = $0 }))
                    Toggle("选中文字后自动翻译", isOn: Binding(get: { model.settings.translateOnSelect }, set: { model.settings.translateOnSelect = $0 }))
                    if mode == .sideBySide {
                        Divider()
                        Toggle("同步滚动", isOn: Binding(get: { model.settings.syncScroll }, set: { model.settings.syncScroll = $0 }))
                        Toggle("点击段落定位另一侧", isOn: Binding(get: { model.settings.clickToLocate }, set: { model.settings.clickToLocate = $0 }))
                        Toggle("悬停时标出两侧对应段落", isOn: Binding(get: { model.settings.hoverParagraph }, set: { model.settings.hoverParagraph = $0 }))
                        Text(originalCtl.alignedAnchors > 0 ? "已按段落对齐（\(originalCtl.alignedAnchors) 处锚点）" : "按页码比例对齐")
                    }
                } label: {
                    Label("显示", systemImage: "textformat.size")
                }
                .help("缩放与显示")
            }

            translateButton(p)

            Button {
                withAnimation(.snappy) { model.settings.showInspector.toggle() }
            } label: {
                Label("侧边面板", systemImage: "sidebar.right")
            }
            .help("显示/隐藏 AI 面板（⌘⌥I）")
            .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }

    @ViewBuilder
    func translateButton(_ p: Paper) -> some View {
        if let job = model.job(paperId, .translate) {
            Button { model.cancelJob(paperId, .translate) } label: {
                HStack(spacing: 6) {
                    if job.progress >= 0 {
                        ProgressView(value: job.progress).progressViewStyle(.circular).controlSize(.small)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(job.progress >= 0 ? "\(Int(job.progress * 100))%" : "处理中").monospacedDigit()
                }
            }
            .help("\(job.stage)\(job.detail.map { " · " + $0 } ?? "")（点击取消）")
        } else if model.job(paperId, .download) != nil {
            ProgressView().controlSize(.small).help("正在下载")
        } else if let pos = model.queuePosition(paperId) {
            Menu {
                Button("立即开始") { model.startQueuedNow(paperId) }
                Button("取消排队") { model.dequeue(paperId) }
            } label: {
                Label("排队中 #\(pos)", systemImage: "hourglass")
            }
            .help("翻译排队中（第 \(pos) 位）")
        } else {
            Menu {
                Button("翻译（继续未完成的部分）") { model.translate(paperId) }
                Button("全部重新翻译") { model.translate(paperId, fresh: true) }
                if !model.files(paperId).supplements.isEmpty {
                    Button("只翻译补充材料") { model.translateSupplements(paperId, fresh: SupplementTranslator.pending(model.files(paperId)).isEmpty) }
                }
                if !p.hasSource && p.translation.status == .done {
                    Divider()
                    Button(p.translation.hasPDF ? "仅重新排版中文 PDF" : "生成中文 PDF") { model.recompile(paperId) }
                }
                if p.hasSource && p.translation.status == .done {
                    Divider()
                    Button("仅重新编译中文 PDF") { model.recompile(paperId) }
                    Button("让 Codex 修复编译错误") { model.aiFixCompile(paperId) }
                    if FileManager.default.fileExists(atPath: model.files(paperId).compileFix.path) {
                        Button("不再套用 Codex 的编译修复") { model.dropCompileFix(paperId) }
                    }
                }
            } label: {
                Label(p.translation.status == .done ? "已翻译" : "翻译", systemImage: p.translation.status == .done ? "checkmark.seal" : "character.book.closed.zh")
            } primaryAction: {
                if p.translation.status == .done { chooseMode(p.translation.hasPDF ? .translated : .bilingual) } else { model.translate(paperId) }
            }
            .help(p.translation.status == .done ? "已翻译（点击查看，右侧箭头可重新翻译）" : "翻译为中文（⌘⇧T）")
        }
    }

    /// 查找栏：结果计数、上一个/下一个、Esc 关闭
    @ViewBuilder
    var searchBar: some View {
        let ctl = activeController
        HStack(spacing: 4) {
            TextField("在 PDF 中查找", text: $session.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .focused($searchFocused)
                .onSubmit {
                    if ctl.searchText == searchText && !ctl.searchResults.isEmpty { ctl.nextResult(1) } else { ctl.search(searchText) }
                }
                .onExitCommand { closeSearch() }
            Group {
                if ctl.searching && ctl.searchResults.isEmpty {
                    ProgressView().controlSize(.mini)
                } else if !ctl.searchText.isEmpty {
                    Text(ctl.searchResults.isEmpty ? "无结果" : "\(ctl.searchIndex + 1)/\(ctl.searchResults.count)\(ctl.searching ? "+" : "")")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 44)
            Button { ctl.nextResult(-1) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(ctl.searchResults.isEmpty)
                .help("上一个（⇧⌘G）")
            Button { ctl.nextResult(1) } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(ctl.searchResults.isEmpty)
                .help("下一个（⌘G）")
            Button { closeSearch() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("关闭查找（Esc）")
        }
    }

    func closeSearch() {
        originalCtl.clearSearch()
        translatedCtl.clearSearch()
        searchText = ""
        showSearch = false
        searchFocused = false
    }

    var activeController: PDFController {
        switch mode {
        case .original: return originalCtl
        case .translated: return translatedCtl
        default:
            if !translatedCtl.selectedText.isEmpty { return translatedCtl }
            if !originalCtl.selectedText.isEmpty { return originalCtl }
            return lastFocused == "translated" ? translatedCtl : originalCtl
        }
    }

    // MARK: 行为

    func setup(_ p: Paper) {
        // 上次因为译文还没好而临时换了模式：重新判断
        guard !session.initialized || session.fallbackMode else { return }
        session.initialized = true
        let remembered = model.settings.rememberMode ? p.readerMode.flatMap(ReadingMode.init).flatMap { availableModes.contains($0) ? $0 : nil } : nil
        let wanted = remembered ?? model.settings.defaultReadingMode
        mode = wanted
        session.fallbackMode = true
        if (wanted == .translated || wanted == .sideBySide) && !p.translation.hasPDF {
            mode = p.translation.hasBilingual ? .bilingual : .original
        } else if wanted == .bilingual && !p.translation.hasBilingual {
            mode = .original
        } else {
            session.fallbackMode = false
        }
        if p.translation.status != .done && model.job(paperId, .translate) != nil { mode = .translated }
        for (doc, ctl) in [("original", originalCtl), ("translated", translatedCtl)] {
            for layout in PDFController.Layout.allCases where ctl.scales[layout] == nil {
                if let z = p.readingPosition[Self.zoomKey(doc, layout)], z.isFinite, z > 0.1, z < 20 { ctl.scales[layout] = CGFloat(z) }
            }
        }
    }

    /// 用户自己切换阅读模式：记住，下次打开这篇论文时还用它
    func chooseMode(_ m: ReadingMode) {
        mode = m
        session.fallbackMode = false
        model.tabs.pin(paperId)
        guard let p = paper else { return }
        // 还没有译文时看原文不算偏好，译好后照常按默认模式打开
        let onlyChoice = m == .original && !p.translation.hasPDF && !p.translation.hasBilingual
        let value = onlyChoice ? nil : m.rawValue
        if p.readerMode != value { model.update(paperId) { $0.readerMode = value } }
    }

    var modeBinding: Binding<ReadingMode> { Binding(get: { session.mode }, set: { chooseMode($0) }) }

    func saveProgress() {
        let original = originalCtl.scrollPosition, translated = translatedCtl.scrollPosition
        // 进度取当前模式下正在看的那份 PDF，且只在用户亲自翻动过之后才更新
        // （只是打开论文、恢复位置时不改，否则会被覆盖成 0；双语视图的进度由 BilingualView 自己保存）
        let progress: Double? = {
            switch mode {
            case .translated: return translatedCtl.userMoved ? translatedCtl.progress : nil
            case .original: return originalCtl.userMoved ? originalCtl.progress : nil
            case .sideBySide: return originalCtl.userMoved || translatedCtl.userMoved ? originalCtl.progress : nil
            case .bilingual, .web, .webTranslated: return nil
            }
        }()
        model.update(paperId) { p in
            if let position = original {
                p.lastPage["original"] = position.page
                p.readingPosition["original"] = Self.encode(position)
            }
            if let position = translated {
                p.lastPage["translated"] = position.page
                p.readingPosition["translated"] = Self.encode(position)
            }
            if let progress { p.readProgress = (progress * 1000).rounded() / 1000 }
            for (doc, ctl) in [("original", originalCtl), ("translated", translatedCtl)] where ctl.pageCount > 0 {
                // 没有手动缩放过（适合宽度）就不记
                for layout in PDFController.Layout.allCases {
                    p.readingPosition[Self.zoomKey(doc, layout)] = ctl.scales[layout].map { (Double($0) * 1000).rounded() / 1000 }
                }
            }
        }
        if session.wasRead { model.tabs.pin(paperId) }
    }

    static func zoomKey(_ doc: String, _ layout: PDFController.Layout) -> String { "zoom.\(doc)" + (layout == .split ? ".split" : "") }

    static func encode(_ position: PDFScrollPosition) -> Double {
        Double(position.page) + (Double(position.offset) * 1000).rounded() / 1000
    }

    // MARK: 对照模式的段落对齐

    func alignmentKey(_ p: Paper) -> String {
        // LaTeX 翻译和网页导入的论文都有分段文件，可以按段落对齐
        mode == .sideBySide && p.translation.hasPDF ? "\(stamps.originalToken)|\(stamps.translatedToken)" : ""
    }

    func computeAlignment(_ p: Paper) async {
        let key = alignmentKey(p)
        guard !key.isEmpty else { return }
        let files = files
        let alignment = await PDFAlignmentCache.shared.alignment(key: paperId + "|" + key, files: files)
        guard !Task.isCancelled, let alignment else { return }
        originalCtl.alignment = alignment
        originalCtl.alignmentSide = .a
        translatedCtl.alignment = alignment
        translatedCtl.alignmentSide = .b
        originalCtl.alignedAnchors = alignment.anchors.count
        // 以最近操作的一侧为准，重新对齐另一侧
        if originalCtl.lastReadingUse >= translatedCtl.lastReadingUse { originalCtl.coordinator?.realign() } else { translatedCtl.coordinator?.realign() }
    }

    // MARK: 段落地图

    func paragraphKey(_ p: Paper) -> String {
        guard mode.isPDF, p.translation.hasBilingual || p.translation.hasPDF else { return "" }
        return "\(stamps.originalToken)|\(stamps.translatedToken)|\(p.translation.hasPDF)"
    }

    func loadParagraphs(_ p: Paper) async {
        let key = paragraphKey(p)
        guard !key.isEmpty else { return }
        // 先让 PDF 显示出来，再在后台算
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        let files = files
        if stamps.originalExists {
            let e = await ParagraphMaps.shared.entry(key: paperId + "|o|" + key, pdf: files.originalPDF, segments: files.segments, translated: false)
            guard !Task.isCancelled else { return }
            originalCtl.paragraphs = e?.map
            originalCtl.canPeek = e?.map.isEmpty == false && stamps.bilingualExists
        }
        if p.translation.hasPDF, stamps.translatedExists {
            let e = await ParagraphMaps.shared.entry(key: paperId + "|t|" + key, pdf: files.translatedPDF, segments: files.segments, translated: true)
            guard !Task.isCancelled else { return }
            translatedCtl.paragraphs = e?.map
            translatedCtl.canPeek = e?.map.isEmpty == false && stamps.bilingualExists
            session.brokenTranslation = e?.missingCJK == true && p.hasSource
        }
    }

    var brokenTranslation: Bool { session.brokenTranslation && model.job(paperId, .translate) == nil }

    /// 在段落旁边弹出它的译文（正在看原文时）或原文（正在看译文时）
    func peek(_ unit: Int?, rect: NSRect, ctl: PDFController, doc: String) {
        guard let view = ctl.view else { return }
        guard let unit, ParagraphPeek.show(unit: unit, bilingual: files.bilingual, version: stamps.translatedToken + fileToken, translated: doc == "translated",
                           fontSize: max(13, model.settings.bilingualFontSize - 1), relativeTo: rect, of: view,
                           actions: .init(copy: { copyToPasteboard($0); model.toast("已复制") },
                                          openBilingual: { key in
                                              chooseMode(.bilingual)
                                              session.bilingualJump = BilingualJump(key: key, hid: nil)
                                          })) else {
            model.toast(doc == "translated" ? "这里没有对上原文段落（图表、参考文献等没有）" : "这里没有对上译文段落（图表、参考文献等没有）")
            return
        }
    }

    var citationActions: CitationActions {
        CitationActions(
            find: { entry in model.papers.first { entry.matches($0) } },
            open: { p in if standalone { model.activateTab(p.id); NSApp.activate() } else { model.tabs.pin(paperId); model.activateTab(p.id) } },
            add: { entry in
                guard let id = entry.arxivId else { return }
                if model.addArxiv(id, reveal: false) != nil { model.toast("正在下载：\((entry.title ?? id).prefix(50))") }
            },
            search: { entry in
                model.addSheetPrefill = entry.title ?? ""
                model.showAddSheet = true
            })
    }

    func handle(_ action: SelectionAction, text: String, page: Int, from doc: String? = nil) {
        switch action {
        case .translate, .explain:
            guard let p = paper else { return }
            // 浮窗跟随选中的文字；双语视图里放在右下角
            if let doc, mode.isPDF {
                let ctl = doc == "translated" ? translatedCtl : originalCtl
                (doc == "translated" ? originalCtl : translatedCtl).clearAssistAnchor()
                ctl.captureAssistAnchor()
                assistDoc = ctl.assistAnchor == nil ? nil : doc
            } else {
                assistDoc = nil
            }
            assist.run(action, text: text, ctx: model.paperContext(p), model: model.settings.chatModel.isEmpty ? nil : model.settings.chatModel)
        case .ask:
            askAbout(text)
            (doc == "translated" ? translatedCtl : originalCtl).selectionAnchor = nil
        case .note:
            appendNote(text, page: page, extra: nil, doc: doc)
            (doc == "translated" ? translatedCtl : originalCtl).selectionAnchor = nil
        default:
            break
        }
    }

    func assistSelection(_ action: SelectionAction) {
        let text = activeController.selectedText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.toast("请先在 PDF 中选中文字")
            return
        }
        let ctl = activeController
        handle(action, text: PDFController.clean(text), page: ctl.pageIndex, from: ctl === translatedCtl ? "translated" : "original")
    }

    func askAbout(_ text: String) {
        session.chatQuote = text
        openInspector(.chat)
    }

    /// - Parameter doc: 摘录来自哪份 PDF（决定笔记里“第 N 页”链接跳到哪里）
    func appendNote(_ text: String, page: Int?, extra: String?, doc: String? = nil) {
        let url = files.notes
        var notes = TextFile.read(url) ?? ""
        if !notes.isEmpty && !notes.hasSuffix("\n\n") { notes += notes.hasSuffix("\n") ? "\n" : "\n\n" }
        notes += "> " + text.replacingOccurrences(of: "\n", with: "\n> ")
        if let page {
            let source = doc ?? (activeController === translatedCtl ? "translated" : "original")
            notes += "\n> —— " + NoteLinks.pageLabel(page: page + 1, doc: source)
        }
        notes += "\n\n"
        if let extra, !extra.isEmpty { notes += extra + "\n\n" }
        try? TextFile.write(notes, to: url)
        NotificationCenter.default.post(name: .notesChanged, object: paperId)
        model.toast("已加入笔记")
    }

    /// 笔记里点击“第 N 页”
    func jumpToPage(_ doc: String, _ page: Int) {
        // 视图还没准备好时（刚切换模式、文档还在解析），等文档装好后再跳，而不是靠固定延时
        if doc == "translated", paper?.translation.hasPDF == true {
            if mode != .translated && mode != .sideBySide { mode = .translated }
            translatedCtl.requestJump(page: page)
        } else {
            if mode != .original && mode != .sideBySide { mode = .original }
            originalCtl.requestJump(page: page)
        }
    }

    func jump(_ doc: String, _ a: PaperAnnotation) {
        if doc == "bilingual" {
            if mode != .bilingual { mode = .bilingual }
            session.bilingualJump = BilingualJump(key: a.anchor ?? "", hid: a.id)
            return
        }
        let page = a.page
        let rect = a.rects.first.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        if doc == "translated" {
            if mode != .translated && mode != .sideBySide { mode = .translated }
            translatedCtl.requestJump(page: page, rect: rect)
        } else {
            if mode != .original && mode != .sideBySide { mode = .original }
            originalCtl.requestJump(page: page, rect: rect)
        }
    }
}

extension Notification.Name {
    static let notesChanged = Notification.Name("PaperReader.notesChanged")
}

extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

// MARK: - 翻译状态页

struct TranslationStatusView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @Binding var mode: ReadingMode
    var originalExists = true

    var body: some View {
        let p = model.paper(paperId)
        VStack(spacing: 18) {
            if let job = model.job(paperId, .download) {
                progressCard(icon: "arrow.down.circle", title: "正在下载论文", job: job, cancel: { model.cancelJob(paperId, .download) })
            } else if let pos = model.queuePosition(paperId) {
                VStack(spacing: 14) {
                    Image(systemName: "hourglass").font(.system(size: 36, weight: .light)).foregroundStyle(Palette.accent)
                    Text("排队等待翻译").font(.title3.weight(.semibold))
                    Text(model.queuePaused ? "翻译队列已暂停（第 \(pos) 位）" : "前面还有 \(pos - 1) 篇，同时最多翻译 \(model.settings.maxConcurrentTranslations) 篇（可在设置中调整）")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack {
                        Button("立即开始") { model.startQueuedNow(paperId) }.buttonStyle(.borderedProminent)
                        Button("取消排队") { model.dequeue(paperId) }
                        Button("阅读原文") { mode = .original }
                    }
                    .controlSize(.large)
                }
            } else if let job = model.job(paperId, .translate) {
                progressCard(icon: "character.book.closed.zh", title: "正在翻译", job: job, cancel: { model.cancelJob(paperId, .translate) })
                if p?.translation.hasBilingual == false {
                    Text("翻译完成后会自动编译成中文 PDF。你可以先切换到「原文」阅读，或在右侧让 AI 先做精读总结。")
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
            } else if let p, !originalExists, mode == .original || p.translation.status == .none {
                missingOriginal(p)
            } else if let p, translatedElsewhere(p) {
                syncedTranslation(p)
            } else if let p {
                VStack(spacing: 14) {
                    Image(systemName: p.translation.status == .failed ? "exclamationmark.triangle" : "character.book.closed.zh")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(p.translation.status == .failed ? .orange : Palette.accent)
                    Text(headline(p)).font(.title3.weight(.semibold))
                    if let e = p.translation.error {
                        Text(e).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460).textSelection(.enabled)
                    }
                    Text(p.hasSource ? "将翻译 LaTeX 源码并重新编译，保留原论文的版式、公式和图表。"
                         : (p.sourceKind == .webPage ? "网页导入的文章：按网页结构逐段翻译，生成同样版式的中文 PDF 与逐段双语对照。" : "这篇论文没有 LaTeX 源码：按 PDF 的版面逐段翻译，译文排回原来的位置，公式、图表和参考文献保留原样。扫描版会先识别文字。"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack {
                        Button {
                            model.translate(paperId)
                        } label: {
                            Label(p.translation.status == .none ? "开始翻译" : "继续翻译", systemImage: "play.fill").padding(.horizontal, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        if p.translation.hasBilingual {
                            Button("查看双语对照") { mode = .bilingual }.controlSize(.large)
                        }
                        Button("阅读原文") { mode = .original }.controlSize(.large)
                    }
                    if p.translation.status == .failed || (p.translation.status == .done && !p.translation.hasPDF && p.hasSource) {
                        HStack {
                            Button("查看编译日志") { NSWorkspace.shared.open(model.files(paperId).compileLog) }
                            Button("让 Codex 修复编译") { model.aiFixCompile(paperId) }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.pane)
    }

    /// 原文 PDF 不在本地：没下载完，文件被移走了，或者这篇是从另一台 Mac 同步来的
    @ViewBuilder
    func missingOriginal(_ p: Paper) -> some View {
        if model.sync.remoteOrigin.contains(paperId) {
            syncedWithoutOriginal(p)
        } else {
            VStack(spacing: 14) {
                Image(systemName: p.arxiv != nil ? "arrow.down.doc" : "questionmark.folder").font(.system(size: 40, weight: .light)).foregroundStyle(Palette.accent)
                Text(p.arxiv != nil ? "原文还没有下载" : "找不到原文 PDF").font(.title3.weight(.semibold))
                Text(p.arxiv != nil ? "上次下载没有完成（断网、退出或取消）。下载完成后会按设置自动翻译。" : "文件可能被移走或删除了，可以在 Finder 中查看这篇论文的文件夹。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                HStack {
                    if let a = p.arxiv {
                        Button { model.download(paperId) } label: { Label("重新下载", systemImage: "arrow.clockwise").padding(.horizontal, 8) }
                            .buttonStyle(.borderedProminent)
                        Button("打开 arXiv 页面") { NSWorkspace.shared.open(a.absURL) }
                    } else {
                        Button("在 Finder 中显示") { model.revealInFinder(paperId) }
                    }
                    if p.translation.hasBilingual { Button("查看双语对照") { mode = .bilingual } }
                }
                .controlSize(.large)
            }
        }
    }

    /// 从另一台 Mac 同步来的论文：条目和文字都在，原文 PDF 要另外取
    func syncedWithoutOriginal(_ p: Paper) -> some View {
        let page = p.origin == .web ? p.sourceURL.flatMap { URL(string: $0) } : nil
        let title: String, detail: String
        if let a = p.arxiv {
            title = "原文还没有下载到这台 Mac"
            detail = "这篇论文是从另一台 Mac 同步来的。条目、笔记、标注、总结和译文文字已经在这里；原文从 arXiv 下载，和那边是同一个版本（\(a.versioned)）。"
        } else if page != nil {
            title = "网页原文还没有取到这台 Mac"
            detail = "这篇是在另一台 Mac 上导入的网页。条目、笔记、标注、总结和译文文字已经同步过来；原文可以在这台 Mac 上重新抓取一次。"
        } else {
            title = "原文 PDF 在另一台 Mac 上"
            detail = "这篇是在另一台 Mac 上导入的 PDF。导入的 PDF 现在还不同步；条目、笔记、标注、总结和译文文字已经同步过来。"
        }
        return VStack(spacing: 14) {
            Image(systemName: p.arxiv != nil || page != nil ? "arrow.down.doc" : "laptopcomputer.and.arrow.down").font(.system(size: 40, weight: .light)).foregroundStyle(Palette.accent)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack {
                if let a = p.arxiv {
                    Button { model.download(paperId) } label: { Label("下载原文", systemImage: "arrow.down.circle").padding(.horizontal, 8) }
                        .buttonStyle(.borderedProminent)
                    Button("打开 arXiv 页面") { NSWorkspace.shared.open(a.absURL) }
                } else if let page {
                    Button { model.importWeb(paperId, url: page) } label: { Label("重新抓取网页", systemImage: "arrow.down.circle").padding(.horizontal, 8) }
                        .buttonStyle(.borderedProminent)
                    Button("打开原网页") { NSWorkspace.shared.open(page) }
                }
                if p.translation.hasBilingual { Button("查看双语对照") { mode = .bilingual } }
            }
            .controlSize(.large)
        }
    }

    /// 译文是在另一台 Mac 上翻译的：文字同步过来了，中文 PDF 没有（这台 Mac 上也没编译过）
    func translatedElsewhere(_ p: Paper) -> Bool {
        guard p.translation.status == .done, !p.translation.hasPDF else { return false }
        // 网页文章的中文 PDF 不经过 TeX，只要翻译完成就会有：没有，就是在别处翻译的
        if p.origin == .web { return true }
        // 没有 LaTeX 源码的 PDF：以前的版本只有双语对照，也是从译文排一份中文 PDF
        if p.translation.mode == .text { return true }
        return !FileManager.default.fileExists(atPath: model.files(paperId).buildDir.path)
    }

    /// 能不能用已有的译文在本机排一份中文 PDF：LaTeX 论文要有 TeX，别的只要原文在
    func canTypeset(_ p: Paper) -> Bool { p.hasSource ? model.toolchain.hasAny : originalExists }

    func typesetHint(_ p: Paper) -> String {
        if p.translation.mode == .text, p.origin != .web {
            return "逐段双语对照可以直接看。也可以按原文的版面排一份中文 PDF：已有的译文对得上就直接用，对不上的段落会让 Codex 补翻。"
        }
        return "这篇是在另一台 Mac 上翻译的。逐段双语对照可以直接看；中文 PDF 现在还不同步。" + (canTypeset(p) ? "可以用同步来的译文在本机重新排版一份，不需要重新翻译。" : "")
    }

    func syncedTranslation(_ p: Paper) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "character.book.closed.zh").font(.system(size: 40, weight: .light)).foregroundStyle(Palette.accent)
            Text(p.translation.mode == .text && p.origin != .web ? "这篇还没有排好的中文 PDF" : "译文已经同步过来，中文 PDF 不在这台 Mac 上").font(.title3.weight(.semibold))
            Text(typesetHint(p))
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            HStack {
                if p.translation.hasBilingual {
                    Button { mode = .bilingual } label: { Label("查看双语对照", systemImage: "text.justify.leading").padding(.horizontal, 8) }
                        .buttonStyle(.borderedProminent)
                }
                if canTypeset(p) { Button("在本机生成中文 PDF") { model.recompile(paperId) } }
                if originalExists { Button("阅读原文") { mode = .original } }
            }
            .controlSize(.large)
        }
    }

    func headline(_ p: Paper) -> String {
        switch p.translation.status {
        case .none: return "还没有中文版本"
        case .failed: return "翻译未完成"
        case .cancelled: return "翻译已暂停"
        case .done: return p.translation.hasPDF ? "已翻译" : "已生成双语对照，但中文 PDF 编译失败"
        case .running: return "等待翻译"
        }
    }

    func progressCard(icon: String, title: String, job: JobState, cancel: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 36, weight: .light)).foregroundStyle(Palette.accent)
                .symbolEffect(.pulse, options: .repeating)
            Text(title).font(.title3.weight(.semibold))
            VStack(spacing: 6) {
                if job.progress >= 0 {
                    ProgressView(value: job.progress).frame(width: 320)
                } else {
                    ProgressView().progressViewStyle(.linear).frame(width: 320)
                }
                HStack {
                    Text(job.stage).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    if let d = job.detail { Text(d).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary) }
                }
                .frame(width: 320)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text("已用时 \(Self.elapsed(job.startedAt))").font(.system(size: 11).monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
            Button("取消", action: cancel).controlSize(.small)
        }
    }

    static func elapsed(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s) 秒" : "\(s / 60) 分 \(s % 60) 秒"
    }
}

// MARK: - 划词浮窗

struct SelectionAssistCard: View {
    @Bindable var assist: SelectionAssist
    var width: CGFloat = 400
    /// 浮窗开着时工具条不显示，在这里也能直接高亮
    var onHighlight: ((String) -> Void)? = nil
    var onAsk: () -> Void
    var onNote: () -> Void
    /// 译文的实际高度：卡片随内容伸缩，不再总是占满最大高度
    @State private var resultHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(isExplain ? "解释" : "翻译", systemImage: isExplain ? "lightbulb" : "character.bubble")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                if assist.running { ProgressView().controlSize(.mini) }
                Spacer()
                Button { assist.close() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            }
            Text(assist.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
            Divider()
            ScrollView {
                Text(LocalizedStringKey(assist.result.isEmpty ? "…" : assist.result))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resultHeight = $0 }
            }
            .frame(height: min(260, max(20, resultHeight)))
            HStack {
                Button("复制") { copyToPasteboard(assist.result) }.disabled(assist.result.isEmpty)
                Button("加入笔记", action: onNote).disabled(assist.result.isEmpty)
                Spacer()
                if let onHighlight { HighlightDots(onPick: onHighlight) }
                Button("继续追问", action: onAsk)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: width)
        // 不透明背景：半透明材质叠在 PDF 正文上，两层文字会混在一起
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
    }

    var isExplain: Bool { if case .explain = assist.mode { return true }; return false }
}

/// 中文 PDF 里一个汉字都没有：旧版本编译出来的方块 / 空白页，提示重新编译
struct BrokenPDFNotice: View {
    var onRecompile: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("这份中文 PDF 里没有可识别的汉字，可能是旧版本编译的（方块或空白页）。译文都在，重新编译即可，不用重新翻译。")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Button("重新编译", action: onRecompile).buttonStyle(.borderedProminent).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: 560)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(12)
    }
}

/// 左下角：页码（点击跳页）、跳转后的“返回”按钮
struct PageIndicator: View {
    let ctl: PDFController
    /// 对照模式下只有当前操作的一侧显示跳页输入框
    let isActive: Bool
    @Binding var showGoToPage: Bool
    var onOpen: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if ctl.pageCount > 0 {
            HStack(spacing: 6) {
                if showGoToPage && isActive {
                    HStack(spacing: 4) {
                        Text("跳到").foregroundStyle(.secondary)
                        TextField("页码", text: $text)
                            .textFieldStyle(.plain)
                            .frame(width: 38)
                            .multilineTextAlignment(.center)
                            .focused($focused)
                            .onSubmit { commit() }
                            .onExitCommand { showGoToPage = false }
                            .onAppear {
                                text = ""
                                DispatchQueue.main.async { focused = true }
                            }
                        Text("/ \(ctl.pageCount)").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.accent.opacity(0.6), lineWidth: 1))
                } else {
                    Button(action: onOpen) {
                        Text("\(ctl.pageIndex + 1) / \(ctl.pageCount)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("跳到指定页（⌘L）")
                }
                if ctl.canGoBack {
                    Button { ctl.goBack() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                            Text("返回")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("回到跳转前的位置（⌘[）")
                    .transition(.opacity)
                }
            }
            .padding(10)
            .animation(.snappy(duration: 0.15), value: ctl.canGoBack)
        }
    }

    func commit() {
        if let n = Int(text.trimmingCharacters(in: .whitespaces)), ctl.pageCount > 0 {
            ctl.go(to: min(max(1, n), ctl.pageCount) - 1)
        }
        showGoToPage = false
    }
}

/// 划词浮窗：放在选中文字的下方（放不下时放到上方），并始终留在阅读区内
struct AssistOverlay: View {
    let ctl: PDFController
    @Bindable var assist: SelectionAssist
    var onAsk: () -> Void
    var onNote: () -> Void
    @State private var cardHeight: CGFloat = 260

    var body: some View {
        if let r = ctl.assistAnchor {
            GeometryReader { geo in
                let w = min(400, max(240, geo.size.width - 24))
                let h = cardHeight
                let below = r.maxY + 10
                let above = r.minY - 10 - h
                let preferred = below + h <= geo.size.height - 8 ? below : (above >= 8 ? above : geo.size.height - h - 8)
                // 选中的文字滚出视野时，浮窗贴着上下边缘，不会跑到看不见的地方
                let y = min(max(8, preferred), max(8, geo.size.height - h - 8))
                let x = min(max(12, r.midX - w / 2), max(12, geo.size.width - w - 12))
                SelectionAssistCard(assist: assist, width: w,
                                    onHighlight: ctl.selectedText.isEmpty ? nil : { ctl.apply(.highlight($0)); assist.close() },
                                    onAsk: onAsk, onNote: onNote)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                    .offset(x: x, y: y)
                    .transition(.opacity)
            }
        }
    }
}
