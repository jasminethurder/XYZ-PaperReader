import AppKit
import CoreServices
import Foundation
import PaperCore

/// 别的设备删了不少论文，等用户决定这台 Mac 上怎么办
struct SyncDeleteRequest: Identifiable, Equatable {
    let id = UUID()
    var papers: [String]
}

/// 多台 Mac 之间的同步：什么时候同步一轮、结果怎么告诉用户。
/// 怎么比较和合并在 PaperCore 的 SyncEngine 里，这里只管时机和界面。
@Observable
@MainActor
final class SyncCoordinator {
    enum Status: Equatable {
        case off
        case idle
        case syncing
        /// 还有文件在路上（iCloud 没传完）
        case waiting(Int)
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var lastSync: Date?
    private(set) var devices: [SyncDeviceInfo] = []
    /// 这台 Mac 的设备编号
    private(set) var deviceID = ""
    /// 从别的设备同步来的论文：原文可能还没下载，下载后也不自动翻译
    private(set) var remoteOrigin: Set<String> = []
    var deleteRequest: SyncDeleteRequest?

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var engineStore: LibraryStore?
    /// 这个「文献库 + 同步文件夹」组合的状态目录。同步关着的时候也算出来：这期间删掉的论文要记着
    @ObservationIgnored private var stateDir: URL?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var scheduledAt: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watcher: FolderWatcher?
    /// 现在用的同步文件夹
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastError = ""
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var postponed: Set<String> = []
    /// 上一轮结束的时间
    @ObservationIgnored private var lastRound: Date?
    /// 正在把同步来的改动写进文献库：这些改动不用再触发一轮
    @ObservationIgnored var applying = false

    /// 文档停止改动多久之后才写出去
    static let docQuiet: TimeInterval = 15

    static var baseDirectory: URL { AppPaths.supportDirectory.appendingPathComponent("sync", isDirectory: true) }

    static func folderURL(_ s: AppSettings) -> URL {
        let path = s.syncFolder.trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? SyncFolder.defaultRoot : URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    var isOn: Bool { engine != nil }

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeChanged() }
        })
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeChanged() }
        })
        // 笔记、对话、标注保存之后：等它们停下来再同步
        observers.append(nc.addObserver(forName: .paperDocSaved, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteDocChange() }
        })
        // 摘录、总结、对话里“加入笔记”是直接往笔记文件里写的
        observers.append(nc.addObserver(forName: .notesChanged, object: nil, queue: .main) { [weak self] n in
            let fromSync = (n.userInfo?["sync"] as? Bool) == true
            MainActor.assumeIsolated { if !fromSync { self?.noteDocChange() } }
        })
        observers.append(nc.addObserver(forName: .paperFilesChanged, object: nil, queue: .main) { [weak self] n in
            let fromSync = (n.userInfo?["sync"] as? Bool) == true
            MainActor.assumeIsolated { if !fromSync { self?.noteChange() } }
        })
    }

    // MARK: 开关

    /// 设置、文献库变了之后调用：按现在的设置重新开始（或者停下）
    func restart() {
        generation += 1
        stop()
        guard let app else { return }
        let settings = app.settings
        let folder = Self.folderURL(settings)
        let store = app.store
        let dir = SyncEngine.stateDirectory(base: Self.baseDirectory, library: store.root, folder: folder)
        stateDir = dir
        #if DEMO
        return
        #else
        guard settings.syncEnabled, app.libraryLoaded else { return }
        status = .syncing
        let gen = generation
        let base = Self.baseDirectory
        let name = Host.current().localizedName ?? "Mac"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let quiet = Self.docQuiet
        let library = store.root
        let load = Task {
            // 上一轮（按之前的设置）还没结束就先等它：两个引擎不同时碰同一份状态
            while running { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard gen == generation else { return }
            // 读状态文件、可能第一次访问 iCloud 云盘（macOS 会询问是否允许，回答之前这一步一直等着）：放到后台，不卡住界面
            let made = await Task.detached(priority: .utility) { () -> (engine: SyncEngine?, id: String, problem: String?) in
                if let problem = Self.problem(folder: folder, library: library) { return (nil, "", problem) }
                let id = SyncIdentity.load(dir: base).identity.id
                let engine = SyncEngine(store: store, folder: SyncFolder(root: folder), stateDir: dir, device: id, deviceName: name,
                                        appVersion: version, docQuiet: quiet)
                return (engine, id, nil)
            }.value
            guard gen == generation else { return }
            guard let made = made.engine.map({ ($0, made.id) }) else {
                status = .failed(made.problem ?? "")
                return
            }
            engine = made.0
            engineStore = store
            deviceID = made.1
            remoteOrigin = await made.0.remoteOrigin()
            guard gen == generation else { return }
            self.folder = folder
            startTimer()
        }
        loadTask = load
        Task {
            await load.value
            guard gen == generation else { return }
            await round()
        }
        #endif
    }

    /// 没有别的动静时，每隔一分半也看一眼（文件夹的变化通知偶尔会漏）
    private func startTimer() {
        let t = Timer(timeInterval: 90, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(after: 0) }
        }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 等同步的状态读好（没开同步时立刻返回）。之后 `remoteOrigin` 才是准的
    func whenLoaded() async {
        await loadTask?.value
    }

    private func stop() {
        scheduled?.cancel()
        scheduled = nil
        scheduledAt = nil
        timer?.invalidate()
        timer = nil
        loadTask = nil
        watcher = nil
        folder = nil
        engine = nil
        engineStore = nil
        again = false
        status = .off
        devices = []
        remoteOrigin = []
        deleteRequest = nil
        lastError = ""
    }

    /// 同步文件夹放得不对的几种情况（返回给用户看的说明）
    nonisolated static func problem(folder: URL, library: URL) -> String? {
        switch SyncFolder.placement(folder: folder, library: library) {
        case .insideLibrary: return "同步文件夹不能放在文献库里面，请另选一个位置"
        case .containsLibrary: return "文献库不能放在同步文件夹里面，请另选一个位置"
        case .ok: break
        }
        if !SyncFolder.iCloudDriveAvailable, AppPaths.contains(SyncFolder.iCloudDrive, folder) {
            return "这台 Mac 还没有打开 iCloud 云盘。请在「系统设置 → Apple 账户 → iCloud」里打开 iCloud 云盘，或者换一个会自动同步的文件夹"
        }
        if !FileManager.default.isDirectory(folder), !FileManager.default.isDirectory(folder.deletingLastPathComponent()) {
            return "找不到同步文件夹所在的位置：\(folder.deletingLastPathComponent().path)"
        }
        return nil
    }

    // MARK: 什么时候同步

    /// 文献库里有改动（论文、文件夹、标签）：几秒后同步
    func noteChange() {
        guard engine != nil, !applying else { return }
        // 一直有改动（比如翻译进行中进度在跳）时，两轮之间至少隔 10 秒
        let since = lastRound.map { Date().timeIntervalSince($0) } ?? 60
        schedule(after: max(3, 10 - since))
    }

    /// 笔记、对话、标注刚保存：等它们停下来之后再同步
    private func noteDocChange() {
        guard engine != nil, !applying else { return }
        schedule(after: Self.docQuiet + 1)
    }

    func syncNow() {
        if engine == nil { restart() } else { schedule(after: 0) }
    }

    private func activeChanged() {
        guard engine != nil else { return }
        // 切回来：看看别的设备有没有新东西；切走：把刚才的改动写出去
        if let last = lastSync, Date().timeIntervalSince(last) < 5 { return }
        schedule(after: 0.5)
    }

    /// 排一轮。已经排了更早的就不动（一直有改动时不会无限往后推）
    private func schedule(after seconds: TimeInterval) {
        guard engine != nil else { return }
        let at = Date().addingTimeInterval(seconds)
        if let s = scheduledAt, s <= at { return }
        scheduled?.cancel()
        scheduledAt = at
        let gen = generation
        scheduled = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled, let self, gen == self.generation else { return }
            self.scheduled = nil
            self.scheduledAt = nil
            await self.round()
        }
    }

    private func round() async {
        guard let engine, let app, let store = engineStore, store === app.store, app.libraryLoaded else { return }
        if running {
            again = true
            return
        }
        running = true
        let gen = generation
        if status != .syncing, lastSync == nil { status = .syncing }
        let input = SyncInput(papers: app.papers, index: app.index, busy: app.syncBusy())
        let result: Result<SyncReport, Error>
        do {
            result = .success(try await engine.run(input) { [weak self] plan in
                await self?.apply(plan, store: store) ?? SyncApplied()
            })
        } catch {
            result = .failure(error)
        }
        running = false
        lastRound = Date()
        // 这期间换了文献库或者改了同步设置：这一轮的结果不用了，但排着的下一轮照常进行
        if gen == generation {
            switch result {
            case .success(let report):
                // 第一轮之后文件夹一定建好了：开始盯着它，别的设备的文件一到就同步
                if watcher == nil, let folder { watcher = FolderWatcher(url: folder) { [weak self] in self?.schedule(after: 2) } }
                finish(report)
            case .failure(let error):
                fail(error)
            }
        }
        if again {
            again = false
            schedule(after: 1)
        }
    }

    private func apply(_ plan: SyncPlan, store: LibraryStore) -> SyncApplied {
        app?.applySync(plan, store: store) ?? SyncApplied()
    }

    private func finish(_ report: SyncReport) {
        guard let app else { return }
        lastSync = Date()
        devices = report.devices
        remoteOrigin = report.remoteOrigin
        status = report.pending > 0 ? .waiting(report.pending) : .idle
        lastError = ""
        if !report.failures.isEmpty { app.toast("同步：" + report.failures.prefix(2).joined(separator: "；"), error: true) }
        if !report.created.isEmpty {
            let ids = report.created
            let one = ids.count == 1 ? app.paper(ids[0])?.displayTitle : nil
            app.toast(one.map { "从另一台 Mac 同步来：\(Self.short($0, 40))" } ?? "从别的设备同步来 \(ids.count) 篇论文", symbol: "arrow.triangle.2.circlepath",
                      actionLabel: ids.count == 1 ? "查看" : nil) { [weak app] in app?.activateTab(ids[0]) }
        }
        for c in report.conflicts.prefix(3) {
            let title = Self.short(app.paper(c.paper)?.displayTitle ?? "", 28)
            app.toast("「\(title)」的\(Self.docLabel(c.doc))在两台 Mac 上都改过：较新的已生效，这台 Mac 上原来的那份另存了副本",
                      symbol: "doc.on.doc", actionLabel: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([c.copy]) }
        }
        let ask = report.needsDeleteConfirmation.filter { !postponed.contains($0) }
        if !ask.isEmpty, deleteRequest?.papers != report.needsDeleteConfirmation { deleteRequest = SyncDeleteRequest(papers: report.needsDeleteConfirmation) }
        if report.needsDeleteConfirmation.isEmpty { deleteRequest = nil }
        // 还有没到齐的文件、刚改过在等的文档：过一会儿再来
        if report.deferred > 0 { schedule(after: Self.docQuiet + 1) } else if report.pending > 0 { schedule(after: 10) }
    }

    private func fail(_ error: Error) {
        if case SyncError.busy = error { return }
        let message = error.localizedDescription
        status = .failed(message)
        // 同样的问题只提示一次，不每一轮都弹
        if message != lastError {
            lastError = message
            app?.toast("同步暂停：\(message)", error: true)
        }
    }

    /// 标题太长时截短，并标出省略
    static func short(_ title: String, _ limit: Int) -> String {
        title.count > limit ? title.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : title
    }

    static func docLabel(_ name: String) -> String {
        switch name {
        case "notes.md": return "笔记"
        case let n where n.hasPrefix("supplement"): return "补充材料"
        case "chat.json", "chats.json": return "对话"
        case "summary.md", "summary_brief.json": return "总结"
        case "segments.json", "bilingual.json", "glossary.json", "compile_fix.json": return "译文"
        case "citation.bib": return "引用信息"
        default: return name.hasPrefix("annotations.") ? "标注" : name
        }
    }

    // MARK: 删除

    /// 用户在这台 Mac 上删了论文：记下来，下一轮同步成删除。
    /// 同步关着的时候也记：不然重新打开同步时，这些论文会被当成“不见了”又补回来
    func recordDeleted(_ ids: [String]) {
        guard let dir = stateDir, engine != nil || FileManager.default.isDirectory(dir) else { return }
        SyncJournal.recordDeleted(ids, dir: dir)
        noteChange()
    }

    /// 别的设备删的那些论文，这台 Mac 上也删（移到废纸篓）
    func approveDeletes(_ r: SyncDeleteRequest) {
        deleteRequest = nil
        postponed.subtract(r.papers)
        guard let engine else { return }
        Task {
            await engine.approveDeletes(r.papers)
            await round()
        }
    }

    /// 保留：这些论文会在所有设备上回来
    func keepDeleted(_ r: SyncDeleteRequest) {
        deleteRequest = nil
        postponed.subtract(r.papers)
        guard let engine else { return }
        Task {
            await engine.keep(r.papers)
            await round()
        }
    }

    /// 这次先不决定（下次启动、或者被删的论文有变化时再问）
    func postponeDeletes(_ r: SyncDeleteRequest) {
        postponed.formUnion(r.papers)
        deleteRequest = nil
    }

    /// 设置页里显示的一句话状态
    var statusText: String {
        switch status {
        case .off: return "未开启"
        case .idle: return lastSync.map { "已同步 · " + Self.ago($0) } ?? "已同步"
        case .syncing: return "正在同步…"
        case .waiting(let n): return "等 iCloud 传完 \(n) 个文件"
        case .failed(let why): return "已暂停：" + why
        }
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(Int(s / 60)) 分钟前" }
        if s < 86400 { return "\(Int(s / 3600)) 小时前" }
        if s < 86400 * 30 { return "\(Int(s / 86400)) 天前" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f.string(from: date)
    }

    // MARK: 退出

    /// 退出前把还没写出去的改动写到同步文件夹（别处的改动留到下次启动）
    func flushBeforeQuit() {
        guard let engine, let app, !running, engineStore === app.store, app.libraryLoaded else { return }
        let input = SyncInput(papers: app.papers, index: app.index, busy: app.syncBusy())
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            _ = try? await engine.run(input, apply: nil)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 4)
    }
}

extension Notification.Name {
    /// 笔记、对话、标注写到磁盘了
    static let paperDocSaved = Notification.Name("PaperReader.paperDocSaved")
}

/// 盯着同步文件夹：别的设备的文件到了就通知（自己写的不算）
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    init?(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { me.onChange() }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf)
        // 用解析过符号链接的真实路径来盯
        let path = realpath(url.path, nil).map { p -> String in defer { free(p) }; return String(cString: p) } ?? url.path
        guard let s = FSEventStreamCreate(nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, flags) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
    }

    deinit {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }
}
