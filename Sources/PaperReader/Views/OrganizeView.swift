import SwiftUI
import PaperCore

/// 要自动归类的论文
struct OrganizeRequest: Identifiable {
    let id = UUID()
    var paperIds: [String]
    /// 不给指定的论文归类，而是通看整个文献库，找已经成形、还没单独分出来的领域
    var discovers = false

    static var discover: OrganizeRequest { OrganizeRequest(paperIds: [], discovers: true) }
}

/// 自动归类的过程：要求 → Codex 出方案 → 预览、修改 → 应用
@Observable @MainActor
final class OrganizeSession {
    enum Phase { case setup, running, preview }
    var phase: Phase = .setup
    var hint = ""
    var error: String?
    /// 不是出错，只是没有结果
    var note: String?
    var progress = 0
    var items: [FolderSuggestion] = []
    /// 新领域的定义，应用时写进文件夹
    var abouts: [[String]: String] = [:]
    /// 正在编辑、还没按回车的文件夹名称
    @ObservationIgnored var drafts: [[String]: String] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ model: AppModel, request: OrganizeRequest) {
        let papers = request.paperIds.compactMap { model.paper($0) }, all = model.papers
        guard request.discovers || !papers.isEmpty, phase != .running else { return }
        let index = model.index, interests = model.radar.topics.map(\.name), hint = hint
        let m = model.settings.summaryModel.isEmpty ? nil : model.settings.summaryModel
        phase = .running
        error = nil
        note = nil
        progress = 0
        task = Task {
            do {
                // 归类不需要深度思考，用低强度，又快又省额度
                let plan = request.discovers
                    ? try await Organizer.file(fresh: [], papers: all, index: index, interests: interests, wish: hint, model: m, effort: "medium")
                    : try await Organizer.fileAll(papers, papers: all, index: index, interests: interests, wish: hint, model: m) { n in
                        Task { @MainActor in self.progress = n }
                    }
                guard !Task.isCancelled else { return }
                items = Self.items(plan, index: index, papers: all)
                abouts = Dictionary(plan.domains.map { ($0.path, $0.about) }, uniquingKeysWith: { a, _ in a })
                drafts = [:]
                if items.isEmpty {
                    note = "没有发现需要单独分出来的新领域，现在的文件夹已经分得比较清楚了。"
                    phase = .setup
                    return
                }
                phase = .preview
                await model.refreshRateLimit()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .setup
            }
        }
    }

    /// 方案 → 预览里的一行一行。新领域里库内原有的论文也列出来，写明从哪里移来
    static func items(_ plan: FilingPlan, index: LibraryIndex, papers: [Paper]) -> [FolderSuggestion] {
        var out = plan.assignments
        let listed = Set(out.map(\.paperId))
        let byId = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for d in plan.domains {
            for id in d.members where !listed.contains(id) {
                let from = byId[id]?.collections.first { c in index.collections.contains { $0.id == c } }.map { index.folderPath($0) }
                out.append(FolderSuggestion(paperId: id, path: d.path, reason: from.map { "从「\($0)」移来" } ?? "现在未归类"))
            }
        }
        return out
    }

    func cancel() {
        task?.cancel()
        task = nil
        if phase == .running { phase = .setup }
    }

    /// 方案里的文件夹，拿不准的放最后
    var paths: [[String]] {
        Array(Set(items.map(\.path))).sorted {
            ($0.isEmpty ? 1 : 0, $0.joined(separator: "\u{1}")) < ($1.isEmpty ? 1 : 0, $1.joined(separator: "\u{1}"))
        }
    }

    func move(_ paperId: String, to path: [String]) {
        if let i = items.firstIndex(where: { $0.paperId == paperId }) { items[i].path = path }
    }

    /// 改文件夹（最里层）的名称；改成和另一个一样就合并
    func rename(_ path: [String], to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !n.isEmpty, n != path.last else { return }
        let new = Array(path.dropLast()) + [n]
        for i in items.indices where items[i].path == path { items[i].path = new }
        if let a = abouts.removeValue(forKey: path), abouts[new] == nil { abouts[new] = a }
        drafts[path] = nil
    }

    func commitDrafts() {
        for (path, name) in drafts { rename(path, to: name) }
        drafts = [:]
    }

    /// 应用后会新建的文件夹数（包括还不存在的上级）
    func newFolders(in index: LibraryIndex) -> Int {
        var missing = Set<[String]>()
        for p in paths { for n in stride(from: 1, through: p.count, by: 1) where index.findFolder(Array(p.prefix(n))) == nil { missing.insert(Array(p.prefix(n))) } }
        return missing.count
    }
}

struct OrganizeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: OrganizeRequest
    @State var session = OrganizeSession()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label(request.discovers ? "发现新领域" : "自动归类", systemImage: request.discovers ? "sparkles" : "wand.and.stars").font(.headline)
                Text("\(request.discovers ? model.papers.count : request.paperIds.count) 篇论文").foregroundStyle(.secondary)
                Spacer()
            }
            switch session.phase {
            case .setup: setup
            case .running: running
            case .preview: preview
            }
        }
        .padding(20)
        .frame(width: 620)
        .onDisappear { session.cancel() }
    }

    var setup: some View {
        @Bindable var session = session
        return VStack(alignment: .leading, spacing: 12) {
            Text(request.discovers ? "Codex 会通看整个文献库，找出已经攒够了论文、研究路线又和同一文件夹里其他论文明显不同的一支，建议单独分成一个领域。方案出来后你可以修改，点「应用」之前不会改动文献库。"
                 : "Codex 会根据标题、摘要和各个文件夹里已有的论文，给每篇论文建议一个文件夹，几篇论文自成一派时会建议新建一个领域。方案出来后你可以修改，点「应用」之前不会改动文献库。")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(request.discovers ? "想重点看哪里？可以不填，例如：机器人智能体里，自己训练开源模型的单独一类" : "想怎么分？可以不填，例如：按方法分；HOI 单独一类；只要一层", text: $session.hint, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...4)
            if let e = session.error {
                Label(e, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled)
            }
            if let n = session.note { Label(n, systemImage: "checkmark.circle").font(.system(size: 12)).foregroundStyle(.secondary) }
            if !model.codexState.isReady {
                Label("Codex 未就绪，暂时不能自动归类。可以多选论文后右键「移到文件夹」。", systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始") { session.start(model, request: request) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.codexState.isReady || (request.paperIds.isEmpty && !request.discovers))
            }
        }
    }

    var running: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(session.progress > 0 ? "正在归类，已完成 \(session.progress) / \(request.paperIds.count) 篇…" : "Codex 正在看标题和摘要，一般不到一分钟…")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            Button("取消") { session.cancel() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    var preview: some View {
        let count = session.items.filter { !$0.path.isEmpty }.count
        let created = session.newFolders(in: model.index)
        return VStack(alignment: .leading, spacing: 12) {
            Text("点新建文件夹的名称可以改名，点论文右边的「换」可以换文件夹。").font(.system(size: 12)).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(session.paths, id: \.self) { path in
                        OrganizeGroup(session: session, path: path)
                    }
                }
                .padding(12)
            }
            .frame(height: 430)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button("重新来") { session.phase = .setup }
                Spacer()
                Text("归类 \(count) 篇" + (created > 0 ? "，新建 \(created) 个文件夹" : "")).font(.system(size: 12)).foregroundStyle(.secondary)
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                // 不设为默认按钮：在名称框里按回车是确认改名，不应该直接应用
                Button("应用") {
                    session.commitDrafts()
                    model.applyFiling(FilingPlan(assignments: session.items), abouts: session.abouts, reveal: true)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(count == 0)
            }
        }
    }
}

/// 预览里的一个文件夹
struct OrganizeGroup: View {
    @Environment(AppModel.self) private var model
    let session: OrganizeSession
    let path: [String]
    @State private var name = ""

    var body: some View {
        let existing = model.index.findFolder(path)
        let items = session.items.filter { $0.path == path }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: path.isEmpty ? "questionmark.folder" : "folder.fill").foregroundStyle(path.isEmpty ? Color.secondary : Palette.accent)
                if path.isEmpty {
                    Text("拿不准，保持原样").fontWeight(.semibold)
                } else {
                    if path.count > 1 { Text(path.dropLast().joined(separator: " / ") + " /").foregroundStyle(.secondary).fixedSize() }
                    if existing != nil {
                        Text(path.last ?? "").fontWeight(.semibold)
                    } else {
                        TextField("名称", text: $name)
                            .textFieldStyle(.plain).fontWeight(.semibold)
                            .fixedSize()
                            .onSubmit { session.rename(path, to: name) }
                            .onChange(of: name) { _, n in session.drafts[path] = n }
                            .help("点击改名")
                        Chip(text: "新建", color: Palette.accent)
                    }
                }
                Text("\(items.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            if let a = session.abouts[path], !a.isEmpty {
                Text(a).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
            }
            ForEach(items) { it in
                if let p = model.paper(it.paperId) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.displayTitle).font(.system(size: 12)).lineLimit(1)
                            Text(it.reason.isEmpty ? (p.titleZh ?? "") : it.reason).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .help(p.displayTitle)
                        Spacer(minLength: 8)
                        Menu("换") {
                            ForEach(targets, id: \.self) { t in
                                Button(t.joined(separator: " / ")) { session.move(it.paperId, to: t) }.disabled(t == path)
                            }
                            Divider()
                            Button("保持原样") { session.move(it.paperId, to: []) }.disabled(path.isEmpty)
                        }
                        .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                    }
                    .padding(.leading, 22)
                }
            }
        }
        .onAppear { name = path.last ?? "" }
    }

    /// 可选的文件夹：方案里的 + 已有的
    var targets: [[String]] {
        var out = session.paths.filter { !$0.isEmpty }
        for r in model.index.folderTree() {
            let n = model.index.folderNames(r.id)
            if !out.contains(n) { out.append(n) }
        }
        return out
    }
}
