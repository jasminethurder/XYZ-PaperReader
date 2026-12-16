#if DEBUG && !DEMO
import AppKit
import PaperCore

/// 一键检查 Codex 的实机检查（角色 c1，由 scripts/codex-check.sh 调度）。
/// 隔离的 HOME 里没有 Codex 的登录信息，文献库是空的：正好是别人第一次打开应用时的样子
extension SyncProbe {
    static func c1() async {
        await wait("文献库读好了", timeout: 30) { app.libraryLoaded }
        await wait("启动时的 Codex 检测结束", timeout: 60) { app.codexState != .checking }
        await sleep(1.5)
        snapshot("first-launch")
        check("没登录时不显示成已连接", !app.codexState.isReady && app.codexNeedsLogin, "\(app.codexState)")
        log("INFO 启动后的状态：\(app.codexState)，模型 \(app.models.count) 个，提示：" + app.toasts.map(\.message).joined(separator: " ／ "))

        app.settingsTab = .codex
        openSettings()
        await sleep(1.5)
        snapshot("codex-before", settingsWindow)

        await app.checkCodex()
        await sleep(0.8)
        snapshot("codex-checked", settingsWindow)
        guard let c = app.codexCheck else { check("有检查结果", false); return }
        let r = c.report
        for x in r.candidates { log("INFO 找到：\(x.origin)｜\(x.version ?? x.problem ?? "?")｜\(x.realPath == c.inUse ? "正在用" : "")") }
        log("INFO 登录：\(r.login.map { "\($0)" } ?? "没查")，检查后的状态：\(app.codexState)")
        check("找到了至少一个 codex", !r.candidates.isEmpty, "\(r.candidates.count)")
        check("有能运行的", r.best != nil)
        check("知道应用在用哪一个", c.inUse != nil && r.candidates.contains { $0.realPath == c.inUse })
        check("查了登录状态", r.login != nil)
        check("同一个文件不重复列出", Set(r.candidates.map(\.realPath)).count == r.candidates.count)

        // 设置里填了一个不存在的位置
        app.settings.codexPath = "/nonexistent/bin/codex"
        await sleep(1.0)
        await wait("改路径之后的检测结束", timeout: 60) { app.codexState != .checking }
        await app.checkCodex()
        await sleep(0.8)
        snapshot("codex-badpath", settingsWindow)
        let bad = app.codexCheck?.report.candidates.first
        check("填错的位置列在最前面，并说明了原因", bad?.origin == "设置里填的" && bad?.works == false && bad?.problem == "这个位置没有文件", bad?.problem ?? "")
        check("其它位置照样找得到", app.codexCheck?.report.best != nil)
        log("INFO 填错路径后的状态：\(app.codexState)，设置里的路径：\(app.settings.codexPath)，自动改用：\(app.codexCheck?.switched ?? "没有")")
        settingsWindow?.close()
    }
}
#endif
