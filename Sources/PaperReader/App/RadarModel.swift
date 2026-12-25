import SwiftUI
import PaperCore

/// 领域追踪中间栏的三个分页
enum RadarTab: String, CaseIterable, Identifiable {
    case picks, later, done
    var id: String { rawValue }
    var label: String {
        switch self {
        case .picks: return "推荐"
        case .later: return "稍后读"
        case .done: return "已处理"
        }
    }
}

/// 领域追踪：关注的方向、每个方向的精选与综述
@Observable
@MainActor
final class RadarModel {
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var store: RadarStore?

    var topics: [ResearchTopic] = []
    var states: [String: TopicState] = [:]
    /// 正在搜索的方向 → 当前进度
    var running: [String: String] = [:]
    /// 正在生成综述的方向
    var summarizing: Set<String> = []
    var liveSummary: [String: String] = [:]
    /// 正在翻译摘要的条目
    var translating: Set<String> = []
    /// 中间栏选中的条目
    var selectedItem: String?
    var tab: RadarTab = .picks
    /// 正在编辑的方向（nil 表示没有打开编辑窗口）
    var editing: ResearchTopic?
    var editingIsNew = false
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    // MARK: 加载与保存

    func load(libraryRoot: URL) {
        for t in tasks.values { t.cancel() }
        tasks = [:]
        running = [:]
        summarizing = []
        let s = RadarStore(libraryRoot: libraryRoot)
        store = s
        topics = s.loadTopics()
        states = Dictionary(topics.map { ($0.id, s.loadState($0.id)) }, uniquingKeysWith: { a, _ in a })
        syncFolders()
        Task.detached(priority: .background) { RadarSources.pruneCache(s.cacheDir) }
    }

    func topic(_ id: String) -> ResearchTopic? { topics.first { $0.id == id } }
    func state(_ id: String) -> TopicState { states[id] ?? TopicState() }

    private func saveTopics() { store?.saveTopics(topics) }

    private func mutate(_ id: String, _ body: (inout TopicState) -> Void) {
        var st = state(id)
        body(&st)
        states[id] = st
        store?.saveState(st, for: id)
    }

    // MARK: 和文件夹同步

    /// 方向对应的文件夹（已经删掉的不算）
    func folder(of t: ResearchTopic) -> PaperCollection? { t.folderId.flatMap { f in app?.index.collections.first { $0.id == f } } }

    /// 方向跟着走的文件夹；只是对应、没有同步的返回 nil
    func followed(_ t: ResearchTopic) -> PaperCollection? { t.link == nil ? nil : folder(of: t) }

    func tracking(_ folder: String) -> ResearchTopic? {
        let list = topics.filter { $0.folderId == folder }
        return list.first { $0.link != nil } ?? list.first
    }

    /// 追踪一个文件夹：直接建好、马上开始找。关键词由 Codex 从文件夹里的论文归纳，不用自己填
    func track(_ folder: String) {
        guard let app else { return }
        if let t = tracking(folder) { app.sidebar = .topic(t.id); return }
        guard let c = app.index.collections.first(where: { $0.id == folder }) else { return }
        let t = FolderTracking.topic(folder: c)
        topics.append(t)
        states[t.id] = TopicState()
        saveTopics()
        selectedItem = nil
        tab = .picks
        app.sidebar = .topic(t.id)
        refresh(t.id)
    }

    /// 让已有的方向跟着一个文件夹走（可撤销）。用户写的关注点、关键词都留着
    func follow(_ id: String, folder: String) {
        guard let app, let i = topics.firstIndex(where: { $0.id == id }), let c = app.index.collections.first(where: { $0.id == folder }) else { return }
        let old = topics[i]
        topics[i].folderId = folder
        topics[i].link = FolderLink()
        topics[i].name = c.name
        saveTopics()
        app.toast("「\(old.name)」现在和文件夹「\(c.name)」同步，下次搜索时按里面的论文来找", symbol: "folder.badge.gearshape", actionLabel: "撤销") { [weak self] in
            guard let self, let k = topics.firstIndex(where: { $0.id == id }) else { return }
            topics[k] = old
            saveTopics()
        }
    }

    /// 不再同步，方向的内容保持现在的样子
    func unfollow(_ id: String) {
        guard let i = topics.firstIndex(where: { $0.id == id }) else { return }
        topics[i].link = nil
        saveTopics()
    }

    /// 文件夹改了名（在这里改的，或者从别的 Mac 同步来的），跟着它的方向也改
    func syncFolders() {
        var changed = false
        for i in topics.indices { if let c = followed(topics[i]), topics[i].name != c.name { topics[i].name = c.name; changed = true } }
        if changed { saveTopics() }
    }

    /// 让 Codex 读一遍文件夹里的论文，归纳出关注点、关键词和来源，并进方向里。只给公开论文：本地导入的可能还没发表
    private func learn(_ id: String, folder c: PaperCollection, members: [Paper], model: String?) async throws {
        let shown = members.filter { $0.origin != .local }.sorted { $0.addedAt > $1.addedAt }.map { FolderTracking.Example(title: $0.title, abstract: $0.abstract) }
        var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.topicDraftBase, lean: true, webSearch: false)
        opts.reasoningSummary = "none"
        let request = Prompts.folderTopicRequest(name: c.name, about: c.about ?? "", papers: shown, existing: topics.filter { $0.id != id }.map(\.name))
        let r = try await CodexService.shared.complete(request, options: opts, effort: "low", outputSchema: Prompts.topicDraftSchema, timeout: 240, idleTimeout: 120)
        try Task.checkCancellation()
        guard var draft = TopicDraft.parse(r.text, description: c.name) else { throw PipelineError.aborted("Codex 的回答整理不出关键词") }
        draft.sources = await TopicDraft.verify(draft.sources).kept
        try Task.checkCancellation()
        // 等的这段时间里用户可能改过这个方向：以现在的为准
        guard let i = topics.firstIndex(where: { $0.id == id }) else { return }
        topics[i] = FolderTracking.absorb(draft, into: topics[i], papers: members.map(\.id), about: c.about ?? "")
        saveTopics()
    }

    // MARK: 方向的增删改

    func newTopic() {
        resetDraft()
        editing = ResearchTopic(name: "", icon: "scope", days: 14, picks: 12)
        editingIsNew = true
    }

    // MARK: 一句话新建方向

    /// 编辑窗口最上面那一栏的状态。放在这里而不是窗口里，窗口只管显示
    var draftText = ""
    var draftRunning = false
    var draftNote: String?
    var draftFailed = false
    /// 最近一次生成的草稿；每生成一次 draftSerial 加一，编辑窗口据此把草稿填进表单
    var draftResult: ResearchTopic?
    /// 修改已有方向时：这一次改了什么，一项一行
    var draftChanges: [String] = []
    var draftSerial = 0
    @ObservationIgnored private var draftTask: Task<Void, Never>?

    func resetDraft() {
        draftTask?.cancel()
        draftTask = nil
        draftText = ""
        draftRunning = false
        draftNote = nil
        draftFailed = false
        draftResult = nil
        draftChanges = []
    }

    func cancelDraft() { draftTask?.cancel() }

    /// revising：编辑窗口里现在的内容（修改已有方向时）；为空表示新建
    func startDraft(revising current: ResearchTopic? = nil) {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draftRunning, text.count >= 4 else { return }
        draftRunning = true
        draftNote = nil
        draftFailed = false
        draftChanges = []
        draftTask = Task { [weak self] in
            guard let self else { return }
            do {
                let r: (topic: ResearchTopic, dropped: [String])
                if let current { r = try await self.reviseTopic(current, instruction: text) } else { r = try await self.draftTopic(text) }
                var note: String
                if let current {
                    let changes = TopicDraft.changes(from: current, to: r.topic)
                    self.draftChanges = changes
                    note = changes.isEmpty ? "按这句话看，没有需要改的地方。" : "改了 \(changes.count) 处，已填进下面，核对后点保存才生效。"
                } else {
                    note = "已按描述填好下面各项，检查一下再添加。"
                    if r.topic.sources.isEmpty && r.dropped.isEmpty { note += "没有另外的来源，只看 arXiv\(r.topic.useHFDaily ? " 和 Hugging Face 每日论文" : "")。" }
                }
                if !r.dropped.isEmpty { note += "去掉了 \(r.dropped.count) 个打不开的来源：\(r.dropped.prefix(3).joined(separator: "、"))。" }
                self.draftNote = note
                self.draftResult = r.topic
                self.draftSerial += 1
            } catch {
                let stopped = error is CancellationError || Task.isCancelled
                self.draftFailed = !stopped
                self.draftNote = stopped ? nil : "没有生成：\(error.localizedDescription)"
            }
            self.draftRunning = false
        }
    }

    /// 一句话起草一个方向：Codex 出草稿，这里清理、核对来源。不保存，交给编辑窗口让用户确认
    func draftTopic(_ description: String) async throws -> (topic: ResearchTopic, dropped: [String]) {
        guard let app else { throw PipelineError.aborted("应用还没有准备好") }
        guard app.codexState.isReady else {
            throw PipelineError.aborted(app.codexNeedsLogin ? "Codex 还没有登录（设置 → Codex）" : "Codex 还没有连接（设置 → Codex）")
        }
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        // 只带公开论文的标题：本地导入的可能还没发表
        let library = promptPapers(app.papers.filter { $0.origin == .arxiv })
        var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.topicDraftBase, lean: true, webSearch: false)
        opts.reasoningSummary = "none"
        let r = try await CodexService.shared.complete(
            Prompts.topicDraftRequest(description: description, existing: topics.map(\.name), library: library),
            options: opts, effort: "low", outputSchema: Prompts.topicDraftSchema, timeout: 240, idleTimeout: 120)
        try Task.checkCancellation()
        guard var t = TopicDraft.parse(r.text, description: description) else {
            throw PipelineError.aborted("Codex 的回答整理不出一个方向，换个说法再试一次")
        }
        let checked = await TopicDraft.verify(t.sources)
        try Task.checkCancellation()
        t.sources = checked.kept
        await app.refreshRateLimit()
        return (t, checked.dropped.map(\.displayName))
    }

    /// 一句话修改已有的方向：把当前配置和用户的话交给 Codex，回来的内容和原来的合并，只核对新加的来源。
    /// 同样不保存，编辑窗口里列出改了什么，用户点保存才生效
    func reviseTopic(_ current: ResearchTopic, instruction: String) async throws -> (topic: ResearchTopic, dropped: [String]) {
        guard let app else { throw PipelineError.aborted("应用还没有准备好") }
        guard app.codexState.isReady else {
            throw PipelineError.aborted(app.codexNeedsLogin ? "Codex 还没有登录（设置 → Codex）" : "Codex 还没有连接（设置 → Codex）")
        }
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.topicReviseBase, lean: true, webSearch: false)
        opts.reasoningSummary = "none"
        let r = try await CodexService.shared.complete(Prompts.topicReviseRequest(current: current, instruction: instruction),
                                                       options: opts, effort: "low", outputSchema: Prompts.topicReviseSchema, timeout: 240, idleTimeout: 120)
        try Task.checkCancellation()
        guard var t = TopicDraft.parse(r.text, description: instruction, revising: current) else {
            throw PipelineError.aborted("Codex 的回答整理不出一个方向，换个说法再试一次")
        }
        let known = Set(current.sources.map(\.id))
        let checked = await TopicDraft.verify(t.sources.filter { !known.contains($0.id) })
        try Task.checkCancellation()
        let bad = Set(checked.dropped.map(\.id))
        t.sources.removeAll { bad.contains($0.id) }
        await app.refreshRateLimit()
        return (t, checked.dropped.map(\.displayName))
    }

    func edit(_ id: String) {
        guard let t = topic(id) else { return }
        resetDraft()
        editing = t
        editingIsNew = false
    }

    func save(_ t: ResearchTopic) {
        var t = t
        if let i = topics.firstIndex(where: { $0.id == t.id }) {
            t = FolderTracking.noteEdits(from: topics[i], to: t)
            if let c = followed(t) {
                // 同步的方向和文件夹是同一个领域：刚开始同步时名称听文件夹的，之后在这里改名，文件夹也跟着改
                if topics[i].link == nil || topics[i].folderId != t.folderId || t.name.isEmpty { t.name = c.name }
                topics[i] = t
                saveTopics()
                if t.name != c.name {
                    var renamed = c
                    renamed.name = t.name
                    app?.updateCollection(renamed)
                    app?.toast("文件夹「\(c.name)」也改名为「\(t.name)」", symbol: "folder")
                }
                return
            }
            // 从这个方向加入文献库的论文带着和方向同名的标签。方向改名时标签跟着改，不然这些论文就不算这个方向的了
            let old = topics[i].name
            if old != t.name, !t.name.isEmpty, let app {
                let n = app.papers.filter { $0.tags.contains(old) }.count
                if n > 0 {
                    app.renameTag(old, to: t.name)
                    app.toast("方向改名了，\(n) 篇论文的标签「\(old)」也改成了「\(t.name)」")
                }
            }
            topics[i] = t
        } else {
            topics.append(t)
            states[t.id] = TopicState()
            app?.sidebar = .topic(t.id)
        }
        saveTopics()
        syncFolders()
    }

    func delete(_ id: String) {
        tasks[id]?.cancel()
        topics.removeAll { $0.id == id }
        states[id] = nil
        store?.deleteState(id)
        saveTopics()
        if app?.sidebar == .topic(id) { app?.sidebar = .all }
    }

    func move(from: IndexSet, to: Int) {
        topics.move(fromOffsets: from, toOffset: to)
        saveTopics()
    }

    /// 把删掉的默认方向加回来
    func restoreDefaults() {
        for t in ResearchTopic.defaults where topic(t.id) == nil {
            topics.append(t)
            states[t.id] = store?.loadState(t.id) ?? TopicState()
        }
        saveTopics()
    }

    var missingDefaults: Bool { ResearchTopic.defaults.contains { topic($0.id) == nil } }

    // MARK: 文献库里的相关论文

    /// 文献库中属于这个方向的论文：打了同名标签，或标题 / 摘要命中关键词
    func libraryPapers(_ t: ResearchTopic) -> [Paper] {
        guard let app else { return [] }
        let scope = t.folderId.map { app.index.folderScope($0) } ?? []
        // 同步的方向：文件夹里有什么就是什么
        if followed(t) != nil { return app.papers.filter { !scope.isDisjoint(with: $0.collections) } }
        let matcher = TopicMatcher(t)
        return app.papers.filter { p in
            if p.tags.contains(t.name) || !scope.isDisjoint(with: p.collections) { return true }
            guard !matcher.isEmpty else { return false }
            let text = p.title + " ; " + (p.titleZh ?? "")
            if matcher.excluded(text + " ; " + p.abstract) { return false }
            let (s, _) = matcher.score(title: text, body: p.abstract)
            return s >= 2
        }
    }

    func libraryContext(_ papers: [Paper]) -> RadarLibraryContext {
        guard let app else { return RadarLibraryContext() }
        var ctx = RadarLibraryContext()
        for p in app.papers {
            if let a = p.arxivId { ctx.arxivIds.insert(a) }
            if let u = p.sourceURL.flatMap(WebURL.normalize) { ctx.urls.insert(u.absoluteString) }
        }
        for p in papers { for a in p.authors { ctx.authors.insert(a.lowercased()) } }
        return ctx
    }

    /// 给 AI 看的文献库论文：收藏、高分、读过的排前面
    /// - online: 这次请求会联网搜索。本地导入的论文可能还没发表，不带上
    func promptPapers(_ papers: [Paper], online: Bool = false) -> [RadarLibraryPaper] {
        papers.filter { !online || $0.origin != .local }.sorted { a, b in
            func weight(_ p: Paper) -> Int { (p.starred ? 4 : 0) + p.rating + (p.status == .finished ? 2 : p.status == .reading ? 1 : 0) }
            return weight(a) != weight(b) ? weight(a) > weight(b) : a.addedAt > b.addedAt
        }.map {
            RadarLibraryPaper(title: $0.title, year: $0.year, status: $0.status.label, starred: $0.starred, rating: $0.rating,
                              tldr: $0.tldr, note: $0.note)
        }
    }

    // MARK: 搜索近期精选

    var anyRunning: Bool { !running.isEmpty }

    func refresh(_ id: String, useAI: Bool = true) {
        guard running[id] == nil, let t = topic(id), let app, let store else { return }
        let ai = useAI && app.codexState.isReady
        let papers = libraryPapers(t)
        let library = libraryContext(papers)
        let prior = state(id)
        let folder = followed(t), about = folder?.about ?? ""
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        let effort = app.settings.summaryEffort
        running[id] = "正在搜索…"
        // 联网搜索时只带公开论文的标题
        let examples = papers.filter { $0.origin != .local }.sorted { $0.addedAt > $1.addedAt }.map(\.displayTitle)
        // 找相似论文只用公开论文的 arXiv 编号；最近标过不感兴趣的当反例
        let liked = folder != nil && t.link?.similar == true ? papers.filter { $0.origin == .arxiv }.sorted { $0.addedAt > $1.addedAt }.compactMap(\.arxivId) : []
        let disliked = prior.items.filter { $0.status == .dismissed }.compactMap(\.arxivId).suffix(10).map { $0 }
        let handled = Set(prior.dismissed + prior.items.filter { $0.status != .new }.map(\.id))
        tasks[id] = Task { [weak self] in
            // 按关键词找、让 Codex 自己去找、按相似程度找，同时进行
            async let similar: Result<[RadarItem], Error>? = {
                guard !liked.isEmpty else { return nil }
                do { return .success(try await SimilarPapers.find(ids: liked, unlike: disliked, since: Date().addingTimeInterval(-Double(t.days) * 86400))) } catch { return .failure(error) }
            }()
            async let scouting: Result<PaperScout.Report, Error>? = {
                guard ai, t.codexSearch else { return nil }
                do {
                    return .success(try await PaperScout.search("方向：\(t.name)\n\(t.focus)", about: about, examples: examples, days: t.days, limit: folder == nil ? 12 : 16, exclude: Set(prior.dismissed), model: model, effort: effort) { stage in
                        Task { @MainActor in if self?.running[id] != nil { self?.running[id] = stage } }
                    })
                } catch { return .failure(error) }
            }()
            // 文件夹是新的，或者里面的论文变了不少：先重新归纳关键词，再按关键词找
            var warnings: [String] = []
            if ai, let folder, FolderTracking.needsLearning(t, papers: papers.map(\.id), about: about) {
                self?.running[id] = "Codex 正在读文件夹里的 \(papers.count) 篇论文…"
                do { try await self?.learn(id, folder: folder, members: papers, model: model) } catch {
                    if !(error is CancellationError) { warnings.append("没能从文件夹里的论文归纳关键词：\(error.localizedDescription)") }
                }
            }
            guard !Task.isCancelled, let t = self?.topic(id) else { self?.running[id] = nil; return }
            var harvest = await RadarEngine.collect(topic: t, state: prior, library: library, cacheDir: store.cacheDir) { stage in
                Task { @MainActor in if self?.running[id] != nil { self?.running[id] = stage } }
            }
            let scouted = await scouting, alike = await similar
            guard let self, !Task.isCancelled else { self?.running[id] = nil; return }
            warnings += harvest.warnings
            switch alike {
            case .success(let items):
                harvest.candidates = PaperScout.merge(items, into: harvest.candidates, topic: t, library: library, exclude: handled, label: SimilarPapers.label)
                harvest.stats.append("相似论文 \(items.count)")
            case .failure(let e): warnings.append("没能找相似论文：\(e.localizedDescription)")
            case nil: break
            }
            switch scouted {
            case .success(let r):
                harvest.candidates = PaperScout.merge(r.items, into: harvest.candidates, topic: t, library: library, exclude: Set(prior.dismissed))
                harvest.stats.append("Codex 搜索 \(r.items.count)")
            case .failure(let e): warnings.append("Codex 联网搜索没有成功：\(e.localizedDescription)")
            case nil: break
            }
            var picks = RadarEngine.ruleBasedPicks(harvest.candidates, count: t.picks)
            var overview: String?
            var usedAI = false
            if ai && (!harvest.candidates.isEmpty || t.webSearch) {
                let cands = RadarEngine.curationCandidates(harvest.candidates, limit: folder == nil ? 45 : 60)
                let forPrompt = self.promptPapers(papers, online: t.webSearch || folder != nil)
                self.running[id] = t.webSearch ? "Codex 正在挑选并联网补充（\(cands.count) 条候选）…" : "Codex 正在挑选（\(cands.count) 条候选）…"
                do {
                    var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.radarBase, lean: true, webSearch: t.webSearch)
                    opts.reasoningSummary = "none"
                    let r = try await CodexService.shared.complete(Prompts.radarCuration(topic: t, candidates: cands, library: forPrompt, scope: about),
                                                                   options: opts, effort: effort, outputSchema: Prompts.radarSchema,
                                                                   timeout: 900, idleTimeout: 240)
                    guard let c = Prompts.parseRadar(r.text) else { throw PipelineError.aborted("Codex 返回的内容无法解析") }
                    var chosen = RadarEngine.applyCuration(c, candidates: cands, library: library, exclude: Set(prior.dismissed), limit: t.picks)
                    // 联网补充的内容里，模型可能写错 arXiv 编号：核对过再显示
                    let extra = chosen.filter { $0.arxivId != nil && $0.matched == ["联网搜索"] }
                    if !extra.isEmpty {
                        let ok = await PaperScout.verify(extra.map { .init(title: $0.title, url: $0.url, date: "", source: $0.source, tldr: $0.tldr ?? "", reason: $0.reason ?? "") }).items
                        let bad = Set(extra.map(\.id)), taken = Set(chosen.map(\.id)).subtracting(bad)
                        chosen = chosen.filter { !bad.contains($0.id) } + ok.filter { !taken.contains($0.id) && !library.arxivIds.contains($0.arxivId ?? "") }.map { var it = $0; it.aiScore = 4; return it }
                    }
                    if chosen.isEmpty {
                        warnings.append("AI 没有挑出值得推荐的内容，下面按规则排序")
                    } else {
                        picks = chosen
                        usedAI = true
                        overview = c.overview.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    await app.refreshRateLimit()
                } catch is CancellationError {
                    self.running[id] = nil
                    return
                } catch {
                    if Task.isCancelled { self.running[id] = nil; return }
                    warnings.append("AI 精选失败，下面按规则排序：\(error.localizedDescription)")
                }
            } else if useAI && !app.codexState.isReady {
                warnings.append("Codex 未就绪，按规则排序（装好 Codex 后可以让 AI 挑选并写推荐理由）")
            }
            self.mutate(id) { st in
                st.merge(picks: picks)
                st.lastRun = Date()
                st.lastRunAI = usedAI
                st.overview = overview?.isEmpty == false ? overview : nil
                var stats = harvest.stats
                if harvest.inLibrary > 0 { stats.append("已在文献库 \(harvest.inLibrary)") }
                st.stats = stats.joined(separator: " · ")
                st.warnings = warnings
                st.seenLinks = harvest.seenLinks
            }
            self.running[id] = nil
            self.tasks[id] = nil
            if app.sidebar != .topic(id) {
                app.toast("「\(t.name)」有 \(picks.count) 条新精选", actionLabel: "查看") { app.sidebar = .topic(id) }
            }
        }
    }

    func refreshAll() {
        for t in topics { refresh(t.id) }
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        running[id] = nil
    }

    // MARK: 领域综述

    func summarize(_ id: String) {
        guard let t = topic(id), let app, !summarizing.contains(id) else { return }
        guard app.codexState.isReady else {
            app.toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        let papers = promptPapers(libraryPapers(t), online: t.webSearch)
        let recent = state(id).items.filter { $0.status != .dismissed }
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        let effort = app.settings.summaryEffort
        summarizing.insert(id)
        liveSummary[id] = ""
        tasks["summary/" + id] = Task { [weak self] in
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.radarSummaryBase, lean: true, webSearch: t.webSearch)
            opts.reasoningSummary = "none"
            let throttle = Throttle(interval: 0.1)
            do {
                let r = try await CodexService.shared.complete(Prompts.radarSummaryRequest(topic: t, library: papers, recent: Array(recent.prefix(25))),
                                                               options: opts, effort: effort, timeout: 1500, idleTimeout: 300) { ev in
                    if case .text(let s) = ev, throttle.ready() { Task { @MainActor in if self?.summarizing.contains(id) == true { self?.liveSummary[id] = s } } }
                }
                let md = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !md.isEmpty {
                    self?.mutate(id) { st in
                        st.summary = md
                        st.summaryAt = Date()
                    }
                }
                await app.refreshRateLimit()
            } catch {
                if !(error is CancellationError) { app.toast("生成综述失败：\(error.localizedDescription)", error: true, detail: "\(error)") }
            }
            self?.summarizing.remove(id)
            self?.liveSummary[id] = nil
            self?.tasks["summary/" + id] = nil
        }
    }

    func cancelSummary(_ id: String) {
        tasks["summary/" + id]?.cancel()
        tasks["summary/" + id] = nil
        summarizing.remove(id)
        liveSummary[id] = nil
    }

    // MARK: 条目操作

    func item(_ itemId: String, in topicId: String) -> RadarItem? {
        states[topicId]?.items.first { $0.id == itemId }
    }

    private func updateItem(_ itemId: String, in topicId: String, _ body: (inout RadarItem) -> Void) {
        mutate(topicId) { st in
            if let i = st.items.firstIndex(where: { $0.id == itemId }) { body(&st.items[i]) }
        }
    }

    func markSeen(_ itemId: String, in topicId: String) {
        guard let it = item(itemId, in: topicId), !it.seen else { return }
        updateItem(itemId, in: topicId) { $0.seen = true }
    }

    func setStatus(_ status: RadarItem.Status, _ itemId: String, in topicId: String) {
        updateItem(itemId, in: topicId) { $0.status = status; $0.seen = true }
        if status == .dismissed {
            mutate(topicId) { st in if !st.dismissed.contains(itemId) { st.dismissed.append(itemId) } }
            if selectedItem == itemId { selectedItem = nil }
        } else {
            mutate(topicId) { st in st.dismissed.removeAll { $0 == itemId } }
        }
    }

    /// 加入文献库（不离开领域追踪页面），并打上方向名的标签
    func addToLibrary(_ itemId: String, in topicId: String, translate: Bool = false) {
        guard let app, let it = item(itemId, in: topicId), let t = topic(topicId) else { return }
        let pid: String?
        // 有对应的文件夹就直接放进去，没有的话由自动归类处理
        let folder = t.folderId.flatMap { f in app.index.collections.contains { $0.id == f } ? f : nil }
        if let a = it.arxivId {
            pid = app.addArxiv(a, collection: folder, reveal: false)
        } else {
            pid = app.addWebPage(it.url, collection: folder, reveal: false)
        }
        guard let pid else { return }
        if translate {
            if app.paper(pid)?.translation.status == .done {
                // 已经翻译过
            } else if FileManager.default.fileExists(atPath: app.files(pid).originalPDF.path) {
                app.translate(pid)
            } else {
                app.translateAfterImport.insert(pid)
            }
        }
        // 同步的方向以文件夹为准，不用再打标签
        if followed(t) == nil { app.addTag(t.name, to: [pid]) }
        updateItem(itemId, in: topicId) { $0.status = .added; $0.paperId = pid; $0.seen = true }
        let place = followed(t).map { "已加入「\($0.name)」" } ?? "已加入文献库"
        app.toast(translate ? place + "，下载完成后开始翻译" : place, actionLabel: "打开") { [weak app] in
            app?.sidebar = .all
            app?.selection = [pid]
        }
    }

    func openPaper(_ pid: String) {
        guard let app else { return }
        app.sidebar = .all
        app.selection = [pid]
    }

    /// 用 Codex 把摘要翻译成中文（结果保存在条目里）
    func translateSummary(_ itemId: String, in topicId: String) {
        guard let app, let it = item(itemId, in: topicId), !translating.contains(itemId) else { return }
        guard app.codexState.isReady else {
            app.toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        let text = it.summary
        guard !text.isEmpty else { return }
        let ctx = PaperContext(title: it.title, authors: it.authors, abstract: "", categories: [])
        let model = app.settings.chatModel.isEmpty ? nil : app.settings.chatModel
        translating.insert(itemId)
        Task { [weak self] in
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.selectionBase, lean: true)
            opts.reasoningSummary = "none"
            do {
                let r = try await CodexService.shared.complete(Prompts.translateSelection(text, ctx: ctx), options: opts, effort: "low", timeout: 300)
                let zh = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !zh.isEmpty { self?.updateItem(itemId, in: topicId) { $0.summaryZh = zh } }
            } catch {
                if !(error is CancellationError) { app.toast("翻译摘要失败：\(error.localizedDescription)", error: true) }
            }
            self?.translating.remove(itemId)
        }
    }

    /// 侧边栏角标：推荐里还没看过的条数
    func unseen(_ id: String) -> Int { states[id]?.unseenCount ?? 0 }
}
