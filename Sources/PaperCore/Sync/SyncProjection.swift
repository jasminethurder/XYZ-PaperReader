import Foundation

/// 记录里的分组名
public enum SyncMap {
    // 论文
    public static let fields = "fields"
    public static let tags = "tags"
    public static let collections = "collections"
    public static let lastPage = "lastPage"
    public static let readingPosition = "readingPosition"
    public static let docs = "docs"
    // 文献库
    public static let folders = "folders"
    public static let tagColors = "tagColors"
    public static let smartCollections = "smartCollections"
}

/// 论文、分类信息和同步记录之间的转换：哪些内容同步，哪些只属于本机
public enum SyncProjection {
    public typealias Values = [String: [String: JSONValue]]
    /// 值为空 = 去掉这一项
    public typealias Changes = [String: [String: JSONValue?]]

    /// paper.json 里逐项同步的字段
    public static let paperFields: [String] = [
        "origin", "arxivId", "arxivVersion", "title", "titleZh", "authors", "abstract", "abstractZh", "categories", "primaryCategory",
        "published", "updated", "comment", "journalRef", "doi", "addedAt", "lastOpenedAt", "starred", "status", "rating",
        "bilingualAnchor", "readerMode", "readProgress", "summaryUpdatedAt", "tldr", "note", "sourceURL", "publication", "coverVariant",
    ]
    /// 另外处理的字段：标签和文件夹按项合并，阅读位置按文档合并，翻译只同步结果
    public static let structuredFields: Set<String> = ["tags", "collections", "lastPage", "readingPosition", "translation"]
    /// 只属于本机：任务进行到哪、源码在不在本机
    public static let localOnlyFields: Set<String> = ["id", "sourceKind", "summaryStatus"]

    /// 翻译完成后同步的信息。进度、出错信息、译文文件在不在本机不同步；
    /// 排版引擎、因编译问题保留原文的段数说的是本机编译出的那份中文 PDF，也各记各的
    static let translationFacts = ["mode", "model", "totalUnits", "failedUnits", "updatedAt"]
    public static let translationKey = "translation"

    /// 本机没有这一项时不当作“被去掉了”（翻译重跑、失败时，别的设备上已有的译文不受影响）
    public static func isSticky(map: String, key: String) -> Bool { map == SyncMap.fields && key == translationKey }

    /// 阅读时一直在变的内容，写出去的频率单独限制
    public static func isVolatile(map: String, key: String) -> Bool {
        if map == SyncMap.lastPage || map == SyncMap.readingPosition { return true }
        return map == SyncMap.fields && ["readProgress", "bilingualAnchor", "lastOpenedAt"].contains(key)
    }

    /// 一篇刚加进来、还没动过的论文各项的值
    private static let blank: Values = {
        var v = values(of: Paper(id: "blank", origin: .local, title: ""))
        for k in ["origin", "title", "addedAt"] { v[SyncMap.fields]?[k] = nil }
        return v
    }()

    /// 这一项是不是还保持着新论文的默认值（没评分、未读、没有标签…）
    public static func isDefault(map: String, key: String, value: JSONValue?) -> Bool {
        guard let value else { return true }
        // 加入时间：两台 Mac 各自加了同一篇时，不让后加的那台改掉原来的
        if map == SyncMap.fields, key == "addedAt" { return true }
        return blank[map]?[key] == value
    }

    static func number(_ d: Double) -> JSONValue {
        if let i = Int64(exactly: d) { return .int(i) }
        return .double(d)
    }

    // MARK: 论文

    public static func values(of paper: Paper) -> Values {
        guard let obj = JSONValue.from(paper)?.object else { return [:] }
        var fields: [String: JSONValue] = [:]
        for k in paperFields { if let v = obj[k] { fields[k] = v } }
        if let t = obj[translationKey]?.object, t["status"]?.string == JobStatus.done.rawValue {
            var facts: [String: JSONValue] = ["status": .string(JobStatus.done.rawValue)]
            for k in translationFacts { if let v = t[k] { facts[k] = v } }
            fields[translationKey] = .object(facts)
        }
        var out: Values = [SyncMap.fields: fields]
        out[SyncMap.tags] = Dictionary(paper.tags.map { ($0, JSONValue.bool(true)) }, uniquingKeysWith: { a, _ in a })
        out[SyncMap.collections] = Dictionary(paper.collections.map { ($0, JSONValue.bool(true)) }, uniquingKeysWith: { a, _ in a })
        out[SyncMap.lastPage] = paper.lastPage.mapValues { .int(Int64($0)) }
        // 缩放比例跟窗口大小有关，各台 Mac 自己记
        out[SyncMap.readingPosition] = paper.readingPosition.filter { !$0.key.hasPrefix("zoom.") && $0.value.isFinite }.mapValues(number)
        return out
    }

    /// 把改动写进一篇论文。本机独有的字段不动
    public static func apply(_ changes: Changes, to paper: Paper) -> Paper? {
        guard var obj = JSONValue.from(paper)?.object else { return nil }
        for (key, value) in changes[SyncMap.fields] ?? [:] {
            if key == translationKey {
                guard let facts = value?.object else { continue }
                var t = obj[translationKey]?.object ?? [:]
                for (k, v) in facts { t[k] = v }
                // 译文是别的设备翻好的：本机上次没翻完留下的进度和报错不再显示
                t["progress"] = .int(1)
                t["stage"] = nil
                t["error"] = nil
                obj[translationKey] = .object(t)
            } else if paperFields.contains(key) {
                obj[key] = value
            }
        }
        if let c = changes[SyncMap.tags] { obj["tags"] = .array(mergeList(paper.tags, c).map(JSONValue.string)) }
        if let c = changes[SyncMap.collections] { obj["collections"] = .array(mergeList(paper.collections, c).map(JSONValue.string)) }
        if let c = changes[SyncMap.lastPage] {
            var m = obj["lastPage"]?.object ?? [:]
            for (k, v) in c { m[k] = v }
            obj["lastPage"] = .object(m)
        }
        if let c = changes[SyncMap.readingPosition] {
            var m = obj["readingPosition"]?.object ?? [:]
            for (k, v) in c where !k.hasPrefix("zoom.") { m[k] = v }
            obj["readingPosition"] = .object(m)
        }
        obj["id"] = .string(paper.id)
        return JSONValue.object(obj).decode(Paper.self)
    }

    /// 用记录里的内容新建一篇论文（另一台设备加进来的）。记录还不完整时返回空
    public static func makePaper(id: String, values: Values) -> Paper? {
        guard let f = values[SyncMap.fields], f["title"] != nil,
              let origin = f["origin"]?.string.flatMap(PaperOrigin.init(rawValue:)) else { return nil }
        let blank = Paper(id: id, origin: origin, title: "")
        return apply(values.mapValues { $0.mapValues(Optional.some) }, to: blank)
    }

    static func isOn(_ v: JSONValue?) -> Bool {
        switch v {
        case .none, .some(.null), .some(.bool(false)): return false
        default: return true
        }
    }

    /// 原来的顺序不变，去掉被删的，新加的排在后面
    static func mergeList(_ list: [String], _ changes: [String: JSONValue?]) -> [String] {
        var out = list.filter { changes[$0].map { isOn($0) } ?? true }
        let have = Set(out)
        out += changes.filter { isOn($0.value) && !have.contains($0.key) }.map(\.key).sorted()
        return out
    }

    /// 由本机文件决定的状态：译文、总结在不在这台 Mac 上
    public static func localize(_ p: inout Paper, files: PaperFiles) {
        let fm = FileManager.default
        if p.translation.status == .done {
            p.translation.hasBilingual = fm.fileExists(atPath: files.bilingual.path)
            p.translation.hasPDF = fm.fileExists(atPath: files.translatedPDF.path)
        }
        if p.summaryStatus != .running {
            let has = fm.fileExists(atPath: files.summary.path)
            if has, p.summaryStatus != .done { p.summaryStatus = .done }
            if !has, p.summaryStatus == .done { p.summaryStatus = .none }
        }
    }

    // MARK: 文件夹、标签颜色、智能分类

    public static func values(of index: LibraryIndex) -> Values {
        var out: Values = [SyncMap.folders: [:], SyncMap.tagColors: [:], SyncMap.smartCollections: [:]]
        for c in index.collections { if let v = JSONValue.from(c) { out[SyncMap.folders]?[c.id] = v } }
        for (tag, hex) in index.tagColors { out[SyncMap.tagColors]?[tag] = .string(hex) }
        for s in index.smartCollections { if let v = JSONValue.from(s) { out[SyncMap.smartCollections]?[s.id] = v } }
        return out
    }

    public static func apply(_ changes: Changes, to index: LibraryIndex) -> LibraryIndex {
        var out = index
        for (id, value) in changes[SyncMap.folders] ?? [:] {
            let i = out.collections.firstIndex { $0.id == id }
            if let value, var c = value.decode(PaperCollection.self) {
                c.id = id
                if let i { out.collections[i] = c } else { out.collections.append(c) }
            } else if value == nil, let i {
                out.collections.remove(at: i)
            }
        }
        for (tag, value) in changes[SyncMap.tagColors] ?? [:] {
            out.tagColors[tag] = value?.string
        }
        for (id, value) in changes[SyncMap.smartCollections] ?? [:] {
            let i = out.smartCollections.firstIndex { $0.id == id }
            if let value, var s = value.decode(SmartCollection.self) {
                s.id = id
                if let i { out.smartCollections[i] = s } else { out.smartCollections.append(s) }
            } else if value == nil, let i {
                out.smartCollections.remove(at: i)
            }
        }
        return out
    }
}

/// 论文文件夹里按文件同步的文字内容
public enum SyncDocs {
    public static let fixed: Set<String> = [
        "notes.md", "chat.json", "chats.json", "summary.md", "summary_brief.json", "glossary.json", "citation.bib", "bilingual.json", "segments.json", "compile_fix.json", "supplements.json",
    ]

    /// 只有这些名字的文件会被读写。别的设备的记录里出现其它名字（包括带路径的）一律不理
    public static func isDoc(_ name: String) -> Bool {
        if fixed.contains(name) { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        // 标注，和补充材料的 PDF、译文
        guard parts.count == 3, parts[0] == "annotations" && parts[2] == "json" || parts[0] == "supplement" && ["pdf", "json"].contains(parts[2]), !parts[1].isEmpty else { return false }
        return parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// 翻译的中间结果也存在这些文件里：本机的翻译完成之后才往外写，没翻完的半成品不会盖掉别的设备上的译文
    public static let translationDocs: Set<String> = ["segments.json", "bilingual.json", "glossary.json", "compile_fix.json"]

    // 任务进行中会反复改写的内容，等任务结束再同步
    public static let whileTranslating: Set<String> = ["segments.json", "bilingual.json", "glossary.json", "compile_fix.json", SyncMap.fields + "/" + SyncProjection.translationKey]
    public static let whileSummarizing: Set<String> = ["summary.md"]
    public static let whileBriefing: Set<String> = ["summary_brief.json"]
    public static let whileChatting: Set<String> = ["chat.json", "chats.json"]

    /// 两边都改过时，较旧的一份存在论文文件夹的这个子文件夹里
    public static let conflictFolder = "冲突副本"
}
