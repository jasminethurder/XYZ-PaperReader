#if DEBUG && !DEMO
import AppKit
import PaperCore

/// 一键更新的实机检查（角色 u1，由 scripts/update-check.sh 调度）：发布信息和“新版本”都是本机的假文件，
/// 先装一个校验值不对的（应当拒绝），再真的更新一次。应用会自己退出，替换和重新打开由脚本接着检查
extension SyncProbe {
    static func u1() async {
        await wait("文献库读好了", timeout: 30) { app.libraryLoaded }
        let u = app.updater
        guard let feed = environment["PR_UPDATE_FEED"] else { check("有假的发布信息", false); return }
        check("自动检查在检查时不联网", u.phase == .idle && u.release == nil)
        app.settingsTab = .general
        openSettings()
        await sleep(1.5)
        // “更新”在这一页的最下面
        func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
        if let root = settingsWindow?.contentView, let s = scrolls(root).max(by: { $0.frame.height < $1.frame.height }), let doc = s.documentView {
            doc.scroll(NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.height : 0))
            await sleep(0.8)
        }
        snapshot("settings", settingsWindow)
        settingsWindow?.close()

        u.check(manual: true)
        await wait("找到了新版本", timeout: 20) { u.phase == .available }
        check("版本号对", u.release?.version == "9.9.9", u.release?.version ?? "")
        check("手动检查时打开了更新说明", u.showSheet)
        await sleep(1.5)
        snapshot("sheet", mainWindow?.attachedSheet)
        snapshot("main")

        // 校验值不对：拒绝，应用还在原处
        let good = (try? Data(contentsOf: URL(fileURLWithPath: feed))) ?? Data()
        let text = String(decoding: good, as: UTF8.self)
        let bad = text.replacingOccurrences(of: #"sha256:[0-9a-f]{64}"#, with: "sha256:" + String(repeating: "0", count: 64), options: .regularExpression)
        check("准备好了校验值不对的发布信息", bad != text)
        try? Data(bad.utf8).write(to: URL(fileURLWithPath: feed))
        u.check(manual: true)
        await wait("重新查到", timeout: 20) { u.phase == .available }
        u.install()
        await wait("校验值不对时拒绝安装", timeout: 60) { if case .failed(let s) = u.phase { return s.contains("校验值") }; return false }
        await sleep(0.8)
        snapshot("rejected", mainWindow?.attachedSheet)

        try? good.write(to: URL(fileURLWithPath: feed))
        u.check(manual: true)
        await wait("又查到了", timeout: 20) { u.phase == .available }
        check("更新前弹窗开着", mainWindow?.attachedSheet != nil)
        touch("installing")
        u.install()
        // 正常情况下几秒之内应用就退出了，走不到下面
        await sleep(30)
        check("应用应当已经退出", false, "\(u.phase)")
    }
}
#endif
