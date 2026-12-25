#if DEBUG && !DEMO
import AppKit
import CryptoKit
import PaperCore
import SwiftUI

/// 同步功能的实机检查。只编进调试版，平常打包的 App 里没有这段代码。
///
/// 做法：两份隔离的 HOME 各开一个应用，当作两台 Mac；共用一个普通的临时文件夹当“iCloud 云盘”。
/// 每个应用按 PR_SYNC_PROBE=<角色> 走自己的步骤，把每一条检查的结果写进 PR_SYNC_PROBE_DIR/<角色>.log，
/// 界面离屏存成 PNG。窗口是全透明的、不接收鼠标，不挡屏幕。由 scripts/sync-check.sh 调度。
@MainActor
enum SyncProbe {
    nonisolated static var environment: [String: String] { ProcessInfo.processInfo.environment }
    nonisolated static var active: Bool { environment["PR_SYNC_PROBE"] != nil }

    static var role = ""
    static var out = URL(fileURLWithPath: NSTemporaryDirectory())
    static var app: AppModel!
    static var started = false
    static var failures = 0
    private static var hider: Timer?

    /// 带译文的那篇公开论文
    static let x = "arxiv-1706.03762"
    static let blanks = ["d1", "d2", "m1", "m2", "m3", "m4", "m5", "m6"].map { "local-check-" + $0 }
    static let noteA = "# 同步检查\n\n这是在 A 上写的笔记。\n"
    static let noteB = "# 同步检查\n\n这是在 A 上写的笔记。\n\nB 接着写了一段。\n"
    static let noteLive = "# 同步检查\n\n两边都开着的时候，B 改的笔记。\n"
    static let noteConflictA = "# 同步检查\n\nA 在 B 不同步的时候改的（较早）。\n"
    static let noteConflictB = "# 同步检查\n\nB 在自己不同步的时候改的（较晚）。\n"

    /// 检查时用的设置：不读、也不写系统里存的那份。文献库和同步文件夹必须都在带标记文件的检查目录里面
    nonisolated static func settings() -> AppSettings? {
        let env = environment
        guard env["PR_SYNC_PROBE"] != nil else { return nil }
        guard let root = env["PR_SYNC_PROBE_ROOT"], FileManager.default.fileExists(atPath: root + "/.paper-reader-sync-check"),
              let library = env["PR_SYNC_PROBE_LIBRARY"], library.hasPrefix(root + "/"),
              let folder = env["PR_SYNC_PROBE_FOLDER"], folder.hasPrefix(root + "/") else {
            fatalError("PR_SYNC_PROBE：文献库和同步文件夹必须在检查目录里")
        }
        var s = AppSettings()
        s.libraryPath = library
        // v1 是会议和期刊检索的检查、c1 是 Codex 的检查、t1 是一句话新建方向的检查、u1 是一键更新的检查、f1 是自动归类等功能的检查，不开同步
        s.syncEnabled = !["v1", "c1", "t1", "u1", "f1"].contains(env["PR_SYNC_PROBE"] ?? "")
        s.syncFolder = folder
        s.autoTranslate = false
        s.autoSummarize = false
        s.watchClipboard = false
        s.lookupVenues = false
        return s
    }

    static func start(_ model: AppModel) {
        guard !started, let r = environment["PR_SYNC_PROBE"], let dir = environment["PR_SYNC_PROBE_DIR"] else { return }
        started = true
        role = r
        out = URL(fileURLWithPath: dir, isDirectory: true)
        app = model
        hideWindows()
        let t = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { hideWindows() } }
        RunLoop.main.add(t, forMode: .common)
        hider = t
        Task { @MainActor in
            await sleep(1.2)
            log("INFO 开始，文献库 \(app.papers.count) 篇，窗口 \(NSApp.windows.filter(\.isVisible).count) 个")
            switch r {
            case "a1": await a1()
            case "b1": await b1()
            case "a2": await a2()
            case "b2": await b2()
            case "v1": await v1()
            case "c1": await c1()
            case "t1": await t1()
            case "u1": await u1()
            case "f1": await f1()
            default: check("认识这个角色", false, r)
            }
            log(failures == 0 ? "DONE 全部通过" : "DONE 有 \(failures) 条没通过")
            touch(r + "-done")
            await sleep(0.3)
            NSApp.terminate(nil)
        }
    }

    // MARK: A：第一次打开同步，做一些改动

    static func a1() async {
        guard await synced("A 第一次同步完成", since: .distantPast) else { return }
        check("只有这一台设备", app.sync.devices.count == 1, "\(app.sync.devices.count)")
        check("没有论文被当成别处同步来的", app.sync.remoteOrigin.isEmpty)
        let n0 = app.papers.count
        check("每篇论文都写出了记录", records() == n0, "\(records()) / \(n0)")
        check("原文和中文 PDF 没有进同步文件夹", largestBlob() < 3_000_000, "最大的文件 \(largestBlob()) 字节")

        // 评分、状态、标签、文件夹、笔记、标注、新论文
        app.update(x) { p in
            p.rating = 4
            p.status = .reading
            p.tags.append("同步检查")
        }
        app.addFolder(PaperCollection(name: "同步检查文件夹", icon: "folder", colorHex: "#5B7CFA"), papers: [x])
        writeNote(x, noteA)
        app.annotationStore(for: x, doc: "original").add(PaperAnnotation(kind: .highlight, page: 0, rects: [AnnotationRect(x: 100, y: 600, w: 200, h: 12)],
                                                                          colorHex: "#FFD60A", text: "Attention Is All You Need", note: "同步检查的批注"))
        for id in blanks { addBlank(id) }
        writeNote(blanks[0], "D1 的笔记\n")
        // 笔记、标注要等停止改动一阵才写出去
        await wait("改动都写到了同步文件夹（含笔记和标注）", timeout: 90) {
            let r = record(x)
            return r.contains("同步检查") && r.contains(sha(app.files(x).notes)) && r.contains(sha(app.files(x).annotations(for: "original")))
                && records() == n0 + blanks.count && record(blanks[0]).contains(sha(app.files(blanks[0]).notes))
        }
        check("同步文件夹里有笔记的内容", blobExists(sha(app.files(x).notes), "md"))

        app.settingsTab = .sync
        openSettings()
        await sleep(1.5)
        snapshot("settings", settingsWindow)
        settingsWindow?.close()

        // 退出前一刻的改动：等不到下一轮，靠退出时那一次写出去
        app.update(x) { $0.starred = true }
        log("INFO 标了星，马上退出")
    }

    // MARK: B：空文献库第一次同步

    static func b1() async {
        guard await synced("B 第一次同步完成", since: .distantPast, timeout: 120) else { return }
        await wait("论文都同步过来了", timeout: 60) { app.papers.count == 3 + blanks.count }
        check("两台设备", app.sync.devices.count == 2, "\(app.sync.devices.count)")
        check("都记为别处同步来的", app.sync.remoteOrigin.count == app.papers.count, "\(app.sync.remoteOrigin.count)")
        guard let p = app.paper(x) else { check("有那篇带译文的论文", false); return }
        check("评分、阅读状态、标签", p.rating == 4 && p.status == .reading && p.tags.contains("同步检查"), "\(p.rating) \(p.status) \(p.tags)")
        check("退出前一刻标的星", p.starred)
        let folder = app.index.collections.first { $0.name == "同步检查文件夹" }
        check("文件夹和论文的归属", folder.map { p.collections.contains($0.id) } == true)
        check("没有多出空文献库自带的文件夹", !app.index.collections.contains { $0.name == "待精读" || $0.name == "我的方向" }, app.index.collections.map(\.name).joined(separator: "、"))
        check("笔记", note(x) == noteA)
        let marks = app.annotationStore(for: x, doc: "original").items
        check("标注和批注", marks.count == 1 && marks.first?.note == "同步检查的批注", "\(marks.count)")
        check("译文文字到了，中文 PDF 不在这台 Mac 上", p.translation.status == .done && p.translation.hasBilingual && !p.translation.hasPDF, "\(p.translation.status) \(p.translation.hasBilingual) \(p.translation.hasPDF)")
        let fm = FileManager.default
        check("对话、精炼总结、术语表", ["chat.json", "summary_brief.json", "glossary.json", "segments.json"].allSatisfy { fm.fileExists(atPath: app.files(x).dir.appendingPathComponent($0).path) })
        check("原文还不在这台 Mac 上", !app.hasOriginal(x))
        check("没有自动开始翻译或总结", app.jobs.isEmpty && app.translationQueue.isEmpty, "\(app.jobs.count) \(app.translationQueue.count)")
        check("另一篇只有条目的论文也在", app.paper(blanks[0]) != nil && note(blanks[0]) == "D1 的笔记\n")

        // 打开这篇论文：先看到说明，停留一会儿后自动下载原文
        app.settings.showInspector = false
        app.activateTab(x)
        let s = app.readerSession(for: x)
        await sleep(0.6)
        log("INFO 打开后的阅读模式 \(s.mode.rawValue)")
        snapshot("reader-opened")
        s.mode = .original
        await sleep(0.3)
        snapshot("reader-no-original")
        if await wait("打开后自动下载了原文", timeout: 240, { app.hasOriginal(x) && app.job(x, .download) == nil }) {
            let q = app.paper(x) ?? p
            check("下载没有改动条目", q.title == p.title && q.rating == 4 && q.translation.status == .done && q.tags == p.tags)
            check("LaTeX 源码也取到了", q.hasSource)
            check("下载后没有自动翻译", app.job(x, .translate) == nil && app.translationQueue.isEmpty)
            checkImages()
            await sleep(1.5)
            snapshot("reader-original")
            s.mode = .translated
            await sleep(0.8)
            snapshot("reader-translated-elsewhere")

            // 卡片上的「在本机生成中文 PDF」：用同步来的译文重新排版，不重新翻译；译文文件本身不该因此变样
            if q.hasSource, app.toolchain.hasAny {
                let docs = ["segments.json", "bilingual.json", "glossary.json"].map { app.files(x).dir.appendingPathComponent($0) }
                let before = docs.map(sha)
                app.recompile(x)
                if await wait("用同步来的译文在本机生成了中文 PDF", timeout: 420, { app.job(x, .translate) == nil && app.paper(x)?.translation.hasPDF == true }) {
                    check("中文 PDF 在这台 Mac 上了", fm.fileExists(atPath: app.files(x).translatedPDF.path))
                    check("译文文件没有因为重新排版而变", docs.map(sha) == before)
                    await sleep(1.0)
                    snapshot("reader-translated-local")
                } else {
                    log("INFO 编译日志末尾：" + String((TextFile.read(app.files(x).compileLog) ?? "").suffix(600)))
                }
            } else {
                log("INFO 这台 Mac 没有 TeX 或没有源码，跳过「在本机生成中文 PDF」")
            }
        }

        // B 也改一些
        app.update(x) { p in
            p.rating = 5
            p.tags.append("来自B")
        }
        writeNote(x, noteB)
        await wait("B 的改动写到了同步文件夹", timeout: 90) {
            let r = record(x)
            return r.contains("来自B") && r.contains(sha(app.files(x).notes))
        }
    }

    // MARK: A 和 B 同时开着

    static func a2() async {
        guard await synced("A 启动后同步完成", since: .distantPast) else { return }
        await wait("B 上次的改动到了 A", timeout: 60) { app.paper(x)?.rating == 5 && app.paper(x)?.tags.contains("来自B") == true && note(x) == noteB }
        check("没有多余的冲突副本", copies(x).isEmpty, "\(copies(x).count)")
        check("A 自己的原文和中文 PDF 都还在", app.hasOriginal(x) && app.paper(x)?.translation.hasPDF == true)
        // 开着笔记页：等会儿看 B 的笔记到了之后，编辑框里是不是新内容
        app.settings.showInspector = true
        app.activateTab(x)
        app.readerSession(for: x).tab = .notes
        touch("a-ready")
        guard await wait("B 就绪", timeout: 120, { exists("b-ready") }) else { return }

        // 1. A 加标签 → B
        app.update(x) { $0.tags.append("live-A") }
        touch("a-tag")
        // 2. B 改笔记 → A（笔记页开着）
        if await wait("B 改的笔记到了 A", timeout: 120, { note(x) == noteLive }) {
            await sleep(1.2)
            snapshot("notes-from-b")
        }
        // 3. 两边在不同步的时候各改了同一篇笔记：较晚的生效，较早的留副本
        guard await wait("B 停了同步", timeout: 60, { exists("b-offline") }) else { return }
        writeNote(x, noteConflictA)
        await wait("A 的改动写到了同步文件夹", timeout: 90) { record(x).contains(sha(app.files(x).notes)) && note(x) == noteConflictA }
        touch("conflict-a")
        if await wait("较晚的那份（B 的）在 A 上生效", timeout: 180, { note(x) == noteConflictB }) {
            let kept = copies(x)
            check("A 上较早的那份留了副本", kept.count == 1 && kept.first.flatMap { TextFile.read($0) } == noteConflictA, "\(kept.map(\.lastPathComponent))")
            await sleep(0.8)
            check("提示了笔记冲突", app.toasts.contains { $0.message.contains("两台 Mac 上都改过") }, app.toasts.map(\.message).joined(separator: " | "))
            snapshot("conflict-toast")
        }
        touch("a-conflict-done")

        // 4. B 删了两篇：A 上移到废纸篓，可以撤销；撤销后两边都回来
        if await wait("B 删的两篇在 A 上也没了", timeout: 180, { app.paper(blanks[0]) == nil && app.paper(blanks[1]) == nil }) {
            await sleep(0.5)
            let undo = app.toasts.last { $0.message.contains("另一台 Mac 上删除了") && $0.actionLabel == "撤销" }
            check("提示了删除，可以撤销", undo != nil, app.toasts.map(\.message).joined(separator: " | "))
            snapshot("remote-delete-toast")
            undo?.action?()
            await sleep(0.5)
            check("撤销后两篇回到 A", app.paper(blanks[0]) != nil && app.paper(blanks[1]) != nil && note(blanks[0]) == "D1 的笔记\n")
        }
        touch("a-undone")

        // 5. B 一次删了六篇：A 先问
        if await wait("A 弹出了确认", timeout: 180, { app.sync.deleteRequest != nil }) {
            let r = app.sync.deleteRequest!
            check("问的是那六篇，A 上一篇都还没动", Set(r.papers) == Set(blanks[2...]) && blanks[2...].allSatisfy { app.paper($0) != nil }, "\(r.papers)")
            await sleep(1.2)
            snapshot("delete-confirm")
            if let sheet = mainWindow?.attachedSheet { snapshot("delete-confirm-sheet", sheet) }
            app.sync.keepDeleted(r)
        }
        touch("a-kept")
        await finish(peer: "b-finished")
    }

    static func b2() async {
        guard await synced("B 启动后同步完成", since: .distantPast) else { return }
        touch("b-ready")
        guard await wait("A 就绪", timeout: 120, { exists("a-ready") }) else { return }

        // 1. A 加的标签
        guard await wait("A 打了标签", timeout: 120, { exists("a-tag") }) else { return }
        await wait("A 加的标签到了 B", timeout: 120) { app.paper(x)?.tags.contains("live-A") == true }
        // 2. B 改笔记
        writeNote(x, noteLive)
        await wait("B 的笔记写到了同步文件夹", timeout: 90) { record(x).contains(sha(app.files(x).notes)) }
        await sleep(8)

        // 3. B 关掉同步，等 A 改完再改，然后重新打开
        app.settings.syncEnabled = false
        await sleep(0.5)
        check("关掉同步后停下了", !app.sync.isOn && app.sync.status == .off)
        touch("b-offline")
        guard await wait("A 改完了笔记", timeout: 180, { exists("conflict-a") }) else { return }
        await sleep(3)
        writeNote(x, noteConflictB)
        await sleep(17)
        app.settings.syncEnabled = true
        await wait("B 较晚的那份留在 B 上，并写到了同步文件夹", timeout: 120) { app.sync.isOn && note(x) == noteConflictB && record(x).contains(sha(app.files(x).notes)) }
        check("B 上没有冲突副本", copies(x).isEmpty)
        guard await wait("A 处理完冲突", timeout: 240, { exists("a-conflict-done") }) else { return }

        // 4. 删两篇
        delete(Array(blanks[0...1]))
        if await wait("A 撤销之后", timeout: 240, { exists("a-undone") }) {
            await wait("两篇回到了 B，笔记也在", timeout: 120) { app.paper(blanks[0]) != nil && app.paper(blanks[1]) != nil && note(blanks[0]) == "D1 的笔记\n" }
        }
        // 5. 一次删六篇
        delete(Array(blanks[2...]))
        if await wait("A 选了保留", timeout: 240, { exists("a-kept") }) {
            await wait("六篇回到了 B", timeout: 120) { blanks[2...].allSatisfy { app.paper($0) != nil } }
        }
        await finish(peer: "a-finished")
    }

    /// 等两边都安静下来，各自把最后的样子写下来（脚本比较两份是否一样）
    static func finish(peer: String) async {
        touch(role == "a2" ? "a-finished" : "b-finished")
        await wait("另一台也走完了", timeout: 300) { exists(peer) }
        await sleep(24)
        await wait("最后一轮同步结束", timeout: 60) { app.sync.status == .idle }
        dump("final")
    }

    // MARK: 操作

    static func addBlank(_ id: String) {
        let p = Paper(id: id, origin: .local, title: "同步检查 " + id.suffix(2).uppercased())
        do {
            try app.store.saveSync(p)
            app.papers.append(p)
        } catch {
            check("新建 \(id)", false, error.localizedDescription)
        }
    }

    /// 和应用里“加入笔记”一样：写文件，再通知
    static func writeNote(_ id: String, _ text: String) {
        try? TextFile.write(text, to: app.files(id).notes)
        NotificationCenter.default.post(name: .notesChanged, object: id)
    }

    /// 和用户删除论文一样，只是废纸篓里的东西马上挪到检查目录里，不留在用户的废纸篓
    static func delete(_ ids: [String]) {
        let r = app.removePapers(Set(ids))
        app.sync.recordDeleted(Array(r.removed))
        check("删除 \(ids.count) 篇", r.removed.count == ids.count)
        let keep = out.appendingPathComponent("trash-" + role, isDirectory: true)
        try? FileManager.default.ensureDirectory(keep)
        for (id, url) in r.trashed {
            do { try FileManager.default.moveItem(at: url, to: keep.appendingPathComponent(id + "-" + UUID().uuidString.prefix(6))) } catch {
                log("INFO 废纸篓里留下了 \(url.path)")
            }
        }
    }

    static func openSettings() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu else { log("INFO 没有菜单，打不开设置"); return }
        for item in menu.items where item.keyEquivalent == "," {
            if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            return
        }
        log("INFO 没找到设置菜单项")
    }

    // MARK: 观察

    static var folder: URL { URL(fileURLWithPath: environment["PR_SYNC_PROBE_FOLDER"] ?? "/nonexistent", isDirectory: true) }

    /// 这台设备写到同步文件夹的那篇论文的记录
    static func record(_ id: String) -> String {
        (try? String(contentsOf: folder.appendingPathComponent("devices/\(app.sync.deviceID)/papers/\(id).json"), encoding: .utf8)) ?? ""
    }

    static func records() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("devices/\(app.sync.deviceID)/papers").path)) ?? []).filter { $0.hasSuffix(".json") }.count
    }

    static func blobExists(_ hash: String, _ ext: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("files/\(hash.prefix(2))/\(hash).\(ext)").path)
    }

    static func largestBlob() -> Int {
        var top = 0
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        while let u = e?.nextObject() as? URL { top = max(top, (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return top
    }

    static func sha(_ url: URL) -> String {
        (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "没有这个文件"
    }

    static func note(_ id: String) -> String { TextFile.read(app.files(id).notes) ?? "" }

    static func copies(_ id: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: app.files(id).dir.appendingPathComponent(SyncDocs.conflictFolder), includingPropertiesForKeys: nil)) ?? []
    }

    /// 双语对照里的插图：地址换算到本机之后，文件应该都在
    static func checkImages() {
        let f = app.files(x)
        guard let data = try? Data(contentsOf: f.bilingual), var payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            check("读双语对照", false)
            return
        }
        let before = (payload["images"] as? [String: String]) ?? [:]
        BilingualExporter.localize(&payload, paperDir: f.dir)
        let after = (payload["images"] as? [String: String]) ?? [:]
        let found = after.values.filter { URL(string: $0).map { FileManager.default.fileExists(atPath: $0.path) } == true }.count
        let foreign = before.values.filter { !$0.contains(f.dir.absoluteString) }.count
        check("双语对照的插图在这台 Mac 上都找得到", !after.isEmpty && found == after.count, "\(found) / \(after.count)（原来 \(before.count) 张，其中 \(foreign) 张是另一台 Mac 上的地址）")
        log("INFO 插图 \(found) / \(after.count)，其中 \(foreign) 张原来是另一台 Mac 上的地址")
    }

    static func dump(_ name: String) {
        var rows: [[String: Any]] = []
        for p in app.papers.sorted(by: { $0.id < $1.id }) {
            let f = app.files(p.id)
            rows.append(["id": p.id, "title": p.title, "rating": p.rating, "status": p.status.rawValue, "starred": p.starred, "tags": p.tags.sorted(),
                         "collections": p.collections.sorted(), "note": sha(f.notes), "translation": p.translation.status.rawValue, "bilingual": sha(f.bilingual),
                         "annotations": sha(f.annotations(for: "original")), "chat": sha(f.chat)])
        }
        let folders = app.index.collections.map { "\($0.id)|\($0.name)|\($0.parentId ?? "")" }.sorted()
        let all: [String: Any] = ["papers": rows, "folders": folders, "tagColors": app.index.tagColors]
        if let d = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .prettyPrinted]) {
            try? d.write(to: out.appendingPathComponent("\(role)-\(name).json"))
        }
        log("INFO 最后有 \(rows.count) 篇论文、\(folders.count) 个文件夹")
    }

    // MARK: 小工具

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1e9)) }

    static func log(_ line: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        let text = "\(f.string(from: Date())) [\(role)] \(line)\n"
        let url = out.appendingPathComponent(role + ".log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            log("PASS \(name)")
        } else {
            failures += 1
            log("FAIL \(name) \(detail())")
        }
    }

    /// 等到条件成立，超时算没通过
    @discardableResult
    static func wait(_ name: String, timeout: Double = 60, _ condition: () -> Bool) async -> Bool {
        let t0 = Date()
        while !condition() {
            if Date().timeIntervalSince(t0) > timeout {
                failures += 1
                log("FAIL \(name)（等了 \(Int(timeout)) 秒，同步状态：\(app.sync.statusText)）")
                return false
            }
            await sleep(0.2)
        }
        log(String(format: "PASS %@（%.1f 秒）", name, Date().timeIntervalSince(t0)))
        return true
    }

    static func synced(_ name: String, since: Date, timeout: Double = 90) async -> Bool {
        await wait(name, timeout: timeout) { app.sync.status == .idle && (app.sync.lastSync ?? .distantPast) > since }
    }

    static func touch(_ name: String) { try? Data().write(to: out.appendingPathComponent(name)) }
    static func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: out.appendingPathComponent(name).path) }

    static var mainWindow: NSWindow? {
        NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) && $0.sheetParent == nil && $0 !== settingsWindow }.max { $0.frame.width < $1.frame.width }
    }

    static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && ($0.identifier?.rawValue.lowercased().contains("settings") == true) }
    }

    static func hideWindows() {
        for w in NSApp.windows where w.alphaValue != 0 {
            w.alphaValue = 0
            w.ignoresMouseEvents = true
        }
    }

    static func snapshot(_ name: String, _ window: NSWindow? = nil) {
        guard let w = window ?? mainWindow, let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
            log("INFO 截图 \(name)：没有窗口")
            return
        }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(role)-\(name).png"))
        log("INFO 截图 \(role)-\(name).png")
    }
}
#endif
