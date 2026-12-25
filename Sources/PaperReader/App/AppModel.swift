import SwiftUI
import AppKit
import PDFKit
import PaperCore

enum SidebarItem: Hashable {
    case all, recent, starred, translated
    /// 没有放进任何文件夹的论文
    case unfiled
    case status(ReadingStatus)
    case collection(String)
    case tag(String)
    /// 智能分类（保存的搜索 + 筛选）
    case smart(String)
    /// 领域追踪：关注的研究方向
    case topic(String)
}

enum PaperSort: String, CaseIterable, Identifiable {
    case added, published, title, opened, citations
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: return "添加时间"
        case .published: return "发表时间"
        case .title: return "标题"
        case .opened: return "最近阅读"
        case .citations: return "被引次数"
        }
    }
}

enum JobKind: String, CaseIterable {
    case download, translate, summary, brief
    var label: String {
        switch self {
        case .download: return "下载 / 导入"
        case .translate: return "翻译"
        case .summary: return "详细精读"
        case .brief: return "精炼总结"
        }
    }
    var symbol: String {
        switch self {
        case .download: return "arrow.down.circle"
        case .translate: return "character.bubble"
        case .summary: return "sparkles"
        case .brief: return "bolt"
        }
    }
}

/// 一个后台任务的状态。用引用类型并单独观察：进度变化只会刷新显示这个任务的视图，
/// 不会让整个论文列表重新计算（以前每次进度上报都会重绘所有行）。
@Observable
@MainActor
final class JobState: Identifiable {
    nonisolated var id: String { "\(paperId)/\(kind.rawValue)" }
    nonisolated let paperId: String
    nonisolated let kind: JobKind
    var stage: String
    var progress: Double     // <0 表示不确定
    var detail: String?
    let startedAt = Date()

    init(paperId: String, kind: JobKind, stage: String, progress: Double) {
        self.paperId = paperId
        self.kind = kind
        self.stage = stage
        self.progress = progress
    }
}

/// 侧边栏各项的数量（一次遍历算出全部，代替每项各遍历一次）
struct SidebarCounts {
    var all = 0, recent = 0, starred = 0, translated = 0, unfiled = 0
    var status: [ReadingStatus: Int] = [:]
    var collection: [String: Int] = [:]
    var tag: [String: Int] = [:]
    var smart: [String: Int] = [:]

    subscript(_ item: SidebarItem) -> Int {
        switch item {
        case .all: return all
        case .recent: return recent
        case .starred: return starred
        case .translated: return translated
        case .unfiled: return unfiled
        case .status(let s): return status[s] ?? 0
        case .collection(let c): return collection[c] ?? 0
        case .tag(let t): return tag[t] ?? 0
        case .smart(let s): return smart[s] ?? 0
        case .topic: return 0
        }
    }
}

/// 新建文件夹：放在哪个文件夹下面，建好后把哪些论文移进去
struct FolderDraft: Identifiable {
    let id = UUID()
    var parentId: String?
    var paperIds: Set<String> = []
}

/// 排队等待翻译的论文
struct QueuedTranslation: Identifiable, Equatable {
    var id: String { paperId }
    let paperId: String
    var fresh: Bool
}

/// 失败的任务记录（任务中心里可以一键重试）
struct JobFailure: Identifiable, Equatable {
    let id = UUID()
    let paperId: String
    let kind: JobKind
    /// 任务名称（例如“翻译”“重新编译”），同名的任务成功后清除这条记录
    let label: String
    let message: String
    let date = Date()
    /// 重试时执行的操作（nil 表示不能重试）
    let retry: (() -> Void)?
    static func == (a: JobFailure, b: JobFailure) -> Bool { a.id == b.id }
}

/// 合并高频的进度上报，最多每 0.12 秒刷新一次界面（最后一次总会送达）
final class JobUpdateCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (String, Double, String?)?
    private var scheduled = false
    private let apply: @MainActor (String, Double, String?) -> Void

    init(apply: @escaping @MainActor (String, Double, String?) -> Void) { self.apply = apply }

    func push(_ stage: String, _ progress: Double, _ detail: String?) {
        lock.lock()
        pending = (stage, progress, detail)
        if scheduled { lock.unlock(); return }
        scheduled = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in
            lock.lock()
            let v = pending
            pending = nil
            scheduled = false
            lock.unlock()
            guard let v else { return }
            MainActor.assumeIsolated { apply(v.0, v.1, v.2) }
        }
    }
}

/// 并行下载 PDF 与源码时合并两路进度
final class DownloadProgressMixer: @unchecked Sendable {
    private let lock = NSLock()
    private var pdf = 0.0
    private var source = 0.0
    private let report: @Sendable (Double) -> Void
    init(report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func update(pdf f: Double? = nil, source g: Double? = nil) {
        lock.lock()
        if let f, f >= 0 { pdf = f }
        if let g, g >= 0 { source = g }
        let total = 0.05 + 0.9 * (0.6 * pdf + 0.4 * source)
        lock.unlock()
        report(total)
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError: Bool = false
    /// 既不是成功也不是出错的提醒用自己的图标
    var symbol: String? = nil
    /// 完整的错误信息（“详情”里显示）
    var detail: String? = nil
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil
    /// 第二个按钮
    var second: (label: String, run: () -> Void)? = nil
    var deadline = Date()
    /// 正在看详情时不自动消失
    var pinned = false
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id && a.deadline == b.deadline && a.pinned == b.pinned }
}

enum CodexState: Equatable {
    case checking
    case ready(String)
    case missing
    case error(String)

    var isReady: Bool { if case .ready = self { return true }; return false }
}

/// 进度汇报（可在任意线程调用）
struct JobReporter: Sendable {
    let report: @Sendable (_ stage: String, _ progress: Double, _ detail: String?) -> Void

    @Sendable func push(_ p: PipelineProgress) {
        report(p.stage, p.fraction, p.total > 0 ? "\(p.done)/\(p.total) 段" + (p.failed > 0 ? "，\(p.failed) 段待重试" : "") : nil)
    }
}

@Observable
@MainActor
final class AppModel {
    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            applySettings(old: oldValue)
        }
    }
    private(set) var store: LibraryStore
    var papers: [Paper] = [] {
        didSet {
            rebuildPaperIndex()
            sync.noteChange()
        }
    }
    var index = LibraryIndex() {
        didSet { sync.noteChange() }
    }
    /// 多台 Mac 之间的同步
    let sync = SyncCoordinator()
    /// 设置窗口现在开着的那一页
    var settingsTab: SettingsTab = .general

    var sidebar: SidebarItem? = .all {
        didSet { if sidebar != oldValue { refreezeOpenedOrder() } }
    }
    var selection: Set<String> = []
    var searchText = ""
    /// 列表分组方式（默认按文件夹；还没有归类时自动显示为不分组）
    var grouping: PaperGrouping = UserDefaults.standard.string(forKey: "list.grouping").flatMap(PaperGrouping.init) ?? .folder {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "list.grouping") }
    }
    /// 主窗口里打开的标签（重新打开 app 后还在）
    var tabs = AppModel.loadTabs() {
        didSet { if tabs != oldValue, let d = try? JSONEncoder().encode(tabs) { UserDefaults.standard.set(d, forKey: "reader.tabs") } }
    }
    @ObservationIgnored var readerSessions: [String: ReaderSession] = [:]
    @ObservationIgnored var readerSessionOrder: [String] = []
    /// 专注阅读：隐藏侧边栏与列表
    var focusReading = false
    /// 首页停在哪一页：案头、书架、星图
    var homeTab = UserDefaults.standard.string(forKey: "home.tab").flatMap(HomeTab.init) ?? .desk {
        didSet { UserDefaults.standard.set(homeTab.rawValue, forKey: "home.tab") }
    }
    /// 正从书架上翻开的书
    var opening: BookOpening?
    /// 正在新建的文件夹
    var folderDraft: FolderDraft?
    /// 正在自动归类
    var organize: OrganizeRequest?
    /// 让 Codex 联网找论文的窗口
    var scout: ScoutRequest?
    var sort: PaperSort = .added {
        didSet { if sort != oldValue { refreezeOpenedOrder() } }
    }

    /// id → papers 中的下标（paper(id) 由 O(n) 变为 O(1)）
    @ObservationIgnored private var paperIndex: [String: Int] = [:]
    /// 搜索用的小写文本缓存（论文未变时直接复用）
    @ObservationIgnored private var blobCache: [String: (Paper, String)] = [:]
    /// “最近阅读”排序时冻结的顺序：点开一篇论文不会让它立刻跳到列表顶部
    @ObservationIgnored private var frozenOpenedOrder: [String: Int]?
    /// 点开时暂不改为“在读”，离开这篇论文时再改（否则在“待读”列表里一点就消失）
    @ObservationIgnored private var pendingReadingPromotion: Set<String> = []

    /// 只有任务开始/结束时才变化；进度在各自的 JobState 里更新
    var jobs: [String: JobState] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    var models: [CodexModel] = []
    var codexState: CodexState = .checking
    /// 中文排版检查结果
    var cjkReport: CJKDoctor.Report?
    var cjkChecking = false
    var codexVersion: String?
    var rateLimit: CodexRateLimit?
    var toolchain = TeXToolchain()
    var toasts: [Toast] = []
    /// 正在把旧的中文 PDF 全部重排：做完几篇 / 一共几篇
    private(set) var retypesetting: (done: Int, total: Int)?
    @ObservationIgnored private var retypesetTask: Task<Void, Never>?
    /// 鼠标停在提示上时暂停计时
    @ObservationIgnored private var toastHovered = false
    @ObservationIgnored private var toastTicker: Task<Void, Never>?
    /// 翻译队列：超过同时翻译篇数时在这里排队
    var translationQueue: [QueuedTranslation] = []
    var queuePaused = false
    /// 因暂停队列而中断、需要放回队列的论文
    @ObservationIgnored private var requeueOnCancel: Set<String> = []
    /// 最近失败的任务
    var failures: [JobFailure] = []
    /// 列表筛选条件
    var filter = PaperFilter()
    var libraryLoaded = false
    /// 待确认删除的论文
    var pendingDelete: Set<String>?
    var showAddSheet = false
    var addSheetPrefill = ""
    var clipboardSuggestion: String?
    @ObservationIgnored private var dismissedClipboard: Set<String> = []

    /// 正在查询会议 / 期刊的论文
    var venueBusy: Set<String> = []
    /// 正在手动填写出处的论文
    var venueEditing: String?
    @ObservationIgnored var venueTask: Task<Void, Never>?
    /// 正在进行的一键检索（进度显示在窗口底部）
    var venueSweep: VenueSweep?
    @ObservationIgnored var venueSweepTask: Task<Void, Never>?

    /// 正在生成中的总结（流式）
    var liveSummary: [String: String] = [:]
    /// 领域追踪
    let radar = RadarModel()
    /// 自动归类
    let filer = AutoFiler()
    /// 请某篇论文的独立窗口打开后做一件事（跳到 AI 引用的原句）
    var windowRequests: [String: ReaderSession.Request] = [:]
    /// 文献库内的引用关系
    let links = LibraryLinks()
    /// 下载完成后要翻译的论文（领域追踪里点“加入并翻译”）
    @ObservationIgnored var translateAfterImport: Set<String> = []
    /// 一次加很多篇时选了不翻译的论文
    @ObservationIgnored var skipAutoTranslate: Set<String> = []
    @ObservationIgnored var chatSessions: [String: ChatSession] = [:]
    @ObservationIgnored var annotationStores: [String: AnnotationStore] = [:]
    /// 这次启动里已经自动开始下载过原文的论文（失败了不反复重试）
    @ObservationIgnored var autoDownloaded: Set<String> = []
    let updater = UpdateModel()
    @ObservationIgnored private var writeFailObserver: NSObjectProtocol?
    @ObservationIgnored private var lastWriteError: (String, Date)?

    init() {
        let s = AppSettings.load()
        settings = s
        Look.current = s.look
        Motion.preferred = s.motion
        store = LibraryStore(root: s.libraryURL)
        ShellEnvironment.shared.setExtraPath(Self.parsePaths(s.extraPath))
        // 文献库写入失败（磁盘满、权限、iCloud 冲突等）以前会被静默忽略，现在提示用户
        LibraryStore.setWriteErrorHandler { message in
            Task { @MainActor in NotificationCenter.default.post(name: .libraryWriteFailed, object: message) }
        }
        writeFailObserver = NotificationCenter.default.addObserver(forName: .libraryWriteFailed, object: nil, queue: .main) { [weak self] n in
            guard let message = n.object as? String else { return }
            MainActor.assumeIsolated { self?.reportWriteError(message) }
        }
        radar.app = self
        filer.app = self
        sync.app = self
        updater.app = self
        // 文献库在后台加载：访问受保护文件夹时 macOS 可能弹窗授权，不能阻塞界面
        Task {
            await reloadLibrary()
            await bootstrap()
        }
    }

    static func loadTabs() -> ReaderTabs {
        UserDefaults.standard.data(forKey: "reader.tabs").flatMap { try? JSONDecoder().decode(ReaderTabs.self, from: $0) } ?? ReaderTabs()
    }

    static func parsePaths(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == ":" || $0 == "\n" }).map { ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath }.filter { !$0.isEmpty }
    }

    // MARK: 启动

    func bootstrap() async {
        // 自定义代理 / 直连不依赖 shell 环境，先配置好，保证 Codex 进程启动时就用上
        HTTPClient.shared.configure(mode: settings.proxyMode, custom: settings.customProxy)
        await CodexService.shared.setPathOverride(settings.codexPath)
        // 登录 shell 环境在后台捕获；TeX 检测和 Codex 版本检查先用上次缓存的 PATH，不必等它
        // （Codex 进程本身会等环境捕获完成后再启动）
        async let envLoaded: Void = ShellEnvironment.shared.load()
        toolchain = TeXToolchain.detect()
        await refreshCodex()
        await envLoaded
        ShellEnvironment.shared.setExtraPath(Self.parsePaths(settings.extraPath))
        // “自动”模式要读终端里的 HTTPS_PROXY，环境捕获完成后再配置一次
        HTTPClient.shared.configure(mode: settings.proxyMode, custom: settings.customProxy)
        toolchain = TeXToolchain.detect()
        // 代理配置好之后再联网看有没有新版本
        updater.launched()
        // 后台检查中文排版环境（有 TeX 时）
        if toolchain.hasAny { await runCJKCheck(force: false) }
    }

    /// 同样的写入错误 10 秒内只提示一次
    private func reportWriteError(_ message: String) {
        if let (last, at) = lastWriteError, last == message, Date().timeIntervalSince(at) < 10 { return }
        lastWriteError = (message, Date())
        toast(message, error: true)
    }

    func runCJKCheck(force: Bool) async {
        guard !cjkChecking else { return }
        cjkChecking = true
        toolchain = TeXToolchain.detect()
        let fonts = settings.fontSet
        let tc = toolchain
        let report = await Task.detached(priority: force ? .userInitiated : .utility) {
            await CJKDoctor.runFullCheck(preferred: fonts, toolchain: tc, useCache: !force)
        }.value
        cjkReport = report
        cjkChecking = false
    }

    // MARK: 一键检查 Codex

    /// 设置里“一键检查”的结果
    struct CodexCheck {
        var report: CodexDoctor.Report
        /// 应用现在用的是哪一个（真实位置）
        var inUse: String?
        /// 这次检查自动改了什么
        var switched: String?
    }
    var codexCheck: CodexCheck?
    var codexChecking = false
    @ObservationIgnored private var applyingCodexPath = false

    /// 换用某个 codex：写进设置，重启后台进程，重新取模型列表
    func useCodex(_ path: String) async {
        applyingCodexPath = true
        settings.codexPath = path
        applyingCodexPath = false
        await CodexService.shared.setPathOverride(path)
        await refreshCodex()
        codexCheck?.inUse = await CodexService.shared.locate().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    }

    /// 把这台 Mac 上的 codex 都找出来，看版本、能不能运行、登录了没有。
    /// 现在连不上、别处有能用的，就直接换过去
    func checkCodex() async {
        guard !codexChecking else { return }
        codexChecking = true
        defer { codexChecking = false }
        await ShellEnvironment.shared.load(force: true)
        let report = await CodexDoctor.check(override: settings.codexPath)
        await refreshCodex()
        var check = CodexCheck(report: report)
        let real: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        var inUse = await CodexService.shared.locate().map(real)
        // 只是没登录的话，换一个 codex 也没用（它们共用同一份登录）
        if !codexState.isReady, !codexNeedsLogin, let best = report.best, best.realPath != inUse {
            await useCodex(best.path)
            inUse = await CodexService.shared.locate().map(real)
            if codexState.isReady { check.switched = best.path }
        }
        check.inUse = inUse
        codexCheck = check
    }

    static let codexLoginHint = "还没有登录 Codex：在“终端”里运行 codex login，登录后回到这里"
    /// 找到了 codex、也连得上，只是还没有登录
    var codexNeedsLogin = false

    /// 回到应用时看一眼：Codex 在后台更新过的话，重启它的进程、刷新模型列表。
    /// 有翻译、总结或对话在跑时先不动，下次回到应用再看
    func checkCodexUpdate() {
        // 刚才还没登录：多半是去终端登录了，回来时再看一次
        if codexNeedsLogin, codexState != .checking {
            Task { [weak self] in
                await self?.refreshCodex()
                if self?.codexState.isReady == true { self?.toast("Codex 已登录，可以用了", symbol: "checkmark.seal") }
            }
            return
        }
        guard codexState.isReady, jobs.isEmpty else { return }
        Task { [weak self] in
            guard let self, await CodexService.shared.restartIfUpdated() else { return }
            let old = self.codexVersion
            let known = Set(self.models.map(\.id))
            await self.refreshCodex()
            guard self.codexState.isReady else { return }
            let fresh = self.models.filter { !known.contains($0.id) }.map(\.displayName)
            if !fresh.isEmpty {
                self.toast("Codex 已更新，新增模型：\(fresh.prefix(3).joined(separator: "、"))", symbol: "sparkles")
            } else if self.codexVersion != old {
                self.toast("Codex 已更新，模型列表已刷新", symbol: "sparkles")
            }
        }
    }

    func refreshCodex() async {
        codexState = .checking
        // 上次是没登录：后台进程记着当时的状态，在终端登录之后要重启它才知道
        if codexNeedsLogin { await CodexService.shared.setPathOverride(settings.codexPath) }
        guard let v = await CodexService.shared.version() else {
            codexNeedsLogin = false
            codexState = .missing
            return
        }
        codexVersion = v
        do {
            models = try await CodexService.shared.listModels(refresh: true)
            codexNeedsLogin = await CodexService.shared.needsLogin()
            if codexNeedsLogin {
                // 模型列表不登录也取得到，但翻译、总结、对话都会失败
                codexState = .error(Self.codexLoginHint)
                return
            }
            codexState = .ready(v)
            pumpQueue()
            rateLimit = await CodexService.shared.rateLimit()
        } catch {
            codexState = .error(error.localizedDescription)
        }
    }

    func refreshRateLimit() async {
        if codexState.isReady { rateLimit = await CodexService.shared.rateLimit() }
    }

    private func applySettings(old: AppSettings) {
        if settings.libraryPath != old.libraryPath {
            store = LibraryStore(root: settings.libraryURL)
            resetVenueSearch()
            // 换文献库：先停掉同步，新的文献库读完再按它重新开始
            libraryLoaded = false
            sync.restart()
            chatSessions = [:]
            annotationStores = [:]
            readerSessions = [:]
            readerSessionOrder = []
            selection = []
            filer.reset()
            Task { await reloadLibrary() }
        }
        if settings.proxyMode != old.proxyMode || settings.customProxy != old.customProxy {
            HTTPClient.shared.configure(mode: settings.proxyMode, custom: settings.customProxy)
            // Codex 进程要重启才能用上新代理；有任务在进行时不打断，下次启动时生效
            if jobs.isEmpty { Task { await CodexService.shared.shutdown() } }
        }
        if settings.extraPath != old.extraPath {
            ShellEnvironment.shared.setExtraPath(Self.parsePaths(settings.extraPath))
            toolchain = TeXToolchain.detect()
        }
        if settings.codexPath != old.codexPath, !applyingCodexPath {
            Task {
                await CodexService.shared.setPathOverride(settings.codexPath)
                await refreshCodex()
            }
        }
        if settings.maxConcurrentTranslations != old.maxConcurrentTranslations { pumpQueue() }
        if Look.current != settings.look {
            Look.current = settings.look
            NotificationCenter.default.post(name: .lookChanged, object: nil)
        }
        Motion.preferred = settings.motion
        if settings.lookupVenues, !old.lookupVenues { updateVenues() }
        if settings.libraryPath == old.libraryPath, settings.syncEnabled != old.syncEnabled || settings.syncFolder != old.syncFolder { sync.restart() }
    }

    // MARK: 文献库

    /// 以前的版本会把标题里的图片路径、尺寸、网址当成文字留在中文标题里，自定义命令写的名字又会丢掉：重新从译文取一次
    private func repairTitles() {
        // 标题写在正文区的（\twocolumn[\icmltitle{…}]），译文里有，以前没有取出来
        let broken = papers.filter { p in
            guard let t = p.titleZh, !t.isEmpty else { return p.hasSource && p.translation.status == .done }
            return LatexTitle.looksBroken(t, original: p.title)
        }.map { (id: $0.id, title: $0.title, segments: files($0.id).segments) }
        guard !broken.isEmpty else { return }
        let store = self.store
        Task {
            let fixed = await Task.detached(priority: .utility) {
                broken.compactMap { b in LatexTitle.rebuild(from: b.segments, original: b.title).flatMap { LatexTitle.looksBroken($0, original: b.title) || !TopicMatcher.containsCJK($0) ? nil : (b.id, $0) } }
            }.value
            guard store === self.store else { return }
            for (id, t) in fixed { update(id) { $0.titleZh = t } }
        }
    }

    /// 以前的中文摘要里，论文自己起的名字会丢掉（“我们提出 ，一种……”）：每个文献库重新从译文取一次
    private func repairAbstracts() {
        let key = "abstracts.repaired", root = store.root.path, store = self.store
        guard !papers.isEmpty, UserDefaults.standard.string(forKey: key) != root else { return }
        let list = papers.filter { $0.hasSource && $0.translation.status == .done }.map { (id: $0.id, old: $0.abstractZh, files: files($0.id)) }
        Task {
            let fixed = await Task.detached(priority: .utility) {
                list.compactMap { p in TranslationPipeline.storedAbstract(p.files).flatMap { $0 == p.old ? nil : (p.id, $0) } }
            }.value
            guard store === self.store else { return }
            for (id, a) in fixed { update(id) { $0.abstractZh = a } }
            UserDefaults.standard.set(root, forKey: key)
        }
    }

    func reloadLibrary() async {
        libraryLoaded = false
        let store = self.store
        let result = await Task.detached(priority: .userInitiated) { () -> LibraryLoadResult in
            store.prepare()
            return store.loadLibrary()
        }.value
        guard store === self.store else { return }
        papers = result.papers
        index = result.index
        radar.load(libraryRoot: store.root)
        libraryLoaded = true
        sync.restart()
        refreezeOpenedOrder()
        let known = Set(papers.map(\.id))
        // 一篇都没有时多半是文献库暂时读不到（外置硬盘没接上），标签先留着
        if !known.isEmpty, !tabs.open.allSatisfy(known.contains) {
            tabs = ReaderTabs(open: tabs.open.filter(known.contains), preview: tabs.preview.flatMap { known.contains($0) ? $0 : nil })
        }
        offerUnfinishedDownloads()
        repairTitles()
        repairAbstracts()
        updateVenues()
        offerFiling()
        offerRetypeset()
        if !result.recovered.isEmpty {
            toast("\(result.recovered.count) 篇论文的信息文件已损坏，已从备份恢复")
        }
        if !result.unreadable.isEmpty {
            toast("\(result.unreadable.count) 篇论文的信息文件无法读取（已保留原文件）：\(result.unreadable.prefix(3).joined(separator: "、"))", error: true)
        }
        if result.indexCorrupted {
            toast("分类信息文件 library.json 已损坏，已改名保留为 library.json.corrupt-*", error: true)
        }
        if result.pendingDownload > 0 {
            toast("\(result.pendingDownload) 篇论文仍在从 iCloud 下载，稍后重新打开文献库即可看到")
        }
        // 调试：启动时自动选中某篇论文（PR_DEBUG_SELECT=<论文 ID>）
        if let sel = ProcessInfo.processInfo.environment["PR_DEBUG_SELECT"], papers.contains(where: { $0.id == sel }) {
            selection = [sel]
        }
        // 调试：启动时打开某个领域并搜索近期精选（PR_DEBUG_RADAR=<方向 ID>）
        if let tid = ProcessInfo.processInfo.environment["PR_DEBUG_RADAR"], radar.topic(tid) != nil {
            sidebar = .topic(tid)
            radar.refresh(tid)
        }
        #if DEMO
        DemoDirector.start(self)
        #elseif DEBUG
        SyncProbe.start(self)
        #endif
        // 打开了同步的空文献库不放自带的文件夹：另一台 Mac 上的分类马上就会同步过来
        if index.collections.isEmpty && papers.isEmpty && !settings.syncEnabled {
            index.collections = PaperCollection.starters
            store.saveIndex(index)
        }
    }

    func paper(_ id: String?) -> Paper? {
        guard let id else { return nil }
        // 访问 papers 以便 SwiftUI 观察到变化
        if let i = paperIndex[id], i < papers.count, papers[i].id == id { return papers[i] }
        return papers.first { $0.id == id }
    }

    private func rebuildPaperIndex() {
        var idx: [String: Int] = [:]
        idx.reserveCapacity(papers.count)
        for (i, p) in papers.enumerated() { idx[p.id] = i }
        paperIndex = idx
        if blobCache.count > papers.count * 2 { blobCache = [:] }
    }

    private func searchBlob(_ p: Paper) -> String {
        if let (cached, blob) = blobCache[p.id], cached == p { return blob }
        let blob = p.searchBlob
        blobCache[p.id] = (p, blob)
        return blob
    }

    /// 当前排序是否为“最近阅读”
    private var sortsByOpened: Bool { (sidebar ?? .all) == .recent || sort == .opened }

    private func refreezeOpenedOrder() {
        guard sortsByOpened else { frozenOpenedOrder = nil; return }
        let ordered = papers.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        var map: [String: Int] = [:]
        for (i, p) in ordered.enumerated() { map[p.id] = i }
        frozenOpenedOrder = map
    }

    var selectedPaper: Paper? {
        selection.count == 1 ? paper(selection.first) : nil
    }

    func files(_ id: String) -> PaperFiles { store.files(for: id) }

    func update(_ id: String, save: Bool = true, _ body: (inout Paper) -> Void) {
        let i: Int
        if let k = paperIndex[id], k < papers.count, papers[k].id == id { i = k }
        else if let k = papers.firstIndex(where: { $0.id == id }) { i = k }
        else { return }
        var p = papers[i]
        body(&p)
        if p != papers[i] {
            papers[i] = p
            if save { store.save(p) }
        }
    }

    var visiblePapers: [Paper] {
        var list = papers
        switch sidebar ?? .all {
        case .all: break
        case .recent: list = list.filter { $0.lastOpenedAt != nil }
        case .starred: list = list.filter(\.starred)
        case .translated: list = list.filter { $0.translation.status == .done }
        case .status(let s): list = list.filter { $0.status == s }
        case .unfiled:
            let known = Set(index.collections.map(\.id))
            list = list.filter { known.isDisjoint(with: $0.collections) }
        case .collection(let c):
            // 包含子文件夹里的论文
            let scope = index.folderScope(c)
            list = list.filter { !scope.isDisjoint(with: $0.collections) }
        case .tag(let t): list = list.filter { $0.tags.contains(t) }
        case .smart(let id):
            if let sc = index.smartCollections.first(where: { $0.id == id }) {
                list = list.filter { sc.matches($0, blob: searchBlob($0)) }
            }
        case .topic(let id):
            if let t = radar.topic(id) {
                let ids = Set(radar.libraryPapers(t).map(\.id))
                list = list.filter { ids.contains($0.id) }
            }
        }
        if !filter.isEmpty { list = list.filter { filter.matches($0) } }
        let terms = PaperSearch.terms(searchText)
        if !terms.isEmpty {
            list = list.filter { p in
                let blob = searchBlob(p)
                return terms.allSatisfy { blob.contains($0) }
            }
        }
        switch sortsByOpened ? .opened : sort {
        case .added: list.sort { $0.addedAt > $1.addedAt }
        case .published: list.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        case .title: list.sort { $0.displayTitle.localizedCompare($1.displayTitle) == .orderedAscending }
        case .citations: list.sort { ($0.publication?.citations ?? -1, $0.published ?? .distantPast) > ($1.publication?.citations ?? -1, $1.published ?? .distantPast) }
        case .opened:
            if let frozen = frozenOpenedOrder {
                // 新加入的（不在冻结顺序里）排最前，其余保持进入列表时的顺序
                list.sort { (frozen[$0.id] ?? -1, $0.id) < (frozen[$1.id] ?? -1, $1.id) }
            } else {
                list.sort { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            }
        }
        return list
    }

    var allTags: [String] {
        Array(Set(papers.flatMap(\.tags))).sorted()
    }

    /// 一次遍历算出侧边栏所有数量
    func sidebarCounts() -> SidebarCounts {
        var c = SidebarCounts()
        c.all = papers.count
        let ancestors = Dictionary(index.collections.map { ($0.id, index.folderAncestors($0.id)) }, uniquingKeysWith: { a, _ in a })
        for p in papers {
            if p.lastOpenedAt != nil { c.recent += 1 }
            if p.starred { c.starred += 1 }
            if p.translation.status == .done { c.translated += 1 }
            c.status[p.status, default: 0] += 1
            // 子文件夹里的论文也算进上级，每篇只算一次
            let inFolders = Set(p.collections.flatMap { ancestors[$0] ?? [] })
            if inFolders.isEmpty { c.unfiled += 1 }
            for f in inFolders { c.collection[f, default: 0] += 1 }
            for t in p.tags { c.tag[t, default: 0] += 1 }
        }
        for sc in index.smartCollections {
            c.smart[sc.id] = papers.reduce(0) { $0 + (sc.matches($1, blob: searchBlob($1)) ? 1 : 0) }
        }
        return c
    }

    /// 文献库中出现过的年份（筛选用）
    /// 文献库里出现过的会议和期刊，篇数多的在前
    var availableVenues: [(short: String, count: Int)] {
        Dictionary(grouping: papers.compactMap { $0.venue?.short }, by: { $0 }).map { ($0.key, $0.value.count) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
    }

    var availableYears: [Int] { Array(Set(papers.compactMap(\.year))).sorted(by: >) }

    // MARK: 智能分类

    func addSmartCollection(name: String, query: String, filter: PaperFilter) {
        let sc = SmartCollection(name: name, query: query, filter: filter)
        index.smartCollections.append(sc)
        store.saveIndex(index)
        sidebar = .smart(sc.id)
        searchText = ""
        self.filter = PaperFilter()
    }

    func updateSmartCollection(_ sc: SmartCollection) {
        guard let i = index.smartCollections.firstIndex(where: { $0.id == sc.id }) else { return }
        index.smartCollections[i] = sc
        store.saveIndex(index)
    }

    func deleteSmartCollection(_ id: String) {
        index.smartCollections.removeAll { $0.id == id }
        store.saveIndex(index)
        if sidebar == .smart(id) { sidebar = .all }
    }

    func count(for item: SidebarItem) -> Int { sidebarCounts()[item] }

    /// 选中一篇论文时调用：记录打开时间（“最近阅读”列表顺序保持冻结，不会跳动）
    func markOpened(_ id: String) {
        guard let p = paper(id) else { return }
        if p.status == .unread { pendingReadingPromotion.insert(id) }
        update(id) { $0.lastOpenedAt = Date() }
    }

    /// 离开一篇论文时调用：把“待读”改为“在读”。原文还没下载好就谈不上读过，保持“待读”
    func commitOpened(_ id: String) {
        guard pendingReadingPromotion.remove(id) != nil, hasOriginal(id) else { return }
        update(id) { p in if p.status == .unread { p.status = .reading } }
    }

    /// 退出前提交所有待改的阅读状态
    func commitAllOpened() {
        for id in pendingReadingPromotion { commitOpened(id) }
    }

    // MARK: 文件夹与标签

    /// 新建文件夹，并把 papers 移进去。gather：再让 Codex 从库里找出属于它的论文
    func addFolder(_ c: PaperCollection, papers ids: Set<String> = [], gather: Bool = false) {
        var c = c
        c.order = (index.folderChildren(of: c.parentId).map(\.order).max() ?? -1) + 1
        index.collections.append(c)
        store.saveIndex(index)
        if !ids.isEmpty { movePapers(ids, to: c.id) }
        if gather { filer.gather(c.id) }
    }

    /// 保存编辑；上级变了就移过去（不能移进自己的下级）
    func updateCollection(_ c: PaperCollection) {
        guard let i = index.collections.firstIndex(where: { $0.id == c.id }) else { return }
        let oldParent = index.folderParent(c.id)
        var new = c
        new.parentId = oldParent
        index.collections[i] = new
        if c.parentId != oldParent { index.moveFolder(c.id, into: c.parentId) }
        store.saveIndex(index)
        radar.syncFolders()
    }

    func moveFolder(_ id: String, into parent: String?, before: String? = nil) {
        index.moveFolder(id, into: parent, before: before)
        store.saveIndex(index)
    }

    /// 删除文件夹：论文不会删除，和子文件夹一起移到上一级（可撤销）
    func deleteCollection(_ id: String) {
        guard let c = index.collections.first(where: { $0.id == id }) else { return }
        let oldFolders = index.collections
        let members = papers.filter { $0.collections.contains(id) }
        let before = members.map { ($0.id, $0.collections) }
        let parent = index.removeFolder(id)
        store.saveIndex(index)
        for p in members {
            update(p.id) { q in
                q.collections.removeAll { $0 == id }
                if let parent, !q.collections.contains(parent) { q.collections.append(parent) }
            }
        }
        if sidebar == .collection(id) { sidebar = parent.map { .collection($0) } ?? .all }
        toast("已删除文件夹「\(c.name)」" + (members.isEmpty ? "" : "，\(members.count) 篇论文移到" + (parent == nil ? "未归类" : "上一级")), actionLabel: "撤销") { [weak self] in
            guard let self else { return }
            index.collections = oldFolders
            store.saveIndex(index)
            for (pid, cols) in before { update(pid) { $0.collections = cols } }
        }
    }

    /// 移到文件夹（nil = 未归类），离开原来的文件夹；可撤销
    func movePapers(_ ids: Set<String>, to folder: String?) {
        let target = folder.map { [$0] } ?? []
        let before = ids.compactMap { id in paper(id).map { (id, $0.collections) } }.filter { $0.1 != target }
        guard !before.isEmpty else { return }
        for (id, _) in before { update(id) { $0.collections = target } }
        let name = folder.flatMap { f in index.collections.first { $0.id == f }?.name } ?? "未归类"
        toast(before.count == 1 ? "已移到「\(name)」" : "\(before.count) 篇已移到「\(name)」", actionLabel: "撤销") { [weak self] in
            for (id, cols) in before { self?.update(id) { $0.collections = cols } }
        }
    }

    /// 没有放进任何文件夹的论文
    var unfiledIds: [String] {
        let known = Set(index.collections.map(\.id))
        return papers.filter { known.isDisjoint(with: $0.collections) }.sorted { $0.addedAt > $1.addedAt }.map(\.id)
    }

    /// 拖放到文件夹：移动；按住 ⌥ 时同时放入，不离开原来的文件夹
    func dropPapers(_ items: [String], on folder: String?) -> Bool {
        let ids = Set(items.filter { paper($0) != nil })
        guard !ids.isEmpty else { return false }
        if let folder, NSEvent.modifierFlags.contains(.option) {
            for id in ids { update(id) { if !$0.collections.contains(folder) { $0.collections.append(folder) } } }
            toast("已同时放入「\(index.collections.first { $0.id == folder }?.name ?? "")」")
        } else {
            movePapers(ids, to: folder)
        }
        return true
    }

    func toggleCollection(_ cid: String, for ids: Set<String>) {
        let allIn = ids.allSatisfy { paper($0)?.collections.contains(cid) == true }
        for id in ids {
            update(id) { p in
                if allIn { p.collections.removeAll { $0 == cid } } else if !p.collections.contains(cid) { p.collections.append(cid) }
            }
        }
    }

    func addTag(_ tag: String, to ids: Set<String>) {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        for id in ids { update(id) { p in if !p.tags.contains(t) { p.tags.append(t) } } }
    }

    func removeTag(_ tag: String, from id: String) {
        update(id) { $0.tags.removeAll { $0 == tag } }
    }

    func renameTag(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != old else { return }
        for p in papers where p.tags.contains(old) {
            update(p.id) { q in q.tags = q.tags.map { $0 == old ? n : $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        }
        if sidebar == .tag(old) { sidebar = .tag(n) }
    }

    /// 请求删除（弹出确认）
    func requestDelete(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        pendingDelete = ids
    }

    func deletePapers(_ ids: Set<String>) {
        let (trashed, removed) = removePapers(ids)
        guard !removed.isEmpty else { return }
        // 记下是用户删的：同步时别的 Mac 上也删。只是文件夹不见了（没接硬盘、手动移走）不会走到这里
        sync.recordDeleted(Array(removed))
        let msg = removed.count == 1 ? "已移到废纸篓" : "已将 \(removed.count) 篇论文移到废纸篓"
        toast(msg, actionLabel: trashed.isEmpty ? nil : "撤销") { [weak self] in
            self?.restorePapers(trashed)
        }
    }

    /// 把论文移到废纸篓，并收拾好界面上和它有关的东西。没能移走的留在文献库里。
    /// - Returns: 废纸篓里的位置（撤销用），和确实移走了的论文
    func removePapers(_ ids: Set<String>) -> (trashed: [(String, URL)], removed: Set<String>) {
        var trashed: [(String, URL)] = []
        var removed: Set<String> = []
        for id in ids {
            cancelJobs(id)
            do {
                if let u = try store.trash(id) { trashed.append((id, u)) }
                removed.insert(id)
            } catch {
                toast("删除失败：\(error.localizedDescription)", error: true)
                continue
            }
            chatSessions[id] = nil
            annotationStores = annotationStores.filter { !$0.key.hasPrefix(id + "/") }
            readerSessions[id] = nil
            readerSessionOrder.removeAll { $0 == id }
            _ = tabs.close(id)
        }
        papers.removeAll { removed.contains($0.id) }
        translationQueue.removeAll { removed.contains($0.paperId) }
        failures.removeAll { removed.contains($0.paperId) }
        selection.subtract(removed)
        return (trashed, removed)
    }

    func restorePapers(_ items: [(String, URL)]) {
        var restored: [String] = []
        for (id, url) in items {
            do {
                if let p = try store.restore(id, from: url) {
                    if !papers.contains(where: { $0.id == id }) { papers.append(p) }
                    restored.append(id)
                }
            } catch {
                toast("恢复失败：\(error.localizedDescription)", error: true)
            }
        }
        if !restored.isEmpty {
            selection = Set(restored)
            toast("已恢复")
        }
    }

    // MARK: 提示

    func toast(_ message: String, error: Bool = false, symbol: String? = nil, detail: String? = nil, actionLabel: String? = nil, second: (label: String, run: () -> Void)? = nil,
               action: (() -> Void)? = nil) {
        let seconds: TimeInterval = actionLabel != nil ? 9 : (error ? 10 : detail != nil ? 8 : 3)
        let t = Toast(message: message, isError: error, symbol: symbol, detail: detail, actionLabel: actionLabel, action: action, second: second,
                      deadline: Date().addingTimeInterval(seconds))
        withAnimation(.snappy) {
            toasts.append(t)
            // 最多同时显示 5 条，先挤掉最早的普通提示
            while toasts.count > 5 {
                if let i = toasts.firstIndex(where: { !$0.isError && $0.action == nil }) { toasts.remove(at: i) } else { toasts.removeFirst() }
            }
        }
        startToastTicker()
    }

    func dismissToast(_ id: UUID) {
        withAnimation(.snappy) { toasts.removeAll { $0.id == id } }
    }

    /// 打开“详情”时固定这条提示，关闭详情后再多留一会儿
    func setToastPinned(_ id: UUID, _ pinned: Bool) {
        guard let i = toasts.firstIndex(where: { $0.id == id }) else { return }
        toasts[i].pinned = pinned
        if !pinned { toasts[i].deadline = max(toasts[i].deadline, Date().addingTimeInterval(2.5)) }
    }

    /// 鼠标停在提示上时暂停消失；移开后再多留一会儿
    func setToastHovered(_ hovered: Bool) {
        toastHovered = hovered
        guard !hovered else { return }
        let minimum = Date().addingTimeInterval(2.5)
        for i in toasts.indices where toasts[i].deadline < minimum { toasts[i].deadline = minimum }
    }

    private func startToastTicker() {
        guard toastTicker == nil else { return }
        toastTicker = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self else { return }
                if self.toasts.isEmpty {
                    // 提示全部消失时复位悬停状态（窗口关闭时可能收不到“鼠标离开”）
                    self.toastHovered = false
                    self.toastTicker = nil
                    return
                }
                guard !self.toastHovered else { continue }
                let now = Date()
                if self.toasts.contains(where: { !$0.pinned && $0.deadline <= now }) {
                    withAnimation(.snappy) { self.toasts.removeAll { !$0.pinned && $0.deadline <= now } }
                }
            }
        }
    }

    // MARK: 剪贴板检测

    func checkClipboard() {
        guard settings.watchClipboard, let s = NSPasteboard.general.string(forType: .string) else { return }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ArxivID.looksLikeArxiv(trimmed), let id = ArxivID.parse(trimmed) else { return }
        guard !dismissedClipboard.contains(id.base), paper(LibraryStore.paperId(forArxiv: id)) == nil else { return }
        withAnimation(.snappy) { clipboardSuggestion = trimmed }
    }

    func dismissClipboard() {
        if let s = clipboardSuggestion, let id = ArxivID.parse(s) { dismissedClipboard.insert(id.base) }
        withAnimation(.snappy) { clipboardSuggestion = nil }
    }

    // MARK: 任务

    func job(_ id: String, _ kind: JobKind) -> JobState? { jobs["\(id)/\(kind.rawValue)"] }
    /// 读 jobs（被观察），而不是 tasks（不被观察），这样视图能在任务开始/结束时刷新
    func isRunning(_ id: String, _ kind: JobKind) -> Bool { jobs["\(id)/\(kind.rawValue)"] != nil }
    var activeJobs: [JobState] { jobs.values.sorted { $0.startedAt < $1.startedAt } }

    /// - Parameters:
    ///   - label: 任务名称（失败记录、提示里显示），默认用任务类型的名称
    ///   - retry: 失败后“重试”执行的操作，默认按任务类型重新执行
    func runJob(_ id: String, _ kind: JobKind, label: String? = nil, retry: (() -> Void)? = nil,
                _ body: @escaping @MainActor (JobReporter) async throws -> Void) {
        let key = "\(id)/\(kind.rawValue)"
        let label = label ?? kind.label
        guard tasks[key] == nil else { return }
        let state = JobState(paperId: id, kind: kind, stage: "准备中…", progress: -1)
        jobs[key] = state
        // 只修改这个 JobState 对象，不写回 jobs 字典，避免触发整个列表刷新
        let coalescer = JobUpdateCoalescer { [weak state] stage, progress, detail in
            guard let state else { return }
            if state.stage != stage { state.stage = stage }
            if state.progress != progress { state.progress = progress }
            if state.detail != detail { state.detail = detail }
        }
        let reporter = JobReporter { stage, progress, detail in
            coalescer.push(stage, progress, detail)
        }
        tasks[key] = Task { [weak self] in
            do {
                try await body(reporter)
                self?.failures.removeAll { $0.paperId == id && $0.label == label }
            } catch is CancellationError {
            } catch CodexError.cancelled {
            } catch {
                self?.recordFailure(id, kind, label: label, retry: retry, error)
            }
            self?.jobs[key] = nil
            self?.tasks[key] = nil
            if kind == .translate {
                // 不管任务怎样结束，都清掉“暂停时放回队列”的标记，免得以后手动取消时被误当成暂停
                self?.requeueOnCancel.remove(id)
                self?.pumpQueue()
            }
        }
    }

    private func recordFailure(_ id: String, _ kind: JobKind, label: String, retry: (() -> Void)?, _ error: Error) {
        let message = error.localizedDescription
        let action = retry ?? defaultRetry(id, kind)
        failures.removeAll { $0.paperId == id && $0.label == label }
        failures.insert(JobFailure(paperId: id, kind: kind, label: label, message: message, retry: action), at: 0)
        if failures.count > 30 { failures.removeLast(failures.count - 30) }
        let title = paper(id)?.displayTitle ?? id
        let failureId = failures[0].id
        toast("\(label)失败：\(message.prefix(120))", error: true,
              detail: "论文：\(title)\n任务：\(label)\n\n\(message)",
              actionLabel: action != nil ? "重试" : nil) { [weak self] in
            guard let self, let f = self.failures.first(where: { $0.id == failureId }) else { action?(); return }
            self.retry(f)
        }
    }

    private func defaultRetry(_ id: String, _ kind: JobKind) -> (() -> Void)? {
        switch kind {
        case .download: return paper(id)?.arxiv != nil ? { [weak self] in self?.download(id) } : nil
        case .translate: return { [weak self] in self?.translate(id) }
        case .summary: return { [weak self] in self?.summarize(id) }
        case .brief: return { [weak self] in self?.summarizeBrief(id) }
        }
    }

    /// 重新执行失败的任务
    func retry(_ f: JobFailure) {
        failures.removeAll { $0.id == f.id }
        f.retry?()
    }

    func clearFailures() { failures = [] }

    // MARK: 翻译队列

    /// 正在进行的翻译类任务数
    var runningTranslations: Int { jobs.values.filter { $0.kind == .translate }.count }

    /// 在队列中的位置（从 1 开始）
    func queuePosition(_ pid: String) -> Int? {
        translationQueue.firstIndex { $0.paperId == pid }.map { $0 + 1 }
    }

    func dequeue(_ pid: String) {
        translationQueue.removeAll { $0.paperId == pid }
    }

    func moveToFront(_ pid: String) {
        guard let i = translationQueue.firstIndex(where: { $0.paperId == pid }), i > 0 else { return }
        let q = translationQueue.remove(at: i)
        translationQueue.insert(q, at: 0)
    }

    /// 不受同时翻译篇数限制，马上开始
    func startQueuedNow(_ pid: String) {
        guard let i = translationQueue.firstIndex(where: { $0.paperId == pid }) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        let q = translationQueue.remove(at: i)
        startTranslation(q.paperId, fresh: q.fresh)
    }

    /// 暂停队列：不再开始新的翻译；interrupt 为 true 时中断正在翻译的论文并放回队首（已译段落会保留）
    func pauseQueue(interrupt: Bool) {
        queuePaused = true
        guard interrupt else { return }
        for j in jobs.values where j.kind == .translate && paper(j.paperId)?.translation.status == .running {
            requeueOnCancel.insert(j.paperId)
            cancelJob(j.paperId, .translate)
        }
    }

    func resumeQueue() {
        queuePaused = false
        pumpQueue()
    }

    func pumpQueue() {
        // Codex 暂时不可用（例如正在重新检测）时先不出队，等它就绪后再继续，免得整个队列被清空
        guard !queuePaused, codexState.isReady else { return }
        while runningTranslations < max(1, settings.maxConcurrentTranslations), !translationQueue.isEmpty {
            let q = translationQueue.removeFirst()
            guard paper(q.paperId) != nil, !isRunning(q.paperId, .translate) else { continue }
            startTranslation(q.paperId, fresh: q.fresh)
        }
    }

    func cancelJob(_ id: String, _ kind: JobKind) {
        let key = "\(id)/\(kind.rawValue)"
        tasks[key]?.cancel()
    }

    func cancelJobs(_ id: String) {
        for k in JobKind.allCases { cancelJob(id, k) }
    }

    // MARK: 添加论文

    /// - reveal: 是否切到“全部论文”并选中（领域追踪里加入时不跳走）
    @discardableResult
    func addArxiv(_ input: String, collection: String? = nil, reveal: Bool = true) -> String? {
        guard let aid = ArxivID.parse(input) else {
            toast("无法识别的 arXiv 链接或编号", error: true)
            return nil
        }
        let pid = LibraryStore.paperId(forArxiv: aid)
        if paper(pid) != nil {
            if reveal { selection = [pid] }
            if needsDownload(pid) {
                // 上次没下载完（退出、断网、取消）：接着下
                toast("这篇论文已经在文献库中，原文没有下载完，正在继续下载")
                download(pid)
            } else if reveal {
                toast("这篇论文已经在文献库中")
            }
            return pid
        }
        if clipboardSuggestion.flatMap(ArxivID.parse)?.base == aid.base { clipboardSuggestion = nil }
        var p = Paper(id: pid, origin: .arxiv, title: "正在获取 arXiv:\(aid.versioned)…")
        p.arxivId = aid.base
        p.arxivVersion = aid.version
        if let collection { p.collections = [collection] }
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        if reveal {
            selection = [pid]
            if sidebar != .all, sidebar != nil {
                if case .collection(let c) = sidebar, c == collection {} else { sidebar = .all }
            }
        }
        download(pid)
        return pid
    }

    /// arXiv 论文，但原文 PDF 不在本地、也没有正在下载
    func needsDownload(_ pid: String) -> Bool {
        guard let p = paper(pid), p.arxiv != nil, !isRunning(pid, .download) else { return false }
        return !hasOriginal(pid)
    }

    func hasOriginal(_ pid: String) -> Bool { FileManager.default.fileExists(atPath: files(pid).originalPDF.path) }

    /// 启动时：有论文上次没下载完就提示一下，由用户决定要不要继续（继续后会按设置自动翻译、总结）
    private func offerUnfinishedDownloads() {
        let ids = papers.filter { $0.origin == .arxiv }.map(\.id)
        let store = self.store
        Task {
            // 从别的 Mac 同步来的论文本来就没有原文（打开时再下载），不算“没下载完”
            await sync.whenLoaded()
            let synced = sync.remoteOrigin
            let ids = ids.filter { !synced.contains($0) }
            let missing = await Task.detached(priority: .utility) {
                // iCloud 里还没下载到本地的文件不算
                ids.filter { id in
                    let u = store.files(for: id).originalPDF
                    let placeholder = u.deletingLastPathComponent().appendingPathComponent("." + u.lastPathComponent + ".icloud")
                    return !FileManager.default.fileExists(atPath: u.path) && !FileManager.default.fileExists(atPath: placeholder.path)
                }
            }.value.filter { needsDownload($0) }
            guard store === self.store, !missing.isEmpty else { return }
            toast("\(missing.count) 篇论文上次没有下载完", symbol: "arrow.down.circle.fill", actionLabel: "继续下载") { [weak self] in
                for id in missing { self?.download(id) }
            }
        }
    }

    func download(_ pid: String) {
        guard let p = paper(pid), let aid = p.arxiv else { return }
        // 别的 Mac 同步来的论文：条目信息、译文、总结都已经有了，只取原文和源码
        if sync.remoteOrigin.contains(pid), !p.title.isEmpty, p.arxivVersion != nil {
            downloadOriginalOnly(pid, aid)
            return
        }
        let files = files(pid)
        runJob(pid, .download) { [weak self] rep in
            guard let self else { return }
            rep.report("获取论文信息并下载", 0.02, nil)
            // 元数据、PDF、LaTeX 源码三者互不依赖，同时进行（以前是一个接一个）
            let mixer = DownloadProgressMixer { f in rep.report("下载 PDF 与 LaTeX 源码", f, nil) }
            async let metaTask = ArxivClient.fetchMetadata(aid)
            async let pdfTask: Void = ArxivClient.downloadPDF(aid, to: files.originalPDF) { f in mixer.update(pdf: f) }
            async let sourceTask = ArxivClient.downloadSource(aid, into: files.sourceDir, workDir: files.dir) { f in mixer.update(source: f) }
            let meta = try await metaTask
            self.update(pid) { p in
                p.title = meta.title
                p.authors = meta.authors
                p.abstract = meta.abstract
                p.categories = meta.categories
                p.primaryCategory = meta.primaryCategory
                p.published = meta.published
                p.updated = meta.updated
                p.comment = meta.comment
                p.journalRef = meta.journalRef
                p.doi = meta.doi
                p.arxivVersion = meta.id.version
            }
            self.filer.enqueue(pid)
            try await pdfTask
            // PDF 一到就通知阅读区，不必等源码下载完
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            let kind = try await sourceTask
            self.update(pid) { $0.sourceKind = kind }
            rep.report("获取引用信息", 0.97, nil)
            if let bib = try? await ArxivClient.fetchBibTeX(meta.id) {
                try? TextFile.write(bib, to: files.bibtex)
            }
            self.findVenue(pid)
            // 预先准备全文（供 AI 使用）
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            let wanted = self.translateAfterImport.remove(pid) != nil
            let skip = self.skipAutoTranslate.remove(pid) != nil
            if (self.settings.autoTranslate && !skip) || wanted { self.translate(pid) }
            if self.settings.autoSummarize && self.codexState.isReady {
                switch self.settings.autoSummaryKind {
                case "detailed": self.summarize(pid)
                case "both": self.summarizeBrief(pid); self.summarize(pid)
                default: self.summarizeBrief(pid)
                }
            }
        }
    }

    /// 打开一篇从另一台 Mac 同步来、原文还不在本机的 arXiv 论文时：自动下载原文
    func downloadSyncedOriginal(_ pid: String) {
        guard sync.remoteOrigin.contains(pid), needsDownload(pid), autoDownloaded.insert(pid).inserted else { return }
        download(pid)
    }

    /// 只下载原文 PDF 和 LaTeX 源码（和另一台 Mac 上同一个版本），不改条目信息，也不自动翻译、总结
    private func downloadOriginalOnly(_ pid: String, _ aid: ArxivID) {
        let files = files(pid)
        runJob(pid, .download, label: "下载原文") { [weak self] rep in
            guard let self else { return }
            rep.report("下载原文", 0.02, nil)
            let mixer = DownloadProgressMixer { f in rep.report("下载 PDF 与 LaTeX 源码", f, nil) }
            async let pdfTask: Void = ArxivClient.downloadPDF(aid, to: files.originalPDF) { f in mixer.update(pdf: f) }
            async let sourceTask = ArxivClient.downloadSource(aid, into: files.sourceDir, workDir: files.dir) { f in mixer.update(source: f) }
            try await pdfTask
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            // 源码只是重新编译中文 PDF 时才用得上，取不到不算失败
            if let kind = try? await sourceTask { self.update(pid) { $0.sourceKind = kind } }
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
        }
    }

    // MARK: 导入本地文件

    /// 拖入或选择的本地文件：PDF、LaTeX 文件夹、.zip / .tar.gz、单个 .tex
    func importFiles(_ urls: [URL]) {
        for url in urls {
            // 文件名中含 arXiv 编号的 PDF：直接从 arXiv 获取（可得到源码与中文 PDF）
            if url.pathExtension.lowercased() == "pdf", let aid = ArxivID.parse(url.deletingPathExtension().lastPathComponent),
               ArxivID.looksLikeArxiv(aid.versioned) {
                addArxiv(aid.versioned)
                continue
            }
            Task { await importLocal(url) }
        }
    }

    private func importLocal(_ url: URL) async {
        let work = AppPaths.supportDirectory.appendingPathComponent("import-tmp", isDirectory: true)
        try? FileManager.default.ensureDirectory(work)
        do {
            let item = try await LocalImporter.analyze(url, workDir: work)
            switch item {
            case .pdf(let pdf):
                importPDF(pdf)
            case .latex(let root, let pdf, let single):
                await importLatex(root: root, pdf: pdf, singleTex: single, displayName: url.deletingPathExtension().lastPathComponent)
            case .unsupported(_, let why):
                toast(why, error: true)
            }
        } catch {
            toast("导入失败：\(error.localizedDescription)", error: true)
        }
        try? FileManager.default.removeItem(at: work)
    }

    private func newLocalId() -> String { "local-" + UUID().uuidString.prefix(8).lowercased() }

    /// 导入 LaTeX 工程（未发表论文可完整翻译成中文 PDF）
    private func importLatex(root: URL, pdf: URL?, singleTex: URL?, displayName: String) async {
        let pid = newLocalId()
        let files = files(pid)
        let copied: Result<(LatexProject, LocalImporter.Metadata), Error> = await Task.detached {
            do {
                try FileManager.default.ensureDirectory(files.dir)
                try LocalImporter.copyProject(from: root, singleTex: singleTex, to: files.sourceDir)
                let project = try LatexProject.detect(root: files.sourceDir)
                if let pdf { try? FileManager.default.copyItem(at: pdf, to: files.originalPDF) }
                return .success((project, LocalImporter.metadata(project: project)))
            } catch {
                try? FileManager.default.removeItem(at: files.dir)
                return .failure(error)
            }
        }.value
        guard case .success(let (_, meta)) = copied else {
            if case .failure(let e) = copied { toast("导入失败：\(e.localizedDescription)", error: true) }
            return
        }
        var p = Paper(id: pid, origin: .local, title: meta.title.isEmpty ? displayName : meta.title)
        p.authors = meta.authors
        p.abstract = meta.abstract
        p.sourceKind = .tarball
        p.tags = ["本地"]
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        selection = [pid]
        toast("已导入 LaTeX 工程：\(p.displayTitle)")
        runJob(pid, .download) { [weak self] rep in
            guard let self else { return }
            if !FileManager.default.fileExists(atPath: files.originalPDF.path) {
                rep.report("编译原文 PDF", -1, nil)
                let project = try LatexProject.detect(root: files.sourceDir)
                let (url, msg) = await LocalImporter.compileOriginal(files: files, project: project) { s in rep.report(s, -1, nil) }
                if url == nil { self.toast(msg + "。仍然可以翻译，生成中文 PDF 与双语对照。", error: true) }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            }
            // 源码中的标题/作者/摘要不完整时，让 Codex 从编译出的 PDF 再识别一次
            if meta.needsReview && self.codexState.isReady && FileManager.default.fileExists(atPath: files.originalPDF.path) {
                rep.report("AI 识别论文信息", -1, nil)
                try? await self.refineMetadata(pid)
            }
            rep.report("准备全文", -1, nil)
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            self.autoProcess(pid)
        }
    }

    /// 导入本地 PDF（无源码：翻译为逐段双语；可用 AI 识别论文信息）
    func importPDF(_ url: URL) {
        let pid = newLocalId()
        let files = files(pid)
        do {
            try FileManager.default.ensureDirectory(files.dir)
            try FileManager.default.copyItem(at: url, to: files.originalPDF)
        } catch {
            toast("导入失败：\(error.localizedDescription)", error: true)
            return
        }
        let doc = PDFDocument(url: files.originalPDF)
        let attrs = doc?.documentAttributes ?? [:]
        var title = (attrs[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        if title.count < 4 || title.lowercased().hasSuffix(".pdf") || title.lowercased().hasPrefix("microsoft word") { title = url.deletingPathExtension().lastPathComponent }
        var p = Paper(id: pid, origin: .local, title: title)
        if let author = attrs[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty {
            p.authors = author.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let first = doc?.page(at: 0)?.string, let r = first.range(of: "Abstract", options: .caseInsensitive) {
            p.abstract = String(first[r.upperBound...].prefix(1500)).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        p.sourceKind = .pdfOnly
        p.tags = ["本地"]
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        selection = [pid]
        toast("已导入 PDF：\(title)")
        runJob(pid, .download) { [weak self] rep in
            guard let self else { return }
            if self.codexState.isReady {
                rep.report("AI 识别论文信息", -1, nil)
                try? await self.refineMetadata(pid)
            }
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            self.autoProcess(pid)
        }
    }

    func addSupplement(_ url: URL, to paperId: String) {
        guard paper(paperId) != nil else { return }
        let targetStore = store
        Task {
            do {
                let pages = try await Task.detached(priority: .userInitiated) {
                    try targetStore.addSupplement(url, to: paperId)
                }.value
                guard store === targetStore, let p = paper(paperId) else { return }
                supplementsChanged(paperId)
                let message = "已附加 \(pages) 页补充材料"
                // 正文已经翻译过：补充材料也翻，或者问一声。还没翻译的，翻译正文时会一起翻
                if p.translation.status == .done, codexState.isReady {
                    if settings.autoTranslate { toast(message + "，正在翻译"); translateSupplements(paperId) } else {
                        toast(message, symbol: "paperclip", actionLabel: "翻译") { [weak self] in self?.translateSupplements(paperId) }
                    }
                } else { toast(message) }
            } catch {
                toast("附加补充材料失败：\(error.localizedDescription)", error: true)
            }
        }
    }

    func supplementsChanged(_ pid: String) {
        NotificationCenter.default.post(name: .paperSupplementsChanged, object: pid)
        chatSessions[pid]?.forgetText()
        sync.noteChange()
    }

    /// 删除一份补充材料（移到废纸篓，可以撤销）
    func removeSupplement(_ s: PaperFiles.Supplement, from pid: String) {
        guard !isRunning(pid, .translate) else { toast("正在翻译，等翻译结束再删除", error: true); return }
        do {
            let undo = try store.removeSupplement(s.id, from: pid)
            supplementsChanged(pid)
            toast("已删除「\(s.title)」", symbol: "trash", actionLabel: "撤销") { [weak self] in
                undo()
                self?.supplementsChanged(pid)
            }
        } catch { toast("删除失败：\(error.localizedDescription)", error: true) }
    }

    /// 翻译补充材料（正文译文不动）。译文已经从别的 Mac 同步来的，只在本机排版，不用 Codex
    func translateSupplements(_ pid: String, fresh: Bool = false, quiet: Bool = false) {
        guard let p = paper(pid), !isRunning(pid, .translate) else { return }
        let files = files(pid), ctx = paperContext(p), cfg = pipelineConfig(fresh: fresh)
        let list = SupplementTranslator.pending(files, fresh: fresh)
        guard !list.isEmpty else { return }
        guard codexState.isReady || list.allSatisfy({ FileManager.default.fileExists(atPath: $0.segments.path) }) else {
            if !quiet { toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true) }
            return
        }
        runJob(pid, .translate, label: "翻译补充材料", retry: { [weak self] in self?.translateSupplements(pid, fresh: fresh) }) { [weak self] rep in
            guard let self else { return }
            let n = try await SupplementTranslator.run(files: files, ctx: ctx, config: cfg, fresh: fresh, makeTranslator: Self.textTranslator(ctx, cfg)) { rep.push($0) }
            self.supplementsChanged(pid)
            guard !quiet else { return }
            if n == 0 { self.toast("补充材料里没有认出可以翻译的英文段落") } else { self.toast("补充材料翻译完成") }
        }
    }

    /// 别的 Mac 上译好的补充材料：文字同步来了，中文 PDF 在本机排一份
    func typesetSyncedSupplements(_ pid: String) {
        let waiting = files(pid).supplements.filter { !$0.isTranslated && FileManager.default.fileExists(atPath: $0.segments.path) }
        if !waiting.isEmpty, waiting.count == SupplementTranslator.pending(files(pid)).count { translateSupplements(pid, quiet: true) }
    }

    nonisolated static func textTranslator(_ ctx: PaperContext, _ cfg: PipelineConfig) -> @Sendable (Prompts.TextKind, [GlossaryEntry]) -> UnitTranslator {
        let model = cfg.model, effort = cfg.effort
        return { kind, glossary in CodexUnitTranslator(baseInstructions: Prompts.textTranslationBase(ctx, glossary: glossary, kind: kind), model: model, effort: effort) }
    }

    /// 用 Codex 从 PDF 前两页识别标题、作者、摘要、年份
    func refineMetadata(_ pid: String) async throws {
        let pdf = files(pid).originalPDF
        let head = await Task.detached { LocalImporter.pdfHead(pdf) }.value
        guard head.count > 120 else { return }
        var opts = CodexThreadOptions(model: settings.translateModel.isEmpty ? nil : settings.translateModel, baseInstructions: Prompts.metaBase, lean: true)
        opts.reasoningSummary = "none"
        let r = try await CodexService.shared.complete(Prompts.metaRequest(head), options: opts, effort: "low", outputSchema: Prompts.metaSchema, timeout: 300)
        var t = r.text
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") { t = String(t[a...b]) }
        guard let data = t.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        update(pid) { p in
            if let title = obj["title"] as? String, title.count > 3 { p.title = title }
            if let authors = obj["authors"] as? [String], !authors.isEmpty { p.authors = authors }
            if let abs = obj["abstract"] as? String, abs.count > 40 { p.abstract = abs }
            if let y = obj["year"] as? String, let year = Int(y), (1900...2100).contains(year) {
                p.published = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 1, day: 1))
            }
        }
    }

    /// 导入完成后按设置自动翻译 / 总结
    func autoProcess(_ pid: String) {
        Task { await detectVenues([pid]) }
        filer.enqueue(pid)
        let wanted = translateAfterImport.remove(pid) != nil
        let skip = skipAutoTranslate.remove(pid) != nil
        if ((settings.autoTranslate && !skip) || wanted) && codexState.isReady { translate(pid) }
        if settings.autoSummarize && codexState.isReady {
            switch settings.autoSummaryKind {
            case "detailed": summarize(pid)
            case "both": summarizeBrief(pid); summarize(pid)
            default: summarizeBrief(pid)
            }
        }
    }

    // MARK: 翻译

    func paperContext(_ p: Paper) -> PaperContext {
        PaperContext(title: p.title, authors: p.authors, abstract: p.abstract, categories: p.categories)
    }

    func pipelineConfig(fresh: Bool) -> PipelineConfig {
        var cfg = PipelineConfig(typeset: TypesetOptions(fonts: settings.fontSet, lineSpread: settings.lineSpread))
        cfg.model = settings.translateModel.isEmpty ? nil : settings.translateModel
        cfg.effort = settings.translateEffort
        cfg.concurrency = max(1, min(12, settings.concurrency))
        cfg.useGlossary = settings.useGlossary
        cfg.style = settings.translationStyle
        cfg.preferredEngine = settings.preferredEngine
        cfg.retranslateAll = fresh
        return cfg
    }

    /// 翻译一篇论文：同时翻译的篇数已满（或队列已暂停）时加入队列
    func translate(_ pid: String, fresh: Bool = false) {
        guard let p = paper(pid) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        guard FileManager.default.fileExists(atPath: files(pid).originalPDF.path) || p.hasSource else {
            toast("论文还没有下载完成", error: true)
            return
        }
        guard !isRunning(pid, .translate) else { return }
        if let i = translationQueue.firstIndex(where: { $0.paperId == pid }) {
            if fresh { translationQueue[i].fresh = true }
            return
        }
        if queuePaused || runningTranslations >= max(1, settings.maxConcurrentTranslations) {
            translationQueue.append(QueuedTranslation(paperId: pid, fresh: fresh))
        } else {
            startTranslation(pid, fresh: fresh)
        }
    }

    private func startTranslation(_ pid: String, fresh: Bool) {
        guard let p = paper(pid), !isRunning(pid, .translate) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        let files = files(pid)
        let ctx = paperContext(p)
        let cfg = pipelineConfig(fresh: fresh)
        let style = settings.translationStyle
        let model = cfg.model, effort = cfg.effort
        let hasSource = p.hasSource
        // 已经译好、这次只是补几段的：没补成也还是译好的，不能变成“翻译失败”
        let prior = !fresh && p.translation.status == .done ? p.translation : nil
        update(pid) { q in
            q.translation.status = .running
            q.translation.error = nil
            q.translation.stage = "准备中"
            q.translation.model = model ?? self.models.first(where: \.isDefault)?.id
        }
        runJob(pid, .translate) { [weak self] rep in
            guard let self else { return }
            let progress: @Sendable (PipelineProgress) -> Void = { rep.push($0) }
            do {
                let outcome: PipelineOutcome
                if hasSource {
                    let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { glossary in
                        CodexUnitTranslator(baseInstructions: Prompts.translationBase(ctx, glossary: glossary, style: style), model: model, effort: effort)
                    }, progress: progress)
                    outcome = try await pipeline.run()
                } else {
                    outcome = try await TextModePipeline(files: files, ctx: ctx, config: cfg, makeTranslator: Self.textTranslator(ctx, cfg), progress: progress).run()
                }
                self.update(pid) { q in
                    q.translation.status = .done
                    q.translation.progress = 1
                    q.translation.stage = outcome.pdf != nil ? "已完成" : "已生成双语对照"
                    q.translation.mode = hasSource ? .latex : .text
                    q.translation.engine = outcome.engine?.rawValue
                    q.translation.totalUnits = outcome.total
                    q.translation.failedUnits = outcome.failed
                    q.translation.revertedUnits = outcome.reverted
                    q.translation.hasPDF = outcome.pdf != nil
                    if outcome.pdf != nil { q.translation.typeset = LatexInjector.version }
                    q.translation.hasBilingual = true
                    q.translation.updatedAt = Date()
                    q.translation.error = outcome.message
                    if let t = outcome.titleTex.map({ LatexTitle.translated($0, original: q.title, source: outcome.titleSource) }) ?? outcome.titleZh, !t.isEmpty { q.titleZh = t }
                    if let a = outcome.abstractZh, !a.isEmpty { q.abstractZh = a }
                }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
                let title = self.paper(pid)?.titleZh ?? p.title
                self.toast(outcome.pdf != nil ? "翻译完成：\(title)" : (outcome.message ?? "翻译完成"))
                // 正文已经能看了，再接着翻补充材料。它没翻成不影响正文
                if !SupplementTranslator.pending(files, fresh: fresh).isEmpty {
                    do {
                        _ = try await SupplementTranslator.run(files: files, ctx: ctx, config: cfg, fresh: fresh, makeTranslator: Self.textTranslator(ctx, cfg), progress: progress)
                        self.supplementsChanged(pid)
                    } catch let e where !Task.isCancelled {
                        self.toast("补充材料没有翻译成功：\(e.localizedDescription)", error: true)
                    } catch {}
                }
                await self.refreshRateLimit()
            } catch {
                let cancelled = error is CancellationError || (error as? CodexError).map { if case .cancelled = $0 { return true }; return false } ?? false
                // 暂停队列时中断的：放回队首，下次继续
                let requeue = cancelled && self.requeueOnCancel.remove(pid) != nil
                if requeue { self.translationQueue.insert(QueuedTranslation(paperId: pid, fresh: false), at: 0) }
                self.update(pid) { q in
                    if let prior { q.translation = prior; return }
                    q.translation.status = cancelled ? .cancelled : .failed
                    q.translation.error = requeue ? "队列已暂停（已翻译的段落会保留）" : (cancelled ? "已取消（已翻译的段落会保留，下次继续）" : error.localizedDescription)
                    q.translation.stage = requeue ? "已暂停" : (cancelled ? "已取消" : "失败")
                }
                if !cancelled { throw error }
            }
        }
    }

    func recompile(_ pid: String) {
        guard let p = paper(pid) else { return }
        guard p.hasSource else { retypeset(p); return }
        guard codexState.isReady, !isRunning(pid, .translate) else { recompileOnly(pid); return }
        // 旧版本漏掉没翻的段落（例如写在导言区的摘要）顺便补上，其余译文照旧
        let files = files(pid)
        Task { [weak self] in
            let missed = await Task.detached { TranslationPipeline.missedUnits(files) }.value
            guard let self else { return }
            if missed > 0 { self.translate(pid) } else { self.recompileOnly(pid) }
        }
    }

    /// 还在用旧规则排的中文 PDF（字体、代码框、环绕的图等后来改进过）
    var outdatedPDFs: [String] {
        papers.filter {
            $0.hasSource && $0.translation.status == .done && $0.translation.hasPDF && ($0.translation.typeset ?? 0) < LatexInjector.version
                && FileManager.default.fileExists(atPath: files($0.id).sourceDir.path)
        }.map(\.id)
    }

    /// 一篇接一篇全部重新排版。译文不变，只补翻旧版本漏掉的段落；没排成的保留原来的 PDF
    func retypesetAll() {
        let ids = outdatedPDFs
        guard retypesetting == nil, !ids.isEmpty else { return }
        retypesetting = (0, ids.count)
        retypesetTask = Task { [weak self] in
            for (i, id) in ids.enumerated() {
                guard let self, !Task.isCancelled else { break }
                retypesetting = (i, ids.count)
                guard !isRunning(id, .translate), !translationQueue.contains(where: { $0.paperId == id }) else { continue }
                // 队列暂停时不补翻，只重排
                let files = files(id), ready = codexState.isReady && !queuePaused
                let missed = ready ? await Task.detached { TranslationPipeline.missedUnits(files) }.value : 0
                guard !Task.isCancelled else { break }
                if missed > 0 { translate(id) } else { recompileOnly(id, quiet: true) }
                while !Task.isCancelled, isRunning(id, .translate) || (!queuePaused && translationQueue.contains(where: { $0.paperId == id })) { try? await Task.sleep(for: .milliseconds(400)) }
            }
            guard let self else { return }
            let left = ids.filter { (self.paper($0)?.translation.typeset ?? 0) < LatexInjector.version }.count
            retypesetting = nil
            retypesetTask = nil
            toast("重新排版了 \(ids.count - left) 篇中文 PDF" + (left > 0 ? "，还有 \(left) 篇没有重排，仍是原来的 PDF" : ""))
        }
    }

    func stopRetypesetting() {
        retypesetTask?.cancel()
    }

    /// 排版规则改进后第一次打开时，问一次要不要把旧的重排
    private func offerRetypeset() {
        let key = "typeset.offered"
        guard UserDefaults.standard.integer(forKey: key) < LatexInjector.version else { return }
        UserDefaults.standard.set(LatexInjector.version, forKey: key)
        let n = outdatedPDFs.count
        guard n > 0 else { return }
        toast("中文排版改进了，有 \(n) 篇论文的中文 PDF 还是旧的", symbol: "doc.richtext", actionLabel: "全部重排") { [weak self] in self?.retypesetAll() }
    }

    private func recompileOnly(_ pid: String, quiet: Bool = false) {
        guard let p = paper(pid) else { return }
        let files = files(pid)
        let ctx = paperContext(p)
        let cfg = pipelineConfig(fresh: false)
        runJob(pid, .translate, label: "重新编译", retry: { [weak self] in self?.recompile(pid) }) { [weak self] rep in
            guard let self else { return }
            let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { _ in FakeUnitTranslator() }) { pr in
                rep.report(pr.stage, pr.fraction, nil)
            }
            let outcome = try await pipeline.rebuildOnly()
            self.update(pid) { q in
                // 没排成时原来的 PDF 还在，照样能看
                q.translation.hasPDF = outcome.pdf != nil || FileManager.default.fileExists(atPath: files.translatedPDF.path)
                q.translation.revertedUnits = outcome.reverted
                if outcome.pdf != nil {
                    q.translation.engine = outcome.engine?.rawValue
                    q.translation.typeset = LatexInjector.version
                    q.translation.status = .done
                    q.translation.error = nil
                }
                if let a = outcome.abstractZh, !a.isEmpty { q.abstractZh = a }
                q.translation.updatedAt = Date()
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            if !quiet || outcome.pdf == nil {
                self.toast(outcome.pdf != nil ? "重新编译完成" : "「\(SyncCoordinator.short(self.paper(pid)?.displayTitle ?? "", 24))」编译失败，请查看编译日志", error: outcome.pdf == nil)
            }
        }
    }

    /// 没有 LaTeX 源码的论文：用已有的译文重新排版中文 PDF。以前只有逐段双语、段落对不上的，缺的段落补翻一次
    private func retypeset(_ p: Paper) {
        let pid = p.id, files = files(pid), ctx = paperContext(p), cfg = pipelineConfig(fresh: false)
        let mayTranslate = !p.translation.hasPDF && codexState.isReady
        runJob(pid, .translate, label: "重新排版", retry: { [weak self] in self?.recompile(pid) }) { [weak self] rep in
            guard let self else { return }
            let pipeline = TextModePipeline(files: files, ctx: ctx, config: cfg, makeTranslator: Self.textTranslator(ctx, cfg)) { rep.push($0) }
            let outcome: PipelineOutcome
            do { outcome = try await pipeline.renderOnly() } catch let e where mayTranslate && !(e is CancellationError) { outcome = try await pipeline.run() }
            self.update(pid) { q in
                q.translation.hasPDF = outcome.pdf != nil
                q.translation.hasBilingual = true
                q.translation.totalUnits = outcome.total
                q.translation.failedUnits = outcome.failed
                q.translation.updatedAt = Date()
                q.translation.error = outcome.message
                if outcome.pdf != nil { q.translation.status = .done }
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            self.toast(outcome.pdf != nil ? "中文 PDF 已排好" : (outcome.message ?? "没能生成中文 PDF"), error: outcome.pdf == nil)
        }
    }

    /// 让 Codex 修复编译错误。改好后由应用自己重新编译、检查完整，再把改动存下来，以后重新编译也照样改
    func aiFixCompile(_ pid: String) {
        guard let p = paper(pid), p.hasSource else { return }
        let files = files(pid), ctx = paperContext(p), cfg = pipelineConfig(fresh: false)
        let model = settings.chatModel.isEmpty ? nil : settings.chatModel
        runJob(pid, .translate, label: "修复编译", retry: { [weak self] in self?.aiFixCompile(pid) }) { [weak self] rep in
            guard let self else { return }
            let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { _ in FakeUnitTranslator() }) { pr in
                rep.report(pr.stage, pr.fraction, nil)
            }
            let outcome = try await pipeline.repairCompile { dir, main, engine, errors in
                var opts = CodexThreadOptions(model: model, baseInstructions: nil, developerInstructions: nil, lean: false)
                opts.cwd = dir
                opts.sandbox = "workspace-write"
                return try await CodexService.shared.complete(Prompts.fixCompileRequest(mainPath: main, engine: engine.rawValue, errors: errors),
                                                              options: opts, effort: "medium", timeout: 1800) { ev in
                    if case .status(let s) = ev { rep.report(s, -1, nil) }
                }.text
            }
            self.update(pid) { q in
                q.translation.hasPDF = true
                q.translation.typeset = LatexInjector.version
                q.translation.status = .done
                q.translation.error = nil
                q.translation.revertedUnits = 0
                q.translation.engine = outcome.engine?.rawValue
                q.translation.updatedAt = Date()
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            self.toast(outcome.message ?? "Codex 已修复编译问题，以后重新编译也会照样修", detail: outcome.fix.map { "改了 \($0.count) 处。\n\n\($0.note)" })
        }
    }

    /// 不再使用 Codex 的编译修复（保留译文，重新编译）
    func dropCompileFix(_ pid: String) {
        let u = files(pid).compileFix
        guard let d = try? Data(contentsOf: u) else { return }
        try? FileManager.default.removeItem(at: u)
        sync.noteChange()
        toast("以后重新编译不再套用 Codex 的修复", symbol: "arrow.uturn.backward", actionLabel: "撤销") { [weak self] in
            try? d.write(to: u, options: .atomic)
            self?.sync.noteChange()
        }
    }

    // MARK: 总结

    func summarize(_ pid: String) {
        guard let p = paper(pid) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI", error: true)
            return
        }
        let files = files(pid)
        let ctx = paperContext(p)
        let model = settings.summaryModel.isEmpty ? nil : settings.summaryModel
        let effort = settings.summaryEffort
        update(pid) { $0.summaryStatus = .running }
        liveSummary[pid] = ""
        runJob(pid, .summary) { [weak self] rep in
            guard let self else { return }
            rep.report("读取全文", -1, nil)
            let text = await Task.detached { PaperText.withSupplements(files: files) }.value
            rep.report("Codex 正在精读论文…", -1, nil)
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.summaryBase, lean: true)
            opts.reasoningSummary = "none"
            let throttle = Throttle(interval: 0.08)
            do {
                let r = try await CodexService.shared.complete(Prompts.summaryRequest(ctx, fullText: text), options: opts, effort: effort, timeout: 1500) { ev in
                    if case .text(let t) = ev, throttle.ready() {
                        Task { @MainActor in self.liveSummary[pid] = t }
                    }
                }
                let md = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                try TextFile.write(md, to: files.summary)
                self.liveSummary[pid] = nil
                let hasBrief = self.loadBrief(pid) != nil
                self.update(pid) { q in
                    q.summaryStatus = .done
                    q.summaryUpdatedAt = Date()
                    if !hasBrief || q.tldr == nil { q.tldr = Self.extractTLDR(md) }
                }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
                await self.refreshRateLimit()
            } catch {
                self.liveSummary[pid] = nil
                self.update(pid) { $0.summaryStatus = (error is CancellationError) ? .cancelled : .failed }
                throw error
            }
        }
    }

    /// 精炼总结：结构化输出，30 秒读懂
    func summarizeBrief(_ pid: String) {
        guard let p = paper(pid) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI", error: true)
            return
        }
        let files = files(pid)
        let ctx = paperContext(p)
        let model = settings.summaryModel.isEmpty ? nil : settings.summaryModel
        let effort = settings.summaryEffort
        runJob(pid, .brief) { [weak self] rep in
            guard let self else { return }
            rep.report("读取全文", -1, nil)
            let text = await Task.detached { String(PaperText.withSupplements(files: files).prefix(120_000)) }.value
            rep.report("Codex 正在提炼要点…", -1, nil)
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.briefBase, lean: true)
            opts.reasoningSummary = "none"
            let r = try await CodexService.shared.complete(Prompts.briefRequest(ctx, fullText: text), options: opts, effort: effort,
                                                           outputSchema: Prompts.briefSchema, timeout: 900)
            guard let brief = Prompts.parseBrief(r.text) else {
                throw PipelineError.aborted("Codex 返回的内容无法解析，请重试")
            }
            try JSONEncoder.pretty.encode(brief).write(to: files.summaryBrief, options: .atomic)
            self.update(pid) { q in
                q.tldr = brief.tldr
                if q.summaryStatus == .none { q.summaryUpdatedAt = Date() }
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            await self.refreshRateLimit()
        }
    }

    func loadBrief(_ pid: String) -> BriefSummary? {
        guard let data = try? Data(contentsOf: files(pid).summaryBrief) else { return nil }
        return try? JSONDecoder().decode(BriefSummary.self, from: data)
    }

    static func extractTLDR(_ md: String) -> String? {
        let lines = md.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: { $0.contains("一句话") }) else { return nil }
        for l in lines.dropFirst(i + 1) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("#") { break }
            return t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"^[-*>]\s*"#, with: "", options: .regularExpression)
        }
        return nil
    }

    // MARK: 对话 / 标注

    func chatSession(for pid: String) -> ChatSession {
        if let s = chatSessions[pid] { return s }
        let s = ChatSession(paperId: pid, model: self)
        chatSessions[pid] = s
        return s
    }

    func annotationStore(for pid: String, doc: String) -> AnnotationStore {
        let key = "\(pid)/\(doc)"
        if let s = annotationStores[key] { return s }
        let s = AnnotationStore(url: files(pid).annotations(for: doc))
        s.onUndo = { [weak self] message in
            // 撤销的标注属于另一篇论文时说一声，否则看不出发生了什么
            guard let self, self.selectedPaper?.id != pid, let p = self.paper(pid) else { return }
            self.toast("\(message)（\(p.displayTitle.prefix(30))）", actionLabel: "查看") { [weak self] in self?.activateTab(pid) }
        }
        annotationStores[key] = s
        return s
    }

    // MARK: 导出

    /// 有正式出处时给会议 / 期刊版；preprint = true 时给 arXiv 上的那份
    func bibtex(for p: Paper, preprint: Bool = false) -> String {
        if !preprint, let v = p.venue { return Citation.bibtex(p, venue: v) }
        if let s = TextFile.read(files(p.id).bibtex), !s.isEmpty { return s }
        return ArxivClient.localBibTeX(title: p.title, authors: p.authors, year: p.year, arxivId: p.arxivId, primaryCategory: p.primaryCategory)
    }

    /// 复制引用。多篇时按列表里的顺序；style 为 nil 时复制 BibTeX
    func copyCitations(_ ids: Set<String>, style: CitationStyle?, preprint: Bool = false) {
        var list = visiblePapers.filter { ids.contains($0.id) }
        list += papers.filter { p in ids.contains(p.id) && !list.contains { $0.id == p.id } }
        guard !list.isEmpty else { return }
        copyToPasteboard(style.map { Citation.list(list, style: $0, preprint: preprint) } ?? list.map { bibtex(for: $0, preprint: preprint) }.joined(separator: "\n\n"))
        let name = (style?.label ?? "BibTeX") + (preprint ? "，arXiv 版" : "")
        toast(list.count == 1 ? "已复制引用（\(name)）" : "已复制 \(list.count) 篇的引用（\(name)）")
    }

    func revealInFinder(_ pid: String) {
        let f = files(pid)
        let target = FileManager.default.fileExists(atPath: f.translatedPDF.path) ? f.translatedPDF : f.dir
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }
}

extension Notification.Name {
    static let paperFilesChanged = Notification.Name("PaperReader.paperFilesChanged")
    static let lookChanged = Notification.Name("PaperReader.lookChanged")
    static let paperSupplementsChanged = Notification.Name("PaperReader.paperSupplementsChanged")
    /// object 为错误信息（String）
    static let libraryWriteFailed = Notification.Name("PaperReader.libraryWriteFailed")
}

/// 简单节流器（线程安全）
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    let interval: TimeInterval
    init(interval: TimeInterval) { self.interval = interval }
    func ready() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(last) >= interval { last = now; return true }
        return false
    }
}
