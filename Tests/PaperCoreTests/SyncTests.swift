import Foundation
import Testing
@testable import PaperCore

// 多台 Mac 之间的同步：用几个各有文献库的“设备”共用一个临时文件夹来模拟。
// 没有用到 iCloud：同步引擎只读写一个普通文件夹，iCloud 只负责把这个文件夹送到别的 Mac。

/// 可以手动拨的钟：测试里的先后顺序不靠真实时间
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_780_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ seconds: TimeInterval = 1) { lock.lock(); t = t.addingTimeInterval(seconds); lock.unlock() }
}

private func setModified(_ url: URL, _ date: Date) {
    try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

/// 一台模拟的 Mac：自己的文献库和同步状态，和别的设备共用同步文件夹
private final class Mac: @unchecked Sendable {
    let label: String
    let home: URL
    let store: LibraryStore
    let folder: SyncFolder
    let stateDir: URL
    let device: String
    private let clock: TestClock
    /// 这台 Mac 的钟比别人快多少
    var skew: TimeInterval
    private let quiet: TimeInterval
    private(set) var engine: SyncEngine

    var papers: [String: Paper] = [:]
    var index = LibraryIndex()
    /// 同步让这台 Mac 移到废纸篓的论文
    var trashed: [String] = []
    var conflicts: [SyncConflict] = []
    var plans = 0

    var now: Date { clock.now.addingTimeInterval(skew) }

    init(_ label: String, base: URL, shared: URL, clock: TestClock, skew: TimeInterval = 0, quiet: TimeInterval = 0) {
        self.label = label
        self.clock = clock
        self.skew = skew
        self.quiet = quiet
        home = base.appendingPathComponent(label, isDirectory: true)
        store = LibraryStore(root: home.appendingPathComponent("Library", isDirectory: true))
        store.prepare()
        folder = SyncFolder(root: shared)
        stateDir = home.appendingPathComponent("state", isDirectory: true)
        // 固定的设备编号：时间戳相同时谁生效是确定的
        device = "mac" + label.lowercased()
        try? FileManager.default.ensureDirectory(stateDir)
        try? JSONEncoder().encode(SyncIdentity(id: device, host: "host-" + label)).write(to: stateDir.appendingPathComponent("device.json"))
        engine = Mac.makeEngine(store, folder, stateDir, device, label, quiet, clock, skew)
    }

    private static func makeEngine(_ store: LibraryStore, _ folder: SyncFolder, _ stateDir: URL, _ device: String, _ label: String,
                                   _ quiet: TimeInterval, _ clock: TestClock, _ skew: TimeInterval) -> SyncEngine {
        SyncEngine(store: store, folder: folder, stateDir: stateDir, device: device, deviceName: label + " 的 Mac", appVersion: "test",
                   docQuiet: quiet, clock: { clock.now.addingTimeInterval(skew) })
    }

    /// 退出应用再打开
    func restart() {
        engine = Mac.makeEngine(store, folder, stateDir, device, label, quiet, clock, skew)
    }

    // MARK: 用户在这台 Mac 上做的事

    func save(_ p: Paper) {
        try? store.saveSync(p)
        setModified(store.files(for: p.id).metadata, now)
        papers[p.id] = p
    }

    func add(_ id: String, title: String? = nil, _ setup: (inout Paper) -> Void = { _ in }) {
        clock.advance()
        var p = Paper(id: id, origin: id.hasPrefix("arxiv-") ? .arxiv : .local, title: title ?? "Paper \(id)")
        p.addedAt = now
        p.authors = ["Ada Lovelace", "Alan Turing"]
        p.abstract = "An abstract about \(id)."
        setup(&p)
        save(p)
    }

    func edit(_ id: String, _ change: (inout Paper) -> Void) {
        clock.advance()
        guard var p = papers[id] else { return }
        change(&p)
        save(p)
    }

    func delete(_ id: String) {
        clock.advance()
        guard papers[id] != nil else { return }
        SyncJournal.recordDeleted([id], at: now, dir: stateDir)
        try? FileManager.default.removeItem(at: store.files(for: id).dir)
        papers[id] = nil
    }

    func editIndex(_ change: (inout LibraryIndex) -> Void) {
        clock.advance()
        change(&index)
        saveIndex()
    }

    private func saveIndex() {
        store.saveIndex(index)
        store.flush()
        setModified(store.indexURL, now)
    }

    func url(_ id: String, _ name: String) -> URL { store.files(for: id).dir.appendingPathComponent(name) }

    func write(_ id: String, _ name: String, _ text: String?) {
        clock.advance()
        let u = url(id, name)
        guard let text else { try? FileManager.default.removeItem(at: u); return }
        try? FileManager.default.ensureDirectory(u.deletingLastPathComponent())
        try? Data(text.utf8).write(to: u, options: .atomic)
        setModified(u, now)
    }

    func read(_ id: String, _ name: String) -> String? {
        (try? Data(contentsOf: url(id, name))).map { String(decoding: $0, as: UTF8.self) }
    }

    func copies(_ id: String) -> [String] {
        let dir = store.files(for: id).dir.appendingPathComponent(SyncDocs.conflictFolder)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { (try? Data(contentsOf: $0)).map { String(decoding: $0, as: UTF8.self) } }.sorted()
    }

    // MARK: 同步

    @discardableResult
    func sync(busy: [String: Set<String>] = [:], exportOnly: Bool = false) async throws -> SyncReport {
        clock.advance()
        let input = SyncInput(papers: Array(papers.values), index: index, busy: busy)
        let apply: SyncApply = { [self] plan in self.apply(plan) }
        return try await engine.run(input, apply: exportOnly ? nil : apply)
    }

    /// 同步；别的设备删得多、要确认时直接同意
    @discardableResult
    func syncApproving() async throws -> SyncReport {
        var r = try await sync()
        if !r.needsDeleteConfirmation.isEmpty {
            await engine.approveDeletes(r.needsDeleteConfirmation)
            r = try await sync()
        }
        return r
    }

    /// 和应用里一样：把计划对到现在的文献库上，保存
    private func apply(_ plan: SyncPlan) -> SyncApplied {
        plans += 1
        var docs: Set<String> = []
        var copies: [SyncConflict] = []
        for w in plan.docWrites {
            let done = w.commit(in: store.files(for: w.paper), now: now)
            if let c = done.copy { copies.append(SyncConflict(paper: w.paper, doc: w.name, copy: c)) }
            if done.done { docs.insert(w.paper + "/" + w.name) }
        }
        var r = plan.resolve(papers: papers, index: index, files: { self.store.files(for: $0) }, docsChanged: Set(plan.docWrites.map(\.paper)))
        r.applied.docs = docs
        r.applied.conflicts = copies
        for p in r.changed + r.added { save(p) }
        for id in r.deletes {
            try? FileManager.default.removeItem(at: store.files(for: id).dir)
            papers[id] = nil
            trashed.append(id)
            r.applied.deleted.insert(id)
        }
        if let i = r.index {
            index = i
            saveIndex()
        }
        conflicts += copies
        return r.applied
    }
}

private final class World {
    let base: URL
    let shared: URL
    let clock = TestClock()

    init() {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("pr-sync-" + UUID().uuidString, isDirectory: true)
        shared = base.appendingPathComponent("Shared", isDirectory: true)
        try? FileManager.default.ensureDirectory(shared)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func mac(_ label: String, skew: TimeInterval = 0, quiet: TimeInterval = 0) -> Mac {
        Mac(label, base: base, shared: shared, clock: clock, skew: skew, quiet: quiet)
    }

    /// 各台设备轮流同步几遍。中间隔够时间，阅读位置这类限频的内容也会写出去
    func settle(_ macs: [Mac], rounds: Int = 3) async throws {
        for _ in 0..<rounds {
            clock.advance(120)
            for m in macs { try await m.syncApproving() }
        }
    }

    /// 同步文件夹里每个文件的大小和修改时间
    func snapshot() -> [String: String] {
        var out: [String: String] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let e = FileManager.default.enumerator(at: shared, includingPropertiesForKeys: keys)
        while let u = e?.nextObject() as? URL {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let key = u.pathComponents.drop { $0 != "Shared" }.dropFirst().joined(separator: "/")
            out[key] = "\(v.fileSize ?? 0)@\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return out
    }
}

private func canonical(_ v: SyncProjection.Values) -> String {
    String(decoding: JSONValue.object(v.mapValues { .object($0) }).canonical, as: UTF8.self)
}

/// 一台设备上所有同步内容的样子：论文的各项、文档的内容、分类信息
private func content(_ m: Mac) -> [String: String] {
    var out: [String: String] = ["<分类>": canonical(SyncProjection.values(of: m.index))]
    for (id, p) in m.papers {
        out[id] = canonical(SyncProjection.values(of: p))
        let dir = m.store.files(for: id).dir
        for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where SyncDocs.isDoc(u.lastPathComponent) {
            out[id + "/" + u.lastPathComponent] = (try? Data(contentsOf: u)).map { String(decoding: $0, as: UTF8.self) }
        }
    }
    return out
}

/// 两台设备不一样的地方（空 = 完全一样）
private func differences(_ a: Mac, _ b: Mac) -> [String] {
    let x = content(a), y = content(b)
    return Set(x.keys).union(y.keys).sorted().compactMap { k in
        x[k] == y[k] ? nil : "\(k): \(a.label)=\(x[k]?.prefix(300) ?? "无") ｜ \(b.label)=\(y[k]?.prefix(300) ?? "无")"
    }
}

private func stamp(_ t: Int64, _ device: String, _ count: Int = 0) -> SyncStamp { SyncStamp(time: t, count: count, device: device) }

/// 别的设备（比如更新版本的应用）写的一份记录
private func plant(_ folder: SyncFolder, device: String, paper id: String, _ rec: SyncRecord, file: String? = nil) throws {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    let url = folder.papers(device).appendingPathComponent((file ?? id) + ".json")
    try SyncFolder.write(try e.encode(SyncRecordFile(id: id, record: rec)), to: url)
}

@Suite("同步：记录与合并")
struct SyncRecordTests {
    @Test("时间戳：先比时间，再比序号，再比设备；能写成文字再读回来")
    func stamps() throws {
        #expect(stamp(5, "a") < stamp(6, "a"))
        #expect(stamp(5, "a", 1) > stamp(5, "b"))
        #expect(stamp(5, "a") < stamp(5, "b"))
        let s = stamp(1_780_000_000_123, "mac.with.dots", 7)
        #expect(SyncStamp(s.description) == s)
        #expect(SyncStamp("abc") == nil)
        #expect(SyncStamp("1.2.") == nil)
        // 在看到 previous 之后做的改动一定比它新，哪怕本机的钟慢
        let later = SyncStamp.next(after: stamp(1000, "b", 2), time: 10, device: "a")
        #expect(later > stamp(1000, "b", 2))
        #expect(SyncStamp.next(after: stamp(1000, "b"), time: 2000, device: "a") == stamp(2000, "a"))
    }

    @Test("合并：不分先后、可以重复，结果都一样")
    func mergeIsOrderFree() throws {
        var rng = Rng(seed: 7)
        for _ in 0..<200 {
            var records: [SyncRecord] = []
            for d in ["a", "b", "c"] {
                var r = SyncRecord()
                if rng.chance(0.9) { r.created = stamp(Int64(rng.int(50)), d) }
                if rng.chance(0.3) { r.deleted = stamp(Int64(rng.int(50)), d) }
                for _ in 0..<rng.int(8) {
                    let key = "k\(rng.int(4))"
                    r.set("fields", key, SyncEntry(v: rng.chance(0.2) ? nil : .int(Int64(rng.int(9))), s: stamp(Int64(rng.int(50)), d, rng.int(2))))
                }
                records.append(r)
            }
            var results: Set<String> = []
            for order in [[0, 1, 2], [2, 1, 0], [1, 0, 2], [1, 2, 0, 1, 0]] {
                var m = SyncRecord()
                for i in order { m.merge(records[i]) }
                m.merge(m)
                results.insert(m.digest)
            }
            #expect(results.count == 1)
        }
    }

    @Test("删除之后，之前的内容不再算数；之后的照常")
    func deletionCutsOff() throws {
        var r = SyncRecord()
        r.created = stamp(10, "a")
        r.set("fields", "rating", SyncEntry(v: .int(3), s: stamp(20, "a")))
        r.set("tags", "x", SyncEntry(v: .bool(true), s: stamp(40, "a")))
        #expect(r.isAlive)
        var d = SyncRecord()
        d.deleted = stamp(30, "b")
        r.merge(d)
        #expect(!r.isAlive)
        #expect(r.entry("fields", "rating") == nil)
        #expect(r.entry("tags", "x") != nil)
        var again = SyncRecord()
        again.created = stamp(50, "a")
        r.merge(again)
        #expect(r.isAlive)
        // 旧内容迟到了也不会回来
        var late = SyncRecord()
        late.set("fields", "rating", SyncEntry(v: .int(5), s: stamp(25, "c")))
        r.merge(late)
        #expect(r.entry("fields", "rating") == nil)
    }

    @Test("论文的每个字段都明确归了类：同步、按项合并，或只属于本机")
    func everyFieldIsClassified() throws {
        let labels = Set(Mirror(reflecting: Paper(id: "x", origin: .local, title: "t")).children.compactMap(\.label))
        let synced = Set(SyncProjection.paperFields)
        #expect(synced.count == SyncProjection.paperFields.count)
        #expect(synced.isDisjoint(with: SyncProjection.structuredFields))
        #expect(synced.isDisjoint(with: SyncProjection.localOnlyFields))
        #expect(SyncProjection.structuredFields.isDisjoint(with: SyncProjection.localOnlyFields))
        let all = synced.union(SyncProjection.structuredFields).union(SyncProjection.localOnlyFields)
        #expect(labels.subtracting(all).isEmpty, "新加的字段要决定同不同步：\(labels.subtracting(all).sorted())")
        #expect(all.subtracting(labels).isEmpty, "已经没有的字段：\(all.subtracting(labels).sorted())")
    }

    @Test("只同步认识的文件名；带路径的、别的名字一律不碰")
    func docNames() throws {
        for ok in ["notes.md", "chat.json", "chats.json", "summary.md", "annotations.original.json", "annotations.supp-2.json", "bilingual.json",
                   "supplements.json", "supplement.00000001-6F9619FF.pdf", "supplement.00000001-6F9619FF.json"] {
            #expect(SyncDocs.isDoc(ok), "\(ok)")
        }
        for bad in ["paper.json", "original.pdf", "../notes.md", "a/notes.md", "annotations..json", "annotations.a/b.json", "annotations.a.b.json", ".sync-1", "", "notes.md.bak", "annotations.原文.json",
                    "supplement.1.zh.pdf", "supplement..pdf", "supplement.a/b.pdf", "supplement.1.exe", "annotations.x.pdf"] {
            #expect(!SyncDocs.isDoc(bad), "\(bad)")
        }
        for bad in ["", ".", "..", ".hidden", "a/b", "a\\b", "名字", String(repeating: "a", count: 200)] {
            #expect(!SyncFolder.isSafeName(bad), "\(bad)")
        }
        #expect(SyncFolder.isSafeName("arxiv-2601.00001v2"))
        #expect(SyncHash.isHash(SyncHash.hex(Data("x".utf8))))
        #expect(!SyncHash.isHash("../" + String(repeating: "a", count: 61)))
    }

    @Test("设备编号：同一台 Mac 不变；整个账户搬到另一台 Mac 后换新的")
    func identity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-sync-id-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = SyncIdentity.load(dir: dir, host: "host-1")
        #expect(first.isNew)
        #expect(SyncFolder.isSafeName(first.identity.id))
        let again = SyncIdentity.load(dir: dir, host: "host-1")
        #expect(!again.isNew)
        #expect(again.identity == first.identity)
        let moved = SyncIdentity.load(dir: dir, host: "host-2")
        #expect(moved.isNew)
        #expect(moved.identity.id != first.identity.id)
        #expect(SyncIdentity.hostDigest() == SyncIdentity.hostDigest())
    }
}

@Suite("同步：多台设备")
struct SyncDeviceTests {
    @Test("第一次同步：另一台空的 Mac 上出现同样的论文、标签、笔记和文件夹")
    func firstSync() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.editIndex {
            $0.collections = [PaperCollection(id: "f1", name: "机器人", order: 0), PaperCollection(id: "f2", name: "抓取", order: 0, parentId: "f1")]
            $0.tagColors = ["重要": "#FF0000"]
            $0.smartCollections = [SmartCollection(id: "s1", name: "今年的", query: "robot", filter: PaperFilter())]
        }
        a.add("arxiv-2601.00001") {
            $0.arxivId = "2601.00001"; $0.arxivVersion = 2
            $0.rating = 4; $0.status = .reading; $0.starred = true
            $0.tags = ["重要", "待复现"]; $0.collections = ["f2"]
            $0.lastPage = ["original": 7]; $0.readingPosition = ["original": 7.25, "zoom.original": 1.5]
            $0.note = "先看第三节"; $0.titleZh = "一篇论文"
            $0.sourceKind = .tarball; $0.summaryStatus = .failed
        }
        a.add("local-abc") { $0.title = "A local PDF" }
        a.write("arxiv-2601.00001", "notes.md", "# 笔记\n很有意思")
        a.write("arxiv-2601.00001", "chat.json", "{\"messages\":[]}")
        a.write("arxiv-2601.00001", "annotations.original.json", "[]")
        // 不同步的文件
        a.write("arxiv-2601.00001", "original.pdf", "%PDF-1.5 fake")
        a.write("arxiv-2601.00001", "fulltext.txt", "text")

        let ra = try await a.sync()
        #expect(ra.first)
        #expect(ra.uploaded == 3)       // 两篇论文 + 分类信息
        let rb = try await b.sync()
        #expect(rb.created.sorted() == ["arxiv-2601.00001", "local-abc"])
        #expect(rb.remoteOrigin == ["arxiv-2601.00001", "local-abc"])
        #expect(rb.devices.map(\.name) == ["B 的 Mac", "A 的 Mac"])
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")

        let p = try #require(b.papers["arxiv-2601.00001"])
        #expect(p.tags.sorted() == ["待复现", "重要"])
        #expect(p.collections == ["f2"])
        #expect(p.rating == 4 && p.status == .reading && p.starred)
        #expect(p.lastPage == ["original": 7])
        // 缩放比例、源码在不在、任务状态是各台 Mac 自己的
        #expect(p.readingPosition == ["original": 7.25])
        #expect(p.sourceKind == nil)
        #expect(p.summaryStatus == .none)
        #expect(b.read("arxiv-2601.00001", "notes.md") == "# 笔记\n很有意思")
        #expect(b.read("arxiv-2601.00001", "original.pdf") == nil)
        #expect(b.read("arxiv-2601.00001", "fulltext.txt") == nil)
        #expect(b.index.collections.map(\.name).sorted() == ["抓取", "机器人"])
        #expect(b.index.collections.first { $0.id == "f2" }?.parentId == "f1")
        #expect(b.index.tagColors == ["重要": "#FF0000"])
        #expect(b.index.smartCollections.map(\.name) == ["今年的"])

        // A 再同步：没有任何变化；之后谁都不再往同步文件夹里写东西
        let ra2 = try await a.sync()
        #expect(ra2.created.isEmpty && ra2.updated.isEmpty && ra2.deleted.isEmpty)
        #expect(a.plans == 0)
        let snap = w.snapshot()
        for m in [a, b, a, b] {
            let r = try await m.sync()
            #expect(r.uploaded == 0)
            #expect(!r.changedLibrary)
        }
        #expect(w.snapshot() == snap)
        // 同步文件夹里没有原文
        #expect(!snap.keys.contains { $0.hasSuffix(".pdf") || $0.hasSuffix(".txt") && !$0.hasSuffix("说明.txt") })
    }

    @Test("会议和期刊的“已检索”标记跟着发表信息一起同步")
    func searchedMark() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1") { $0.arxivId = "2601.00001" }
        try await w.settle([a, b], rounds: 1)
        #expect(b.papers["p1"]?.isInVenueSearch(.unsearched) == true)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        a.edit("p1") {
            var pub = Publication()
            pub.merge([Venue(short: "ICLR", name: "ICLR", year: 2026, kind: .conference, source: .openReview)])
            pub.searchedAt = when
            $0.publication = pub
        }
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        let p = try #require(b.papers["p1"])
        #expect(p.publication?.searchedAt == when && p.venue?.short == "ICLR")
        #expect(!p.isInVenueSearch(.unsearched))
    }

    @Test("各改各的：一台加标签，另一台改评分，两边都保留")
    func differentFields() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1") { $0.tags = ["旧"] }
        try await w.settle([a, b], rounds: 1)
        // 两台都离线
        a.edit("p1") { $0.tags.append("机器人") }
        b.edit("p1") { $0.rating = 5; $0.tags.removeAll { $0 == "旧" }; $0.tags.append("VLA") }
        b.edit("p1") { $0.status = .finished }
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        let p = try #require(a.papers["p1"])
        #expect(p.tags.sorted() == ["VLA", "机器人"])
        #expect(p.rating == 5 && p.status == .finished)
    }

    @Test("同一项两边都改了：后改的生效，和谁先同步无关", arguments: [true, false])
    func sameField(aFirst: Bool) async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        a.edit("p1") { $0.rating = 3; $0.note = "A 写的" }
        w.clock.advance(30)
        b.edit("p1") { $0.rating = 4 }
        try await w.settle(aFirst ? [a, b] : [b, a], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.papers["p1"]?.rating == 4)
        #expect(b.papers["p1"]?.note == "A 写的")
    }

    @Test("看到对方的改动之后再改，一定生效，哪怕这台 Mac 的钟慢了一小时")
    func clockSkew() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B", skew: -3600)
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        a.edit("p1") { $0.rating = 3 }
        try await w.settle([a, b], rounds: 1)
        #expect(b.papers["p1"]?.rating == 3)
        b.edit("p1") { $0.rating = 5 }
        try await w.settle([a, b], rounds: 2)
        #expect(a.papers["p1"]?.rating == 5)
        #expect(b.papers["p1"]?.rating == 5)
        // 反过来也一样
        a.edit("p1") { $0.rating = 1 }
        try await w.settle([a, b], rounds: 2)
        #expect(b.papers["p1"]?.rating == 1)
    }

    @Test("删除：另一台 Mac 上这篇也进废纸篓；没看到删除就改了它的设备也一样")
    func deletion() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B"), c = w.mac("C")
        a.add("p1"); a.add("p2")
        a.write("p1", "notes.md", "笔记")
        try await w.settle([a, b, c], rounds: 1)
        c.edit("p1") { $0.rating = 5 }      // C 离线改
        a.delete("p1")
        let ra = try await a.sync()
        #expect(ra.uploaded == 1)
        let rb = try await b.sync()
        #expect(rb.deleted == ["p1"])
        #expect(b.trashed == ["p1"])
        #expect(b.papers.keys.sorted() == ["p2"])
        try await w.settle([a, b, c], rounds: 2)
        #expect(c.trashed == ["p1"])
        #expect(a.papers.keys.sorted() == ["p2"] && c.papers.keys.sorted() == ["p2"])
        #expect(a.trashed.isEmpty)
        #expect(SyncJournal.load(dir: a.stateDir).isEmpty)
    }

    @Test("删了又加回来：别的设备上重新出现")
    func addAgain() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1") { $0.rating = 2; $0.tags = ["旧标签"] }
        try await w.settle([a, b], rounds: 1)
        a.delete("p1")
        try await w.settle([a, b], rounds: 1)
        #expect(b.papers.isEmpty)
        b.add("p1") { $0.rating = 5 }
        b.write("p1", "notes.md", "重新加的")
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.papers["p1"]?.rating == 5)
        #expect(a.papers["p1"]?.tags == [])
        #expect(a.read("p1", "notes.md") == "重新加的")
    }

    @Test("撤销删除：还没同步就恢复的论文不会在任何设备上被删")
    func undoDelete() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1") { $0.rating = 3 }
        try await w.settle([a, b], rounds: 1)
        let kept = try #require(a.papers["p1"])
        a.delete("p1")
        a.save(kept)       // 从废纸篓恢复
        try await w.settle([a, b], rounds: 2)
        #expect(a.papers["p1"]?.rating == 3 && b.papers["p1"]?.rating == 3)
        #expect(b.trashed.isEmpty)
        #expect(SyncJournal.load(dir: a.stateDir).isEmpty)
    }

    @Test("一台删了、另一台在那之后又加回来：加回来的留下")
    func deleteThenReAddElsewhere() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1"); a.add("p2")
        try await w.settle([a, b], rounds: 1)
        // 都离线：A 删了；B 稍后也删了，接着又加回来
        a.delete("p1")
        w.clock.advance(60)
        b.delete("p1")
        w.clock.advance(60)
        b.add("p1") { $0.rating = 4 }
        b.write("p1", "notes.md", "新的笔记")
        try await w.settle([a, b], rounds: 3)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.papers["p1"]?.rating == 4)
        #expect(b.trashed.isEmpty)
        #expect(a.read("p1", "notes.md") == "新的笔记")
    }

    @Test("别的设备一下删了很多：先问，不直接删；同意后才删")
    func deleteGuardApprove() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<12 { a.add("p\(i)") }
        try await w.settle([a, b], rounds: 1)
        for i in 0..<8 { a.delete("p\(i)") }
        try await a.sync()
        let r = try await b.sync()
        #expect(r.needsDeleteConfirmation.count == 8)
        #expect(r.deleted.isEmpty && b.papers.count == 12)
        // 没回答之前，每一轮都不删
        let r2 = try await b.sync()
        #expect(r2.needsDeleteConfirmation.count == 8 && b.papers.count == 12)
        await b.engine.approveDeletes(r.needsDeleteConfirmation)
        let r3 = try await b.sync()
        #expect(r3.deleted.count == 8)
        #expect(b.papers.keys.sorted() == ["p10", "p11", "p8", "p9"])
        // 少量删除不用问
        a.delete("p8")
        try await a.sync()
        let r4 = try await b.sync()
        #expect(r4.deleted == ["p8"] && r4.needsDeleteConfirmation.isEmpty)
    }

    @Test("别的设备一下删了很多：选择保留，那些论文在所有设备上回来")
    func deleteGuardKeep() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<12 { a.add("p\(i)") { $0.rating = 3; $0.tags = ["t"] } }
        a.write("p0", "notes.md", "别丢")
        try await w.settle([a, b], rounds: 1)
        for i in 0..<8 { a.delete("p\(i)") }
        try await a.sync()
        let r = try await b.sync()
        #expect(r.needsDeleteConfirmation.count == 8)
        await b.engine.keep(r.needsDeleteConfirmation)
        try await w.settle([b, a], rounds: 2)
        #expect(a.papers.count == 12 && b.papers.count == 12)
        #expect(b.trashed.isEmpty)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.papers["p0"]?.rating == 3 && a.papers["p0"]?.tags == ["t"])
        #expect(a.read("p0", "notes.md") == "别丢")
    }

    @Test("文献库读不到（论文大半不见了）：同步暂停，不当作删除")
    func emptyLibraryIsNotDeletion() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<10 { a.add("p\(i)") }
        try await w.settle([a, b], rounds: 1)
        let saved = b.papers
        b.papers = [:]          // 外置硬盘没接上
        await #expect(throws: SyncError.self) { try await b.sync() }
        try await a.sync()
        #expect(a.papers.count == 10 && a.trashed.isEmpty)
        b.papers = saved
        try await w.settle([a, b], rounds: 1)
        #expect(a.papers.count == 10 && b.papers.count == 10)
    }

    @Test("论文文件夹被手动拿走（没有在应用里删）：从同步里补回来，别的设备不受影响")
    func vanishedFolderComesBack() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<10 { a.add("p\(i)") { $0.rating = 2 } }
        a.write("p3", "notes.md", "还在")
        try await w.settle([a, b], rounds: 1)
        try FileManager.default.removeItem(at: b.store.files(for: "p3").dir)
        b.papers["p3"] = nil
        let r = try await b.sync()
        #expect(r.created == ["p3"])
        #expect(b.papers["p3"]?.rating == 2)
        #expect(b.read("p3", "notes.md") == "还在")
        try await a.sync()
        #expect(a.papers.count == 10 && a.trashed.isEmpty)
    }

    @Test("笔记：改动、接着改、删除都能传过去，接着改不会留冲突副本")
    func docs() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        a.write("p1", "notes.md", "第一版")
        try await w.settle([a, b], rounds: 1)
        #expect(b.read("p1", "notes.md") == "第一版")
        b.write("p1", "notes.md", "第二版")
        try await w.settle([a, b], rounds: 2)
        #expect(a.read("p1", "notes.md") == "第二版")
        a.write("p1", "notes.md", "第三版")
        a.write("p1", "annotations.original.json", "[1]")
        try await w.settle([a, b], rounds: 2)
        #expect(b.read("p1", "notes.md") == "第三版")
        #expect(b.read("p1", "annotations.original.json") == "[1]")
        b.write("p1", "notes.md", nil)
        try await w.settle([a, b], rounds: 2)
        #expect(a.read("p1", "notes.md") == nil)
        #expect(a.copies("p1").isEmpty && b.copies("p1").isEmpty)
        #expect(a.conflicts.isEmpty && b.conflicts.isEmpty)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
    }

    @Test("两台离线改了同一份笔记：后改的生效，先改的那份留在它自己的 Mac 上", arguments: [true, false])
    func docConflict(aFirst: Bool) async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B"), c = w.mac("C")
        a.add("p1")
        a.write("p1", "notes.md", "原来的")
        try await w.settle([a, b, c], rounds: 1)
        a.write("p1", "notes.md", "A 改的")
        w.clock.advance(30)
        b.write("p1", "notes.md", "B 改的")
        try await w.settle(aFirst ? [a, b, c] : [b, a, c], rounds: 2)
        for m in [a, b, c] { #expect(m.read("p1", "notes.md") == "B 改的") }
        #expect(a.copies("p1") == ["A 改的"])
        #expect(a.conflicts.map(\.doc) == ["notes.md"])
        #expect(b.copies("p1").isEmpty && c.copies("p1").isEmpty)
        #expect(b.conflicts.isEmpty && c.conflicts.isEmpty)
        // 之后接着改，不再产生副本
        a.write("p1", "notes.md", "合并好的")
        try await w.settle([a, b, c], rounds: 2)
        for m in [a, b, c] { #expect(m.read("p1", "notes.md") == "合并好的") }
        #expect(a.copies("p1") == ["A 改的"] && b.copies("p1").isEmpty)
    }

    @Test("两台 Mac 各自都有同一篇论文和各自的笔记，第一次同步：新的生效，旧的留副本，评分标签合起来")
    func bothHadTheSamePaper() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("arxiv-2601.00001") { $0.rating = 5; $0.tags = ["A 的标签"]; $0.status = .reading }
        a.write("arxiv-2601.00001", "notes.md", "A 的笔记")
        w.clock.advance(3600)
        b.add("arxiv-2601.00001") { $0.tags = ["B 的标签"]; $0.note = "B 的备注" }
        b.write("arxiv-2601.00001", "notes.md", "B 的笔记")
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        let p = try #require(a.papers["arxiv-2601.00001"])
        // B 那边没评过分、没读过：不会把 A 的评分和阅读状态冲掉
        #expect(p.rating == 5 && p.status == .reading)
        #expect(p.tags.sorted() == ["A 的标签", "B 的标签"])
        #expect(p.note == "B 的备注")
        #expect(a.read("arxiv-2601.00001", "notes.md") == "B 的笔记")
        #expect(a.copies("arxiv-2601.00001") == ["A 的笔记"])
        #expect(b.copies("arxiv-2601.00001").isEmpty)
    }

    @Test("同步了一阵之后，在另一台上也加了同一篇：新加的默认值不会盖掉已有的评分")
    func addedLaterOnAnotherMac() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("seed"); try await w.settle([a, b], rounds: 1)
        a.add("arxiv-2601.00002") { $0.rating = 4; $0.starred = true; $0.tags = ["精读"] }
        a.write("arxiv-2601.00002", "notes.md", "读过了")
        try await a.sync()
        // B 还没同步到，就自己也加了这一篇
        w.clock.advance(600)
        b.add("arxiv-2601.00002")
        try await w.settle([b, a], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        let p = try #require(b.papers["arxiv-2601.00002"])
        #expect(p.rating == 4 && p.starred && p.tags == ["精读"])
        #expect(b.read("arxiv-2601.00002", "notes.md") == "读过了")
        #expect(a.copies("arxiv-2601.00002").isEmpty && b.copies("arxiv-2601.00002").isEmpty)
    }

    @Test("记录先到、文档后到：等文档到齐再写，不留半截文件")
    func blobArrivesLater() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        a.write("p1", "notes.md", "内容")
        try await a.sync()
        // iCloud 先把记录送到了，文档还在路上
        let files = w.shared.appendingPathComponent("files"), parked = w.base.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: files, to: parked)
        let r1 = try await b.sync()
        #expect(r1.created == ["p1"])
        #expect(r1.pending == 1)
        #expect(b.read("p1", "notes.md") == nil)
        try? FileManager.default.removeItem(at: files)
        try FileManager.default.moveItem(at: parked, to: files)
        let r2 = try await b.sync()
        #expect(r2.pending == 0 && r2.docsWritten == 1)
        #expect(b.read("p1", "notes.md") == "内容")
        // 内容对不上的文件（没传完）不会被写进文献库
        a.write("p1", "notes.md", "新内容")
        try await a.sync()
        let blob = a.folder.blob(SyncHash.hex(Data("新内容".utf8)), name: "notes.md")
        try Data("新".utf8).write(to: blob)
        let r3 = try await b.sync()
        #expect(r3.pending == 1)
        #expect(b.read("p1", "notes.md") == "内容")
        try Data("新内容".utf8).write(to: blob)
        try await b.sync()
        #expect(b.read("p1", "notes.md") == "新内容")
        #expect(b.copies("p1").isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: b.store.files(for: "p1").dir.path).filter { $0.hasPrefix(".sync-") }
        #expect(leftovers.isEmpty)
    }

    @Test("同步文件夹里的坏数据：读不懂的、名字不对的、想写到别处的，一律不理")
    func hostileRecords() async throws {
        let w = World()
        let a = w.mac("A")
        a.add("p1") { $0.rating = 2 }
        try await a.sync()
        let f = a.folder
        let t = Int64(w.clock.now.timeIntervalSince1970 * 1000) + 100_000
        try SyncFolder.write(Data("{ not json".utf8), to: f.paperRecord(device: "bad1", paper: "p1"))
        try SyncFolder.write(Data(), to: f.paperRecord(device: "bad1", paper: "p9"))
        // 文件名和里面写的编号对不上
        var r = SyncRecord()
        r.created = stamp(t, "bad2")
        r.set(SyncMap.fields, "title", SyncEntry(v: .string("Injected"), s: stamp(t, "bad2")))
        r.set(SyncMap.fields, "origin", SyncEntry(v: .string("local"), s: stamp(t, "bad2")))
        try plant(f, device: "bad2", paper: "p1", r, file: "other")
        // 想改本机才有的字段、想写别的文件
        var evil = SyncRecord()
        evil.set(SyncMap.fields, "id", SyncEntry(v: .string("../../evil"), s: stamp(t, "bad3")))
        evil.set(SyncMap.fields, "sourceKind", SyncEntry(v: .string("tarball"), s: stamp(t, "bad3")))
        evil.set(SyncMap.fields, "rating", SyncEntry(v: .string("很多"), s: stamp(t, "bad3")))
        let hash = SyncHash.hex(Data("pwn".utf8))
        try FileManager.default.ensureDirectory(f.blob(hash, name: "x.json").deletingLastPathComponent())
        try Data("pwn".utf8).write(to: f.blob(hash, name: "x.json"))
        for name in ["../../../escape.json", "paper.json", "original.pdf", "sub/notes.md", ".hidden"] {
            evil.set(SyncMap.docs, name, SyncEntry(v: .object(["h": .string(hash), "n": .int(3), "a": .array([])]), s: stamp(t, "bad3")))
        }
        evil.set(SyncMap.docs, "notes.md", SyncEntry(v: .object(["h": .string("../../../etc/passwd"), "n": .int(3)]), s: stamp(t, "bad3")))
        try plant(f, device: "bad3", paper: "p1", evil)
        // 设备目录、论文编号的名字不对
        try plant(f, device: "bad4", paper: "..", r, file: "..evil")
        try SyncFolder.write(Data("x".utf8), to: f.devices.appendingPathComponent(".hidden/papers/p1.json"))

        let before = try FileManager.default.subpathsOfDirectory(atPath: a.home.path).filter { !$0.hasPrefix("state") }.sorted()
        let metaBefore = try Data(contentsOf: a.store.files(for: "p1").metadata)
        for _ in 0..<3 { try await a.sync() }
        let p = try #require(a.papers["p1"])
        #expect(p.id == "p1" && p.sourceKind == nil)
        #expect(p.rating == 0 || p.rating == 2)     // 类型不对的值不会让应用出错
        #expect(p.title == "Paper p1")
        #expect(a.papers.count == 1)
        let after = try FileManager.default.subpathsOfDirectory(atPath: a.home.path).filter { !$0.hasPrefix("state") && !$0.hasSuffix(".bak") }.sorted()
        #expect(after == before.filter { !$0.hasSuffix(".bak") })
        #expect(!FileManager.default.fileExists(atPath: w.base.appendingPathComponent("escape.json").path))
        #expect(a.read("p1", "notes.md") == nil)
        _ = metaBefore
    }

    @Test("别的设备写的值在本机存下来略有不同（去掉了多余空格等）：不会来回改个不停")
    func normalisedValuesSettle() async throws {
        let w = World()
        let a = w.mac("A")
        a.add("p1")
        try await a.sync()
        let t = Int64(w.clock.now.timeIntervalSince1970 * 1000) + 60_000
        var r = SyncRecord()
        r.set(SyncMap.fields, "authors", SyncEntry(v: .array([.string("  Grace   Hopper "), .string("")]), s: stamp(t, "zzz")))
        r.set(SyncMap.fields, "rating", SyncEntry(v: .string("五星"), s: stamp(t, "zzz")))
        r.set(SyncMap.fields, "published", SyncEntry(v: .string("不是日期"), s: stamp(t, "zzz")))
        try plant(a.folder, device: "zzz", paper: "p1", r)
        w.clock.advance(120)
        let r1 = try await a.sync()
        #expect(r1.updated == ["p1"])
        let authors = try #require(a.papers["p1"]?.authors)
        #expect(authors != ["  Grace   Hopper ", ""])
        let plans = a.plans
        let snap = w.snapshot()
        for _ in 0..<3 {
            w.clock.advance(120)
            let r = try await a.sync()
            #expect(r.updated.isEmpty && r.uploaded == 0)
        }
        #expect(a.plans == plans)
        #expect(w.snapshot() == snap)
        // 本机的记录里留着对方原来的值，没有换成本机整理后的
        let mine = try JSONDecoder().decode(SyncRecordFile.self, from: Data(contentsOf: a.folder.paperRecord(device: a.device, paper: "p1")))
        #expect(mine.record.entry(SyncMap.fields, "authors")?.s.device == "zzz")
        // 之后在本机认真改，照常生效
        a.edit("p1") { $0.authors = ["Grace Hopper", "Ada Lovelace"] }
        let r2 = try await a.sync()
        #expect(r2.uploaded == 1)
        let mine2 = try JSONDecoder().decode(SyncRecordFile.self, from: Data(contentsOf: a.folder.paperRecord(device: a.device, paper: "p1")))
        #expect(mine2.record.entry(SyncMap.fields, "authors")?.s.device == a.device)
    }

    @Test("更新版本的应用写的、这个版本不认识的内容：原样留着，不会被弄丢")
    func unknownContentSurvives() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        let t = Int64(w.clock.now.timeIntervalSince1970 * 1000) + 1000
        var r = SyncRecord()
        r.set(SyncMap.fields, "futureField", SyncEntry(v: .string("新功能"), s: stamp(t, "new")))
        r.set("futureMap", "k", SyncEntry(v: .object(["x": .int(1)]), s: stamp(t, "new")))
        r.set(SyncMap.docs, "future.bin", SyncEntry(v: .object(["h": .string(SyncHash.hex(Data("f".utf8))), "n": .int(1)]), s: stamp(t, "new")))
        try plant(a.folder, device: "new", paper: "p1", r)
        try await w.settle([a, b], rounds: 2)
        a.edit("p1") { $0.rating = 4 }
        b.edit("p1") { $0.tags = ["x"] }
        try await w.settle([a, b], rounds: 2)
        for m in [a, b] {
            let file = try JSONDecoder().decode(SyncRecordFile.self, from: Data(contentsOf: m.folder.paperRecord(device: m.device, paper: "p1")))
            #expect(file.record.value(SyncMap.fields, "futureField") == .string("新功能"))
            #expect(file.record.value("futureMap", "k") == .object(["x": .int(1)]))
            #expect(file.record.entry(SyncMap.docs, "future.bin")?.s.device == "new")
            #expect(m.papers["p1"]?.rating == 4 && m.papers["p1"]?.tags == ["x"])
        }
        // 更新格式的同步文件夹：整个停下来，不去改
        let format = w.shared.appendingPathComponent("format.json")
        try Data("{\"format\":99,\"app\":\"Paper Reader\"}".utf8).write(to: format)
        await #expect(throws: SyncError.self) { try await a.sync() }
    }

    @Test("本机的同步状态丢了：从同步文件夹重建，不重复、不丢、不误删")
    func stateLoss() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<6 { a.add("p\(i)") { $0.rating = i % 5; $0.tags = ["t\(i)"] } }
        a.write("p1", "notes.md", "笔记")
        try await w.settle([a, b], rounds: 2)
        b.edit("p2") { $0.rating = 5 }
        try await w.settle([a, b], rounds: 2)
        let records = try FileManager.default.contentsOfDirectory(at: b.folder.papers(b.device), includingPropertiesForKeys: nil)
        let before = Dictionary(uniqueKeysWithValues: try records.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        let content0 = content(b)
        try FileManager.default.removeItem(at: b.stateDir.appendingPathComponent("state.json"))
        b.restart()
        let r = try await b.sync()
        #expect(r.first)
        #expect(r.created.isEmpty && r.deleted.isEmpty && r.updated.isEmpty && r.conflicts.isEmpty)
        #expect(content(b) == content0)
        for u in records { #expect(try Data(contentsOf: u) == before[u.lastPathComponent], "\(u.lastPathComponent)") }
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.papers["p2"]?.rating == 5)
        #expect(a.trashed.isEmpty && b.trashed.isEmpty)
        #expect(a.copies("p1").isEmpty && b.copies("p1").isEmpty)
        // 第一次同步前留了底
        let backups = try FileManager.default.contentsOfDirectory(atPath: b.stateDir.path).filter { $0.hasPrefix("backup-") }
        #expect(!backups.isEmpty)
    }

    @Test("同步到一半应用被强制退出（文献库已经改了、状态没记下）：下次接着来，不报错、不重复、不留副本")
    func interruptedRound() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<8 { a.add("p\(i)") { $0.rating = 1 } }
        a.write("p0", "notes.md", "v1")
        try await w.settle([a, b], rounds: 1)
        let stateFile = b.stateDir.appendingPathComponent("state.json")
        let saved = try Data(contentsOf: stateFile)
        for i in 1..<6 { a.delete("p\(i)") }
        a.write("p0", "notes.md", "v2")
        a.edit("p6") { $0.rating = 5 }
        a.add("p9")
        try await a.sync()
        try await b.sync()
        #expect(b.papers.count == 4 && b.read("p0", "notes.md") == "v2")
        // B 的这一轮其实没记下来
        try saved.write(to: stateFile)
        b.restart()
        let r = try await b.sync()
        #expect(r.created.isEmpty && r.deleted.isEmpty && r.conflicts.isEmpty && r.needsDeleteConfirmation.isEmpty)
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.copies("p0").isEmpty && b.copies("p0").isEmpty)
        #expect(a.papers.count == 4 && a.trashed.isEmpty)
        #expect(a.read("p0", "notes.md") == "v2" && a.papers["p6"]?.rating == 5)
    }

    @Test("第一次同步还没做完就退出：什么都不写，留给下次")
    func quitBeforeFirstSync() async throws {
        let w = World()
        let a = w.mac("A")
        a.add("p1")
        let r = try await a.sync(exportOnly: true)
        #expect(r.uploaded == 0 && r.first)
        #expect(w.snapshot().isEmpty)
        #expect(try await a.sync().uploaded == 2)
    }

    @Test("阅读位置变得很勤：隔一阵才写出一次，退出前一定写出")
    func readingPositionIsThrottled() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        w.clock.advance(120)
        a.edit("p1") { $0.lastPage = ["original": 3]; $0.readProgress = 0.1 }
        #expect(try await a.sync().uploaded == 1)
        w.clock.advance(5)
        a.edit("p1") { $0.lastPage = ["original": 4]; $0.readProgress = 0.2 }
        #expect(try await a.sync().uploaded == 0)
        // 同时改的评分不受限制
        a.edit("p1") { $0.rating = 3 }
        #expect(try await a.sync().uploaded == 1)
        try await b.sync()
        #expect(b.papers["p1"]?.rating == 3 && b.papers["p1"]?.lastPage == ["original": 3])
        w.clock.advance(60)
        #expect(try await a.sync().uploaded == 1)
        try await b.sync()
        #expect(b.papers["p1"]?.lastPage == ["original": 4])
        // 退出应用前的那一轮：不等
        a.edit("p1") { $0.lastPage = ["original": 9] }
        #expect(try await a.sync(exportOnly: true).uploaded == 1)
        try await b.sync()
        #expect(b.papers["p1"]?.lastPage == ["original": 9])
        // 别处的阅读位置不会盖掉本机刚翻到的
        b.edit("p1") { $0.lastPage = ["original": 12] }
        w.clock.advance(1)
        a.edit("p1") { $0.lastPage = ["original": 10] }
        try await w.settle([b, a], rounds: 2)
        #expect(a.papers["p1"]?.lastPage == ["original": 10] && b.papers["p1"]?.lastPage == ["original": 10])
    }

    @Test("正在输入的笔记：停下来一会儿才写出去；退出前不等")
    func quietPeriod() async throws {
        let w = World()
        let a = w.mac("A", quiet: 15), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        a.write("p1", "notes.md", "正在写")
        let r1 = try await a.sync()
        #expect(r1.deferred == 1 && r1.uploaded == 0)
        w.clock.advance(5)
        a.write("p1", "notes.md", "正在写，又写了一句")
        #expect(try await a.sync().deferred == 1)
        w.clock.advance(20)
        let r2 = try await a.sync()
        #expect(r2.deferred == 0 && r2.uploaded == 1)
        try await b.sync()
        #expect(b.read("p1", "notes.md") == "正在写，又写了一句")
        a.write("p1", "notes.md", "退出前的最后一句")
        #expect(try await a.sync(exportOnly: true).uploaded == 1)
        try await b.sync()
        #expect(b.read("p1", "notes.md") == "退出前的最后一句")
        // 只有最后停下来的那些版本进了同步文件夹
        let blobs = w.snapshot().keys.filter { $0.hasPrefix("files/") }
        #expect(blobs.count == 2)
    }

    @Test("任务正在改写的内容先不同步，任务结束后再同步")
    func busyContentWaits() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        a.write("p1", "chat.json", "{\"half\":")
        let r1 = try await a.sync(busy: ["p1": SyncDocs.whileChatting])
        #expect(r1.uploaded == 0)
        // 这期间别的设备的对话也不会写进来打断
        b.write("p1", "chats.json", "[\"B 的归档\"]")
        try await b.sync()
        try await a.sync(busy: ["p1": SyncDocs.whileChatting])
        #expect(a.read("p1", "chats.json") == nil)
        a.write("p1", "chat.json", "{\"half\":false}")
        try await w.settle([a, b], rounds: 2)
        #expect(b.read("p1", "chat.json") == "{\"half\":false}")
        #expect(a.read("p1", "chats.json") == "[\"B 的归档\"]")
    }

    @Test("翻译：翻完才同步；没翻完的半成品不会盖掉别的设备上的译文")
    func translation() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        // A 翻译中：中间结果不往外写
        a.edit("p1") { $0.translation.status = .running; $0.translation.progress = 0.4 }
        a.write("p1", "segments.json", "{\"partial\":true}")
        let busy = ["p1": SyncDocs.whileTranslating]
        #expect(try await a.sync(busy: busy).uploaded == 0)
        // 任务被打断（应用退出）：状态不是完成，仍然不写
        a.restart()
        #expect(try await a.sync().uploaded == 0)
        try await b.sync()
        #expect(b.read("p1", "segments.json") == nil)
        #expect(b.papers["p1"]?.translation.status == TranslationInfo().status)
        // 翻完了
        a.write("p1", "segments.json", "{\"done\":true}")
        a.write("p1", "bilingual.json", "{\"blocks\":[]}")
        a.write("p1", "translated.pdf", "%PDF")
        a.edit("p1") {
            $0.translation.status = .done; $0.translation.progress = 1; $0.translation.mode = .latex
            $0.translation.engine = "xelatex"; $0.translation.totalUnits = 120; $0.translation.updatedAt = a.now
            $0.translation.hasPDF = true; $0.translation.hasBilingual = true; $0.titleZh = "中文标题"
        }
        try await w.settle([a, b], rounds: 2)
        let pb = try #require(b.papers["p1"])
        #expect(pb.translation.status == .done && pb.translation.totalUnits == 120 && pb.translation.mode == .latex)
        #expect(pb.translation.hasBilingual)
        #expect(!pb.translation.hasPDF)         // 译文 PDF 不在这一步同步
        #expect(pb.titleZh == "中文标题")
        #expect(b.read("p1", "bilingual.json") == "{\"blocks\":[]}")
        #expect(b.read("p1", "translated.pdf") == nil)
        #expect(a.papers["p1"]?.translation.hasPDF == true)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        // 排版引擎、因编译保留原文的段数说的是各自那份中文 PDF，不同步：
        // B 用同步来的译文在本机排版一份，不往外写，A 的也不受影响
        #expect(pb.translation.engine == nil && pb.translation.revertedUnits == 0)
        b.edit("p1") { $0.translation.engine = "tectonic"; $0.translation.revertedUnits = 3; $0.translation.hasPDF = true }
        #expect(try await b.sync().uploaded == 0)
        try await w.settle([a, b], rounds: 2)
        #expect(a.papers["p1"]?.translation.engine == "xelatex" && a.papers["p1"]?.translation.revertedUnits == 0)
        #expect(b.papers["p1"]?.translation.engine == "tectonic" && b.papers["p1"]?.translation.revertedUnits == 3)
        #expect(b.papers["p1"]?.translation.hasPDF == true && b.papers["p1"]?.translation.status == .done)
        // B 上重新翻译失败：半成品留在 B，自己的状态是失败，A 的译文不动
        b.edit("p1") { $0.translation.status = .failed; $0.translation.error = "网络错误"; $0.translation.hasBilingual = false }
        b.write("p1", "segments.json", "{\"partial\":\"B\"}")
        try await w.settle([a, b], rounds: 2)
        #expect(a.read("p1", "segments.json") == "{\"done\":true}")
        #expect(a.papers["p1"]?.translation.status == .done)
        #expect(b.papers["p1"]?.translation.status == .failed)
        #expect(b.read("p1", "segments.json") == "{\"partial\":\"B\"}")
        #expect(a.copies("p1").isEmpty && b.copies("p1").isEmpty)
        // B 重新翻完：新的译文传给 A
        b.write("p1", "segments.json", "{\"done\":\"B\"}")
        b.write("p1", "bilingual.json", "{\"blocks\":[\"B\"]}")
        b.edit("p1") { $0.translation = TranslationInfo(); $0.translation.status = .done; $0.translation.mode = .text; $0.translation.totalUnits = 80; $0.translation.updatedAt = b.now }
        try await w.settle([a, b], rounds: 2)
        #expect(a.read("p1", "segments.json") == "{\"done\":\"B\"}")
        #expect(a.papers["p1"]?.translation.totalUnits == 80 && a.papers["p1"]?.translation.mode == .text)
        #expect(a.papers["p1"]?.translation.hasPDF == true)     // A 本机的旧译文 PDF 还在
    }

    /// 两台都有同一版译文（v1）
    private func bothTranslated(_ w: World) async throws -> (Mac, Mac) {
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        a.write("p1", "segments.json", "{\"done\":\"v1\"}")
        a.write("p1", "bilingual.json", "{\"blocks\":[\"v1\"]}")
        a.edit("p1") {
            $0.translation.status = .done; $0.translation.progress = 1; $0.translation.mode = .latex
            $0.translation.totalUnits = 120; $0.translation.updatedAt = a.now; $0.translation.hasBilingual = true
        }
        try await w.settle([a, b], rounds: 2)
        #expect(b.papers["p1"]?.translation.status == .done && b.read("p1", "segments.json") == "{\"done\":\"v1\"}")
        return (a, b)
    }

    @Test("翻译：本机重新翻译没翻完时，别的 Mac 只是重新排版，本机的半成品不会被当成新译文传出去")
    func unfinishedRetranslationStaysLocal() async throws {
        let w = World()
        let (a, b) = try await bothTranslated(w)
        // A 重新翻译，中途失败：手里是半成品
        a.edit("p1") { $0.translation.status = .failed; $0.translation.error = "网络错误"; $0.translation.progress = 0.3 }
        a.write("p1", "segments.json", "{\"partial\":\"A\"}")
        try await w.settle([a, b], rounds: 2)
        #expect(b.read("p1", "segments.json") == "{\"done\":\"v1\"}")
        // B 这时在本机重新排版了一份中文 PDF：译文文字没动，只有完成时间变了
        b.edit("p1") { $0.translation.updatedAt = b.now; $0.translation.hasPDF = true; $0.translation.engine = "xelatex" }
        try await w.settle([a, b], rounds: 3)
        // A 还是“没翻完”，半成品留在 A；B 的译文没有被半成品换掉
        #expect(a.papers["p1"]?.translation.status == .failed)
        #expect(a.papers["p1"]?.translation.error == "网络错误")
        #expect(a.read("p1", "segments.json") == "{\"partial\":\"A\"}")
        #expect(b.read("p1", "segments.json") == "{\"done\":\"v1\"}")
        #expect(b.papers["p1"]?.translation.status == .done)
        #expect(a.copies("p1").isEmpty && b.copies("p1").isEmpty)

        // A 接着翻完：新译文传给 B
        a.write("p1", "segments.json", "{\"done\":\"v2\"}")
        a.write("p1", "bilingual.json", "{\"blocks\":[\"v2\"]}")
        a.edit("p1") {
            $0.translation.status = .done; $0.translation.error = nil; $0.translation.progress = 1
            $0.translation.totalUnits = 130; $0.translation.updatedAt = a.now; $0.translation.hasBilingual = true
        }
        try await w.settle([a, b], rounds: 2)
        #expect(b.read("p1", "segments.json") == "{\"done\":\"v2\"}" && b.read("p1", "bilingual.json") == "{\"blocks\":[\"v2\"]}")
        #expect(b.papers["p1"]?.translation.totalUnits == 130)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
    }

    @Test("翻译：本机没翻完，别的 Mac 翻好了新的一版，文字到了之后本机跟着记成已翻译")
    func remoteTranslationReplacesUnfinishedLocal() async throws {
        let w = World()
        let (a, b) = try await bothTranslated(w)
        a.edit("p1") { $0.translation.status = .failed; $0.translation.error = "网络错误"; $0.translation.progress = 0.3 }
        a.write("p1", "segments.json", "{\"partial\":\"A\"}")
        try await w.settle([a, b], rounds: 2)
        // B 重新翻译了一版
        b.write("p1", "segments.json", "{\"done\":\"v2\"}")
        b.write("p1", "bilingual.json", "{\"blocks\":[\"v2\"]}")
        b.edit("p1") { $0.translation.totalUnits = 90; $0.translation.updatedAt = b.now }
        try await w.settle([a, b], rounds: 3)
        #expect(a.read("p1", "segments.json") == "{\"done\":\"v2\"}" && a.read("p1", "bilingual.json") == "{\"blocks\":[\"v2\"]}")
        #expect(a.papers["p1"]?.translation.status == .done && a.papers["p1"]?.translation.totalUnits == 90)
        #expect(a.papers["p1"]?.translation.error == nil)
        // A 的半成品另存了一份，没有传出去
        #expect(a.copies("p1") == ["{\"partial\":\"A\"}"])
        #expect(b.read("p1", "segments.json") == "{\"done\":\"v2\"}" && b.copies("p1").isEmpty)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
    }

    @Test("总结：文件到了之后，另一台 Mac 上显示为已总结")
    func summaryArrives() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        a.write("p1", "summary.md", "# 精读")
        a.write("p1", "summary_brief.json", "{}")
        a.edit("p1") { $0.summaryStatus = .done; $0.summaryUpdatedAt = a.now; $0.tldr = "一句话" }
        try await a.sync()
        // 文字先到，文件后到
        let files = w.shared.appendingPathComponent("files"), parked = w.base.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: files, to: parked)
        try await b.sync()
        #expect(b.papers["p1"]?.tldr == "一句话" && b.papers["p1"]?.summaryStatus != .done)
        try? FileManager.default.removeItem(at: files)
        try FileManager.default.moveItem(at: parked, to: files)
        try await b.sync()
        #expect(b.papers["p1"]?.summaryStatus == .done)
        #expect(b.read("p1", "summary.md") == "# 精读")
        try await w.settle([a, b], rounds: 1)
        #expect(a.papers["p1"]?.summaryStatus == .done)
    }

    @Test("文件夹：改名、移动、删除、颜色都同步；第一次同步时两边同名的空文件夹不会变成两个")
    func folders() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.editIndex { $0.collections = [PaperCollection(id: "fa", name: "机器人", order: 0), PaperCollection(id: "fa2", name: "只有 A 有", order: 1)] }
        b.editIndex { $0.collections = [PaperCollection(id: "fb", name: "机器人", order: 0), PaperCollection(id: "fb2", name: "B 在用", order: 1)] ; $0.tagColors = ["x": "#111111"] }
        b.add("p1") { $0.collections = ["fb2"] }
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(a.index.collections.map(\.name).sorted() == ["B 在用", "只有 A 有", "机器人"])
        #expect(a.index.collections.first { $0.name == "机器人" }?.id == "fa")
        #expect(a.index.tagColors == ["x": "#111111"])
        // 之后的改动
        a.editIndex { i in
            i.collections[i.collections.firstIndex { $0.id == "fa" }!].name = "具身智能"
            i.collections.removeAll { $0.id == "fa2" }
        }
        b.editIndex { i in
            i.collections[i.collections.firstIndex { $0.id == "fb2" }!].parentId = "fa"
            i.tagColors["x"] = nil; i.tagColors["y"] = "#222222"
        }
        try await w.settle([a, b], rounds: 2)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
        #expect(b.index.collections.map(\.name).sorted() == ["B 在用", "具身智能"])
        #expect(a.index.collections.first { $0.id == "fb2" }?.parentId == "fa")
        #expect(a.index.tagColors == ["y": "#222222"])
        let snap = w.snapshot()
        try await w.settle([a, b], rounds: 1)
        #expect(w.snapshot() == snap)
    }

    @Test("写入前本机又改了：不覆盖，下一轮按两边都改了处理")
    func editDuringRound() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        a.edit("p1") { $0.rating = 2; $0.note = "A" }
        try await a.sync()
        // B 的这一轮算好计划之后、写入之前，用户在 B 上改了评分
        w.clock.advance(10)
        let input = SyncInput(papers: Array(b.papers.values), index: b.index)
        let report = try await b.engine.run(input) { plan in
            b.edit("p1") { $0.rating = 5 }
            var r = plan.resolve(papers: b.papers, index: b.index, files: { b.store.files(for: $0) })
            for p in r.changed { b.save(p) }
            r.applied.deleted = []
            return r.applied
        }
        #expect(report.updated == ["p1"])
        #expect(b.papers["p1"]?.rating == 5 && b.papers["p1"]?.note == "A")
        try await w.settle([a, b], rounds: 2)
        #expect(a.papers["p1"]?.rating == 5 && b.papers["p1"]?.rating == 5)
        #expect(differences(a, b).isEmpty, "\(differences(a, b))")
    }

    @Test("换上去之前本机的笔记刚好被保存了：这一轮不换，下一轮按两边都改了处理，两份内容都留着")
    func docChangedBeforeCommit() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        a.write("p1", "notes.md", "原来的")
        try await w.settle([a, b], rounds: 1)
        a.write("p1", "notes.md", "A 的新版")
        try await a.sync()
        w.clock.advance(10)
        let input = SyncInput(papers: Array(b.papers.values), index: b.index)
        let r = try await b.engine.run(input) { plan in
            b.write("p1", "notes.md", "B 刚写的")
            var applied = SyncApplied()
            for d in plan.docWrites where d.commit(in: b.store.files(for: d.paper)).done { applied.docs.insert(d.paper + "/" + d.name) }
            return applied
        }
        #expect(r.docsWritten == 0 && r.deferred == 1)
        #expect(b.read("p1", "notes.md") == "B 刚写的")
        try await w.settle([a, b], rounds: 2)
        #expect(a.read("p1", "notes.md") == "B 刚写的" && b.read("p1", "notes.md") == "B 刚写的")
        #expect(a.copies("p1") == ["A 的新版"] && b.copies("p1").isEmpty)
        for m in [a, b] {
            let left = try FileManager.default.contentsOfDirectory(atPath: m.store.files(for: "p1").dir.path).filter { $0.hasPrefix(".sync-") }
            #expect(left.isEmpty)
        }
    }

    @Test("文档放进同步文件夹的过程中又被改了：不会留下内容和名字对不上的文件")
    func blobIsVerified() throws {
        let w = World()
        let f = SyncFolder(root: w.shared)
        let file = w.base.appendingPathComponent("notes.md")
        try Data("新内容".utf8).write(to: file)
        let stale = SyncHash.hex(Data("旧内容".utf8))
        #expect(f.storeBlob(from: file, hash: stale, name: "notes.md") == .changed)
        #expect(!FileManager.default.fileExists(atPath: f.blob(stale, name: "notes.md").path))
        let fresh = try #require(SyncHash.file(file))
        #expect(fresh == SyncHash.hex(Data("新内容".utf8)))
        #expect(f.storeBlob(from: file, hash: fresh, name: "notes.md") == .stored)
        #expect(try Data(contentsOf: f.blob(fresh, name: "notes.md")) == Data("新内容".utf8))
        let dir = f.blob(fresh, name: "notes.md").deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".tmp-") }.isEmpty)
    }

    @Test("上次退出前没来得及同步的改动：下次启动时按当时的时间算，不会盖掉之后别处的改动")
    func editsBeforeQuitKeepTheirTime() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        a.add("p1")
        try await w.settle([a, b], rounds: 1)
        // A 改完就断电了（没有同步）；一天后 B 改了同一项；又过一天 A 才重新打开
        a.edit("p1") { $0.rating = 2 }
        w.clock.advance(86400)
        b.edit("p1") { $0.rating = 4 }
        try await b.sync()
        w.clock.advance(86400)
        a.restart()
        try await w.settle([a, b], rounds: 2)
        #expect(a.papers["p1"]?.rating == 4 && b.papers["p1"]?.rating == 4)
    }

    @Test("随机操作：三台设备穿插着改、删、同步、重启，最后内容都一样，之后不再写同步文件夹", arguments: [1, 2, 3, 5, 8, 13, 21, 34, 55, 89])
    func randomConvergence(seed: Int) async throws {
        let w = World()
        let macs = [w.mac("A"), w.mac("B"), w.mac("C")]
        var rng = Rng(seed: UInt64(seed))
        let ids = (0..<6).map { "arxiv-2601.0000\($0)" }
        let docNames = ["notes.md", "chat.json", "annotations.original.json", "summary.md"]
        for step in 0..<320 {
            let m = rng.pick(macs)
            w.clock.advance(Double(rng.int(40)))
            let id = rng.pick(ids)
            switch rng.int(100) {
            case 0..<10:
                if m.papers[id] == nil {
                    let r = rng.int(6), tag = "t\(rng.int(4))"
                    m.add(id) { $0.rating = r; if r > 2 { $0.tags = [tag] } }
                }
            case 10..<28:
                let r = rng.int(6), s = rng.int(3), n = rng.chance(0.3) ? nil : "note \(step)"
                switch rng.int(4) {
                case 0: m.edit(id) { $0.rating = r }
                case 1: m.edit(id) { $0.status = [.unread, .reading, .finished][s] }
                case 2: m.edit(id) { $0.note = n }
                default: m.edit(id) { $0.starred.toggle(); $0.title = "Title \(step)" }
                }
            case 28..<40:
                let tag = "t\(rng.int(5))", folder = "f\(rng.int(3))"
                if rng.chance(0.7) {
                    m.edit(id) { if let i = $0.tags.firstIndex(of: tag) { $0.tags.remove(at: i) } else { $0.tags.append(tag) } }
                } else {
                    m.edit(id) { if let i = $0.collections.firstIndex(of: folder) { $0.collections.remove(at: i) } else { $0.collections.append(folder) } }
                }
            case 40..<48:
                let page = rng.int(30), pos = Double(rng.int(3000)) / 100
                m.edit(id) { $0.lastPage["original"] = page; $0.readingPosition["original"] = pos; $0.readProgress = pos / 30 }
            case 48..<60:
                if m.papers[id] != nil { m.write(id, rng.pick(docNames), "\(m.label) 在第 \(step) 步写的") }
            case 60..<63:
                if m.papers[id] != nil { m.write(id, rng.pick(docNames), nil) }
            case 63..<67:
                m.delete(id)
            case 67..<73:
                let f = "f\(rng.int(3))", name = "文件夹 \(step)", color = rng.chance(0.3) ? nil : "#00\(rng.int(9))000"
                switch rng.int(3) {
                case 0: m.editIndex { i in
                    if let k = i.collections.firstIndex(where: { $0.id == f }) { i.collections[k].name = name } else { i.collections.append(PaperCollection(id: f, name: name, order: step)) }
                }
                case 1: m.editIndex { $0.collections.removeAll { $0.id == f } }
                default: m.editIndex { $0.tagColors["t\(step % 4)"] = color }
                }
            case 73..<76:
                m.restart()
            case 76..<79:
                try await m.sync(exportOnly: true)
            default:
                try await m.syncApproving()
            }
        }
        try await w.settle(macs, rounds: 5)
        for other in macs.dropFirst() {
            let d = differences(macs[0], other)
            #expect(d.isEmpty, "种子 \(seed)：\(d.prefix(4))")
        }
        let snap = w.snapshot()
        for m in macs {
            w.clock.advance(120)
            let r = try await m.sync()
            #expect(r.uploaded == 0 && !r.changedLibrary && r.pending == 0, "种子 \(seed)：\(m.label) 还在写")
        }
        #expect(w.snapshot() == snap, "种子 \(seed)")
    }
}

/// 可以重现的随机数
private struct Rng {
    private var s: UInt64
    init(seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
    mutating func chance(_ p: Double) -> Bool { Double(next() % 10_000) / 10_000 < p }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
}

// MARK: - 双语对照里的插图地址

@Suite struct BilingualPathTests {
    let here = URL(fileURLWithPath: "/Users/b/Library B/papers/arxiv-1706.03762", isDirectory: true)

    @Test func 另一台Mac上的地址换算到本机() {
        let other = "file:///Users/a/PaperReader%20Library/papers/arxiv-1706.03762/source/Figures/model%20arch.png"
        #expect(BilingualExporter.rebase(other, paperDir: here) == "file:///Users/b/Library%20B/papers/arxiv-1706.03762/source/Figures/model%20arch.png")
        // 本机生成的地址换算后不变
        let own = here.appendingPathComponent("source/fig.pdf").absoluteString
        #expect(BilingualExporter.rebase(own, paperDir: here) == own)
    }

    @Test func 论文文件夹以外的地址不要() {
        #expect(BilingualExporter.rebase("file:///etc/passwd", paperDir: here) == nil)
        #expect(BilingualExporter.rebase("https://example.com/papers/arxiv-1706.03762/a.png", paperDir: here) == nil)
        #expect(BilingualExporter.rebase("file:///Users/a/papers/arxiv-1706.03762/source/../../../../../etc/passwd", paperDir: here) == nil)
        // 上级目录恰好和论文同名：认“papers/论文”这一段
        let nested = "file:///Users/a/arxiv-1706.03762/papers/arxiv-1706.03762/source/a.png"
        #expect(BilingualExporter.rebase(nested, paperDir: here) == "file:///Users/b/Library%20B/papers/arxiv-1706.03762/source/a.png")
    }

    @Test func 整份文件的换算() throws {
        let payload: [String: Any] = [
            "version": 1, "blocks": [["id": 1, "t": "p", "en": "Hello", "zh": "你好"]], "macros": [:],
            "images": ["fig1": "file:///Users/a/Lib/papers/arxiv-1706.03762/source/fig1.png", "bad": "file:///private/etc/hosts"],
            "baseURL": "file:///Users/a/Lib/papers/arxiv-1706.03762/source/",
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let out = try #require(JSONSerialization.jsonObject(with: BilingualExporter.localized(data, paperDir: here)) as? [String: Any])
        #expect(out["images"] as? [String: String] == ["fig1": "file:///Users/b/Library%20B/papers/arxiv-1706.03762/source/fig1.png"])
        #expect((out["baseURL"] as? String)?.hasPrefix("file:///Users/b/Library%20B/papers/arxiv-1706.03762/source") == true)
        #expect((out["blocks"] as? [[String: Any]])?.count == 1)

        // 本机生成的文件：原样返回，一个字节都不动
        var own = payload
        own["images"] = ["fig1": here.appendingPathComponent("source/fig1.png").absoluteString]
        own["baseURL"] = here.appendingPathComponent("source", isDirectory: true).absoluteString
        let same = try JSONSerialization.data(withJSONObject: own)
        #expect(BilingualExporter.localized(same, paperDir: here) == same)
    }
}

// MARK: - 文献库很大时

@Suite struct SyncScaleTests {
    /// 应用开着的时候每隔一会儿就同步一轮：没有改动的一轮必须很轻，不能把每篇论文、每份文档重新读一遍
    @Test func 一千篇论文时没有改动的一轮很快() async throws {
        let w = World()
        let a = w.mac("A"), b = w.mac("B")
        for i in 0..<1000 {
            a.add("p\(i)") { p in
                p.tags = ["t\(i % 7)"]
                p.rating = i % 6
            }
            if i % 2 == 0 { a.write("p\(i)", "notes.md", "第 \(i) 篇的笔记") }
            if i % 5 == 0 { a.write("p\(i)", "chat.json", "{\"messages\":[]}") }
        }
        func timed(_ body: () async throws -> Void) async rethrows -> Double {
            let t = Date()
            try await body()
            return Date().timeIntervalSince(t)
        }
        let first = try await timed { try await a.sync() }
        w.clock.advance(120)
        let idle = try await timed { try await a.sync() }
        let join = try await timed { try await b.sync() }
        #expect(b.papers.count == 1000)
        w.clock.advance(120)
        let idleB = try await timed { try await b.sync() }
        a.edit("p5") { $0.rating = 5 }
        w.clock.advance(5)
        let one = try await timed { try await a.sync() }
        let fetch = try await timed { try await b.sync() }
        #expect(b.papers["p5"]?.rating == 5)
        print(String(format: "同步耗时（1000 篇）：第一次 %.2f 秒，没有改动 %.3f 秒，另一台加入 %.2f 秒，另一台没有改动 %.3f 秒，改一篇 %.3f 秒，另一台收到 %.3f 秒", first, idle, join, idleB, one, fetch))
        #expect(idle < 1.5)
        #expect(idleB < 1.5)
        #expect(one < 1.5)
        #expect(fetch < 1.5)
    }
}

// MARK: - iCloud 还没下载到本机的文件

@Suite struct SyncPlaceholderTests {
    /// 较早的系统上，iCloud 里还没下载的文件在本机是 “.名字.icloud” 占位文件：要算作“还在路上”，不能当作没有
    @Test func 占位文件算作还在路上() throws {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("pr-ph-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.ensureDirectory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{}".utf8).write(to: dir.appendingPathComponent("here.json"))
        try Data().write(to: dir.appendingPathComponent(".later.json.icloud"))
        #expect(SyncFolder.availability(of: dir.appendingPathComponent("here.json")) == .ready)
        #expect(SyncFolder.availability(of: dir.appendingPathComponent("later.json")) == .pending)
        #expect(SyncFolder.availability(of: dir.appendingPathComponent("nothing.json")) == .missing)
        #expect(SyncFolder.requestPlaceholders(in: dir) == 1)
    }
}

// MARK: - 路径

@Suite struct SyncPathTests {
    @Test func 字面整理不看磁盘() {
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/a//b/./c/../d/")) == "/a/b/d")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/private/tmp/x")) == "/tmp/x")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/private/var/folders/x")) == "/var/folders/x")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/private/other/x")) == "/private/other/x")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/privatex/tmp")) == "/privatex/tmp")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Paper Reader", isDirectory: true))
                == "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Paper Reader")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/")) == "/")
        #expect(AppPaths.lexicalPath(URL(fileURLWithPath: "/../..")) == "/")
    }

    /// 临时目录的全称带 /private（/private/var/folders/… 或 /private/tmp/…）。
    /// 系统的 standardizedFileURL 只在路径已经存在时才把 /private 去掉：同一个文件夹建好前后是两种写法
    private func longTemp() -> String {
        let tmp = FileManager.default.temporaryDirectory.path
        if tmp.hasPrefix("/private/") { return tmp }
        return ["/var/", "/tmp/"].contains { tmp.hasPrefix($0) } ? "/private" + tmp : tmp
    }

    @Test func 状态目录不随同步文件夹建没建好而变() throws {
        let fm = FileManager.default
        let long = longTemp()
        let name = "pr-key-" + UUID().uuidString
        let root = URL(fileURLWithPath: long, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("lib", isDirectory: true)
        let folder = root.appendingPathComponent("cloud/Paper Reader", isDirectory: true)
        let base = root.appendingPathComponent("base", isDirectory: true)
        let key = { (l: URL, f: URL) in SyncEngine.stateDirectory(base: base, library: l, folder: f).lastPathComponent }
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        #expect(!fm.fileExists(folder))
        let before = key(library, folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(fm.isDirectory(folder))
        let after = key(library, folder)
        #expect(before == after)

        // 同一个位置的另一种写法、多一个斜杠，也是同一份
        if long.hasPrefix("/private/") {
            let short = URL(fileURLWithPath: String(long.dropFirst("/private".count)), isDirectory: true).appendingPathComponent(name, isDirectory: true)
            #expect(key(short.appendingPathComponent("lib"), short.appendingPathComponent("cloud/Paper Reader")) == after)
        }
        #expect(key(URL(fileURLWithPath: library.path + "/"), URL(fileURLWithPath: folder.path + "/./")) == after)
        // 换了文献库或者同步文件夹，就是另一份
        #expect(key(library.appendingPathComponent("x"), folder) != after)
        #expect(key(library, folder.appendingPathComponent("x")) != after)
        #expect(key(folder, library) != after)
    }

    @Test func 文件夹互相套着放能认出来() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pr-place-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("real/lib", isDirectory: true)
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        // 同步文件夹这时都还没建
        #expect(SyncFolder.placement(folder: library.appendingPathComponent("sync"), library: library) == .insideLibrary)
        #expect(SyncFolder.placement(folder: library.appendingPathComponent("a/b/sync"), library: library) == .insideLibrary)
        #expect(SyncFolder.placement(folder: library, library: library) == .insideLibrary)
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("real"), library: library) == .containsLibrary)
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("cloud/Paper Reader"), library: library) == .ok)
        // 名字只是开头一样的不算
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("real/lib2"), library: library) == .ok)
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("rea"), library: library) == .ok)
        // 绕一道符号链接、换成带 /private 的写法，也认得出来
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("real"))
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("link/lib/sync"), library: library) == .insideLibrary)
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("cloud"), library: root.appendingPathComponent("link/lib")) == .ok)
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("real"), library: root.appendingPathComponent("link/lib")) == .containsLibrary)
        let p = library.path
        if p.hasPrefix("/var/") || p.hasPrefix("/tmp/") {
            #expect(SyncFolder.placement(folder: URL(fileURLWithPath: "/private" + p + "/sync"), library: library) == .insideLibrary)
        }
        // 文献库还没建的时候同样能比
        let later = root.appendingPathComponent("later/lib", isDirectory: true)
        #expect(SyncFolder.placement(folder: later.appendingPathComponent("sync"), library: later) == .insideLibrary)
        #expect(SyncFolder.placement(folder: root.appendingPathComponent("later"), library: later) == .containsLibrary)
    }
}

// MARK: - 内容没变就不重写

@Suite struct UnchangedWriteTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-same-" + UUID().uuidString, isDirectory: true)
            .appendingPathComponent("papers/arxiv-1706.03762", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().deletingLastPathComponent()) }

    private func modified(_ url: URL) -> Double {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
    }

    @Test func 键的顺序不同不算改动() throws {
        defer { cleanup() }
        let fm = FileManager.default
        let url = dir.appendingPathComponent("a.json")
        let a = Data(#"{"a":1,"b":{"x":[1,2,3],"y":"好"}}"#.utf8)
        let b = Data(#"{"b":{"y":"好","x":[1,2,3]},"a":1}"#.utf8)     // 内容一样，顺序不同
        let c = Data(#"{"b":{"y":"坏","x":[1,2,3]},"a":1}"#.utf8)     // 一样长，内容不同
        #expect(JSONFile.sameContent(a, b))
        #expect(!JSONFile.sameContent(a, c))
        #expect(!JSONFile.sameContent(a, Data(#"{"a":1,"b":{"x":[1,3,2],"y":"好"}}"#.utf8)))   // 数组的顺序是内容
        #expect(!JSONFile.sameContent(a, Data("不是 JSON".utf8)))

        #expect(try JSONFile.writeIfChanged(a, to: url))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
        #expect(try !JSONFile.writeIfChanged(b, to: url))
        #expect(try Data(contentsOf: url) == a)
        #expect(modified(url) == 1_000_000)
        #expect(try JSONFile.writeIfChanged(c, to: url))
        #expect(try Data(contentsOf: url) == c)
        #expect(modified(url) != 1_000_000)
    }

    @Test func 对照内容只差在另一台Mac的路径时不重写() throws {
        defer { cleanup() }
        let fm = FileManager.default
        let url = dir.appendingPathComponent("bilingual.json")
        // 另一台 Mac 生成、同步过来的
        let other = BilingualExporter.Payload(
            blocks: [BilingualExporter.Block(t: "u", id: 1, kind: "p", en: "Hello", zh: "你好", state: "done", key: "u1")],
            macros: ["\\R": "\\mathbb{R}", "\\E": "\\mathbb{E}"],
            images: ["fig1": "file:///Users/a/Lib/papers/arxiv-1706.03762/source/./Figures/fig1.png", "fig2": "file:///Users/a/Lib/papers/arxiv-1706.03762/source/fig2.pdf"],
            baseURL: "file:///Users/a/Lib/papers/arxiv-1706.03762/source/")
        let synced = try JSONEncoder().encode(other)
        try synced.write(to: url)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)

        // 本机重新编译出来的：内容一样，路径是本机的
        var mine = other
        let source = dir.appendingPathComponent("source", isDirectory: true)
        mine.images = ["fig1": source.absoluteString + "./Figures/fig1.png", "fig2": source.absoluteString + "fig2.pdf"]
        mine.baseURL = source.absoluteString
        BilingualExporter.write(mine, to: url)
        #expect(try Data(contentsOf: url) == synced)
        #expect(modified(url) == 1_000_000)

        // 译文真的变了：写，路径是本机的
        mine.blocks[0].zh = "您好"
        BilingualExporter.write(mine, to: url)
        let now = try JSONDecoder().decode(BilingualExporter.Payload.self, from: Data(contentsOf: url))
        #expect(now.blocks[0].zh == "您好")
        #expect(now.baseURL == mine.baseURL)

        // 图多了一张、交叉引用的编号变了：也写
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
        mine.images["fig3"] = source.absoluteString + "fig3.png"
        BilingualExporter.write(mine, to: url)
        #expect(modified(url) != 1_000_000)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
        mine.labels = ["fig:arch": "2"]
        BilingualExporter.write(mine, to: url)
        #expect(modified(url) != 1_000_000)
        // 再写一遍同样的：不动
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
        BilingualExporter.write(mine, to: url)
        #expect(modified(url) == 1_000_000)
    }
}
