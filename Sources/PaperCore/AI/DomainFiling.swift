import Foundation

/// Codex 发现的一个新领域：现有文件夹里没有单独分出来的一支
public struct DomainProposal: Hashable, Sendable, Identifiable {
    /// 从顶层到新文件夹的名称
    public var path: [String]
    /// 一两句话的定义。写进文件夹，以后归类新论文时按它判断
    public var about: String
    public var members: [String]
    public var reason: String
    public var id: String { path.joined(separator: "\u{1}") }

    public init(path: [String], about: String, members: [String], reason: String = "") {
        self.path = path
        self.about = about
        self.members = members
        self.reason = reason
    }
}

/// 一次归类的方案：每篇新论文放哪里，以及要不要新建领域
public struct FilingPlan: Sendable {
    public var assignments: [FolderSuggestion]
    public var domains: [DomainProposal]

    public init(assignments: [FolderSuggestion] = [], domains: [DomainProposal] = []) {
        self.assignments = assignments
        self.domains = domains
    }
}

/// 方案落到文献库上的结果。只算不改，由调用方写入，撤销时用 before
public struct FilingOutcome: Sendable {
    public struct Move: Sendable, Hashable {
        public var paperId: String
        public var before: [String]
        public var after: [String]
    }
    public var index: LibraryIndex
    public var created: [String] = []
    public var moves: [Move] = []
    /// 真的新建了的领域（文件夹编号）
    public var domains: [String] = []
}

public extension LibraryIndex {
    /// 把方案算成具体的改动。
    ///
    /// 已经归好类的论文只在一种情况下挪动：它直接放在新领域的上级文件夹里，或者还没归类。
    /// 用户放在别处的论文留在原处，不会因为“也相关”就被搬走。
    func applying(_ plan: FilingPlan, papers: [Paper], palette: [String]) -> FilingOutcome {
        var out = FilingOutcome(index: self)
        let known = Set(collections.map(\.id))
        let byId = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var current: [String: [String]] = [:]
        func place(_ id: String, _ new: [String]) { if byId[id]?.collections != new { current[id] = new } else { current[id] = nil } }

        for a in plan.assignments where !a.path.isEmpty && byId[a.paperId] != nil {
            let r = out.index.ensureFolder(a.path, palette: palette)
            out.created += r.created
            if let f = r.id { place(a.paperId, [f]) }
        }
        for d in plan.domains {
            // 先看有没有论文真的要放进去，免得留下一个空文件夹
            let parents = Set((1..<max(1, d.path.count)).compactMap { out.index.findFolder(Array(d.path.prefix($0))) })
            let fresh = Set(plan.assignments.filter { !$0.path.isEmpty }.map(\.paperId))
            let movable = d.members.filter { id in
                guard let p = byId[id] else { return false }
                let at = (current[id] ?? p.collections).filter { known.contains($0) || out.created.contains($0) }
                // 新论文以领域为准；库里的论文只从上级文件夹往下挪
                return fresh.contains(id) || at.isEmpty || Set(at).isSubset(of: parents)
            }
            guard !movable.isEmpty else { continue }
            // 和原来的文件夹比：新论文归类时可能刚刚把它建出来
            let existed = findFolder(d.path) != nil
            let r = out.index.ensureFolder(d.path, palette: palette)
            out.created += r.created
            guard let f = r.id else { continue }
            if !existed {
                out.domains.append(f)
                if let i = out.index.collections.firstIndex(where: { $0.id == f }), !d.about.isEmpty { out.index.collections[i].about = d.about }
            }
            for id in movable { place(id, [f]) }
        }
        // 归类时先新建、后来论文又改放进新领域的文件夹：空着的不留
        for f in out.created.reversed() {
            let used = current.values.contains { $0.contains(f) } || !out.index.folderChildren(of: f).isEmpty
            if !used {
                out.index.removeFolder(f)
                out.created.removeAll { $0 == f }
            }
        }
        out.moves = current.sorted { $0.key < $1.key }.compactMap { id, after in byId[id].map { .init(paperId: id, before: $0.collections, after: after) } }
        return out
    }
}

public extension Prompts {
    /// 一篇论文写成两行：编号、标题、所在文件夹；一句话总结和摘要开头
    private static func filingLine(_ ref: String, _ p: Paper, folder: String?, abstract n: Int) -> String {
        var s = "[\(ref)] \(p.displayTitle)"
        if let y = p.year { s += "（\(y)）" }
        if let folder { s += "　现在在：\(folder.isEmpty ? "未归类" : folder)" }
        s += "\n"
        if let t = p.tldr, !t.isEmpty { s += "    \(t.prefix(120))\n" }
        let a = p.abstract.trimmingCharacters(in: .whitespacesAndNewlines)
        if n > 0, !a.isEmpty { s += "    \(a.prefix(n).replacingOccurrences(of: "\n", with: " "))\n" }
        return s
    }

    /// 每篇摘要给多长：论文少就给全。规模、开源与否、怎么训练的，常常写在摘要后半段，只给开头会判断错
    private static func room(_ count: Int) -> Int { max(160, min(1200, 60_000 / max(1, count))) }

    /// 文件夹清单：名称、定义、代表论文。只给名称的话，“机器人智能体”和“VLA”里到底放的是什么，模型只能猜
    static func folderList(_ index: LibraryIndex, papers: [Paper], samples: Int = 6) -> String {
        var s = ""
        for row in index.folderTree() where !FilingRules.isStatusFolder(row.folder.name) {
            let direct = papers.filter { $0.collections.contains(row.id) }
            s += "- " + jsonNames(index.folderNames(row.id)) + "（\(direct.count) 篇）"
            if let a = row.folder.about, !a.isEmpty { s += "：\(a.prefix(200))" }
            s += "\n"
            let picks = direct.sorted { $0.addedAt > $1.addedAt }.prefix(samples).map { String($0.displayTitle.prefix(80)) }
            if !picks.isEmpty { s += "    例如：" + picks.joined(separator: "；") + "\n" }
        }
        return s
    }

    private static func jsonNames(_ a: [String]) -> String {
        (try? JSONEncoder().encode(a)).map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/") } ?? "[]"
    }

    /// - Parameters:
    ///   - fresh: 要归类的论文；related: 库里和它们相关的论文
    ///   - hints: 本地聚类得到的几簇（论文编号），只是线索
    static func filingRequest(fresh: [Paper], related: [Paper], index: LibraryIndex, papers: [Paper], interests: [String],
                              hints: [[String]] = [], wish: String = "") -> String {
        var refs: [String: String] = [:]
        var s = fresh.isEmpty ? "请看看用户的文献库里，有没有已经成形、但现有文件夹还没有单独分出来的新领域。\n"
            : "用户的文献库新加了 \(fresh.count) 篇论文。请做两件事：第一，给每篇新论文选一个文件夹（assignments）；第二，看新论文和库里的相关论文合在一起，有没有形成一个现有文件夹还没有单独分出来的新领域（domains）。\n"
        let list = folderList(index, papers: papers)
        s += "\n【已有的文件夹】从外到内的名称、篇数、定义、代表论文：\n" + (list.isEmpty ? "（还没有文件夹）\n" : list)
        if !interests.isEmpty { s += "\n【用户在追踪的方向】供参考：\(interests.joined(separator: "；"))\n" }
        let w = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        if !w.isEmpty { s += "\n【用户的要求】优先满足：\(w)\n" }
        s += """

        【assignments 的规则】
        1. 只给【新论文】归类，每个编号恰好出现一次。folder 是从外到内的名称数组。
        2. 有合适的已有文件夹就直接用，名称一字不差；有子文件夹时放进最贴切的那个子文件夹。代表论文比名称更能说明一个文件夹收的是什么。
        3. 没有合适的才写一个新的，最多两层，名称简短（不超过 14 个字），用中文，专有名词保留英文；不要新建和已有的意思相近的。
        4. 实在判断不了主题的，folder 给空数组。reason 用一句话说明依据，不超过 24 个字。

        【domains 的规则】
        1. 新领域是一种新的研究范式或问题设定：这几篇论文在“解决什么问题、用什么路线”上彼此一致，又和同一文件夹里其他论文明显不同。\
        例如同样做机器人智能体，一批直接调用闭源大模型、研究外围的 harness，另一批自己训练几十亿到几百亿参数的开源模型、追求实时控制，后者就可以单独成为一个领域。
        2. 至少要有 3 篇论文（新论文和库里的加起来）。只列真正属于它的，宁缺毋滥；综述、评测、仅仅提到这个词的论文不算。
        3. 它只是某个文件夹里的一部分时，建在那个文件夹下面：folder 写成“那个文件夹的完整名称 + 新名称”。和哪个文件夹都不沾边时才建在顶层。
        4. 不要为了凑数而分。已有文件夹已经能说清楚的，或者只是方法细节、数据集、发表时间不同的，都不算；没有就给空数组。最多 \(fresh.isEmpty ? 4 : 1) 个\(fresh.isEmpty ? "" : "，而且里面至少有一篇新论文")。
        5. about 用一两句话写清楚收什么、不收什么，之后新论文会按它来归类。name 不超过 14 个字。reason 说明为什么现在应该单独分出来，不超过 60 个字。

        """
        if !fresh.isEmpty {
            s += "\n【新论文】\n"
            for (i, p) in fresh.enumerated() {
                refs[p.id] = "N\(i)"
                s += filingLine("N\(i)", p, folder: nil, abstract: 1200)
            }
        }
        if !related.isEmpty {
            s += fresh.isEmpty ? "\n【库里的论文】\n" : "\n【库里的相关论文】只用来判断新领域，不用归类：\n"
            for (i, p) in related.enumerated() {
                refs[p.id] = "L\(i)"
                let at = p.collections.first { c in index.collections.contains { $0.id == c } }.map { index.folderPath($0) } ?? ""
                s += filingLine("L\(i)", p, folder: at, abstract: room(related.count))
            }
        }
        let clusters = hints.map { $0.compactMap { refs[$0] } }.filter { $0.count >= 3 }.prefix(8)
        if !clusters.isEmpty {
            s += "\n【用词相近的几组】由程序按词频聚类得到，只是线索，不一定对：\n" + clusters.map { "- " + $0.joined(separator: "、") }.joined(separator: "\n") + "\n"
        }
        return s
    }

    static let filingSchema: [String: Any] = {
        func strings() -> [String: Any] { ["type": "array", "items": ["type": "string"]] }
        return [
            "type": "object",
            "properties": [
                "assignments": ["type": "array", "items": [
                    "type": "object",
                    "properties": ["paper": ["type": "string"], "folder": strings(), "reason": ["type": "string"]],
                    "required": ["paper", "folder", "reason"], "additionalProperties": false,
                ]],
                "domains": ["type": "array", "items": [
                    "type": "object",
                    "properties": ["folder": strings(), "about": ["type": "string"], "papers": strings(), "reason": ["type": "string"]],
                    "required": ["folder", "about", "papers", "reason"], "additionalProperties": false,
                ]],
            ],
            "required": ["assignments", "domains"],
            "additionalProperties": false,
        ]
    }()

    /// 模型写的编号可能带方括号
    private static func filingRef(_ raw: String, fresh: [Paper], related: [Paper]) -> String? {
        let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]【】 "))
        guard let kind = t.first, let i = Int(t.dropFirst()) else { return nil }
        if kind == "N", fresh.indices.contains(i) { return fresh[i].id }
        if kind == "L", related.indices.contains(i) { return related[i].id }
        return nil
    }

    private static func names(_ raw: Any?, limit: Int) -> [String] {
        Array((raw as? [String] ?? []).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) }.filter { !$0.isEmpty }.prefix(limit))
    }

    /// 解析并核对。领域少于 3 篇、和已有文件夹重名、几乎占满上级文件夹的，都不算新领域
    static func parseFiling(_ text: String, fresh: [Paper], related: [Paper], index: LibraryIndex, papers: [Paper]) -> FilingPlan? {
        guard let json = extractJSONObject(text), let data = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rows = o["assignments"] as? [[String: Any]] ?? []
        let groups = o["domains"] as? [[String: Any]] ?? []
        guard o["assignments"] != nil || o["domains"] != nil else { return nil }

        var chosen: [String: FolderSuggestion] = [:]
        for a in rows {
            guard let id = filingRef(a["paper"] as? String ?? "", fresh: fresh, related: []), chosen[id] == nil else { continue }
            var path = names(a["folder"], limit: 4)
            // 新建的最多两层；已有的多深都行
            if index.findFolder(path) == nil { path = Array(path.prefix(2)) }
            if let last = path.last, FilingRules.isStatusFolder(last) { path = [] }
            chosen[id] = FolderSuggestion(paperId: id, path: path, reason: a["reason"] as? String ?? "")
        }
        var plan = FilingPlan(assignments: fresh.map { chosen[$0.id] ?? FolderSuggestion(paperId: $0.id, path: []) })

        var taken = Set<String>()
        for g in groups {
            let path = names(g["folder"], limit: 4)
            guard let last = path.last, !FilingRules.isStatusFolder(last) else { continue }
            var seen = Set<String>()
            let members = (g["papers"] as? [String] ?? []).compactMap { filingRef($0, fresh: fresh, related: related) }
                .filter { !taken.contains($0) && seen.insert($0).inserted }
            guard members.count >= 3, fresh.isEmpty || fresh.contains(where: { members.contains($0.id) }) else { continue }
            if index.findFolder(path) != nil { continue }
            // 新领域几乎就是上级文件夹的全部内容：等于给它改了个名字
            if path.count > 1, let parent = index.findFolder(Array(path.dropLast())) {
                let scope = index.folderScope(parent)
                let inside = Set(papers.filter { !scope.isDisjoint(with: $0.collections) }.map(\.id)).union(fresh.map(\.id).filter { chosen[$0]?.path.starts(with: path.dropLast()) == true })
                let stay = inside.subtracting(members)
                if stay.count < 2 { continue }
            }
            taken.formUnion(members)
            let text = { (k: String, n: Int) in String((g[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(n)) }
            plan.domains.append(DomainProposal(path: path, about: text("about", 300), members: members, reason: text("reason", 160)))
        }
        // 新论文归进了新领域：assignments 里也按领域写，免得白白新建一个别的文件夹
        for d in plan.domains { for i in plan.assignments.indices where d.members.contains(plan.assignments[i].paperId) { plan.assignments[i].path = d.path } }
        return plan
    }

    // MARK: 一个领域在现有文件夹里的位置

    static func locateRequest(name: String, about: String, titles: [String], index: LibraryIndex, papers: [Paper]) -> String {
        """
        用户刚找到一批论文，属于领域「\(name)」。\(about)
        代表论文：\(titles.prefix(12).map { String($0.prefix(100)) }.joined(separator: "；"))

        请看看它和用户已有的文件夹是什么关系：
        - same：已经有一个文件夹收的就是这一类论文（叫法可以不同，范围大致相同），写出它从外到内的完整名称，一字不差。只是更宽的上级领域不算。没有就给空数组。
        - parent：没有 same 时，这个领域应该建在哪个已有文件夹下面，写出那个文件夹从外到内的完整名称；和哪个都不沾边就给空数组。

        【已有的文件夹】从外到内的名称、篇数、定义、代表论文：
        \(folderList(index, papers: papers))
        """
    }

    static let locateSchema: [String: Any] = [
        "type": "object",
        "properties": ["same": ["type": "array", "items": ["type": "string"]], "parent": ["type": "array", "items": ["type": "string"]]],
        "required": ["same", "parent"],
        "additionalProperties": false,
    ]

    /// 只认真的存在的文件夹
    static func parseLocate(_ text: String, index: LibraryIndex) -> (same: String?, parent: String?)? {
        guard let json = extractJSONObject(text), let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        func folder(_ k: String) -> String? {
            let path = names(o[k], limit: 6)
            guard let last = path.last, !FilingRules.isStatusFolder(last) else { return nil }
            return index.findFolder(path)
        }
        let same = folder("same")
        return (same, same == nil ? folder("parent") : nil)
    }

    // MARK: 给一个领域收集论文

    static func gatherRequest(path: [String], about: String, members: [Paper], candidates: [Paper], index: LibraryIndex) -> String {
        var s = "用户的文献库里有一个文件夹 \(jsonNames(path))，代表一个研究领域。请从【候选论文】里找出属于这个领域、应该放进来的。\n"
        if !about.isEmpty { s += "\n【这个领域】\(about)\n" }
        if !members.isEmpty {
            s += "\n【已经在里面的论文】\n" + members.prefix(20).map { "- \($0.displayTitle)" + ($0.tldr.map { "：\($0.prefix(80))" } ?? "") }.joined(separator: "\n") + "\n"
        }
        s += """

        【规则】
        1. papers 里只写真正属于这个领域的论文编号：研究的问题和路线要对得上，只是用到或提到相关概念的不算。一篇都没有就给空数组。
        2. about 用一两句话写清楚这个领域收什么、不收什么（已经给了定义就在它的基础上写准确，不要改变范围）。

        【候选论文】

        """
        for (i, p) in candidates.enumerated() {
            let at = p.collections.first { c in index.collections.contains { $0.id == c } }.map { index.folderPath($0) } ?? ""
            s += filingLine("L\(i)", p, folder: at, abstract: room(candidates.count))
        }
        return s
    }

    static let gatherSchema: [String: Any] = [
        "type": "object",
        "properties": ["about": ["type": "string"], "papers": ["type": "array", "items": ["type": "string"]]],
        "required": ["about", "papers"],
        "additionalProperties": false,
    ]

    static func parseGather(_ text: String, candidates: [Paper]) -> (about: String, papers: [String])? {
        guard let json = extractJSONObject(text), let data = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = o["papers"] as? [String] else { return nil }
        var seen = Set<String>()
        let ids = list.compactMap { filingRef($0, fresh: [], related: candidates) }.filter { seen.insert($0).inserted }
        return (String((o["about"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)), ids)
    }
}

public extension Organizer {
    /// 联网找到的领域，库里是不是已经有对应的文件夹；没有的话应该建在哪里。出错时返回两个 nil（建在顶层）
    static func locate(name: String, about: String, titles: [String], index: LibraryIndex, papers: [Paper], model: String?) async -> (same: String?, parent: String?) {
        guard !index.collections.isEmpty else { return (nil, nil) }
        if let f = index.collections.first(where: { $0.name == name })?.id { return (f, nil) }
        let r = try? await CodexService.shared.complete(Prompts.locateRequest(name: name, about: about, titles: titles, index: index, papers: papers),
                                                        options: CodexThreadOptions(model: model, baseInstructions: Prompts.organizeBase, lean: true),
                                                        effort: "low", outputSchema: Prompts.locateSchema, timeout: 120)
        return r.flatMap { Prompts.parseLocate($0.text, index: index) } ?? (nil, nil)
    }

    /// 和新论文相关的库内论文：每篇最像的几篇，加上这些论文集中所在的文件夹里的其余论文
    static func related(to fresh: [Paper], papers: [Paper], similarity: PaperSimilarity, limit: Int = 48) -> [Paper] {
        let ids = Set(fresh.map(\.id))
        let pool = Set(papers.map(\.id)).subtracting(ids)
        let byId = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var score: [String: Double] = [:]
        for p in fresh { for n in similarity.nearest(to: p.id, among: pool, limit: 10) { score[n.id] = max(score[n.id] ?? 0, n.score) } }
        var votes: [String: Double] = [:]
        for (id, s) in score { for c in byId[id]?.collections ?? [] { votes[c, default: 0] += s } }
        // 新领域往往是从一个越来越挤的文件夹里长出来的：把票数最多的两个文件夹里的论文都带上
        for c in votes.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(2).map(\.key) {
            for p in papers where p.collections.contains(c) && !ids.contains(p.id) {
                score[p.id] = max(score[p.id] ?? 0, 0.01 + (fresh.map { similarity.score($0.id, p.id) }.max() ?? 0))
            }
        }
        return score.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(limit).compactMap { byId[$0.key] }
    }

    /// 给新论文归类，顺便看有没有长出新领域。fresh 为空 = 通看整个文献库找新领域
    static func file(fresh: [Paper], papers: [Paper], index: LibraryIndex, interests: [String], wish: String = "", discover: Bool = true,
                     model: String?, effort: String = "low") async throws -> FilingPlan {
        let sim = PaperSimilarity(papers)
        let related = fresh.isEmpty ? Array(papers.sorted { $0.addedAt > $1.addedAt }.prefix(240)) : related(to: fresh, papers: papers, similarity: sim)
        let involved = Set(fresh.map(\.id)).union(related.map(\.id))
        let hints = discover ? sim.clusters(among: involved) : []
        let r = try await CodexService.shared.complete(
            Prompts.filingRequest(fresh: fresh, related: discover ? related : [], index: index, papers: papers, interests: interests, hints: hints, wish: wish),
            options: CodexThreadOptions(model: model, baseInstructions: Prompts.organizeBase, lean: true),
            effort: effort, outputSchema: Prompts.filingSchema, timeout: 600, idleTimeout: 240)
        guard var plan = Prompts.parseFiling(r.text, fresh: fresh, related: related, index: index, papers: papers) else {
            throw PipelineError.aborted("Codex 返回的内容无法解析")
        }
        if !discover { plan.domains = [] }
        return plan
    }

    /// 一次归类很多篇：分批给 Codex，后一批看得到前面定下的文件夹和里面的论文
    static func fileAll(_ fresh: [Paper], papers: [Paper], index: LibraryIndex, interests: [String], wish: String = "", model: String?, effort: String = "low",
                        batchSize: Int = 40, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> FilingPlan {
        var index = index, papers = papers, out = FilingPlan()
        for start in stride(from: 0, to: fresh.count, by: batchSize) {
            try Task.checkCancellation()
            progress(start)
            let batch = Array(fresh[start..<min(start + batchSize, fresh.count)])
            let plan = try await file(fresh: batch, papers: papers, index: index, interests: interests, wish: wish, model: model, effort: effort)
            let r = index.applying(plan, papers: papers, palette: [])
            index = r.index
            let after = Dictionary(r.moves.map { ($0.paperId, $0.after) }, uniquingKeysWith: { a, _ in a })
            for i in papers.indices { if let a = after[papers[i].id] { papers[i].collections = a } }
            out.assignments += plan.assignments
            out.domains += plan.domains
        }
        return out
    }

    /// 没有 Codex 时：按库里最像的论文归类。拿不准的留空
    static func fileLocally(fresh: [Paper], papers: [Paper], index: LibraryIndex) -> FilingPlan {
        let sim = PaperSimilarity(papers)
        return FilingPlan(assignments: fresh.map { p in
            guard let f = sim.folder(for: p.id, index: index, papers: papers) else { return FolderSuggestion(paperId: p.id, path: []) }
            return FolderSuggestion(paperId: p.id, path: index.folderNames(f.id), reason: "和里面的论文用词最接近")
        })
    }

    /// 给一个领域（文件夹）从库里收集论文。返回属于它的论文和整理好的定义
    static func gather(folder: String, papers: [Paper], index: LibraryIndex, model: String?, effort: String = "low") async throws -> (about: String, papers: [String]) {
        let scope = index.folderScope(folder)
        let members = papers.filter { !scope.isDisjoint(with: $0.collections) }
        let inside = Set(members.map(\.id))
        let about = index.collections.first { $0.id == folder }?.about ?? ""
        // 论文很多时先按相似度筛一遍：没有成员可比的新文件夹，拿名称和定义当成一篇论文来比
        var probe = Paper(id: "probe", origin: .local, title: index.folderNames(folder).suffix(2).joined(separator: " "))
        probe.abstract = about
        let sim = PaperSimilarity(papers + [probe])
        let rest = papers.filter { !inside.contains($0.id) }
        let anchors = members.map(\.id) + ["probe"]
        let ranked = rest.map { p in (p, anchors.map { sim.score($0, p.id) }.max() ?? 0) }.sorted { ($0.1, $1.0.id) > ($1.1, $0.0.id) }
        let candidates = ranked.prefix(120).map(\.0)
        guard !candidates.isEmpty else { return (about, []) }
        let r = try await CodexService.shared.complete(
            Prompts.gatherRequest(path: index.folderNames(folder), about: about, members: members, candidates: candidates, index: index),
            options: CodexThreadOptions(model: model, baseInstructions: Prompts.organizeBase, lean: true),
            effort: effort, outputSchema: Prompts.gatherSchema, timeout: 600, idleTimeout: 240)
        guard let got = Prompts.parseGather(r.text, candidates: candidates) else { throw PipelineError.aborted("Codex 返回的内容无法解析") }
        return got
    }
}
