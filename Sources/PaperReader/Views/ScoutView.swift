import SwiftUI
import PaperCore

/// 打开“让 Codex 找论文”时带的信息
struct ScoutRequest: Identifiable {
    let id = UUID()
    /// 给哪个文件夹找
    var folder: String?
    var query = ""
}

/// 找到的论文放到哪里
enum ScoutTarget: Hashable {
    /// 按平常的自动归类
    case auto
    /// 用 Codex 起的名字新建一个领域
    case new
    case folder(String)
}

@Observable @MainActor
final class ScoutSession {
    enum Phase { case setup, running, results }
    var phase: Phase = .setup
    var query = ""
    /// 只要最近多少天的，0 = 不限
    var days = 0
    var stage = ""
    var error: String?
    var report = PaperScout.Report()
    var chosen: Set<String> = []
    var target: ScoutTarget = .auto
    var newName = ""
    /// 新领域建在哪个文件夹下面（nil = 顶层）
    var parent: String?
    private(set) var startedAt = Date()
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ model: AppModel, folder: String?) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase != .running, !q.isEmpty || folder != nil else { return }
        let c = folder.flatMap { f in model.index.collections.first { $0.id == f } }
        let scope = folder.map { model.index.folderScope($0) } ?? []
        // 联网搜索时只带公开论文的标题：本地导入的可能还没发表
        let examples = model.papers.filter { $0.origin != .local && !scope.isDisjoint(with: $0.collections) }.sorted { $0.addedAt > $1.addedAt }.map(\.displayTitle)
        let text = [c.map { "领域：\($0.name)" }, q.isEmpty ? nil : q].compactMap { $0 }.joined(separator: "\n")
        let days = days == 0 ? nil : days, m = model.settings.summaryModel.isEmpty ? nil : model.settings.summaryModel
        let effort = model.settings.summaryEffort
        phase = .running
        error = nil
        startedAt = Date()
        stage = "Codex 正在联网搜索…"
        task = Task {
            do {
                let r = try await PaperScout.search(text, about: c?.about ?? "", examples: examples, days: days, model: m, effort: effort) { s in
                    Task { @MainActor in if self.phase == .running { self.stage = s } }
                }
                guard !Task.isCancelled else { return }
                var place: (same: String?, parent: String?) = (nil, nil)
                if folder == nil, !r.items.isEmpty, !r.name.isEmpty {
                    stage = "正在对照已有的文件夹…"
                    place = await Organizer.locate(name: r.name, about: r.about, titles: r.items.map(\.title), index: model.index, papers: model.papers, model: m)
                    guard !Task.isCancelled else { return }
                }
                report = r
                newName = r.name
                parent = place.parent
                target = (folder ?? place.same).map { .folder($0) } ?? (r.name.isEmpty ? .auto : .new)
                // 条件有出入的列出来，但不替用户选上
                chosen = Set(r.items.map(\.id)).subtracting(r.near)
                if chosen.isEmpty { chosen = r.near }
                if r.items.isEmpty {
                    error = "没有找到" + (r.dropped > 0 ? "能核实的论文（\(r.dropped) 条对不上，已去掉）" : "论文") + "，换个说法再试一次。"
                    phase = .setup
                } else {
                    phase = .results
                }
                await model.refreshRateLimit()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .setup
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if phase == .running { phase = .setup }
    }
}

/// 让 Codex 联网找一个领域的论文，核对后加入文献库
struct ScoutView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ScoutRequest
    @State var session = ScoutSession()
    @State private var translate = false

    private var folder: PaperCollection? { request.folder.flatMap { f in model.index.collections.first { $0.id == f } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label(folder.map { "找「\($0.name)」的论文" } ?? "让 Codex 找论文", systemImage: "globe.badge.chevron.backward").font(.headline)
                Spacer()
            }
            switch session.phase {
            case .setup: setup
            case .running: running
            case .results: results
            }
        }
        .padding(20)
        .frame(width: 680)
        .onAppear {
            if session.query.isEmpty { session.query = request.query }
            translate = model.settings.autoTranslate
        }
        .onDisappear { session.cancel() }
    }

    var setup: some View {
        @Bindable var session = session
        return VStack(alignment: .leading, spacing: 12) {
            Text(folder == nil ? "用一句话说明想找哪一类论文。Codex 会自己换着说法联网搜索，找到的每一篇都会到 arXiv 核对编号和标题，再由你挑选加入。"
                 : "Codex 会参照这个文件夹里已有的论文联网搜索，找到的每一篇都会到 arXiv 核对编号和标题，再由你挑选加入。可以补充说明，也可以直接开始。")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(folder == nil ? "例如：不调用闭源大模型，自己训练 4B–27B 的开源模型做实时 robot-use agent，像 AuroRUA、PEAR" : "补充说明（可以不填），例如：只要有真机实验的",
                      text: $session.query, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(3...6)
            Picker("时间", selection: $session.days) {
                Text("不限").tag(0)
                Text("最近 30 天").tag(30)
                Text("最近 90 天").tag(90)
                Text("最近一年").tag(365)
            }
            .fixedSize()
            if let e = session.error {
                Label(e, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled)
            }
            if !model.codexState.isReady {
                Label("Codex 未就绪，暂时不能搜索（设置 → Codex）", systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack {
                Text("一般要一到三分钟").font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始搜索") { session.start(model, folder: request.folder) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.codexState.isReady || (folder == nil && session.query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2))
            }
        }
    }

    var running: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(session.stage).font(.system(size: 12.5)).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text("已用时 \(TranslationStatusView.elapsed(session.startedAt))").font(.system(size: 11).monospacedDigit()).foregroundStyle(.tertiary)
            }
            Button("停止") { session.cancel() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    /// 库里已经有的那篇
    func existing(_ it: RadarItem) -> Paper? {
        if let a = it.arxivId.flatMap(ArxivID.parse) { return model.paper(LibraryStore.paperId(forArxiv: a)) }
        return WebURL.normalize(it.url).flatMap { model.paper(WebURL.paperId(for: $0)) }
    }

    var results: some View {
        @Bindable var session = session
        let r = session.report
        let new = r.items.filter { session.chosen.contains($0.id) && existing($0) == nil }
        let inLibrary = r.items.filter { session.chosen.contains($0.id) && existing($0) != nil }
        return VStack(alignment: .leading, spacing: 12) {
            if folder == nil, !r.name.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.name).font(.system(size: 14, weight: .semibold))
                    if !r.about.isEmpty { Text(r.about).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(r.items) { it in row(it) }
                }
                .padding(12)
            }
            .frame(height: 380)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 10) {
                Picker("放到", selection: $session.target) {
                    Text("自动归类").tag(ScoutTarget.auto)
                    if !r.name.isEmpty { Text("新建领域").tag(ScoutTarget.new) }
                    Divider()
                    ForEach(model.index.folderTree()) { row in Text(model.index.folderPath(row.id)).tag(ScoutTarget.folder(row.id)) }
                }
                .fixedSize()
                if session.target == .new {
                    TextField("名称", text: $session.newName).textFieldStyle(.roundedBorder).frame(width: 170)
                    Picker("建在", selection: $session.parent) {
                        Text("最外层").tag(String?.none)
                        Divider()
                        ForEach(model.index.folderTree()) { row in Text(model.index.folderPath(row.id)).tag(String?.some(row.id)) }
                    }
                    .frame(maxWidth: 200)
                }
                Spacer()
                Toggle("加入后翻译", isOn: $translate).help("一次加入很多篇时会用掉较多 Codex 额度")
            }
            .font(.system(size: 12))
            HStack {
                Button("重新搜索") { session.phase = .setup }
                Text("找到 \(r.items.count) 篇" + (r.dropped > 0 ? "，去掉核对不上的 \(r.dropped) 条" : "")).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(new.isEmpty && !inLibrary.isEmpty && session.target != .auto ? "放入 \(inLibrary.count) 篇" : "加入 \(new.count) 篇") {
                    model.addFound(new, existing: inLibrary.compactMap { existing($0)?.id }, target: session.target, name: session.newName, parent: session.parent, about: r.about, translate: translate)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(new.isEmpty && (inLibrary.isEmpty || session.target == .auto))
            }
        }
    }

    func row(_ it: RadarItem) -> some View {
        let have = existing(it) != nil
        return HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(get: { session.chosen.contains(it.id) }, set: { on in if on { session.chosen.insert(it.id) } else { session.chosen.remove(it.id) } }))
                .labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 3) {
                Text(title: it.title).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if let t = it.tldr { Text(t).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                // 相近的要让人看得到差在哪里，才好决定要不要
                if session.report.near.contains(it.id), let r = it.reason { Text(r).font(.system(size: 11.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 6) {
                    if have { Chip(text: "已在库中", color: Palette.accent) }
                    if session.report.near.contains(it.id) { Chip(text: "相近", color: .orange) }
                    if let d = it.date { Chip(text: d.shortString) }
                    Chip(text: it.source)
                    if let u = URL(string: it.url) { Button("查看") { NSWorkspace.shared.open(u) }.buttonStyle(.link).font(.system(size: 11)).help(it.url) }
                }
            }
            Spacer(minLength: 0)
        }
        .help(it.reason ?? "")
    }
}

extension AppModel {
    /// 把找到的论文加入文献库并放进领域。一次最多同时下载 3 篇，不给 arXiv 压力
    func addFound(_ items: [RadarItem], existing: [String], target: ScoutTarget, name: String, parent: String? = nil, about: String, translate: Bool) {
        var folder: String?
        switch target {
        case .auto: break
        case .folder(let f): folder = f
        case .new:
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty else { break }
            let above = parent.flatMap { f in index.collections.contains { $0.id == f } ? index.folderNames(f) : nil } ?? []
            let r = index.ensureFolder(above + [n], palette: Palette.collectionColors)
            if let f = r.id, r.created.contains(f), let i = index.collections.firstIndex(where: { $0.id == f }) { index.collections[i].about = about }
            store.saveIndex(index)
            folder = r.id
        }
        if let folder, !existing.isEmpty { applyGather(existing, to: folder, quiet: true) }
        guard !items.isEmpty else { return }
        let where_ = folder.flatMap { f in self.index.collections.first { $0.id == f }?.name }
        toast("正在加入 \(items.count) 篇论文" + (where_.map { "到「\($0)」" } ?? ""), symbol: "arrow.down.circle.fill")
        let store = self.store
        Task {
            for it in items {
                while jobs.values.filter({ $0.kind == .download }).count >= 3 { try? await Task.sleep(for: .milliseconds(400)) }
                guard store === self.store else { return }
                let id = it.arxivId.map { a in ArxivID.parse(a).map { LibraryStore.paperId(forArxiv: $0) } ?? "" } ?? WebURL.normalize(it.url).map { WebURL.paperId(for: $0) } ?? ""
                if translate { translateAfterImport.insert(id) } else { skipAutoTranslate.insert(id) }
                // 加到一半时用户把这个文件夹删了：按自动归类处理
                let to = folder.flatMap { f in index.collections.contains { $0.id == f } ? f : nil }
                if let a = it.arxivId { addArxiv(a, collection: to, reveal: false) } else { addWebPage(it.url, collection: to, reveal: false) }
            }
        }
    }
}
