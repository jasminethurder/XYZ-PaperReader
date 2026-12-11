import Foundation

/// 一轮同步的输入：文献库现在的样子
public struct SyncInput: Sendable {
    public var papers: [Paper]
    public var index: LibraryIndex
    /// 任务正在改写、这一轮先不碰的内容：论文 → 文档名或 "fields/键"
    public var busy: [String: Set<String>]

    public init(papers: [Paper], index: LibraryIndex, busy: [String: Set<String>] = [:]) {
        self.papers = papers
        self.index = index
        self.busy = busy
    }
}

public struct SyncPaperChange: Sendable {
    public var id: String
    /// 别的设备加进来的论文
    public var isNew: Bool
    public var changes: SyncProjection.Changes
    /// 做计划时本机内容的摘要（"分组/键"）。写入前再核对一次：这期间本机改过的就不覆盖
    public var base: [String: String]
    /// 改动里带着“已翻译”时：记录里这篇译文文字的各个文件（文件名 → 内容摘要）
    public var translationDocs: [String: String] = [:]

    /// 记录里的译文文字是不是已经在本机了。
    /// 本机这篇没翻完（失败、暂停）时，别的 Mac 的“已翻译”要等它的译文文字也到了才算数：
    /// 不然状态先变成已完成，本机手里的半成品就会被当成新译文传给别的 Mac。
    public func translationTextArrived(in files: PaperFiles) -> Bool {
        guard !translationDocs.isEmpty else { return false }
        return translationDocs.allSatisfy { name, hash in SyncHash.file(files.dir.appendingPathComponent(name)) == hash }
    }
}

public struct SyncIndexChange: Sendable {
    public var changes: SyncProjection.Changes
    public var base: [String: String]
}

/// 两台设备都改了同一份文档：较新的生效，这台设备上较旧的那份另存了一份
public struct SyncConflict: Sendable, Hashable {
    public var paper: String
    public var doc: String
    public var copy: URL

    public init(paper: String, doc: String, copy: URL) {
        self.paper = paper
        self.doc = doc
        self.copy = copy
    }
}

/// 一份要换进论文文件夹的文档（笔记、对话、标注…）。内容已经放在论文文件夹里的临时文件中、核对过了，
/// 最后“换上去”这一步交给应用在主线程上做（见 `commit`）：这样不会和应用自己保存笔记、标注的动作交错。
public struct SyncDocWrite: Sendable {
    public var paper: String
    public var name: String
    /// 新内容；空 = 这份文档在别的设备上被删了
    public var staged: URL?
    /// 新内容的 SHA-256（删除时为 "-"）
    public var hash: String
    /// 做计划时本机这份文件的大小和修改时间（当时没有则为空）。换之前再核对：不一样说明本机刚改过，这一轮不换
    public var expected: SyncFileStat?
    /// 本机这份是这台设备上改出来的，而且新内容不是在它的基础上改的：换之前另存一份
    public var keepCopy: Bool
}

/// 要写进本机文献库的改动
public struct SyncPlan: Sendable {
    public var papers: [SyncPaperChange] = []
    /// 别的设备删掉的论文
    public var deletes: [String] = []
    public var index: SyncIndexChange?
    public var docWrites: [SyncDocWrite] = []

    public var isEmpty: Bool { papers.isEmpty && deletes.isEmpty && index == nil && docWrites.isEmpty }
}

public struct SyncApplied: Sendable {
    /// 写入之后论文实际的样子
    public var papers: [String: Paper] = [:]
    /// 因为本机刚改过而没有写入的项："分组/键"
    public var skipped: [String: Set<String>] = [:]
    public var deleted: Set<String> = []
    public var index: LibraryIndex?
    public var indexSkipped: Set<String> = []
    /// 换上去了的文档："论文/文件名"
    public var docs: Set<String> = []
    public var conflicts: [SyncConflict] = []

    public init() {}
}

/// 把计划写进文献库（应用里在主线程执行）
public typealias SyncApply = @Sendable (SyncPlan) async -> SyncApplied

public struct SyncReport: Sendable {
    public var devices: [SyncDeviceInfo] = []
    /// 这台设备第一次同步（或者状态重建）
    public var first = false
    /// 写到同步文件夹的记录数
    public var uploaded = 0
    public var created: [String] = []
    public var updated: [String] = []
    public var deleted: [String] = []
    public var docsWritten = 0
    /// 还没到齐的文件（等 iCloud 下载）
    public var pending = 0
    /// 刚改过、等写完再同步的文档
    public var deferred = 0
    public var conflicts: [SyncConflict] = []
    /// 别的设备删得比较多，等用户确认
    public var needsDeleteConfirmation: [String] = []
    public var failures: [String] = []
    /// 从别的设备同步来的论文
    public var remoteOrigin: Set<String> = []

    public var changedLibrary: Bool { !created.isEmpty || !updated.isEmpty || !deleted.isEmpty || docsWritten > 0 }
}

/// 同步引擎：比较本机文献库、本机记住的状态和同步文件夹，算出该写出去什么、该写进来什么。
///
/// 一轮的顺序：读别的设备的记录并合并 → 找出本机改过的内容并记上时间 → 把别处更新的内容写进本机 → 写出自己的记录。
/// 本机文献库一直是完整的；同步文件夹读不到、iCloud 没登录时，只是这一轮不做事。
public actor SyncEngine {
    public nonisolated let store: LibraryStore
    public nonisolated let folder: SyncFolder
    public nonisolated let stateDir: URL
    public nonisolated let device: String
    private let deviceName: String
    private let appVersion: String
    private let clock: @Sendable () -> Date

    private var state: SyncLocalState
    /// 没有本机状态（第一次同步）：按文件修改时间排先后
    private var fresh: Bool
    /// 这次启动后的第一轮：上次退出前没来得及同步的改动，按文件修改时间算
    private var firstRound = true
    private var keepQueue: Set<String> = []
    private var inRound = false
    /// 上一轮看到的论文（只在内存里）：没变的不用再逐项比较
    private var lastPapers: [String: Paper] = [:]
    private var lastSaved = ""

    /// 阅读位置最多隔多久写出一次
    static let volatileInterval: Int64 = 45_000
    static let deviceInfoInterval: Int64 = 6 * 3600 * 1000
    /// 文档停止改动多久之后才写出去（正在输入的笔记不会每隔几秒就写出一个版本）
    private let docQuiet: Int64

    public init(store: LibraryStore, folder: SyncFolder, stateDir: URL, device: String, deviceName: String, appVersion: String,
                docQuiet: TimeInterval = 15, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.folder = folder
        self.stateDir = stateDir
        self.device = device
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.docQuiet = Int64(docQuiet * 1000)
        self.clock = clock
        if let data = try? Data(contentsOf: stateDir.appendingPathComponent("state.json")),
           let s = try? JSONDecoder().decode(SyncLocalState.self, from: data),
           s.version == SyncLocalState.currentVersion, s.device == device {
            state = s
            fresh = false
        } else {
            var s = SyncLocalState()
            s.device = device
            state = s
            fresh = true
        }
    }

    /// 每个「文献库 + 同步文件夹」的组合各有一份状态。
    /// 只按路径的字面来算、不看磁盘：同步文件夹建好前后、云盘或外接硬盘在不在，算出来的都是同一份。
    /// （不然同一台 Mac 第二次打开会被当成第一次同步，再合并、再备份一遍。）
    public static func stateDirectory(base: URL, library: URL, folder: URL) -> URL {
        let key = AppPaths.lexicalPath(library) + "\n" + AppPaths.lexicalPath(folder)
        return base.appendingPathComponent("state-" + StableHash.hex(key, bytes: 8), isDirectory: true)
    }

    // MARK: 用户的决定

    /// 同意在本机也删除这些论文
    public func approveDeletes(_ ids: [String]) { state.approvedDeletes.formUnion(ids) }

    /// 不删：这些论文在所有设备上恢复
    public func keep(_ ids: [String]) { keepQueue.formUnion(ids) }

    public func remoteOrigin() -> Set<String> { state.remoteOrigin }

    // MARK: 一轮同步

    /// - Parameter apply: 把改动写进文献库。为空时只把本机的改动写出去（退出应用时用），别处的改动留到下一轮
    public func run(_ input: SyncInput, apply: SyncApply?) async throws -> SyncReport {
        // 上一轮在等应用写入时，不能再插进来一轮
        guard !inRound else { throw SyncError.busy }
        inRound = true
        defer { inRound = false }
        var report = SyncReport()
        report.first = fresh
        // 还没完整同步过一轮就要退出：没有什么要抢着写出去的，留给下次启动
        if apply == nil, fresh { return report }
        let fm = FileManager.default
        guard fm.isDirectory(store.papersDir) else { throw SyncError.libraryUnavailable }
        try folder.prepare(device: device)
        let nowMs = Self.ms(clock())
        let local = Dictionary(input.papers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        let journal = SyncJournal.load(dir: stateDir)
        if fresh { backup(input) }

        // 1. 别的设备的记录
        var before: [String: SyncRecord] = [:]
        var libraryBefore: SyncRecord?
        mergeRemote(&before, &libraryBefore, &report)

        // 文献库里原来的论文大半不见了（磁盘没接上、文件夹被移走）：既不当作删除，也不往里重建
        var vanished = 0
        for id in state.present where local[id] == nil && journal[id] == nil {
            if state.papers[id]?.isAlive == true { vanished += 1 } else { forget(id) }     // 已经删掉的：只是上一轮没来得及记下
        }
        if vanished > max(3, state.present.count / 2) { throw SyncError.libraryLooksEmpty(vanished) }

        // 2. 用户主动删除的、决定保留的
        var consumed: Set<String> = []
        for (id, t) in journal {
            consumed.insert(id)
            if let back = local[id] {
                // 删了又加回来，或者撤销了删除：算作那之后重新加入。别的设备在这之前的删除不会再把它带走
                if var rec = state.papers[id] {
                    let c = SyncStamp(time: min(nowMs, max(t, Self.ms(back.addedAt))), device: device)
                    if rec.created.map({ c > $0 }) ?? true {
                        rec.created = c
                        state.papers[id] = rec
                    }
                }
                continue
            }
            if var rec = state.papers[id], rec.isAlive {
                rec.deleted = SyncStamp.next(after: SyncStamp.later(rec.created, rec.deleted), time: t, device: device)
                rec.prune()
                state.papers[id] = rec
            }
            forget(id)
        }
        for id in keepQueue {
            state.approvedDeletes.remove(id)
            guard local[id] != nil, var rec = state.papers[id], !rec.isAlive else { continue }
            rec.created = SyncStamp.next(after: SyncStamp.later(rec.created, rec.deleted), time: nowMs, device: device)
            state.papers[id] = rec
            // 删除之前的内容已经作废，本机的内容全部重新记一遍
            state.seen[id] = nil
            state.applied[id] = nil
            state.paperDigest[id] = nil
        }
        keepQueue = []

        // 3. 本机 → 记录
        var plan = SyncPlan()
        var unsettled: Set<String> = []
        var deferred: [String: Set<String>] = [:]
        var pendingDelete: [String] = []
        // 这一轮发现的改动，是上一轮之后、现在之前做的。具体时间按文件的修改时间估计
        // （应用开着时每次改动几秒内就会同步；上次退出前没来得及同步的、同步停了一阵之后的，也不会被算成“刚刚改的”）
        let since = state.lastRoundAt
        func editTime(_ file: URL) -> Int64 { min(nowMs, max(Self.modified(file) ?? nowMs, since)) }

        for paper in input.papers {
            let id = paper.id
            guard SyncFolder.isSafeName(id) else { continue }
            var rec = state.papers[id] ?? SyncRecord()
            let wasPresent = state.present.contains(id)
            var newcomer = false
            if !wasPresent {
                if !rec.isAlive {
                    let t = min(nowMs, max(Self.ms(paper.addedAt), since))
                    rec.created = SyncStamp.next(after: SyncStamp.later(rec.created, rec.deleted), time: t, device: device)
                    state.seen[id] = nil
                    state.applied[id] = nil
                    state.paperDigest[id] = nil
                }
                state.present.insert(id)
                newcomer = true
            } else if !rec.isAlive {
                pendingDelete.append(id)     // 别的设备删了，本机还在
                continue
            }

            let files = store.files(for: id)
            let busy = input.busy[id] ?? []
            // 论文和上一轮一模一样、别处也没改它：不用逐项比较
            let unchanged = lastPapers[id] == paper && state.paperDigest[id] != nil && before[id] == nil && !state.unsettled.contains(id) && busy.isEmpty && !newcomer
            let v = unchanged ? [:] : SyncProjection.values(of: paper)
            let digest = unchanged ? "" : Self.digest(v)
            if !unchanged, state.paperDigest[id] != digest || before[id] != nil || state.unsettled.contains(id) || !busy.isEmpty {
                var slot = Slot(record: rec, seen: state.seen[id] ?? [:], applied: state.applied[id] ?? [:])
                let fileTime = editTime(files.metadata)
                // 阅读位置变得很勤，隔一阵才写出一次
                let recently = apply != nil && !firstRound && nowMs - (state.volatileAt[id] ?? 0) < Self.volatileInterval
                var wroteVolatile = false
                for (map, mine) in v {
                    for key in Set(mine.keys).union(Self.knownKeys(rec, map)) {
                        let path = map + "/" + key
                        let volatile = SyncProjection.isVolatile(map: map, key: key)
                        if busy.contains(path) || (volatile && recently && JSONValue.digest(mine[key]) != slot.seen[path]) {
                            deferred[id, default: []].insert(path)
                            continue
                        }
                        // 第一次见到这篇论文：还是默认值的项（没评分、未读…）排在最前面，不会盖掉别的设备上已经填好的内容
                        let time = newcomer && SyncProjection.isDefault(map: map, key: key, value: mine[key]) ? 0 : fileTime
                        if reconcile(&slot, map: map, key: key, local: mine[key], before: before[id], time: time), volatile { wroteVolatile = true }
                    }
                }
                rec = slot.record
                state.seen[id] = slot.seen
                state.applied[id] = slot.applied.isEmpty ? nil : slot.applied
                if wroteVolatile { state.volatileAt[id] = nowMs }

                // 记录里比本机新的内容
                var change = SyncPaperChange(id: id, isNew: false, changes: [:], base: [:])
                for (map, mine) in v {
                    for key in Set(mine.keys).union(Self.knownKeys(rec, map)) {
                        let path = map + "/" + key
                        if deferred[id]?.contains(path) == true { continue }
                        guard let known = rec.entry(map, key) else { continue }
                        let h = JSONValue.digest(mine[key]), kh = JSONValue.digest(known.v)
                        if h == kh { continue }
                        if h == slot.seen[path], slot.applied[path] == kh { continue }
                        if known.v == nil, SyncProjection.isSticky(map: map, key: key) { continue }
                        change.changes[map, default: [:]][key] = known.v
                        change.base[path] = h
                    }
                }
                if let facts = change.changes[SyncMap.fields]?[SyncProjection.translationKey], facts != nil {
                    for name in SyncDocs.translationDocs {
                        if let h = rec.entry(SyncMap.docs, name)?.v?.object?["h"]?.string { change.translationDocs[name] = h }
                    }
                }
                if !change.changes.isEmpty {
                    plan.papers.append(change)
                    unsettled.insert(id)
                } else if deferred[id] == nil {
                    state.paperDigest[id] = digest
                } else {
                    state.paperDigest[id] = nil
                }
            }
            syncDocs(id: id, rec: &rec, before: before[id], busy: busy, onDisk: true, translated: paper.translation.status == .done,
                     writeLocal: apply != nil, nowMs: nowMs, plan: &plan, report: &report, unsettled: &unsettled)
            state.papers[id] = rec
        }

        // 文件夹、标签颜色、智能分类
        var lib = Slot(record: state.library, seen: state.librarySeen, applied: state.libraryApplied)
        if lib.record.created == nil { lib.record.created = SyncStamp(time: 0, device: device) }
        let libValues = SyncProjection.values(of: input.index)
        let libTime = editTime(store.indexURL)
        let duplicates = fresh ? duplicateFolders(input, record: lib.record) : []
        for (map, mine) in libValues {
            for key in Set(mine.keys).union(lib.record.keys(map)) where !(map == SyncMap.folders && duplicates.contains(key)) {
                _ = reconcile(&lib, map: map, key: key, local: mine[key], before: libraryBefore, time: libTime)
            }
        }
        var indexChange = SyncIndexChange(changes: [:], base: [:])
        for (map, mine) in libValues {
            for key in Set(mine.keys).union(lib.record.keys(map)) {
                let path = map + "/" + key
                let h = JSONValue.digest(mine[key])
                if map == SyncMap.folders, duplicates.contains(key) {
                    // 两台 Mac 各自建的同名空文件夹：只留别的设备已经有的那个
                    indexChange.changes[map, default: [:]][key] = JSONValue?.none
                    indexChange.base[path] = h
                    continue
                }
                guard let known = lib.record.entry(map, key) else { continue }
                let kh = JSONValue.digest(known.v)
                if h == kh { continue }
                if h == lib.seen[path], lib.applied[path] == kh { continue }
                indexChange.changes[map, default: [:]][key] = known.v
                indexChange.base[path] = h
            }
        }
        if !indexChange.changes.isEmpty { plan.index = indexChange }
        state.library = lib.record
        state.librarySeen = lib.seen
        state.libraryApplied = lib.applied

        // 4. 记录 → 本机：别的设备加的论文、删的论文
        if apply != nil {
            for (id, rec) in state.papers where rec.isAlive && local[id] == nil && SyncFolder.isSafeName(id) {
                var v: SyncProjection.Values = [:]
                for map in rec.maps.keys where map != SyncMap.docs {
                    for key in rec.keys(map) { if let value = rec.value(map, key) { v[map, default: [:]][key] = value } }
                }
                guard SyncProjection.makePaper(id: id, values: v) != nil else { unsettled.insert(id); continue }
                var copy = rec
                try? fm.ensureDirectory(store.files(for: id).dir)
                syncDocs(id: id, rec: &copy, before: nil, busy: [], onDisk: false, translated: true, writeLocal: true, nowMs: nowMs, plan: &plan, report: &report, unsettled: &unsettled)
                plan.papers.append(SyncPaperChange(id: id, isNew: true, changes: v.mapValues { $0.mapValues(Optional.some) }, base: [:]))
                unsettled.insert(id)
            }
            if !pendingDelete.isEmpty {
                let limit = max(5, state.present.count / 5)
                let unapproved = pendingDelete.filter { !state.approvedDeletes.contains($0) }
                if unapproved.count > limit {
                    report.needsDeleteConfirmation = unapproved.sorted()
                    plan.deletes = pendingDelete.filter(state.approvedDeletes.contains).sorted()
                } else {
                    plan.deletes = pendingDelete.sorted()
                }
            }
        } else {
            // 只写出、不写入的一轮：别处的改动留给下一轮
            unsettled.formUnion(before.keys)
            unsettled.formUnion(state.unsettled)
        }

        // 5. 写进文献库
        var applied = SyncApplied()
        if let apply, !plan.isEmpty { applied = await apply(plan) }
        for change in plan.papers {
            guard let final = applied.papers[change.id] else { continue }
            let id = change.id
            let finalValues = SyncProjection.values(of: final)
            let skipped = applied.skipped[id] ?? []
            var settled = true
            for (map, keys) in change.changes {
                for (key, value) in keys {
                    let path = map + "/" + key
                    if skipped.contains(path) { settled = false; continue }
                    let h = JSONValue.digest(finalValues[map]?[key]), kh = JSONValue.digest(value)
                    state.seen[id, default: [:]][path] = h
                    if h == kh { state.applied[id]?[path] = nil } else { state.applied[id, default: [:]][path] = kh }
                }
            }
            if change.isNew {
                state.present.insert(id)
                state.remoteOrigin.insert(id)
                report.created.append(id)
            } else {
                report.updated.append(id)
            }
            if settled, deferred[id] == nil {
                unsettled.remove(id)
                state.paperDigest[id] = Self.digest(finalValues)
            } else {
                state.paperDigest[id] = nil
            }
        }
        // 文档还没到齐的论文下一轮接着处理
        unsettled.formUnion(pendingDocs)
        pendingDocs = []
        for w in plan.docWrites {
            if applied.docs.contains(w.paper + "/" + w.name) {
                state.seen[w.paper, default: [:]][SyncMap.docs + "/" + w.name] = w.hash
                state.authored[w.paper]?[w.name] = nil
                state.docStat[w.paper]?[w.name] = nil
                if w.staged != nil, let st = SyncFileStat.of(store.files(for: w.paper).dir.appendingPathComponent(w.name)) {
                    state.docStat[w.paper, default: [:]][w.name] = SyncDocStat(n: st.n, m: st.m, h: w.hash)
                }
                report.docsWritten += 1
            } else {
                // 本机这份刚被改过，或者没能换上去：下一轮重新比较
                if let s = w.staged { try? fm.removeItem(at: s) }
                unsettled.insert(w.paper)
                report.deferred += 1
            }
        }
        for id in applied.deleted {
            forget(id)
            report.deleted.append(id)
        }
        if let change = plan.index, let final = applied.index {
            let finalValues = SyncProjection.values(of: final)
            for (map, keys) in change.changes {
                for (key, value) in keys {
                    let path = map + "/" + key
                    if applied.indexSkipped.contains(path) { continue }
                    let h = JSONValue.digest(finalValues[map]?[key]), kh = JSONValue.digest(value)
                    state.librarySeen[path] = h
                    if h == kh || value == nil { state.libraryApplied[path] = nil } else { state.libraryApplied[path] = kh }
                }
            }
        }
        state.unsettled = unsettled
        report.conflicts = applied.conflicts

        // 6. 写出自己的记录
        export(nowMs: nowMs, report: &report)
        state.lastRoundAt = nowMs
        saveState()
        SyncJournal.remove(consumed, dir: stateDir)
        lastPapers = local
        fresh = false
        firstRound = false
        report.remoteOrigin = state.remoteOrigin
        return report
    }

    // MARK: 逐项比较

    private struct Slot {
        var record: SyncRecord
        var seen: [String: String]
        var applied: [String: String]
    }

    /// 比较本机的一项和记录里的一项；本机改过并且该它生效时，写进记录。返回记录有没有变
    private func reconcile(_ slot: inout Slot, map: String, key: String, local: JSONValue?, before: SyncRecord?, time: Int64) -> Bool {
        let path = map + "/" + key
        let h = JSONValue.digest(local)
        let known = slot.record.entry(map, key)
        let kh = known.map { JSONValue.digest($0.v) } ?? JSONValue.absentDigest
        let seen = slot.seen[path]
        // 和上次看到的一样：本机没改过。例外：记录里这一项已经没有了（论文在别处删过又加回来），本机的值重新记一遍
        if h == seen, known != nil || local == nil { return false }
        if h == kh {
            slot.seen[path] = h
            slot.applied[path] = nil
            return false
        }
        if local == nil {
            if SyncProjection.isSticky(map: map, key: key) {
                // 本机不再有（比如正在重新翻译），但不去撤掉别的设备上的
                if seen != nil {
                    slot.seen[path] = h
                    slot.applied[path] = kh
                }
                return false
            }
            if seen == nil { return false }       // 本机从来没有：等着把记录里的写进来
        }
        // 本机的值和记录不一样，而且不是上次看到的样子：本机改过
        let stamp: SyncStamp
        let basedOnKnown = seen != nil && (slot.applied[path] ?? seen) == kh && !(before.map { $0.entry(map, key) != known } ?? false)
        if let known, known.s.device != device, !basedOnKnown {
            // 两边各改各的：时间晚的生效
            let candidate = SyncStamp.next(after: slot.record.deleted, time: time, device: device)
            guard candidate > known.s else { return false }
            stamp = candidate
        } else {
            // 在记录里那个值的基础上改的（或者那个值本来就是这台设备写的）：一定比它新
            stamp = SyncStamp.next(after: SyncStamp.later(known?.s, slot.record.deleted), time: time, device: device)
        }
        slot.record.set(map, key, SyncEntry(v: local, s: stamp))
        slot.seen[path] = h
        slot.applied[path] = nil
        return true
    }

    /// 这个版本认识的键。别的设备（更新的版本）写的其它字段原样留着，不当作“本机删掉了”
    private static func knownKeys(_ rec: SyncRecord, _ map: String) -> [String] {
        let keys = rec.keys(map)
        switch map {
        case SyncMap.fields: return keys.filter { SyncProjection.paperFields.contains($0) || $0 == SyncProjection.translationKey }
        case SyncMap.readingPosition: return keys.filter { !$0.hasPrefix("zoom.") }
        default: return keys
        }
    }

    /// 第一次同步时：这台 Mac 上的空文件夹，和别的设备上已有的文件夹同名同位置
    private func duplicateFolders(_ input: SyncInput, record: SyncRecord) -> Set<String> {
        var used: Set<String> = []
        for p in input.papers { used.formUnion(p.collections) }
        var existing: Set<String> = []
        var others = false
        for map in record.maps.values { if map.values.contains(where: { $0.s.device != device }) { others = true } }
        for key in record.keys(SyncMap.folders) {
            guard let e = record.entry(SyncMap.folders, key), e.s.device != device, let c = e.v?.decode(PaperCollection.self) else { continue }
            existing.insert((c.parentId ?? "") + "\n" + c.name)
        }
        var out: Set<String> = []
        for c in input.index.collections where !used.contains(c.id) && record.entry(SyncMap.folders, c.id) == nil {
            // 同名同位置的；或者是应用第一次打开时自带的那两个（别的设备已经整理过分类，就不再带过去）
            let starter = others && PaperCollection.starters.contains { $0.name == c.name && $0.icon == c.icon && $0.colorHex == c.colorHex } && c.parentId == nil
            guard starter || existing.contains((c.parentId ?? "") + "\n" + c.name) else { continue }
            // 下面还有子文件夹的不动
            if input.index.collections.contains(where: { $0.parentId == c.id }) { continue }
            out.insert(c.id)
        }
        return out
    }

    // MARK: 文档

    private var pendingDocs: Set<String> = []

    private func scanDocs(_ dir: URL) -> [String: SyncFileStat] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        var out: [String: SyncFileStat] = [:]
        for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])) ?? [] {
            let name = u.lastPathComponent
            if name.hasPrefix(".sync-") {
                // 上次没写完留下的临时文件
                if let d = Self.modified(u), Self.ms(clock()) - d > 3_600_000 { try? fm.removeItem(at: u) }
                continue
            }
            guard SyncDocs.isDoc(name), let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let m = Int64((v.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1_000_000_000)
            out[name] = SyncFileStat(n: Int64(v.fileSize ?? 0), m: m)
        }
        return out
    }

    /// 一篇论文的文档：本机改过的放进同步文件夹并记进记录；记录里更新的写进论文文件夹
    /// - Parameters:
    ///   - onDisk: 论文已经在本机文献库里（否则是正要建的新论文，只往里写）
    ///   - translated: 本机的翻译已经完成（没完成时翻译相关的文件只收不发）
    ///   - writeLocal: 这一轮是否往本机写（否则是退出前只写出的一轮）
    private func syncDocs(id: String, rec: inout SyncRecord, before: SyncRecord?, busy: Set<String>, onDisk: Bool, translated: Bool, writeLocal: Bool, nowMs: Int64,
                          plan: inout SyncPlan, report: inout SyncReport, unsettled: inout Set<String>) {
        let fm = FileManager.default
        let dir = store.files(for: id).dir
        let onFile = scanDocs(dir)
        var names = Set(onFile.keys)
        names.formUnion(rec.keys(SyncMap.docs).filter(SyncDocs.isDoc))
        for path in (state.seen[id] ?? [:]).keys where path.hasPrefix(SyncMap.docs + "/") {
            let name = String(path.dropFirst(SyncMap.docs.count + 1))
            if SyncDocs.isDoc(name) { names.insert(name) }
        }
        for name in names.sorted() where !busy.contains(name) {
            let path = SyncMap.docs + "/" + name
            let file = dir.appendingPathComponent(name)
            // 本机这份的内容摘要（没有文件 = "-"）
            var lh = JSONValue.absentDigest
            var size: Int64 = 0
            var editedAt = nowMs
            if let st = onFile[name] {
                if let c = state.docStat[id]?[name], c.n == st.n, c.m == st.m {
                    lh = c.h
                } else {
                    guard let h = SyncHash.file(file) else { continue }
                    lh = h
                    state.docStat[id, default: [:]][name] = SyncDocStat(n: st.n, m: st.m, h: h)
                }
                size = st.n
                editedAt = min(nowMs, st.m / 1_000_000)
            } else {
                state.docStat[id]?[name] = nil
            }
            let known = rec.entry(SyncMap.docs, name)
            let kh = known?.v?.object?["h"]?.string ?? JSONValue.absentDigest
            let seen = state.seen[id]?[path]
            if lh == kh {
                if seen != lh { state.seen[id, default: [:]][path] = lh }
                continue
            }
            let held = !translated && SyncDocs.translationDocs.contains(name)
            // 本机这份和上次看到的不一样；或者记录里已经没有这份文档了（论文在别处删过又加回来），本机这份重新写出去
            let orphan = known == nil && lh != JSONValue.absentDigest
            if onDisk, !held, lh != seen || orphan, !(lh == JSONValue.absentDigest && seen == nil) {
                // 本机改过（或第一次见到这份文档）
                if writeLocal, lh != JSONValue.absentDigest, nowMs - editedAt < docQuiet {
                    report.deferred += 1
                    continue
                }
                let stamp: SyncStamp
                let basedOnKnown = seen != nil && seen == kh && !(before.map { $0.entry(SyncMap.docs, name) != known } ?? false)
                var wins = true
                if let known, known.s.device != device, !basedOnKnown {
                    stamp = SyncStamp.next(after: rec.deleted, time: editedAt, device: device)
                    wins = stamp > known.s
                } else {
                    stamp = SyncStamp.next(after: SyncStamp.later(known?.s, rec.deleted), time: editedAt, device: device)
                }
                if wins {
                    if lh == JSONValue.absentDigest {
                        rec.set(SyncMap.docs, name, SyncEntry(v: nil, s: stamp))
                    } else {
                        switch folder.storeBlob(from: file, hash: lh, name: name) {
                        case .stored: break
                        case .changed:
                            // 复制的时候又被改了：下一轮再来
                            state.docStat[id]?[name] = nil
                            report.deferred += 1
                            continue
                        case .failed:
                            report.failures.append("没能把 \(name) 放进同步文件夹")
                            continue
                        }
                        // 这一版是在哪些版本的基础上改的（别的设备据此判断是接着改，还是各改各的）
                        var ancestors: [JSONValue] = []
                        if let s = seen, s != JSONValue.absentDigest, s != lh {
                            ancestors.append(.string(s))
                            if kh == s, let old = known?.v?.object?["a"]?.array { ancestors += old }
                        }
                        let value: JSONValue = .object(["h": .string(lh), "n": .int(size), "a": .array(Array(ancestors.prefix(8)))])
                        rec.set(SyncMap.docs, name, SyncEntry(v: value, s: stamp))
                        state.authored[id, default: [:]][name] = lh
                    }
                    state.seen[id, default: [:]][path] = lh
                    continue
                }
            }
            // 记录里的比本机新：写进本机
            guard let known, writeLocal else {
                if known != nil { unsettled.insert(id) }
                continue
            }
            if onDisk, kh == seen { continue }      // 记录没有新内容（本机这份暂时不往外写）
            let mine = lh != JSONValue.absentDigest && (lh != seen || state.authored[id]?[name] == lh)
            guard let target = known.v?.object, let hash = target["h"]?.string else {
                // 别的设备删了这份文档
                if lh != JSONValue.absentDigest {
                    plan.docWrites.append(SyncDocWrite(paper: id, name: name, staged: nil, hash: JSONValue.absentDigest, expected: onFile[name], keepCopy: mine && lh != seen))
                } else {
                    state.seen[id, default: [:]][path] = JSONValue.absentDigest
                    state.docStat[id]?[name] = nil
                    state.authored[id]?[name] = nil
                }
                continue
            }
            guard SyncHash.isHash(hash) else { continue }
            let blob = folder.blob(hash, name: name)
            guard SyncFolder.availability(of: blob) == .ready else {
                report.pending += 1
                pendingDocs.insert(id)
                continue
            }
            // 先复制成论文文件夹里的临时文件，核对内容，再一步换上去
            let tmp = dir.appendingPathComponent(".sync-" + UUID().uuidString)
            do { try fm.copyItem(at: blob, to: tmp) } catch {
                report.pending += 1
                pendingDocs.insert(id)
                continue
            }
            guard SyncHash.file(tmp) == hash else {
                try? fm.removeItem(at: tmp)
                report.pending += 1
                pendingDocs.insert(id)
                continue
            }
            let ancestors = Set((target["a"]?.array ?? []).compactMap(\.string))
            plan.docWrites.append(SyncDocWrite(paper: id, name: name, staged: tmp, hash: hash, expected: onFile[name], keepCopy: mine && !ancestors.contains(lh)))
        }
    }

    private func scanOne(_ file: URL) -> SyncFileStat? { SyncFileStat.of(file) }

    // MARK: 同步文件夹

    private func mergeRemote(_ before: inout [String: SyncRecord], _ libraryBefore: inout SyncRecord?, _ report: inout SyncReport) {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        for dev in folder.deviceIDs() {
            if dev != device, let data = SyncFolder.read(folder.deviceInfo(dev)), var info = try? decoder.decode(SyncDeviceInfo.self, from: data) {
                info.id = dev
                report.devices.append(info)
            }
            // 自己写的记录平时不用读；状态丢了重建时读回来，原来的时间戳就还在
            if dev == device, !fresh { continue }

            func changed(_ url: URL, _ key: String) -> SyncFileStat? {
                guard let st = scanOne(url) else { return nil }
                return state.remote[key] == st ? nil : st
            }

            let libURL = folder.libraryRecord(dev)
            if let st = changed(libURL, dev + "/library.json") {
                if let data = SyncFolder.read(libURL), let file = try? decoder.decode(SyncRecordFile.self, from: data), file.format <= SyncFolder.formatVersion {
                    let old = state.library
                    if state.library.merge(file.record), libraryBefore == nil { libraryBefore = old }
                    state.remote[dev + "/library.json"] = st
                } else if fm.fileExists(atPath: libURL.path) {
                    report.pending += 1
                }
            }
            // 还只是占位文件的记录：请 iCloud 下载，下一轮再读
            report.pending += SyncFolder.requestPlaceholders(in: folder.papers(dev)) + SyncFolder.requestPlaceholders(in: folder.device(dev))
            for u in (try? fm.contentsOfDirectory(at: folder.papers(dev), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [] where u.pathExtension == "json" {
                let id = u.deletingPathExtension().lastPathComponent
                guard SyncFolder.isSafeName(id) else { continue }
                let key = dev + "/" + u.lastPathComponent
                guard let st = changed(u, key) else { continue }
                // 还没下载到本机、或者只到了一半的文件：这一轮跳过
                guard let data = SyncFolder.read(u), let file = try? decoder.decode(SyncRecordFile.self, from: data),
                      file.id == id, file.format <= SyncFolder.formatVersion else {
                    report.pending += 1
                    continue
                }
                var rec = state.papers[id] ?? SyncRecord()
                let old = rec
                if rec.merge(file.record) {
                    if before[id] == nil { before[id] = old }
                    state.papers[id] = rec
                }
                state.remote[key] = st
            }
        }
    }

    private func export(nowMs: Int64, report: inout SyncReport) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        func write(_ id: String, _ rec: SyncRecord, to url: URL) {
            let d = rec.digest
            if state.exported[id] == d { return }
            do {
                try SyncFolder.write(try encoder.encode(SyncRecordFile(id: id, record: rec)), to: url)
                state.exported[id] = d
                report.uploaded += 1
            } catch {
                report.failures.append("没能写入同步文件夹：\(error.localizedDescription)")
            }
        }
        for (id, rec) in state.papers where SyncFolder.isSafeName(id) && (rec.created != nil || rec.deleted != nil) {
            write(id, rec, to: folder.paperRecord(device: device, paper: id))
        }
        write("", state.library, to: folder.libraryRecord(device))

        let me = SyncDeviceInfo(id: device, name: deviceName, app: appVersion, updatedAt: Date(timeIntervalSince1970: Double(nowMs) / 1000))
        if report.uploaded > 0 || nowMs - state.deviceInfoAt > Self.deviceInfoInterval {
            if let data = try? encoder.encode(me), (try? SyncFolder.write(data, to: folder.deviceInfo(device))) != nil { state.deviceInfoAt = nowMs }
        }
        report.devices.removeAll { $0.id == device }
        report.devices.insert(me, at: 0)
    }

    // MARK: 本机状态

    private func forget(_ id: String) {
        state.present.remove(id)
        state.seen[id] = nil
        state.applied[id] = nil
        state.docStat[id] = nil
        state.authored[id] = nil
        state.paperDigest[id] = nil
        state.unsettled.remove(id)
        state.volatileAt[id] = nil
        state.remoteOrigin.remove(id)
        state.approvedDeletes.remove(id)
    }

    private func saveState() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        let d = SyncHash.hex(data, bytes: 16)
        if d == lastSaved { return }
        try? FileManager.default.ensureDirectory(stateDir)
        if (try? data.write(to: stateDir.appendingPathComponent("state.json"), options: .atomic)) != nil { lastSaved = d }
    }

    /// 第一次同步前，把每篇论文的 paper.json 和 library.json 留一份底
    private func backup(_ input: SyncInput) {
        let fm = FileManager.default
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = stateDir.appendingPathComponent("backup-" + f.string(from: clock()), isDirectory: true)
        guard !input.papers.isEmpty, (try? fm.ensureDirectory(dir)) != nil else { return }
        try? fm.copyItem(at: store.indexURL, to: dir.appendingPathComponent("library.json"))
        for p in input.papers where SyncFolder.isSafeName(p.id) {
            try? fm.copyItem(at: store.files(for: p.id).metadata, to: dir.appendingPathComponent(p.id + ".json"))
        }
    }

    // MARK: 小工具

    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    static func modified(_ url: URL) -> Int64? {
        var u = url
        u.removeAllCachedResourceValues()
        return (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map(ms)
    }

    static func digest(_ v: SyncProjection.Values) -> String {
        JSONValue.object(v.mapValues { .object($0) }).digest
    }
}
