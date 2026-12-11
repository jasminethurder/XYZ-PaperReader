import CryptoKit
import Foundation

// 多台 Mac 之间同步用的数据结构。
//
// 每台设备只写自己的记录文件，读的时候把所有设备的记录合并起来：
// 每一项（一个字段、一个标签、一份文档）都带一个时间戳，时间戳大的生效。
// 合并不分先后、可以重复，所以不管 iCloud 以什么顺序把文件送到，各台设备最后得到的结果一样。

/// 任意 JSON 值：记录里保存的字段值
public indirect enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int64.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([JSONValue].self) { self = .array(v); return }
        self = .object(try c.decode([String: JSONValue].self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

public extension JSONValue {
    /// 把任意可编码的值转成 JSON 值（日期写成 ISO 8601，和 paper.json 一致）
    static func from<T: Encodable>(_ value: T) -> JSONValue? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(type, from: data)
    }

    var object: [String: JSONValue]? { if case .object(let o) = self { return o } else { return nil } }
    var string: String? { if case .string(let s) = self { return s } else { return nil } }
    var array: [JSONValue]? { if case .array(let a) = self { return a } else { return nil } }
    var integer: Int64? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int64(exactly: v)
        default: return nil
        }
    }

    /// 键按字典序排好的 JSON：同样的内容总是同样的字节
    var canonical: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data()
    }

    /// 内容摘要：只用来在本机判断“这个值变了没有”
    var digest: String { SyncHash.hex(canonical, bytes: 16) }

    /// 没有值（字段不存在）时的摘要
    static let absentDigest = "-"
    static func digest(_ v: JSONValue?) -> String { v?.digest ?? absentDigest }
}

public enum SyncHash {
    public static func hex(_ data: Data, bytes: Int = 32) -> String {
        SHA256.hash(data: data).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// 文件内容的 SHA-256（分块读，大文件也不会整个读进内存）
    public static func file(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        while true {
            let chunk: Data?
            do { chunk = try h.read(upToCount: 1 << 20) } catch { return nil }
            // 读到末尾时返回空
            guard let chunk, !chunk.isEmpty else { break }
            sha.update(data: chunk)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func isHash(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }
    }
}

/// 一次改动的时间戳：毫秒时间、同一毫秒内的序号、哪台设备。大的生效
public struct SyncStamp: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var time: Int64
    public var count: Int
    public var device: String

    public init(time: Int64, count: Int = 0, device: String) {
        self.time = time
        self.count = count
        self.device = device
    }

    public static func < (a: SyncStamp, b: SyncStamp) -> Bool {
        if a.time != b.time { return a.time < b.time }
        if a.count != b.count { return a.count < b.count }
        return a.device < b.device
    }

    public var description: String { "\(time).\(count).\(device)" }

    public init?(_ text: String) {
        let parts = text.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let t = Int64(parts[0]), let c = Int(parts[1]), !parts[2].isEmpty else { return nil }
        self.init(time: t, count: c, device: String(parts[2]))
    }

    /// 一定比 `previous` 晚的时间戳：在看到 `previous` 之后做的改动用它，两台设备的时钟差一点也不会被旧值盖回去
    public static func next(after previous: SyncStamp?, time: Int64, device: String) -> SyncStamp {
        guard let p = previous, p.time >= time else { return SyncStamp(time: time, device: device) }
        return SyncStamp(time: p.time, count: p.count + 1, device: device)
    }

    public static func later(_ a: SyncStamp?, _ b: SyncStamp?) -> SyncStamp? {
        guard let a else { return b }
        guard let b else { return a }
        return max(a, b)
    }
}

extension SyncStamp: Codable {
    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let s = SyncStamp(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "时间戳格式不对：\(text)"))
        }
        self = s
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// 一项内容和它的时间戳。`v` 为空表示这一项被去掉了
public struct SyncEntry: Codable, Hashable, Sendable {
    public var v: JSONValue?
    public var s: SyncStamp

    public init(v: JSONValue?, s: SyncStamp) {
        self.v = v
        self.s = s
    }
}

/// 一篇论文（或整个文献库的分类信息）的同步记录
public struct SyncRecord: Codable, Hashable, Sendable {
    /// 最近一次加入文献库的时间
    public var created: SyncStamp?
    /// 最近一次删除的时间；比 `created` 晚就是已删除
    public var deleted: SyncStamp?
    /// 分组（fields、tags、docs…）→ 键 → 内容。不认识的分组原样保留，新版本加的内容不会被旧版本弄丢
    public var maps: [String: [String: SyncEntry]] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey { case created, deleted, maps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        created = try c.decodeIfPresent(SyncStamp.self, forKey: .created)
        deleted = try c.decodeIfPresent(SyncStamp.self, forKey: .deleted)
        maps = try c.decodeIfPresent([String: [String: SyncEntry]].self, forKey: .maps) ?? [:]
    }

    public var isAlive: Bool {
        guard let created else { return false }
        guard let deleted else { return true }
        return created > deleted
    }

    /// 删除之前的内容不算数
    public func entry(_ map: String, _ key: String) -> SyncEntry? {
        guard let e = maps[map]?[key] else { return nil }
        if let d = deleted, e.s <= d { return nil }
        return e
    }

    public func value(_ map: String, _ key: String) -> JSONValue? { entry(map, key)?.v }

    public func keys(_ map: String) -> [String] {
        guard let m = maps[map] else { return [] }
        guard let d = deleted else { return Array(m.keys) }
        return m.filter { $0.value.s > d }.map(\.key)
    }

    public mutating func set(_ map: String, _ key: String, _ entry: SyncEntry) {
        maps[map, default: [:]][key] = entry
    }

    /// 并入另一份记录：每一项取时间戳大的。返回有没有变化
    @discardableResult
    public mutating func merge(_ other: SyncRecord) -> Bool {
        var changed = false
        if let c = other.created, created.map({ c > $0 }) ?? true { created = c; changed = true }
        if let d = other.deleted, deleted.map({ d > $0 }) ?? true { deleted = d; changed = true }
        for (name, entries) in other.maps {
            for (key, theirs) in entries {
                if let mine = maps[name]?[key], mine.s >= theirs.s { continue }
                if let d = deleted, theirs.s <= d { continue }
                maps[name, default: [:]][key] = theirs
                changed = true
            }
        }
        if prune() { changed = true }
        return changed
    }

    /// 去掉删除之前的内容（它们再也不会生效）
    @discardableResult
    public mutating func prune() -> Bool {
        guard let d = deleted else { return false }
        var changed = false
        for (name, entries) in maps {
            let kept = entries.filter { $0.value.s > d }
            if kept.count != entries.count {
                maps[name] = kept.isEmpty ? nil : kept
                changed = true
            }
        }
        return changed
    }

    public var digest: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return SyncHash.hex((try? e.encode(self)) ?? Data(), bytes: 16)
    }
}

/// 写在同步文件夹里的记录文件
public struct SyncRecordFile: Codable, Sendable {
    public var format: Int
    public var id: String
    public var record: SyncRecord

    public init(id: String, record: SyncRecord) {
        self.format = SyncFolder.formatVersion
        self.id = id
        self.record = record
    }
}
