#if DEBUG && !DEMO
import AppKit
import PaperCore
import SwiftUI
import WebKit

/// 自动归类、发现新领域、联网找论文、补充材料、跨论文对话的实机检查（角色 f1，由 scripts/filing-check.sh 调度）。
/// 用的是文献库的副本和本机已有的 Codex 登录（不拷贝，只是指过去），会用掉一点额度
extension SyncProbe {
    static var freshIds: [String] { (environment["PR_PROBE_FRESH"] ?? "").split(separator: ",").map(String.init) }
    static func has(_ step: String) -> Bool { (environment["PR_PROBE_STEPS"] ?? "file,discover,scout,editors,supplement,chat").split(separator: ",").contains { $0 == step } }

    static func f1() async {
        await wait("文献库读好了", timeout: 30) { app.libraryLoaded }
        await wait("Codex 连上了", timeout: 90) { app.codexState.isReady }
        guard app.codexState.isReady else { check("Codex 已登录（这一项要用真的 Codex）", false, "\(app.codexState)"); return }
        let ids = freshIds.filter { app.paper($0) != nil }
        check("指定的论文都在库里", !ids.isEmpty && ids.count == freshIds.count, "\(ids)")
        if has("file") { await fileFresh(ids) }
        if has("discover") { await discover() }
        if has("scout") { await scout() }
        if has("editors") { await editors() }
        if has("track") { await track() }
        if has("retypeset") { await retypeset(ids) }
        if has("supplement"), let id = environment["PR_PROBE_SUPPLEMENT"] { await supplement(id) }
        if has("chat") { await chat(ids) }
    }

    static func folders(_ id: String) -> [String] { (app.paper(id)?.collections ?? []).map { app.index.folderPath($0) } }

    /// 刚加进来的几篇：自动归类，撤销，再归类
    static func fileFresh(_ ids: [String]) async {
        for id in ids { app.update(id) { $0.collections = [] } }
        let before = app.index.collections.count
        let t0 = Date()
        for id in ids { app.filer.enqueue(id) }
        await wait("开始归类", timeout: 20) { app.filer.working > 0 }
        snapshot("filing-running")
        await wait("归类完了", timeout: 240) { app.filer.working == 0 }
        log(String(format: "INFO 归类用了 %.0f 秒，新建 %d 个文件夹", Date().timeIntervalSince(t0), app.index.collections.count - before))
        for id in ids { log("INFO \(app.paper(id)?.displayTitle.prefix(50) ?? "") → \(folders(id))") }
        for c in app.index.collections.suffix(max(0, app.index.collections.count - before)) {
            let n = app.papers.filter { $0.collections.contains(c.id) }
            log("INFO 新文件夹 \(app.index.folderPath(c.id))：\(c.about ?? "（没有定义）")｜" + n.map { "\($0.id)" }.joined(separator: " "))
        }
        check("都归类了", ids.allSatisfy { !folders($0).isEmpty })
        guard let t = app.toasts.last(where: { $0.actionLabel == "撤销" }) else { check("有可以撤销的提示", false); return }
        log("INFO 提示：\(t.message)")
        app.grouping = .folder
        app.sidebar = .all
        await sleep(1)
        snapshot("filing-done")
        let done = app.papers.map { ($0.id, $0.collections) }, index = app.index
        t.action?()
        await sleep(0.5)
        check("撤销之后回到未归类，新建的文件夹也没了", ids.allSatisfy { folders($0).isEmpty } && app.index.collections.count == before, "\(app.index.collections.count) / \(before)")
        // 恢复成归类之后的样子，后面的步骤接着用
        app.index = index
        app.store.saveIndex(index)
        for (id, c) in done where app.paper(id)?.collections != c { app.update(id) { $0.collections = c } }
    }

    static func discover() async {
        let s = OrganizeSession()
        let w = host(OrganizeView(request: .discover, session: s).environment(app))
        s.start(app, request: .discover)
        await wait("找新领域完成", timeout: 240) { s.phase != .running }
        log("INFO 新领域：\(s.paths.map { $0.joined(separator: " / ") })｜\(s.note ?? s.error ?? "")")
        for p in s.paths { log("INFO 　\(p.last ?? "")：" + s.items.filter { $0.path == p }.map(\.paperId).joined(separator: " ")) }
        check("没有出错", s.error == nil, s.error ?? "")
        await sleep(1)
        snapshot("discover", w)
        w.close()
    }

    /// 联网找论文，挑两篇加进新领域
    static func scout() async {
        let s = ScoutSession(), before = Set(app.papers.map(\.id))
        s.query = environment["PR_PROBE_QUERY"] ?? "训练开源的小模型（4B 到 27B），实时地调用工具控制真实机器人，不依赖闭源大模型"
        s.days = 365
        let w = host(ScoutView(request: ScoutRequest(), session: s).environment(app))
        await sleep(1)
        snapshot("scout-setup", w)
        let t0 = Date()
        s.start(app, folder: nil)
        await wait("找完了", timeout: 420) { s.phase != .running }
        log(String(format: "INFO 搜索用了 %.0f 秒，找到 %d 篇，去掉 %d 条", Date().timeIntervalSince(t0), s.report.items.count, s.report.dropped))
        log("INFO 领域：\(s.report.name)｜\(s.report.about)")
        for it in s.report.items { log("INFO 　\(it.arxivId ?? it.url) \(it.title)" + (s.report.near.contains(it.id) ? "（相近：\(it.reason ?? "")）" : "")) }
        if case .folder(let f) = s.target { log("INFO 默认放到已有的「\(app.index.folderPath(f))」") } else { log("INFO 默认新建「\(s.newName)」，建在「\(s.parent.map { app.index.folderPath($0) } ?? "最外层")」") }
        await sleep(1)
        snapshot("scout-results", w)
        w.close()
        let new = Array(s.report.items.filter { $0.arxivId.flatMap(ArxivID.parse).map { !before.contains(LibraryStore.paperId(forArxiv: $0)) } ?? false }.prefix(2))
        guard !new.isEmpty, !s.report.name.isEmpty else { check("有新论文可以加", false); return }
        app.addFound(new, existing: [], target: s.target, name: s.newName, parent: s.parent, about: s.report.about, translate: false)
        await wait("\(new.count) 篇加进来了", timeout: 180) { app.papers.filter { !before.contains($0.id) && !$0.title.isEmpty }.count == new.count && app.jobs.isEmpty }
        for p in app.papers where !before.contains(p.id) { log("INFO 加入 \(p.id) → \(folders(p.id))") }
        let want: String? = if case .folder(let f) = s.target { f } else { app.index.collections.first { $0.name == s.newName }?.id }
        check("都放进了那个领域", want != nil && app.papers.filter { !before.contains($0.id) }.allSatisfy { $0.collections.contains(want!) })
        if let want {
            app.sidebar = .collection(want)
            await sleep(1)
            snapshot("scout-added")
        }
    }

    /// 旧的中文 PDF 全部重排（只排指定的几篇，其余的先标成新的）
    static func retypeset(_ ids: [String]) async {
        check("升级后第一次打开会问要不要重排", app.toasts.contains { $0.actionLabel == "全部重排" })
        for id in app.outdatedPDFs where !ids.contains(id) { app.update(id) { $0.translation.typeset = LatexInjector.version } }
        check("只剩指定的几篇是旧的", Set(app.outdatedPDFs) == Set(ids), "\(app.outdatedPDFs)")
        func stamp(_ id: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: app.files(id).translatedPDF.path))?[.modificationDate] as? Date }
        let before = ids.map(stamp), missed = ids.map { TranslationPipeline.missedUnits(app.files($0)) }
        let t0 = Date()
        app.settingsTab = .typeset
        openSettings()
        app.retypesetAll()
        await sleep(3)
        check("开始之后显示进度", app.retypesetting?.total == ids.count)
        snapshot("retypeset-running")
        snapshot("retypeset-settings", settingsWindow)
        settingsWindow?.close()
        await wait("都排完了", timeout: 1200) { app.retypesetting == nil }
        log(String(format: "INFO 用了 %.0f 秒，漏翻的段落 ", Date().timeIntervalSince(t0)) + "\(missed) → \(ids.map { TranslationPipeline.missedUnits(app.files($0)) })")
        for (id, b) in zip(ids, before) {
            let p = app.paper(id)
            check("\(id) 换成了新的 PDF", stamp(id) != b && p?.translation.status == .done && p?.translation.typeset == LatexInjector.version, "\(p?.translation.error ?? "")")
        }
        check("没有旧的了，提示做完", app.outdatedPDFs.isEmpty && app.toasts.contains { $0.message.hasPrefix("重新排版了 \(ids.count) 篇") }, app.toasts.map(\.message).joined(separator: "；"))
        snapshot("retypeset-done")
    }

    /// 从文件夹开始追踪：不用填关键词，直接找到新论文；改名两边一起改；加入的论文进文件夹
    static func track() async {
        let want = environment["PR_PROBE_FOLDER"]
        guard let c = app.index.collections.first(where: { $0.name == want }) ?? app.index.collections.first(where: { $0.about != nil }) else { check("有可以追踪的文件夹", false); return }
        let radar = app.radar, before = radar.topics.count
        let members = app.papers.filter { !app.index.folderScope(c.id).isDisjoint(with: $0.collections) }
        log("INFO 追踪「\(c.name)」，里面 \(members.count) 篇：\(c.about ?? "（没有定义）")")
        let t0 = Date()
        radar.track(c.id)
        guard let id = radar.tracking(c.id)?.id else { check("建好了方向", false); return }
        check("建好并选中，马上开始找", radar.topics.count == before + 1 && app.sidebar == .topic(id) && radar.running[id] != nil)
        var stages: [String] = []
        let deadline = Date().addingTimeInterval(1100)
        while let s = radar.running[id], Date() < deadline {
            if stages.last != s {
                stages.append(s)
                if stages.count == 2 { snapshot("track-running") }
            }
            await sleep(0.5)
        }
        check("找完了", radar.running[id] == nil)
        guard let t = radar.topic(id) else { return }
        let st = radar.state(id)
        log(String(format: "INFO 用了 %.0f 秒", Date().timeIntervalSince(t0)))
        log("INFO 经过：\(stages.prefix(14).joined(separator: " → "))")
        log("INFO 关注点：\(t.focus)")
        log("INFO 关键词 \(t.keywords.count) 个：\(t.keywords.joined(separator: ", "))｜分类 \(t.arxivCategories.joined(separator: " "))｜联网 \(t.webSearch)｜\(t.days) 天")
        log("INFO 统计：\(st.stats ?? "")｜提醒：\(st.warnings.joined(separator: "；"))")
        log("INFO 概览：\(st.overview ?? "")")
        for it in st.items { log("INFO 　\(it.arxivId ?? it.url) \(it.title)｜\(it.matched.joined(separator: ", "))｜\(it.reason ?? "")") }
        check("从文件夹里的论文归纳出了关键词", t.keywords.count >= 6, "\(t.keywords.count)")
        check("找到了新论文，而且都不在库里", !st.items.isEmpty && st.items.allSatisfy { i in !app.papers.contains { $0.arxivId != nil && $0.arxivId == i.arxivId } })
        check("Codex 搜索和相似论文都用上了", (st.stats ?? "").contains("Codex 搜索") && (st.stats ?? "").contains("相似论文"), st.stats ?? "")
        radar.selectedItem = st.items.first?.id
        await sleep(1.5)
        snapshot("track-done")

        // 改名：两边一起改
        var renamed = c
        renamed.name = c.name + "2"
        app.updateCollection(renamed)
        check("文件夹改名，方向跟着改", radar.topic(id)?.name == renamed.name)
        var edited = radar.topic(id)!
        edited.name = c.name
        let gone = edited.keywords.removeLast()
        radar.save(edited)
        check("方向改名，文件夹跟着改；删掉的关键词记住了", app.index.collections.first { $0.id == c.id }?.name == c.name && radar.topic(id)?.link?.rejected == [gone])
        let e = host(TopicEditor(topic: radar.topic(id)!, isNew: false) { _ in }.environment(app))
        await sleep(1.5)
        snapshot("track-editor", e)
        e.close()

        // 加入一篇：放进文件夹，不打标签，文献库里多一篇之后不用马上重新归纳
        guard let it = st.items.first(where: { $0.arxivId != nil }) else { return }
        let known = Set(app.papers.map(\.id))
        radar.addToLibrary(it.id, in: id)
        await wait("加进来了", timeout: 120) { app.papers.contains { !known.contains($0.id) && !$0.title.isEmpty } && app.jobs.isEmpty }
        let p = app.papers.first { !known.contains($0.id) }
        check("放进了这个文件夹，没有多打标签", p?.collections == [c.id] && p?.tags.isEmpty == true, "\(p?.collections ?? []) \(p?.tags ?? [])")
        app.sidebar = .collection(c.id)
        app.toast("发现新领域「示例」，已归入 4 篇论文", symbol: "sparkles", actionLabel: "撤销", second: ("追踪", {})) {}
        await sleep(1)
        snapshot("track-folder")
    }

    /// 新建文件夹、编辑方向、设置里的自动归类
    static func editors() async {
        var c = app.index.collections.last ?? PaperCollection(name: "示例", icon: "folder", colorHex: "#5B7CFA")
        c.about = c.about ?? "收什么、不收什么"
        let a = host(CollectionEditor(collection: c, isNew: true) { _, _ in }.environment(app))
        var t = ResearchTopic(name: c.name, days: 14)
        t.focus = c.about ?? ""
        let b = host(TopicEditor(topic: t, isNew: true) { _ in }.environment(app))
        app.settingsTab = .general
        openSettings()
        await sleep(2)
        snapshot("editor-folder", a)
        snapshot("editor-topic", b)
        snapshot("settings-general", settingsWindow)
        a.close()
        b.close()
        settingsWindow?.close()
    }

    /// 没有源码的论文：中文 PDF、补充材料面板、双语对照
    static func supplement(_ id: String) async {
        guard app.paper(id) != nil else { check("有那篇带补充材料的论文", false, id); return }
        app.sidebar = .all
        app.selection = [id]
        await sleep(1)
        let r = app.readerSession(for: id)
        r.mode = .sideBySide
        await wait("对照的两边都打开了", timeout: 30) { r.originalCtl.pageCount > 0 && r.translatedCtl.pageCount > 0 }
        log("INFO 原文 \(r.originalCtl.pageCount) 页，中文 \(r.translatedCtl.pageCount) 页")
        r.ask(.tab(.info))
        await sleep(2)
        // 补充材料在信息面板靠下的位置
        func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        if let sv = mainWindow?.contentView.map(scrolls)?.max(by: { $0.convert($0.bounds, to: nil).maxX < $1.convert($1.bounds, to: nil).maxX }), let doc = sv.documentView {
            sv.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? max(0, doc.bounds.height - sv.contentView.bounds.height) : 0))
            sv.reflectScrolledClipView(sv.contentView)
            await sleep(0.5)
        }
        snapshot("supplement-info")
        r.mode = .translated
        await sleep(2)
        snapshot("pdf-translated")
        r.mode = .bilingual
        await sleep(3)
        snapshot("bilingual")
        await web("bilingual-web")
    }

    /// 几篇一起问
    static func chat(_ ids: [String]) async {
        guard ids.count > 1 else { return }
        app.sidebar = .all
        app.chatAcross(ids)
        await sleep(2)
        let s = app.chatSession(for: ids[0])
        check("其余几篇都加进了对话", Set(s.activeRefs.map(\.id)) == Set(ids.dropFirst()), "\(s.activeRefs)")
        snapshot("chat-empty")
        s.send("这几篇各自训练了什么模型？用一张小表比较，每格不超过 15 个字，并给出出处。", model: nil, effort: "low", webSearch: false)
        await sleep(1)
        await wait("回答完了", timeout: 300) { !s.isResponding }
        await sleep(2)
        snapshot("chat-done")
        await web("chat-web")
        let text = s.messages.last?.text ?? ""
        let n = text.components(separatedBy: "<src>[").count - 1
        log("INFO 回答 \(text.count) 字，带编号的出处 \(n) 处")
        check("引用了别的论文", n > 0)
        // 点一处别的论文的出处：在新窗口里打开那一篇
        guard let page = webViews().first, let label = try? await page.evaluateJavaScript("(() => { const b = [...document.querySelectorAll('.src')].find((x) => /^\\[[2-9]\\]/.test(x.quote)); if (!b) return ''; b.click(); return b.textContent; })()") as? String, !label.isEmpty else {
            check("页面上有别的论文的出处", false)
            return
        }
        log("INFO 点了出处「\(label)」")
        let count = NSApp.windows.filter(\.isVisible).count
        await wait("新窗口打开了，出处交给了它", timeout: 15) { NSApp.windows.filter(\.isVisible).count >= count && app.windowRequests.isEmpty }
        await sleep(3)
        log("INFO 窗口：" + NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }.map(\.title).joined(separator: "｜"))
    }

    /// 单独开一个窗口放弹窗的内容，开始时就给定状态
    static func host(_ v: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: v))
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.orderFront(nil)
        return w
    }

    /// 网页部分的截图（cacheDisplay 画不出网页）
    static func webViews() -> [WKWebView] {
        func all(_ v: NSView) -> [WKWebView] { (v as? WKWebView).map { [$0] } ?? v.subviews.flatMap(all) }
        return (mainWindow?.contentView.map(all) ?? []).filter { $0.bounds.width > 100 && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func web(_ name: String) async {
        for (i, v) in webViews().enumerated() {
            // 窗口是透明的，系统会暂停网页的动画帧，对话页攒着没画的内容要手动画一次
            _ = try? await v.evaluateJavaScript("if (typeof pendingState !== 'undefined' && pendingState) { doRender(pendingState); pendingState = null; } 0")
            await sleep(0.5)
            let text = (try? await v.evaluateJavaScript("document.body.innerText")) as? String ?? ""
            try? text.write(to: out.appendingPathComponent("\(role)-\(name)-\(i).txt"), atomically: true, encoding: .utf8)
            guard let img = try? await v.takeSnapshot(configuration: nil), let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t) else { continue }
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(role)-\(name)-\(i).png"))
        }
    }
}
#endif
