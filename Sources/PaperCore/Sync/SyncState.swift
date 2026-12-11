import Foundation

/// 这台 Mac 在同步里的身份。存在应用支持目录里（不在文献库里），所以把文献库整个复制到另一台 Mac 也不会出现两台设备用同一个编号。
public struct SyncIdentity: Codable, Sendable, Equatable {
    public var id: String
    /// 本机硬件标识的摘要：用迁移助理把整个账户搬到新 Mac 后，这里对不上，就换一个新编号
    public var host: String

    public init(id: String, host: String) {
        self.id = id
        self.host = host
    }

    public static func hostDigest() -> String {
        var uuid = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&uuid, &wait) == 0 else { return "unknown" }
        return SyncHash.hex(Data(uuid) + Data("paper-reader-sync".utf8), bytes: 8)
    }

    static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
    }

    /// 读出本机的编号；没有、或者是从别的 Mac 搬来的，就新建一个。返回的第二项表示是不是新建的
    public static func load(dir: URL, host: String = SyncIdentity.hostDigest()) -> (identity: SyncIdentity, isNew: Bool) {
        let url = dir.appendingPathComponent("device.json")
        if let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(SyncIdentity.self, from: data),
           old.host == host, SyncFolder.isSafeName(old.id) {
            return (old, false)
        }
        let fresh = SyncIdentity(id: newID(), host: host)
        try? FileManager.default.ensureDirectory(dir)
        if let data = try? JSONEncoder().encode(fresh) { try? data.write(to: url, options: .atomic) }
        return (fresh, true)
    }
}

struct SyncDocStat: Codable, Hashable, Sendable {
    /// 大小
    var n: Int64
    /// 修改时间（纳秒）
    var m: Int64
    /// 内容的 SHA-256
    var h: String
}

/// 一个文件的大小和修改时间（纳秒）：用来判断“这个文件从上次看到之后变没变”
public struct SyncFileStat: Codable, Hashable, Sendable {
    public var n: Int64
    public var m: Int64

    public init(n: Int64, m: Int64) {
        self.n = n
        self.m = m
    }

    /// 文件不存在时为空
    public static func of(_ url: URL) -> SyncFileStat? {
        var u = url
        u.removeAllCachedResourceValues()
        guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]), v.isRegularFile == true else { return nil }
        return SyncFileStat(n: Int64(v.fileSize ?? 0), m: Int64((v.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1_000_000_000))
    }
}

/// 这台设备记住的同步状态（应用支持目录里，丢了也能从同步文件夹和文献库重建）
struct SyncLocalState: Codable, Sendable {
    static let currentVersion = 1
    var version = SyncLocalState.currentVersion
    var device = ""
    /// 合并后的记录：论文编号 → 记录
    var papers: [String: SyncRecord] = [:]
    var library = SyncRecord()
    /// 上次看到的本机内容的摘要：论文 → "分组/键" → 摘要。和现在不一样就是本机改过
    var seen: [String: [String: String]] = [:]
    /// 记录里的值已经写进本机、但本机存下来的样子略有不同时，记下那个记录值的摘要，免得每一轮都重写
    var applied: [String: [String: String]] = [:]
    var librarySeen: [String: String] = [:]
    var libraryApplied: [String: String] = [:]
    /// 上一轮在本机文献库里的论文
    var present: Set<String> = []
    /// 整篇论文同步内容的摘要：没变就不逐项比较
    var paperDigest: [String: String] = [:]
    /// 还有记录里的改动没写进本机的论文（下一轮继续）
    var unsettled: Set<String> = []
    var docStat: [String: [String: SyncDocStat]] = [:]
    /// 这台设备自己写出去的文档版本：论文 → 文档名 → 内容摘要。别的设备的版本要换掉它时，据此判断要不要留一份副本
    var authored: [String: [String: String]] = [:]
    /// 上次写到同步文件夹的记录摘要（空编号 = 文献库记录）
    var exported: [String: String] = [:]
    /// 别的设备的记录文件上次合并时的大小和时间："设备/文件名"
    var remote: [String: SyncFileStat] = [:]
    /// 从别的设备同步来的论文（原文可能还没下载，下载后也不自动翻译）
    var remoteOrigin: Set<String> = []
    /// 上次写出阅读位置的时间（毫秒）
    var volatileAt: [String: Int64] = [:]
    /// 用户已经同意在本机删除的论文
    var approvedDeletes: Set<String> = []
    var deviceInfoAt: Int64 = 0
    /// 上一轮同步的时间（毫秒）：这之后发现的改动不会早于它
    var lastRoundAt: Int64 = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decode(T.self, forKey: k)) ?? def }
        version = v(.version, 0)
        device = v(.device, "")
        papers = v(.papers, [:])
        library = v(.library, SyncRecord())
        seen = v(.seen, [:])
        applied = v(.applied, [:])
        librarySeen = v(.librarySeen, [:])
        libraryApplied = v(.libraryApplied, [:])
        present = v(.present, [])
        paperDigest = v(.paperDigest, [:])
        unsettled = v(.unsettled, [])
        docStat = v(.docStat, [:])
        authored = v(.authored, [:])
        exported = v(.exported, [:])
        remote = v(.remote, [:])
        remoteOrigin = v(.remoteOrigin, [])
        volatileAt = v(.volatileAt, [:])
        approvedDeletes = v(.approvedDeletes, [])
        deviceInfoAt = v(.deviceInfoAt, 0)
        lastRoundAt = v(.lastRoundAt, 0)
    }
}

/// 用户主动删除的论文。删除时立刻记下来（单独一个小文件），下一轮同步变成删除记录；
/// 论文只是从文献库里不见了（文件夹读不到、被手动移走）不会走到这里，也就不会被同步成删除。
public enum SyncJournal {
    static func url(_ dir: URL) -> URL { dir.appendingPathComponent("deleted.json") }

    public static func load(dir: URL) -> [String: Int64] {
        guard let data = try? Data(contentsOf: url(dir)) else { return [:] }
        return (try? JSONDecoder().decode([String: Int64].self, from: data)) ?? [:]
    }

    static func save(_ entries: [String: Int64], dir: URL) {
        let u = url(dir)
        if entries.isEmpty { try? FileManager.default.removeItem(at: u); return }
        try? FileManager.default.ensureDirectory(dir)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: u, options: .atomic) }
    }

    private static let lock = NSLock()

    public static func recordDeleted(_ ids: [String], at date: Date = Date(), dir: URL) {
        lock.lock(); defer { lock.unlock() }
        var all = load(dir: dir)
        let t = Int64(date.timeIntervalSince1970 * 1000)
        for id in ids { all[id] = t }
        save(all, dir: dir)
    }

    static func remove(_ ids: Set<String>, dir: URL) {
        guard !ids.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var all = load(dir: dir)
        for id in ids { all[id] = nil }
        save(all, dir: dir)
    }
}
