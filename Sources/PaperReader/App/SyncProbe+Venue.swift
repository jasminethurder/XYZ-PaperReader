#if DEBUG && !DEMO
import AppKit
import PaperCore

/// 一键检索会议和期刊的实机检查（角色 v1，由 scripts/venue-check.sh 调度）。
/// 用几篇公开的经典论文，真的去问 OpenAlex、Crossref 和 OpenReview 各一遍，请求量很小
extension SyncProbe {
    static func v1() async {
        await wait("文献库读好了", timeout: 30) { app.libraryLoaded && !app.papers.isEmpty }
        // 等启动时的本机识别（arXiv 备注、论文首页）做完
        await sleep(4)
        let public0 = app.papers.filter { $0.origin == .arxiv }.map(\.id)
        // 从头来：去掉已有的发表信息，只留本机识别得出来的
        for id in public0 { app.update(id) { $0.publication = nil } }
        await app.detectVenues(public0)
        addBlank("local-check-v1")          // 没有编号的本地论文：可能还没公开，不该被检索
        let manual = public0.last!
        app.setVenue(manual, nil)           // 手动标成预印本的：不算“还没检索”
        let targets = app.venueSearchTargets(.unsearched)
        check("还没检索过的 = 公开论文里没有手动填过的", Set(targets) == Set(public0).subtracting([manual]), "\(targets.count) / \(public0.count)")
        check("没公开的本地论文不在任何范围里", !app.venueSearchTargets(.all).contains("local-check-v1"))
        check("全部 = 所有公开论文", app.venueSearchTargets(.all).count == public0.count)
        let before = Dictionary(uniqueKeysWithValues: targets.map { ($0, app.paper($0)?.venue?.fullLabel ?? "—") })

        let t0 = Date()
        app.searchVenues(.unsearched)
        check("开始之后有进度", app.venueSweep?.total == targets.count && app.venueBusy.count == targets.count)
        app.searchVenues(.all)
        check("正在检索时不会再开一轮", app.venueSweep?.scope == .unsearched)
        await wait("查完了一半", timeout: 240) { (app.venueSweep?.done ?? targets.count) * 2 >= targets.count }
        snapshot("sweep-running")
        await wait("这一轮结束", timeout: 480) { app.venueSweep == nil }
        let seconds = Date().timeIntervalSince(t0)
        log(String(format: "INFO 用了 %.0f 秒，平均每篇 %.1f 秒", seconds, seconds / Double(max(targets.count, 1))))
        await sleep(0.6)
        snapshot("sweep-done")
        log("INFO 结束时的提示：" + app.toasts.map { $0.message + ($0.detail.map { "｜" + $0 } ?? "") }.joined(separator: " ／ "))

        for id in targets {
            let p = app.paper(id)
            log("INFO \(id)：\(before[id] ?? "—") → \(p?.venue?.fullLabel ?? "—")（\(p?.venue?.source.label ?? "没有出处")）被引 \(p?.publication?.citations.map(String.init) ?? "—")，\(p?.publication?.searchedAt != nil ? "已检索" : "没查全")")
        }
        let marked = targets.filter { app.paper($0)?.publication?.searchedAt != nil }
        check("查过的都记成了已检索", marked.count == targets.count, "\(marked.count) / \(targets.count)")
        check("之后没有还没检索过的了", app.venueSearchTargets(.unsearched).isEmpty, "\(app.venueSearchTargets(.unsearched).count)")
        check("手动标成预印本的没有被动过", app.paper(manual)?.publication?.searchedAt == nil && app.paper(manual)?.venue == nil && app.paper(manual)?.publication?.manual == true)
        check("没公开的本地论文没有被查", app.paper("local-check-v1")?.publication == nil)
        check("检索完不再显示忙碌", app.venueBusy.isEmpty)
        let named = targets.filter { app.paper($0)?.venue != nil }.count
        check("大部分经典论文查到了出处", named * 3 >= targets.count * 2, "\(named) / \(targets.count)")
        let reviewed = targets.filter { id in ([app.paper(id)?.venue].compactMap { $0 } + (app.paper(id)?.publication?.others ?? [])).contains { $0.source == .openReview } }
        log("INFO 出处来自 OpenReview 的有 \(reviewed.count) 篇：\(reviewed.joined(separator: " "))")

        let n = app.toasts.count
        app.searchVenues(.unsearched)
        check("再点一次：没有要查的，只提示一句", app.venueSweep == nil && app.toasts.count == n + 1 && app.toasts.last?.message == "没有还没检索过的论文", app.toasts.last?.message ?? "")

        // 信息面板里的标记
        app.settings.showInspector = true
        app.activateTab(targets[0])
        app.readerSession(for: targets[0]).tab = .info
        await sleep(2)
        snapshot("inspector-searched")
        app.settingsTab = .general
        openSettings()
        await sleep(1.5)
        snapshot("settings", settingsWindow)
        settingsWindow?.close()

        // 停止：正在查的这一篇查完就停
        app.searchVenues(.all)
        check("重新检索全部：包括手动填过的", app.venueSweep?.total == public0.count, "\(app.venueSweep?.total ?? -1)")
        await wait("查了两篇", timeout: 120) { (app.venueSweep?.done ?? 99) >= 2 }
        app.stopVenueSearch()
        await wait("停下来了", timeout: 60) { app.venueSweep == nil }
        check("停下之后不再忙碌，并说明停在哪里", app.venueBusy.isEmpty && app.toasts.last?.message.hasPrefix("已停止") == true, app.toasts.last?.message ?? "")
        check("手动标成预印本的还是预印本", app.paper(manual)?.venue == nil && app.paper(manual)?.publication?.manual == true)
    }
}
#endif
