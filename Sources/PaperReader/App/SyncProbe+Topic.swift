#if DEBUG && !DEMO
import AppKit
import PaperCore

/// 一句话新建追踪方向的实机检查（角色 t1，由 scripts/codex-check.sh <目录> t1 调度）。
/// 要用真的 Codex 生成一次，所以这一项用的是本机已有的 Codex 登录（不拷贝，只是指过去）；文献库仍然是隔离的空库
extension SyncProbe {
    static func t1() async {
        await wait("文献库读好了", timeout: 30) { app.libraryLoaded }
        await wait("Codex 连上了", timeout: 90) { app.codexState.isReady }
        guard app.codexState.isReady else { check("Codex 已登录（这一项要用真的 Codex）", false, "\(app.codexState)"); return }
        let before = app.radar.topics.count

        app.radar.newTopic()
        await sleep(1.5)
        var sheet: NSWindow? { mainWindow?.attachedSheet }
        snapshot("editor-empty", sheet)
        check("新建时一句话那一栏是空的", app.radar.draftText.isEmpty && app.radar.draftResult == nil && app.radar.draftNote == nil)

        app.radar.draftText = "我做图神经网络在推荐系统里的应用，关心冷启动和大规模训练，不关心纯 NLP 的工作"
        let t0 = Date()
        app.radar.startDraft()
        check("开始之后显示进行中", app.radar.draftRunning)
        app.radar.startDraft()
        await sleep(1.2)
        snapshot("editor-running", sheet)
        await wait("生成完了", timeout: 240) { !app.radar.draftRunning }
        log(String(format: "INFO 生成用了 %.0f 秒", Date().timeIntervalSince(t0)))
        await sleep(1.2)
        snapshot("editor-filled", sheet)
        guard let t = app.radar.draftResult else { check("生成出了草稿", false, app.radar.draftNote ?? ""); return }
        log("INFO 名称：\(t.name)｜图标 \(t.icon)｜\(t.days) 天｜联网 \(t.webSearch)｜HF 每日论文 \(t.useHFDaily)")
        log("INFO 关注点：\(t.focus)")
        log("INFO 关键词 \(t.keywords.count) 个：\(t.keywords.joined(separator: ", "))")
        log("INFO 排除词：\(t.excludes.joined(separator: ", "))｜分类：\(t.arxivCategories.joined(separator: ", "))")
        log("INFO 来源：\(t.sources.map { "\($0.kind.rawValue) \($0.value)" }.joined(separator: "；"))")
        log("INFO 提示：\(app.radar.draftNote ?? "")")
        check("没有报错", !app.radar.draftFailed && app.radar.draftNote?.hasPrefix("已按描述填好") == true)
        check("有名称和关注点", !t.name.isEmpty && t.focus.count >= 20)
        check("关键词够用，而且有英文的", t.keywords.count >= 8 && t.keywords.contains { !TopicMatcher.containsCJK($0) }, "\(t.keywords.count)")
        check("arXiv 分类都是真实存在的", !t.arxivCategories.isEmpty && t.arxivCategories.allSatisfy { TopicDraft.arxivCategories.contains($0) }, t.arxivCategories.joined(separator: " "))
        check("能拼出 arXiv 查询", t.arxivSearchQuery?.isEmpty == false)
        check("生成之后还没有保存，要用户点添加", app.radar.topics.count == before)

        // 停止：不留下错误提示，上一次的草稿还在
        app.radar.draftText = "量子纠错码的实验实现"
        app.radar.startDraft()
        await sleep(0.6)
        app.radar.cancelDraft()
        await wait("停下来了", timeout: 60) { !app.radar.draftRunning }
        check("停止之后不算失败，原来的草稿还在", !app.radar.draftFailed && app.radar.draftNote == nil && app.radar.draftResult?.id == t.id)

        // 添加之后：出现在侧边栏并选中；再新建时一句话那一栏是干净的
        app.radar.save(t)
        app.radar.editing = nil
        await sleep(1.0)
        check("添加之后多了一个方向并且选中", app.radar.topics.count == before + 1 && app.sidebar == .topic(t.id))
        snapshot("sidebar-added")
        app.radar.newTopic()
        check("再新建时不带着上一次的内容", app.radar.draftText.isEmpty && app.radar.draftResult == nil)
        app.radar.editing = nil

        // 修改已有的方向：默认的“具身智能 Agent”改成 RUA
        guard let cur = app.radar.topic("topic-agentic-robot") else { check("有默认的方向可以改", false); return }
        app.radar.edit(cur.id)
        await sleep(1.5)
        snapshot("revise-empty", sheet)
        check("打开已有方向时一句话那一栏是空的", app.radar.draftText.isEmpty && app.radar.draftResult == nil && app.radar.draftChanges.isEmpty)
        app.radar.draftText = "现在我想更新到 RUA，就是最新的名称定义 robot use agent"
        app.radar.startDraft(revising: cur)
        await wait("改完了", timeout: 240) { !app.radar.draftRunning }
        await sleep(1.2)
        snapshot("revise-done", sheet)
        guard let r = app.radar.draftResult else { check("改出了结果", false, app.radar.draftNote ?? ""); return }
        log("INFO 修改：\(app.radar.draftNote ?? "")")
        for line in app.radar.draftChanges { log("INFO   · \(line)") }
        check("还是同一个方向", r.id == cur.id)
        check("名称里有 RUA", r.name.localizedCaseInsensitiveContains("RUA"), r.name)
        check("关键词里有新术语", r.keywords.contains { $0.lowercased() == "rua" } && r.keywords.contains { $0.lowercased().replacingOccurrences(of: "-", with: " ").contains("robot use agent") })
        let kept = Set(r.keywords.map { $0.lowercased() })
        check("原来的关键词一个没少", cur.keywords.allSatisfy { kept.contains($0.lowercased()) }, cur.keywords.filter { !kept.contains($0.lowercased()) }.joined(separator: ", "))
        check("没提到的都没动", r.arxivCategories == cur.arxivCategories && r.sources == cur.sources && r.days == cur.days && r.picks == cur.picks
              && r.excludes == cur.excludes && r.arxivQuery == cur.arxivQuery && r.webSearch == cur.webSearch)
        check("列出了改动", !app.radar.draftChanges.isEmpty && app.radar.draftChanges.contains { $0.hasPrefix("名称：") })
        check("改完还没有保存，要用户点保存", app.radar.topic(cur.id)?.name == cur.name)
        // 从这个方向加入文献库的论文带着同名标签：方向改名，标签要跟着改
        addBlank("local-check-t1")
        app.addTag(cur.name, to: ["local-check-t1"])
        app.radar.save(r)
        check("方向改名后，论文上的同名标签跟着改了", app.paper("local-check-t1")?.tags == [r.name], app.paper("local-check-t1")?.tags.joined(separator: ",") ?? "")
        check("这篇论文仍然算这个方向的", app.radar.libraryPapers(r).contains { $0.id == "local-check-t1" })
        app.radar.editing = nil
        await sleep(0.8)
        check("保存之后方向数量不变，名称换了", app.radar.topics.count == before + 1 && app.radar.topic(cur.id)?.name == r.name)
        snapshot("sidebar-revised")
    }
}
#endif
