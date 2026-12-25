import SwiftUI
import PaperCore

/// 自动归类：新论文的标题和摘要一到手，就放进合适的文件夹；攒够了同一路线的论文，就单独分出一个新领域。
///
/// 只处理刚加进来、还没归类的论文。用户自己放好的、手动移回“未归类”的、从别的 Mac 同步来的都不动；
/// 每次改动都能撤销。
@Observable
@MainActor
final class AutoFiler {
    @ObservationIgnored weak var app: AppModel?
    /// 正在归类几篇（侧边栏底部显示）
    private(set) var working = 0
    /// 正在给哪些文件夹收集论文
    private(set) var gathering: Set<String> = []
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// 新论文的信息齐了。等几秒，把同时加进来的几篇一起处理：一次请求更省，也更容易看出它们是一类
    func enqueue(_ id: String) {
        guard let app, app.settings.autoFile, eligible(id) else { return }
        if !queue.contains(id) { queue.append(id) }
        schedule(after: 5)
    }

    private func schedule(after seconds: Double) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.drain()
        }
    }

    /// 还没归类的论文。asked：用户点名要归类的，从别的 Mac 同步来的也算
    private func eligible(_ id: String, asked: Bool = false) -> Bool {
        guard let app, let p = app.paper(id) else { return false }
        return Set(app.index.collections.map(\.id)).isDisjoint(with: p.collections) && (asked || !app.sync.remoteOrigin.contains(id))
    }

    private func drain() {
        guard task == nil else { return }    // 这一批做完会接着看队列
        // 同时加了很多篇时，后面的还在取信息：等它们一起，最多等到都下载完
        let waiting = app?.jobs.values.contains { $0.kind == .download && $0.stage != "获取引用信息" && !queue.contains($0.paperId) && eligible($0.paperId) } ?? false
        if waiting, waited < 6 { waited += 1; schedule(after: 5); return }
        waited = 0
        let ids = Array(queue.prefix(40))
        queue.removeFirst(ids.count)
        run(ids)
    }
    @ObservationIgnored private var waited = 0

    /// 立即归类这些论文，直接写进文献库（可撤销）
    func run(_ ids: [String], asked: Bool = false) {
        guard let app, task == nil else { queue += ids.filter { !queue.contains($0) }; return }
        let ids = ids.filter { eligible($0, asked: asked) }
        guard !ids.isEmpty else { next(); return }
        let store = app.store, papers = app.papers, index = app.index
        let fresh = ids.compactMap { app.paper($0) }
        let interests = app.radar.topics.map(\.name), discover = app.settings.autoDomains
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        working = ids.count
        task = Task { [weak self] in
            // 刚打开应用时 Codex 还在连接，等它一会儿
            for _ in 0..<40 where self?.app?.codexState == .checking { try? await Task.sleep(for: .milliseconds(500)) }
            let ready = self?.app?.codexState.isReady ?? false
            var plan: FilingPlan?
            if ready {
                plan = try? await Organizer.file(fresh: fresh, papers: papers, index: index, interests: interests, discover: discover, model: model)
            }
            if plan == nil {
                // Codex 没连上或者出错：按库里最像的论文归类，拿不准的留在“未归类”
                plan = await Task.detached(priority: .utility) { Organizer.fileLocally(fresh: fresh, papers: papers, index: index) }.value
            }
            guard let self, let app = self.app, app.store === store, !Task.isCancelled else { return }
            // 等的这几秒里，用户可能已经自己放好了
            plan?.assignments.removeAll { !self.eligible($0.paperId, asked: asked) }
            if let plan { app.applyFiling(plan) }
            self.working = 0
            self.task = nil
            self.next()
            if ready { await app.refreshRateLimit() }
        }
    }

    private func next() { if !queue.isEmpty { schedule(after: 1) } }

    /// 换文献库时停下来
    func reset() {
        timer?.cancel()
        task?.cancel()
        task = nil
        queue = []
        working = 0
        gathering = []
    }

    // MARK: 给一个领域收集论文

    /// 从库里找出属于这个文件夹的论文放进来。还没归类的、直接放在上级文件夹里的移过来；已经在别处的同时放入，不离开原处
    func gather(_ folder: String, quiet: Bool = false) {
        guard let app, let c = app.index.collections.first(where: { $0.id == folder }), !gathering.contains(folder) else { return }
        guard app.codexState.isReady else {
            if !quiet { app.toast("Codex 未就绪，暂时不能自动收集论文", error: true) }
            return
        }
        let store = app.store, papers = app.papers, index = app.index
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        gathering.insert(folder)
        Task { [weak self] in
            defer { self?.gathering.remove(folder) }
            do {
                let r = try await Organizer.gather(folder: folder, papers: papers, index: index, model: model)
                guard let app = self?.app, app.store === store, let i = app.index.collections.firstIndex(where: { $0.id == folder }) else { return }
                if !r.about.isEmpty, app.index.collections[i].about?.isEmpty ?? true {
                    app.index.collections[i].about = r.about
                    app.store.saveIndex(app.index)
                }
                app.applyGather(r.papers, to: folder, quiet: quiet)
                await app.refreshRateLimit()
            } catch {
                if !quiet { self?.app?.toast("给「\(c.name)」收集论文失败：\(error.localizedDescription)", error: true) }
            }
        }
    }
}

extension AppModel {
    /// 把归类方案写进文献库，提示结果，可撤销
    func applyFiling(_ plan: FilingPlan, abouts: [[String]: String] = [:], reveal: Bool = false) {
        var out = index.applying(plan, papers: papers, palette: Palette.collectionColors)
        guard !out.moves.isEmpty else { return }
        for f in out.created {
            if let i = out.index.collections.firstIndex(where: { $0.id == f }), let a = abouts[out.index.folderNames(f)], !a.isEmpty { out.index.collections[i].about = a }
        }
        index = out.index
        store.saveIndex(index)
        for m in out.moves { update(m.paperId) { $0.collections = m.after } }
        if reveal {
            if grouping == .none { grouping = .folder }
            sidebar = .all
        }

        let undo = { [weak self] in
            guard let self else { return }
            for m in out.moves where paper(m.paperId)?.collections == m.after { update(m.paperId) { $0.collections = m.before } }
            removeEmptyFolders(out.created)
        }
        func name(_ f: String) -> String { index.collections.first { $0.id == f }?.name ?? "" }
        if let d = out.domains.first {
            let n = out.moves.filter { $0.after.contains(d) }.count
            let more = out.domains.count > 1 ? "等 \(out.domains.count) 个新领域" : ""
            let detail = out.domains.compactMap { f -> String? in
                guard let c = index.collections.first(where: { $0.id == f }) else { return nil }
                let list = out.moves.filter { $0.after.contains(f) }.compactMap { paper($0.paperId)?.displayTitle }
                return "\(index.folderPath(f))\n\(c.about ?? "")\n" + list.map { "· \($0)" }.joined(separator: "\n")
            }.joined(separator: "\n\n")
            toast("发现新领域「\(name(d))」\(more)，已归入 \(more.isEmpty ? n : out.moves.count) 篇论文", symbol: "sparkles", detail: detail, actionLabel: "撤销", action: undo)
        } else if out.moves.count == 1, let f = out.moves[0].after.first {
            toast("「\(SyncCoordinator.short(paper(out.moves[0].paperId)?.displayTitle ?? "", 24))」已归入「\(name(f))」", symbol: "folder", actionLabel: "撤销", action: undo)
        } else {
            toast("已归类 \(out.moves.count) 篇" + (out.created.isEmpty ? "" : "，新建 \(out.created.count) 个文件夹"), symbol: "folder", actionLabel: "撤销", action: undo)
        }
    }

    /// 只删掉仍然空着的文件夹（从里到外）
    func removeEmptyFolders(_ ids: [String]) {
        for f in ids.reversed() where index.folderChildren(of: f).isEmpty && !papers.contains(where: { $0.collections.contains(f) }) {
            index.removeFolder(f)
            if sidebar == .collection(f) { sidebar = .all }
        }
        store.saveIndex(index)
    }

    func applyGather(_ ids: [String], to folder: String, quiet: Bool = false) {
        guard let name = index.collections.first(where: { $0.id == folder })?.name else { return }
        let above = Set(index.folderAncestors(folder)).subtracting([folder]), scope = index.folderScope(folder), known = Set(index.collections.map(\.id))
        var moves: [(id: String, before: [String], after: [String])] = [], shared = 0
        for id in ids {
            guard let p = paper(id), scope.isDisjoint(with: p.collections) else { continue }
            let at = p.collections.filter(known.contains)
            let movable = Set(at).isSubset(of: above)
            if !movable { shared += 1 }
            moves.append((id, p.collections, movable ? [folder] : p.collections + [folder]))
        }
        guard !moves.isEmpty else {
            if !quiet { toast("库里没有找到更多属于「\(name)」的论文", symbol: "folder") }
            return
        }
        for m in moves { update(m.id) { $0.collections = m.after } }
        toast("「\(name)」收入 \(moves.count) 篇论文" + (shared > 0 ? "，其中 \(shared) 篇也留在原来的文件夹" : ""), symbol: "folder.badge.plus",
              detail: moves.compactMap { paper($0.id)?.displayTitle }.map { "· \($0)" }.joined(separator: "\n"), actionLabel: "撤销") { [weak self] in
            guard let self else { return }
            for m in moves where paper(m.id)?.collections == m.after { update(m.id) { $0.collections = m.before } }
        }
    }

    /// 升级到有自动归类的版本后，第一次打开时库里已经有没归类的论文：问一次要不要归类，之后不再提
    func offerFiling() {
        let key = "filing.offered"
        guard settings.autoFile, !UserDefaults.standard.bool(forKey: key), !papers.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: key)
        let ids = unfiledIds
        guard !ids.isEmpty else { return }
        toast("有 \(ids.count) 篇论文还没归类，以后新加的会自动归类", symbol: "wand.and.stars", actionLabel: "现在归类") { [weak self] in self?.filer.run(ids, asked: true) }
    }

    /// 从一个文件夹开始追踪：已经有对应的方向就打开它，没有就用里面的论文起草一个
    func trackFolder(_ id: String) {
        if let t = radar.topics.first(where: { $0.folderId == id }) { sidebar = .topic(t.id); return }
        guard let c = index.collections.first(where: { $0.id == id }) else { return }
        radar.newTopic()
        radar.editing?.name = c.name
        radar.editing?.focus = c.about ?? ""
        radar.editing?.folderId = id
        let scope = index.folderScope(id)
        // 只写公开论文的标题：本地导入的可能还没发表
        let titles = papers.filter { !scope.isDisjoint(with: $0.collections) && $0.origin != .local }.prefix(10).map { SyncCoordinator.short($0.displayTitle, 70) }
        radar.draftText = "我想追踪「\(c.name)」这个领域。" + (c.about.map { $0 + " " } ?? "") + (titles.isEmpty ? "" : "代表论文：" + titles.joined(separator: "；"))
        if codexState.isReady { radar.startDraft() }
    }

    /// 新方向对应的文件夹：没有同名的就建一个，并从库里收入相关的论文
    func folderForTopic(_ t: ResearchTopic) -> String? {
        let name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let f = index.findFolder([name]) { return f }
        let c = PaperCollection(name: name, icon: "folder", colorHex: Palette.collectionColors[index.collections.count % Palette.collectionColors.count], about: t.focus.isEmpty ? nil : t.focus)
        addFolder(c)
        filer.gather(c.id, quiet: true)
        return c.id
    }

    /// 打开“让 Codex 找论文”
    func openScout(folder: String? = nil, query: String = "") {
        scout = ScoutRequest(folder: folder, query: query)
    }
}
