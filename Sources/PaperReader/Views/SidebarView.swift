import SwiftUI
import PaperCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: PaperCollection?
    /// 收起的文件夹（每行一个 ID）
    @AppStorage("sidebar.collapsedFolders") private var collapsedRaw = ""
    @State private var renamingTag: String?
    @State private var renamingSmart: SmartCollection?

    var collapsedFolders: Set<String> { Set(collapsedRaw.split(separator: "\n").map(String.init)) }

    var body: some View {
        @Bindable var model = model
        let folders = model.index.folderTree(collapsed: collapsedFolders)
        // 一次遍历算出所有数量（以前每一行各遍历一遍全部论文）
        let counts = model.sidebarCounts()
        let tags = counts.tag.keys.sorted()
        List(selection: $model.sidebar) {
            Section("文献库") {
                row(.all, "全部论文", "books.vertical", counts)
                row(.recent, "最近阅读", "clock", counts)
                row(.starred, "收藏", "star", counts)
                row(.translated, "已翻译", "character.book.closed.zh", counts)
            }
            Section {
                ForEach(folders) { r in
                    folderRow(r, count: counts[.collection(r.id)])
                }
                .onMove { from, to in reorder(folders, from: from, to: to) }
                row(.unfiled, "未归类", "tray", counts)
                    .dropDestination(for: String.self) { ids, _ in model.dropPapers(ids, on: nil) }
                    .contextMenu {
                        Button("自动归类…") { model.organize = OrganizeRequest(paperIds: model.unfiledIds) }.disabled(counts.unfiled == 0)
                    }
            } header: {
                HStack {
                    Text("文件夹")
                    Spacer()
                    Menu {
                        Button("新建文件夹…") { model.folderDraft = FolderDraft() }
                        Button("自动归类未归类的论文（\(counts.unfiled)）…") { model.organize = OrganizeRequest(paperIds: model.unfiledIds) }
                            .disabled(counts.unfiled == 0)
                        Button("通看全库，找新领域…") { model.organize = .discover }.disabled(model.papers.count < 6)
                        Divider()
                        Button("让 Codex 找论文…") { model.openScout() }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("新建文件夹、自动归类、找新领域")
                }
            }
            Section {
                ForEach(model.radar.topics) { t in
                    TopicSidebarRow(topic: t).tag(SidebarItem.topic(t.id))
                }
                .onMove { from, to in model.radar.move(from: from, to: to) }
            } header: {
                HStack {
                    Text("领域追踪")
                    Spacer()
                    Menu {
                        Button("新建方向…") { model.radar.newTopic() }
                        Menu("从文件夹开始追踪") {
                            ForEach(model.index.folderTree().filter { model.radar.tracking($0.id) == nil }) { r in
                                Button(model.index.folderPath(r.id)) { model.radar.track(r.id) }
                            }
                        }
                        .disabled(model.index.collections.allSatisfy { model.radar.tracking($0.id) != nil })
                        Button("全部搜索近期精选") { model.radar.refreshAll() }
                            .disabled(model.radar.topics.isEmpty)
                        if model.radar.missingDefaults {
                            Divider()
                            Button("恢复默认方向") { model.radar.restoreDefaults() }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("新建方向、全部更新")
                }
            }
            Section("阅读状态") {
                ForEach(ReadingStatus.allCases) { s in
                    row(.status(s), s.label, s.symbol, counts)
                }
            }
            if !model.index.smartCollections.isEmpty {
                Section("智能分类") {
                    ForEach(model.index.smartCollections) { sc in
                        Label(sc.name, systemImage: sc.icon)
                            .badge(counts[.smart(sc.id)])
                            .tag(SidebarItem.smart(sc.id))
                            .help(smartHelp(sc))
                            .contextMenu {
                                Button("重命名…") { renamingSmart = sc }
                                Button("用当前搜索与筛选更新") {
                                    var u = sc
                                    u.query = model.searchText
                                    u.filter = model.filter
                                    model.updateSmartCollection(u)
                                    model.searchText = ""
                                    model.filter = PaperFilter()
                                }
                                .disabled(model.searchText.trimmingCharacters(in: .whitespaces).isEmpty && model.filter.isEmpty)
                                Divider()
                                Button("删除智能分类", role: .destructive) { model.deleteSmartCollection(sc.id) }
                            }
                    }
                }
            }
            if !tags.isEmpty {
                Section("标签") {
                    ForEach(tags, id: \.self) { t in
                        Label {
                            Text(t)
                        } icon: {
                            Circle().fill(Palette.tagColor(t, custom: model.index.tagColors)).frame(width: 8, height: 8)
                        }
                        .badge(counts[.tag(t)])
                        .tag(SidebarItem.tag(t))
                        .contextMenu {
                            Button("重命名…") { renamingTag = t }
                            Menu("颜色") {
                                ForEach(Palette.tagColors, id: \.self) { hex in
                                    Button { model.index.tagColors[t] = hex; model.store.saveIndex(model.index) } label: {
                                        Label(hex, systemImage: "circle.fill")
                                    }
                                }
                            }
                        }
                        .dropDestination(for: String.self) { ids, _ in
                            model.addTag(t, to: Set(ids)); return true
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarFooter() }
        .splitGrip(.trailing, width: 7)
        .sheet(item: Binding(get: { model.radar.editing }, set: { model.radar.editing = $0 })) { t in
            TopicEditor(topic: t, isNew: model.radar.editingIsNew) { model.radar.save($0) }.environment(model)
        }
        .sheet(item: $editing) { c in
            CollectionEditor(collection: c) { c, _ in model.updateCollection(c) }.environment(model)
        }
        .sheet(item: Binding(get: { renamingTag.map { IdentifiedString(value: $0) } }, set: { renamingTag = $0?.value })) { t in
            RenameSheet(title: "重命名标签", initial: t.value) { model.renameTag(t.value, to: $0) }
        }
        .sheet(item: $renamingSmart) { sc in
            RenameSheet(title: "重命名智能分类", initial: sc.name) { name in
                var u = sc
                u.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? sc.name : name
                model.updateSmartCollection(u)
            }
        }
    }

    func smartHelp(_ sc: SmartCollection) -> String {
        let parts = (sc.query.trimmingCharacters(in: .whitespaces).isEmpty ? [] : ["搜索“\(sc.query)”"]) + sc.filter.summary
        return parts.isEmpty ? "全部论文" : parts.joined(separator: " · ")
    }

    func row(_ item: SidebarItem, _ title: String, _ symbol: String, _ counts: SidebarCounts) -> some View {
        Label(title, systemImage: symbol)
            .badge(counts[item])
            .tag(item)
    }

    func folderRow(_ r: FolderRow, count: Int) -> some View {
        let c = r.folder
        let collapsed = collapsedFolders.contains(c.id)
        return Label {
            HStack(spacing: 4) {
                Text(c.name).lineLimit(1)
                if model.filer.gathering.contains(c.id) { ProgressView().controlSize(.mini).help("正在从库里找属于这个领域的论文") }
                if let t = model.radar.tracking(c.id) {
                    Button { model.sidebar = .topic(t.id) } label: {
                        Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 9)).foregroundStyle(.secondary)
                            .frame(width: 16, height: 16).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("正在追踪这个领域，点击查看新论文")
                }
                if r.hasChildren {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            collapsedRaw = collapsedFolders.symmetricDifference([c.id]).sorted().joined(separator: "\n")
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(collapsed ? "展开子文件夹" : "收起子文件夹")
                }
            }
        } icon: {
            Image(systemName: c.icon).foregroundStyle(Color(hex: c.colorHex))
        }
        .padding(.leading, CGFloat(r.depth) * 14)
        .help(c.about ?? "")
        .badge(count)
        .tag(SidebarItem.collection(c.id))
        .contextMenu {
            Button("和这些论文对话") { model.chatWithFolder(c.id) }.disabled(count == 0)
            Button("让 Codex 找这个领域的论文…") { model.openScout(folder: c.id) }
            Button("从库里收入相关的论文") { model.filer.gather(c.id) }.disabled(model.filer.gathering.contains(c.id))
            Button(model.radar.tracking(c.id) != nil ? "打开这个领域的追踪" : "追踪这个领域的新论文") { model.radar.track(c.id) }
            Divider()
            Button("新建子文件夹…") { model.folderDraft = FolderDraft(parentId: c.id) }
            Button("编辑…") { editing = c }
            Divider()
            Button("删除文件夹", role: .destructive) { model.deleteCollection(c.id) }
        }
        .dropDestination(for: String.self) { ids, _ in model.dropPapers(ids, on: c.id) }
    }

    /// 拖动排序：放到哪一行前面，就成为那一行的同级；放到最后则到顶层末尾
    func reorder(_ rows: [FolderRow], from: IndexSet, to: Int) {
        guard let i = from.first else { return }
        let next = to < rows.count ? rows[to].id : nil
        guard next != rows[i].id else { return }
        model.moveFolder(rows[i].id, into: next.flatMap { model.index.folderParent($0) }, before: next)
    }
}

struct IdentifiedString: Identifiable { let value: String; var id: String { value } }

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var showJobs = false

    var body: some View {
        VStack(spacing: 6) {
            if !model.activeJobs.isEmpty || !model.translationQueue.isEmpty || !model.failures.isEmpty {
                Button { showJobs.toggle() } label: {
                    HStack(spacing: 6) {
                        if !model.activeJobs.isEmpty {
                            ProgressView().controlSize(.mini)
                        } else if !model.failures.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 10))
                        } else {
                            Image(systemName: model.queuePaused ? "pause.circle" : "hourglass").font(.system(size: 10))
                        }
                        Text(footerSummary).font(.system(size: 11.5)).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up").font(.system(size: 9))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("任务中心")
                .popover(isPresented: $showJobs, arrowEdge: .trailing) { JobsPopover().environment(model) }
            }
            if let r = model.retypesetting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在重排中文 PDF \(r.done + 1)/\(r.total)").font(.system(size: 11.5)).lineLimit(1)
                    Spacer()
                    Button("停止") { model.stopRetypesetting() }.controlSize(.mini).help("正在排的这篇会做完，后面的不再继续")
                }
            }
            if model.filer.working > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在归类 \(model.filer.working) 篇新论文").font(.system(size: 11.5)).lineLimit(1)
                    Spacer()
                }
            }
            UpdateFooterRow()
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                #if !DEMO   // 演示动图里不显示自己账号的用量
                if let rl = model.rateLimit {
                    Text("额度 \(Int(rl.usedPercent))%")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(rl.usedPercent > 85 ? .orange : .secondary)
                        .help(rl.resetsAt.map { "Codex 用量（本周期已用 \(Int(rl.usedPercent))%），\($0.relativeString)重置" } ?? "Codex 用量")
                }
                #endif
                Button { openSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("设置")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    var footerSummary: String {
        var parts: [String] = []
        if !model.activeJobs.isEmpty { parts.append("\(model.activeJobs.count) 个进行中") }
        if !model.translationQueue.isEmpty { parts.append("\(model.translationQueue.count) 篇排队" + (model.queuePaused ? "（已暂停）" : "")) }
        if !model.failures.isEmpty { parts.append("\(model.failures.count) 个失败") }
        return parts.joined(separator: " · ")
    }

    var statusColor: Color {
        switch model.codexState {
        case .ready: return .green
        case .checking: return .yellow
        default: return .orange
        }
    }

    var statusText: String {
        switch model.codexState {
        case .ready: return "Codex 已连接"
        case .checking: return "正在连接 Codex…"
        case .missing: return "未找到 Codex"
        case .error: return model.codexNeedsLogin ? "Codex 还没有登录" : "Codex 连接失败"
        }
    }
}

/// 任务中心：进行中、排队、失败
struct JobsPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !model.activeJobs.isEmpty {
                    section("进行中")
                    ForEach(model.activeJobs) { j in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: j.kind.symbol).foregroundStyle(Palette.accent)
                                title(j.paperId)
                                Spacer()
                                Button { model.cancelJob(j.paperId, j.kind) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("取消")
                            }
                            if j.progress >= 0 { ProgressView(value: j.progress) } else { ProgressView().progressViewStyle(.linear) }
                            Text([j.stage, j.detail].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !model.translationQueue.isEmpty || model.queuePaused {
                    HStack {
                        section(model.queuePaused ? "翻译队列（已暂停）" : "翻译队列")
                        Spacer()
                        if model.queuePaused {
                            Button("继续") { model.resumeQueue() }
                        } else {
                            Menu("暂停") {
                                Button("暂停（正在翻译的继续完成）") { model.pauseQueue(interrupt: false) }
                                Button("暂停并中断正在翻译的") { model.pauseQueue(interrupt: true) }
                            }
                            .fixedSize()
                        }
                    }
                    .controlSize(.small)
                    if model.translationQueue.isEmpty {
                        Text("队列为空").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.translationQueue.enumerated()), id: \.element.id) { k, q in
                        HStack(spacing: 6) {
                            Text("\(k + 1)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary).frame(width: 16)
                            title(q.paperId)
                            if q.fresh { Text("重译").font(.system(size: 10)).foregroundStyle(.secondary) }
                            Spacer()
                            Menu {
                                Button("立即开始") { model.startQueuedNow(q.paperId) }
                                Button("移到最前") { model.moveToFront(q.paperId) }.disabled(k == 0)
                                Divider()
                                Button("移出队列") { model.dequeue(q.paperId) }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                    Text("同时最多翻译 \(model.settings.maxConcurrentTranslations) 篇，可在设置 → 翻译中调整").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                if !model.failures.isEmpty {
                    HStack {
                        section("最近失败")
                        Spacer()
                        Button("全部重试") { for f in model.failures where f.retry != nil { model.retry(f) } }
                        Button("清除") { model.clearFailures() }
                    }
                    .controlSize(.small)
                    ForEach(model.failures) { f in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: f.kind.symbol).foregroundStyle(.orange)
                                title(f.paperId)
                                Spacer()
                                if f.retry != nil {
                                    Button("重试") { model.retry(f) }.controlSize(.small)
                                }
                            }
                            Text("\(f.label)失败 · \(f.date.relativeString)：\(f.message)")
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                                .contextMenu { Button("复制错误信息") { copyToPasteboard(f.message) } }
                        }
                    }
                }
                if model.activeJobs.isEmpty && model.translationQueue.isEmpty && model.failures.isEmpty && !model.queuePaused {
                    Text("没有任务").foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
        .frame(width: 360)
        .frame(maxHeight: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    func section(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }

    func title(_ pid: String) -> some View {
        Button { model.selection = [pid] } label: {
            Text(model.paper(pid)?.displayTitle ?? pid).lineLimit(1).font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.plain)
        .help("在列表中选中")
    }
}

/// 新建 / 编辑文件夹
struct CollectionEditor: View {
    @Environment(AppModel.self) private var model
    @State var collection: PaperCollection
    var isNew = false
    /// 第二个参数：保存后让 Codex 从库里收集属于它的论文
    var onSave: (PaperCollection, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var gather = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "新建文件夹" : "编辑文件夹").font(.headline)
            TextField("名称", text: $collection.name).textFieldStyle(.roundedBorder)
            TextField("收什么、不收什么（可以不填，自动归类时按它判断）", text: Binding(get: { collection.about ?? "" }, set: { collection.about = $0.isEmpty ? nil : $0 }), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...5)
            if isNew, model.codexState.isReady, !FilingRules.isStatusFolder(collection.name) {
                Toggle("让 Codex 从库里收入属于它的论文", isOn: $gather)
            }
            Picker("位置", selection: $collection.parentId) {
                Text("顶层").tag(String?.none)
                ForEach(model.index.folderTree().filter { isNew || model.index.canMoveFolder(collection.id, into: $0.id) }) { r in
                    Text(model.index.folderPath(r.id)).tag(Optional(r.id))
                }
            }
            Text("图标").font(.subheadline).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30)), count: 8), spacing: 8) {
                ForEach(Palette.collectionIcons, id: \.self) { icon in
                    Image(systemName: icon)
                        .frame(width: 28, height: 28)
                        .background(collection.icon == icon ? Color(hex: collection.colorHex).opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Color(hex: collection.colorHex))
                        .onTapGesture { collection.icon = icon }
                }
            }
            Text("颜色").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(Palette.collectionColors, id: \.self) { hex in
                    Circle().fill(Color(hex: hex)).frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(.primary.opacity(collection.colorHex == hex ? 0.7 : 0), lineWidth: 2))
                        .onTapGesture { collection.colorHex = hex }
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    onSave(collection, isNew && gather && model.codexState.isReady && !FilingRules.isStatusFolder(collection.name))
                    dismiss()
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(collection.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

struct RenameSheet: View {
    var title: String
    @State var initial: String
    var onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("", text: $initial).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { onSave(initial); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 300)
    }
}
