import SwiftUI
import UniformTypeIdentifiers
import PaperCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var split = SplitColumns()
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 150, ideal: 230, max: 320)
        } content: {
            Group {
                if case .topic(let tid) = model.sidebar {
                    TopicFeedView(topicId: tid)
                } else {
                    PaperListView()
                }
            }
            .navigationSplitViewColumnWidth(min: 130, ideal: 360, max: 620)
        } detail: {
            // 用 ZStack 而不是 Group：加在 Group 上的 overlay 会跟着内容切换重建，翻书动效就会从头再放一遍
            ZStack {
                if case .topic(let tid) = model.sidebar {
                    TopicDetailView(topicId: tid)
                } else if let p = model.selectedPaper {
                    PaperDetailView(session: model.readerSession(for: p.id))
                        .id(p.id)
                } else if model.selection.count > 1 {
                    MultiSelectionView()
                } else {
                    HomeView()
                }
            }
            // 正在翻开的书盖在阅读区上面，等正文加载好再散去
            .overlay { if let o = model.opening { BookOpeningView(opening: o).id(o.id).allowsHitTesting(false) } }
            .splitGrip(.leading, width: 5)
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear { split.repair() }
        .onChange(of: model.focusReading) { _, on in
            if !split.setFocused(on) { withAnimation { columns = on ? .detailOnly : .all } }
        }
        // 专注时用系统的侧栏按钮叫出了侧边栏：退出专注，列表也一起回来
        .onChange(of: columns) { _, c in if c == .all { model.focusReading = false } }
        // 没有论文可看时（取消选择、切到领域追踪）退出专注，否则找不到列表
        .onChange(of: model.selectedPaper == nil) { _, none in if none { model.focusReading = false } }
        .onChange(of: model.selection) { old, new in
            // 离开的论文：此时才把“待读”改成“在读”（避免在“待读”列表里一点就消失）
            for id in old where !new.contains(id) { model.commitOpened(id) }
            if new.count == 1, let id = new.first, model.paper(id) != nil {
                model.markOpened(id)
                model.showInTabs(id, from: old.count == 1 ? old.first : nil)
            }
        }
        .sheet(isPresented: $model.showAddSheet) {
            AddPaperView(prefill: model.addSheetPrefill)
                .environment(model)
        }
        .sheet(item: Binding(get: { model.venueEditing.flatMap { model.paper($0) } }, set: { if $0 == nil { model.venueEditing = nil } })) { VenueEditor(paper: $0).environment(model) }
        .sheet(isPresented: Binding(get: { model.updater.showSheet && model.updater.release != nil }, set: { model.updater.showSheet = $0 })) { UpdateSheet().environment(model) }
        .sheet(item: $model.organize) { OrganizeView(request: $0).environment(model) }
        .sheet(item: $model.scout) { ScoutView(request: $0).environment(model) }
        .sheet(item: $model.folderDraft) { d in
            CollectionEditor(collection: PaperCollection(name: "", icon: "folder", colorHex: Palette.collectionColors.randomElement()!, parentId: d.parentId), isNew: true) {
                model.addFolder($0, papers: d.paperIds, gather: $1)
            }
            .environment(model)
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay { if dropTargeted { DropOverlay().transition(.opacity) } }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        // 比阅读区左下角的页码、「返回」按钮高一点，不挡住它们
        .overlay(alignment: .bottom) { ToastStack().padding(.bottom, 46) }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }), titleVisibility: .visible) {
            Button("移到废纸篓", role: .destructive) {
                if let ids = model.pendingDelete { model.deletePapers(ids) }
                model.pendingDelete = nil
            }
            Button("取消", role: .cancel) { model.pendingDelete = nil }
        } message: {
            Text("论文文件夹（PDF、译文、笔记、标注、对话）会移到废纸篓，可以撤销。")
        }
        // 别的 Mac 上删了不少论文：先问一声，再动这台 Mac 上的
        .alert(syncDeleteTitle, isPresented: Binding(get: { model.sync.deleteRequest != nil }, set: { if !$0, let r = model.sync.deleteRequest { model.sync.postponeDeletes(r) } }),
               presenting: model.sync.deleteRequest) { r in
            Button("移到废纸篓", role: .destructive) { model.sync.approveDeletes(r) }
            Button("保留这些论文") { model.sync.keepDeleted(r) }
            Button("稍后再说", role: .cancel) { model.sync.postponeDeletes(r) }
        } message: { r in
            Text(syncDeleteMessage(r))
        }
        .overlay(alignment: .top) { ClipboardBanner().padding(.top, 8) }
        .tint(Palette.tint)
    }
}

/// 专注阅读：收起侧边栏和列表，退出时按原来的宽度还原。
///
/// 三栏的 `NavigationSplitView` 在 macOS 27 上设成 `.detailOnly` 没有反应（两栏的可以），
/// 所以直接收起底层 `NSSplitViewController` 的前两栏。
@MainActor
final class SplitColumns {
    private var focused = false
    /// 想要的状态。动画没播完时只记在这里，播完再做：收起和展开叠在一起会把栏宽弄乱，甚至丢掉列表
    private var wanted = false
    private var animating = false
    private var sidebarWasHidden = false
    /// 收起之前各分隔线的位置；本来就收起的那一栏为 nil
    private var dividers: [CGFloat?] = []

    private var controller: NSSplitViewController? {
        func find(_ v: NSView) -> NSSplitViewController? {
            if let c = (v as? NSSplitView)?.delegate as? NSSplitViewController, c.splitViewItems.count == 3 { return c }
            for s in v.subviews { if let c = find(s) { return c } }
            return nil
        }
        let window = NSApp.windows.first { $0.identifier?.rawValue == "main" }
        return (window?.contentView?.superview ?? window?.contentView).flatMap(find)
    }

    /// 找不到分栏控制器时返回 false，由调用方改用 SwiftUI 的方式
    func setFocused(_ on: Bool) -> Bool {
        guard let c = controller else { return false }
        wanted = on
        step(c)
        return true
    }

    private func step(_ c: NSSplitViewController) {
        guard !animating, wanted != focused else { return }
        animating = true
        focused = wanted
        let items = Array(c.splitViewItems.dropLast())
        if focused {
            sidebarWasHidden = items[0].isCollapsed
            dividers = zip(items, c.splitView.arrangedSubviews).map { $0.isCollapsed ? nil : $1.frame.maxX }
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            // 必须用 animator()：直接赋值时系统会在展开时把窗口撑宽
            if focused {
                for i in items { i.animator().isCollapsed = true }
            } else {
                items[1].animator().isCollapsed = false
                if !sidebarWasHidden { items[0].animator().isCollapsed = false }
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.focused { self.restoreDividers(c) }
                // SwiftUI 也要跟着调整一会儿，等它停下来再接受下一次
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    MainActor.assumeIsolated {
                        self.fitToWindow(c)
                        self.animating = false
                        self.step(c)
                    }
                }
            }
        })
    }

    private func restoreDividers(_ c: NSSplitViewController) {
        for (k, x) in dividers.enumerated().reversed() { if let x { c.splitView.setPosition(x, ofDividerAt: k) } }
    }

    /// 动画进行中 SwiftUI 要是正好重新排版，会把三栏量得比窗口还宽，并一直保持下去
    private func fitToWindow(_ c: NSSplitViewController) {
        guard let host = c.view.superview, let content = host.superview, host.frame.width > content.bounds.width + 1 else { return }
        host.frame = NSRect(x: 0, y: host.frame.minY, width: content.bounds.width, height: host.frame.height)
        host.layoutSubtreeIfNeeded()
        if !focused { restoreDividers(c) }
    }

    /// 系统会记住各栏是否收起。上次在专注状态下退出的话，把列表叫回来
    func repair() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.focused, let list = self.controller?.splitViewItems[1], list.isCollapsed else { return }
            list.animator().isCollapsed = false
        }
    }
}

// MARK: - 提示

/// 一键检索会议 / 期刊的进度，可以随时停下
struct VenueSweepBar: View {
    @Environment(AppModel.self) private var model
    let sweep: VenueSweep

    var body: some View {
        HStack(spacing: 9) {
            ProgressView(value: Double(sweep.done), total: Double(max(sweep.total, 1)))
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text("正在检索会议和期刊 \(sweep.done) / \(sweep.total)" + (sweep.found > 0 ? " · 新查到 \(sweep.found) 篇" : ""))
                .font(.system(size: 12.5)).monospacedDigit()
            Button("停止") { model.stopVenueSearch() }
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }
}

/// 菜单里的一键检索：未检索的、还没有出处的、全部
struct VenueSearchMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.venueSweep {
            Button("停止检索（\(s.done) / \(s.total)）") { model.stopVenueSearch() }
        } else {
            let fresh = model.venueSearchTargets(.unsearched).count, bare = model.venueSearchTargets(.unpublished).count, all = model.venueSearchTargets(.all).count
            Button(fresh > 0 ? "检索还没检索过的（\(fresh) 篇）" : "检索还没检索过的（都检索过了）") { model.searchVenues(.unsearched) }
                .disabled(fresh == 0)
            Button("重新检索还没有出处的（\(bare) 篇）") { model.searchVenues(.unpublished) }
                .disabled(bare == 0)
            Button("重新检索全部（\(all) 篇）") { model.searchVenues(.all) }
                .disabled(all == 0)
        }
    }
}

struct ToastStack: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 8) {
            if let s = model.venueSweep {
                VenueSweepBar(sweep: s)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ForEach(model.toasts) { t in
                ToastView(toast: t)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // 鼠标停在提示上时暂停计时，方便阅读或点按钮
        .onHover { model.setToastHovered($0) }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    let toast: Toast
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol ?? (toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                .foregroundStyle(toast.symbol != nil ? Palette.accent : toast.isError ? .orange : .green)
            Text(toast.message).font(.system(size: 12.5)).lineLimit(3)
            if toast.isError || toast.detail != nil {
                Button("详情") { showDetail = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .popover(isPresented: $showDetail, arrowEdge: .top) {
                        ToastDetail(text: toast.detail ?? toast.message)
                    }
                    // 看详情时这条提示不消失（详情是单独的小窗，鼠标移进去会被当成离开了提示）
                    .onChange(of: showDetail) { _, open in model.setToastPinned(toast.id, open) }
            }
            if toast.isError {
                Button { copyToPasteboard(toast.detail ?? toast.message); model.toast("已复制错误信息") } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("复制错误信息")
            }
            if let s = toast.second {
                Button(s.label) {
                    s.run()
                    model.dismissToast(toast.id)
                }
                .controlSize(.small)
            }
            if let label = toast.actionLabel, let action = toast.action {
                Button(label) {
                    action()
                    model.dismissToast(toast.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Button { model.dismissToast(toast.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .frame(maxWidth: 600)
    }
}

struct ToastDetail: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            HStack {
                Spacer()
                Button("复制") { copyToPasteboard(text) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 440)
    }
}

extension ContentView {
    /// 处理拖入窗口的内容：本地文件 / arXiv 链接
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.importFiles([url]) }
                }
            } else if p.canLoadObject(ofClass: URL.self) {
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.addLink(url.absoluteString) }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                handled = true
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    guard let s else { return }
                    Task { @MainActor in if AppModel.canAddLink(s) { model.addLink(s) } }
                }
            }
        }
        return handled
    }

    var syncDeleteTitle: String {
        "另一台 Mac 上删除了 \(model.sync.deleteRequest?.papers.count ?? 0) 篇论文"
    }

    func syncDeleteMessage(_ r: SyncDeleteRequest) -> String {
        let titles = r.papers.compactMap { model.paper($0)?.displayTitle }.prefix(3).map { "「\(SyncCoordinator.short($0, 30))」" }
        let sample = titles.isEmpty ? "" : "包括" + titles.joined(separator: "、") + (r.papers.count > titles.count ? "等" : "") + "。\n"
        return sample + "这台 Mac 上也移到废纸篓吗？选“保留”的话，这些论文会回到所有 Mac 上。"
    }

    var deleteTitle: String {
        guard let ids = model.pendingDelete else { return "" }
        if ids.count == 1, let p = model.paper(ids.first) { return "将「\(p.displayTitle.prefix(40))」移到废纸篓？" }
        return "将 \(ids.count) 篇论文移到废纸篓？"
    }
}

struct ClipboardBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        // 启动时文献库还没读完就会检查剪贴板：等读完、确实没有这篇再提示
        if let s = model.clipboardSuggestion, let id = ArxivID.parse(s), model.libraryLoaded, model.paper(LibraryStore.paperId(forArxiv: id)) == nil {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.clipboard").foregroundStyle(Palette.accent)
                Text("检测到剪贴板中的 arXiv 论文 **\(id.versioned)**").font(.system(size: 12.5))
                Button("添加并翻译") { model.addArxiv(s) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button { model.dismissClipboard() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// 环境检查清单
struct StatusChecklist: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row(ok: model.codexState.isReady, checking: model.codexState == .checking,
                title: codexTitle, hint: codexHint)
            row(ok: model.toolchain.hasAny, checking: false,
                title: model.toolchain.hasAny ? "TeX 已就绪（\(model.toolchain.available.map(\.rawValue).joined(separator: " / "))）" : "未检测到 TeX",
                hint: "没有 TeX 时只能生成双语网页视图。可安装 MacTeX，或在设置中一键安装 Tectonic")
            if model.toolchain.hasAny {
                row(ok: model.cjkReport?.ok ?? false, checking: model.cjkChecking || model.cjkReport == nil,
                    title: cjkTitle,
                    hint: model.cjkReport.map { CJKDoctor.fixHint($0) } ?? "")
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    var cjkTitle: String {
        guard let r = model.cjkReport else { return "正在检查中文排版…" }
        if let b = r.best { return "中文排版正常（\(b.0.rawValue)，\(b.0 == .pdflatex ? "文鼎字体" : b.1.summary)）" }
        return "中文排版有问题：生成的中文 PDF 可能出现方块"
    }

    var codexHint: String {
        if model.codexNeedsLogin { return "在“终端”里运行 codex login，用你的 ChatGPT 账号登录。登录后回到这里会自动连上" }
        if case .error = model.codexState { return "到 设置 → Codex 点“一键检查”，看是哪里出了问题" }
        return "需要安装 Codex CLI 并登录：npm i -g @openai/codex && codex login。装好后到 设置 → Codex 点“一键检查”"
    }

    var codexTitle: String {
        if model.codexNeedsLogin { return "Codex 已安装，还没有登录" }
        switch model.codexState {
        case .checking: return "正在检查 Codex…"
        case .ready(let v): return "Codex 已连接（\(v)，\(model.models.count) 个模型可用）"
        case .missing: return "未找到 Codex CLI"
        case .error(let e): return "Codex 错误：\(e)"
        }
    }

    @ViewBuilder
    func row(ok: Bool, checking: Bool, title: String, hint: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if checking { ProgressView().controlSize(.small).frame(width: 16) }
            else { Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ok ? .green : .orange) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                if !ok && !checking {
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if !ok && !checking {
                Button("设置") { openSettings() }.controlSize(.small)
            }
        }
    }
}

struct MultiSelectionView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("已选择 \(model.selection.count) 篇论文").font(.title3.weight(.semibold))
            HStack {
                Menu("移到文件夹") { MoveToFolderItems(ids: model.selection) }
                    .fixedSize()
                Button("自动归类…") { model.organize = OrganizeRequest(paperIds: model.selection.sorted()) }
                Button("全部翻译") {
                    for id in model.selection.sorted() { model.translate(id) }
                    let queued = model.selection.filter { model.queuePosition($0) != nil }.count
                    if queued > 0 { model.toast("\(model.selection.count - queued) 篇开始翻译，\(queued) 篇排队（侧边栏底部可查看队列）") }
                }
                Button("全部总结") { for id in model.selection { model.summarize(id) } }
                Button("移到废纸篓…", role: .destructive) { model.requestDelete(model.selection) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


/// 拖入文件时的提示层
struct DropOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.9)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2.5, dash: [9, 6]))
                .padding(24)
            VStack(spacing: 14) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 44)).foregroundStyle(Palette.accent)
                Text("松开以导入").font(.system(size: 20, weight: .semibold))
                VStack(alignment: .leading, spacing: 6) {
                    Label("PDF：AI 识别标题作者，翻译为逐段双语", systemImage: "doc.richtext")
                    Label("LaTeX 工程（文件夹 / .zip / .tar.gz / .tex）：编译原文并翻译成保留版式的中文 PDF", systemImage: "chevron.left.forwardslash.chevron.right")
                    Label("arXiv 链接：自动下载；其它网页（技术报告、博客）：提取正文后翻译", systemImage: "link")
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
    }
}
