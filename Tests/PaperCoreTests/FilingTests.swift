import Foundation
import Testing
@testable import PaperCore

@Suite("自动归类与新领域")
struct FilingTests {
    func paper(_ id: String, _ title: String, _ abstract: String = "", in folders: [String] = []) -> Paper {
        var p = Paper(id: id, origin: .arxiv, title: title)
        p.abstract = abstract
        p.collections = folders
        return p
    }

    /// 具身智能 › 机器人智能体；人–物交互；待精读
    var index: LibraryIndex {
        var ix = LibraryIndex()
        ix.collections = [
            PaperCollection(id: "emb", name: "具身智能", order: 0), PaperCollection(id: "agent", name: "机器人智能体", order: 0, parentId: "emb"),
            PaperCollection(id: "hoi", name: "人–物交互", order: 1), PaperCollection(id: "todo", name: "待精读", order: 2),
        ]
        return ix
    }

    var library: [Paper] {
        [paper("r1", "Fast robot-use agent", "Post-training an open robot-use agent with reinforcement learning in simulation for real-time robot control.", in: ["agent"]),
         paper("r2", "Lento robot-use agent", "An open real-time robot-use agent trained in simulation with reinforcement learning.", in: ["agent"]),
         paper("r3", "Harness for robot agents", "A robot-use harness that calls closed frontier models through tools.", in: ["agent"]),
         paper("r4", "Robot harness study", "A study of harness design for robot-use with frontier models and tools.", in: ["agent"]),
         paper("h1", "Human-object interaction detection", "Zero-shot human-object interaction detection with vision-language priors.", in: ["hoi"]),
         paper("h2", "Open-vocabulary human-object interaction", "Open-vocabulary human-object interaction detection via diffusion.", in: ["hoi"]),
         paper("h3", "Pose-aware human-object interaction", "Human-object interaction detection with pose cues.", in: ["hoi"])]
    }

    let fresh = Paper(id: "n1", origin: .arxiv, title: "Aurora robot-use agent")

    @Test("聚类把用词相近的分到一起，最像的论文排在前面")
    func clusters() {
        let sim = PaperSimilarity(library)
        let groups = sim.clusters(threshold: 0.05).map(Set.init)
        #expect(groups.contains(["h1", "h2", "h3"]))
        #expect(!groups.contains { $0.contains("h1") && $0.contains("r1") })
        #expect(sim.nearest(to: "r1", limit: 1).first?.id == "r2")
        #expect(PaperSimilarity([]).clusters().isEmpty)
    }

    @Test("没有 Codex 时按最像的论文归类，拿不准的留空，不会放进“待精读”")
    func local() {
        var papers = library
        for i in papers.indices where papers[i].id == "r1" { papers[i].collections = ["agent", "todo"] }
        let hoi = paper("n2", "Few-shot human-object interaction detection", "Human-object interaction detection with diffusion priors.")
        let other = paper("n3", "Quantum chromodynamics on the lattice", "Hadron masses.")
        let plan = Organizer.fileLocally(fresh: [hoi, other], papers: papers + [hoi, other], index: index)
        #expect(plan.assignments.map(\.path) == [["人–物交互"], []])
        #expect(plan.domains.isEmpty)
    }

    func parse(_ json: String, related: [Paper]? = nil) -> FilingPlan? {
        Prompts.parseFiling(json, fresh: [fresh], related: related ?? library, index: index, papers: library + [fresh])
    }

    @Test("新领域：库里的论文从上级文件夹移进来，新论文直接放进去")
    func domain() throws {
        // L0 = r1, L1 = r2
        let plan = try #require(parse(#"{"assignments":[{"paper":"N0","folder":["具身智能","机器人智能体"],"reason":"x"}],"domains":[{"folder":["具身智能","机器人智能体","开源实时 RUA"],"about":"自己训练的开源模型","papers":["N0","L0","[L1]"],"reason":"y"}]}"#))
        #expect(plan.domains.first?.members == ["n1", "r1", "r2"])
        let out = index.applying(plan, papers: library + [fresh], palette: ["#111111"])
        let f = try #require(out.domains.first)
        #expect(out.index.folderPath(f) == "具身智能 / 机器人智能体 / 开源实时 RUA")
        #expect(out.index.collections.first { $0.id == f }?.about == "自己训练的开源模型")
        #expect(out.created == [f])
        #expect(Dictionary(uniqueKeysWithValues: out.moves.map { ($0.paperId, $0.after) }) == ["n1": [f], "r1": [f], "r2": [f]])
        #expect(out.moves.first { $0.paperId == "r1" }?.before == ["agent"])
        // 上级文件夹仍然看得到它们
        #expect(out.index.folderScope("agent").contains(f))
    }

    @Test("用户放在别处的论文不会被搬走")
    func keepsUserChoice() throws {
        var papers = library
        for i in papers.indices where papers[i].id == "r2" { papers[i].collections = ["hoi"] }
        for i in papers.indices where papers[i].id == "r1" { papers[i].collections = ["agent", "todo"] }
        let plan = FilingPlan(assignments: [FolderSuggestion(paperId: "n1", path: ["具身智能", "机器人智能体", "新"])],
                              domains: [DomainProposal(path: ["具身智能", "机器人智能体", "新"], about: "", members: ["n1", "r1", "r2", "r3"])])
        let out = index.applying(plan, papers: papers + [fresh], palette: [])
        // r2 在别的文件夹、r1 同时标了“待精读”：都不动
        #expect(Set(out.moves.map(\.paperId)) == ["n1", "r3"])
    }

    @Test("凑不够三篇、没有新论文、和已有文件夹重名、等于把上级改个名字的，都不算新领域")
    func rejects() {
        func domains(_ folder: String, _ papers: String) -> Int {
            parse(#"{"assignments":[{"paper":"N0","folder":["具身智能","机器人智能体"],"reason":""}],"domains":[{"folder":\#(folder),"about":"","papers":\#(papers),"reason":""}]}"#)?.domains.count ?? -1
        }
        #expect(domains(#"["具身智能","机器人智能体","新"]"#, #"["N0","L0","L1"]"#) == 1)
        #expect(domains(#"["具身智能","机器人智能体","新"]"#, #"["N0","L0","L0","L99"]"#) == 0)
        #expect(domains(#"["具身智能","机器人智能体","新"]"#, #"["L0","L1","L2"]"#) == 0)
        #expect(domains(#"["具身智能","机器人智能体"]"#, #"["N0","L0","L1"]"#) == 0)
        #expect(domains(#"["具身智能","机器人智能体","新"]"#, #"["N0","L0","L1","L2","L3"]"#) == 0)
        #expect(domains(#"["待精读"]"#, #"["N0","L0","L1"]"#) == 0)
    }

    @Test("归类方案：无效编号、重复、状态文件夹去掉；新建最多两层；漏掉的留空")
    func parseAssignments() {
        #expect(parse("抱歉，我做不到") == nil)
        #expect(parse(#"{"assignments":[],"domains":[]}"#)?.assignments == [FolderSuggestion(paperId: "n1", path: [])])
        #expect(parse(#"{"assignments":[{"paper":"N7","folder":["越界"],"reason":""},{"paper":"N0","folder":[" 新 ","","子","太细"],"reason":"a"},{"paper":"N0","folder":["重复"],"reason":""}],"domains":[]}"#)?.assignments.first?.path == ["新", "子"])
        #expect(parse(#"{"assignments":[{"paper":"N0","folder":["待精读"],"reason":""}],"domains":[]}"#)?.assignments.first?.path == [])
    }

    @Test("归类时顺带新建、最后没用上的文件夹不留下")
    func noEmptyFolder() {
        let plan = FilingPlan(assignments: [FolderSuggestion(paperId: "n1", path: ["临时"])],
                              domains: [DomainProposal(path: ["具身智能", "机器人智能体", "新"], about: "", members: ["n1", "r1", "r2"])])
        let out = index.applying(plan, papers: library + [fresh], palette: [])
        #expect(out.index.findFolder(["临时"]) == nil && out.created.count == 1)
    }

    @Test("提示词带上文件夹的定义、代表论文和完整摘要，不带备注，也不把“待精读”当主题")
    func prompt() {
        var ix = index
        ix.collections[1].about = "用大模型操作机器人"
        var p = fresh
        p.abstract = String(repeating: "x", count: 800) + " open 27B model"
        p.note = "我的私人备注"
        let s = Prompts.filingRequest(fresh: [p], related: library, index: ix, papers: library + [p], interests: ["RUA"], hints: [["n1", "r1", "r2"], ["r1"]], wish: " 按方法分 ")
        #expect(s.contains(#"["具身智能","机器人智能体"]（4 篇）：用大模型操作机器人"#))
        #expect(s.contains("Harness for robot agents") && s.contains("open 27B model") && s.contains("优先满足：按方法分") && s.contains("- N0、L0、L1"))
        #expect(!s.contains("我的私人备注") && !s.contains(#"["待精读"]"#))
    }

    @Test("收集论文：只认有效的编号")
    func gather() {
        let r = Prompts.parseGather(#"{"about":" 定义 ","papers":["L1","L1","N0","L99","x"]}"#, candidates: library)
        #expect(r?.about == "定义" && r?.papers == ["r2"])
        #expect(Prompts.parseGather("{}", candidates: library) == nil)
    }

    @Test("旧的文件夹数据没有定义字段也能读，新字段能存能取")
    func aboutField() throws {
        let old = ##"{"id":"a","name":"A","icon":"folder","colorHex":"#111111","order":0}"##
        #expect(try JSONDecoder().decode(PaperCollection.self, from: Data(old.utf8)).about == nil)
        var c = PaperCollection(id: "a", name: "A")
        c.about = "定义"
        #expect(try JSONDecoder().decode(PaperCollection.self, from: JSONEncoder().encode(c)).about == "定义")
    }
}

@Suite("Codex 联网找论文")
struct ScoutTests {
    func meta(_ id: String, _ title: String) -> ArxivMetadata {
        ArxivMetadata(id: ArxivID.parse(id)!, title: title, abstract: "abs", authors: ["A"], published: Date(timeIntervalSince1970: 1_796_000_000), updated: nil, categories: ["cs.RO"], primaryCategory: "cs.RO", comment: nil, journalRef: nil, doi: nil)
    }

    @Test("标题相同的判断：允许省略副标题，不同的论文不混淆")
    func titles() {
        #expect(PaperScout.sameTitle("AuroRUA: Training VLMs into Open-Source Robot-Use Agents", "AuroRUA: Training VLMs into Open-Source Robot-Use Agents with Reflective Fine-Tuning"))
        #expect(PaperScout.sameTitle("Fast-RUA: post-training a real-time robot-use agent", "Fast-RUA: Post-Training a Real-Time Robot-Use Agent"))
        #expect(!PaperScout.sameTitle("Fast-RUA: Post-Training a Real-Time Robot-Use Agent", "Attention Is All You Need"))
        #expect(!PaperScout.sameTitle("", "x"))
    }

    @Test("逐条核对：对得上的用 arXiv 的正式信息，编号写错的按标题找回，都不行的去掉")
    func verify() async {
        let right = meta("2612.31345", "AuroRUA: Training VLMs into Open-Source Robot-Use Agents with Reflective Fine-Tuning")
        let fixed = meta("2612.06021", "Fast-RUA: Post-Training a Real-Time Robot-Use Agent")
        let wrong = meta("2612.00001", "Something Completely Different About Proteins")
        let found: [PaperScout.Found] = [
            .init(title: "AuroRUA: Training VLMs into Open-Source Robot-Use Agents", url: "https://arxiv.org/abs/2612.31345v2", tldr: "t", reason: "r"),
            .init(title: "Fast-RUA: Post-Training a Real-Time Robot-Use Agent", url: "https://arxiv.org/abs/2612.00001"),
            .init(title: "Made Up Paper That Does Not Exist", url: "https://arxiv.org/abs/2612.99998"),
            .init(title: "A blog post about robots", url: "https://example.com/post?utm_source=x"),
            .init(title: "A dead link about robots", url: "https://dead.example.com/x"),
            .init(title: "AuroRUA: Training VLMs into Open-Source Robot-Use Agents", url: "https://huggingface.co/papers/2612.31345"),
        ]
        let r = await PaperScout.verify(found, metadata: { ids in [right, wrong].filter { ids.contains($0.id.base) } },
                                        byTitle: { t in t.contains("Fast-RUA") ? [wrong, fixed] : [] }, opens: { $0.host == "example.com" })
        #expect(r.items.map(\.id) == ["arxiv:2612.31345", "arxiv:2612.06021", "url:https://example.com/post"])
        #expect(r.dropped == 2)
        #expect(r.items[0].title == right.title && r.items[0].tldr == "t" && r.items[0].summary == "abs")
    }

    @Test("条件有出入的标成相近；旧格式没有这一项也能读")
    func near() async {
        let text = #"{"name":"n","about":"a","papers":[{"title":"Open Agents One","url":"https://example.com/1","near":true},{"title":"Open Agents Two","url":"https://example.com/2"}]}"#
        let got = Prompts.parseScout(text)
        #expect(got?.found.map(\.near) == [true, false])
        let r = await PaperScout.verify(got?.found ?? [], metadata: { _ in [] }, byTitle: { _ in [] }, opens: { _ in true })
        #expect(r.near == ["url:https://example.com/1"] && r.items.count == 2)
        #expect((r.items.first { $0.id.hasSuffix("/1") }?.score ?? 9) < (r.items.first { $0.id.hasSuffix("/2") }?.score ?? 0))
    }

    @Test("找到的领域对应已有的文件夹时用已有的；写错的、“待精读”这类不认")
    func locate() {
        var index = LibraryIndex()
        let top = PaperCollection(name: "机器人智能体", icon: "folder", colorHex: "#111111")
        let sub = PaperCollection(name: "开源 RUA", icon: "folder", colorHex: "#111111", parentId: top.id)
        let todo = PaperCollection(name: "待精读", icon: "folder", colorHex: "#111111")
        index.collections = [top, sub, todo]
        let a = Prompts.parseLocate(#"{"same":["机器人智能体","开源 RUA"],"parent":["机器人智能体"]}"#, index: index)
        #expect(a?.same == sub.id && a?.parent == nil)
        let b = Prompts.parseLocate(#"{"same":[],"parent":["机器人智能体"]}"#, index: index)
        #expect(b?.same == nil && b?.parent == top.id)
        let c = Prompts.parseLocate(#"{"same":["没有这个"],"parent":["待精读"]}"#, index: index)
        #expect(c != nil && c?.same == nil && c?.parent == nil)
        let prompt = Prompts.locateRequest(name: "开源实时 RUA", about: "", titles: ["AuroRUA"], index: index, papers: [])
        #expect(prompt.contains("开源 RUA") && !prompt.contains("待精读"))
    }

    @Test("arXiv 连不上时不当成编号错误，保留并标明没有核对")
    func offline() async {
        struct Down: Error {}
        let r = await PaperScout.verify([.init(title: "AuroRUA robot agents", url: "https://arxiv.org/abs/2612.31345")], metadata: { _ in throw Down() }, byTitle: { _ in throw Down() }, opens: { _ in false })
        #expect(r.items.first?.arxivId == "2612.31345" && r.items.first?.source.contains("未核对") == true && r.dropped == 0)
    }

    @Test("并进领域追踪的候选：重复的只加分，库里已有的、太旧的、不感兴趣的不要")
    func merge() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        func item(_ id: String, days: Double = 1) -> RadarItem {
            var it = RadarItem(id: "arxiv:" + id, kind: .paper, title: "Paper " + id, url: "https://arxiv.org/abs/" + id, source: "arXiv")
            it.arxivId = id; it.score = 8; it.tldr = "t"; it.date = now.addingTimeInterval(-days * 86400)
            return it
        }
        var known = item("1.1"); known.score = 3; known.tldr = nil
        let topic = ResearchTopic(name: "x", days: 14)
        let r = PaperScout.merge([item("1.1"), item("1.2"), item("1.3"), item("1.4", days: 60), item("1.5")], into: [known], topic: topic,
                                 library: RadarLibraryContext(arxivIds: ["1.3"]), exclude: ["arxiv:1.5"], now: now)
        #expect(r.map(\.id) == ["arxiv:1.2", "arxiv:1.1"])
        #expect(r[1].score == 7 && r[1].tldr == "t")
    }

    @Test("方向的新字段：旧数据默认打开 Codex 搜索、不对应文件夹；AI 改方向时保留")
    func topicFields() throws {
        let old = try JSONDecoder().decode(ResearchTopic.self, from: Data(#"{"id":"t","name":"n"}"#.utf8))
        #expect(old.codexSearch && old.folderId == nil)
        var cur = ResearchTopic(id: "t", name: "RUA", keywords: ["robot-use agent"], codexSearch: false, folderId: "f")
        cur.focus = "x"
        let new = TopicDraft.parse(#"{"name":"RUA 2","keywords":["robot-use agent"]}"#, description: "改名", revising: cur)
        #expect(new?.codexSearch == false && new?.folderId == "f" && new?.name == "RUA 2")
    }
}
