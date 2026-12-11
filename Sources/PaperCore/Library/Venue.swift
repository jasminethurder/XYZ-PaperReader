import Foundation

/// 论文的正式出处：发表在哪个会议、期刊或研讨会
public struct Venue: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case conference, journal, workshop }
    /// 信息从哪里来
    public enum Source: String, Codable, Sendable {
        case comment, journalRef, firstPage, openAlex, crossref, openReview, manual

        public var label: String {
            switch self {
            case .comment: return "arXiv 备注"
            case .journalRef: return "arXiv 期刊引用"
            case .firstPage: return "论文首页"
            case .openAlex: return "OpenAlex"
            case .crossref: return "Crossref"
            case .openReview: return "OpenReview"
            case .manual: return "手动填写"
            }
        }
    }

    /// 简称：CVPR、RA-L；没有通用简称时和全称相同
    public var short: String
    public var name: String
    public var year: Int?
    public var kind: Kind
    /// Oral、Spotlight、Best Paper、Findings 等
    public var note: String?
    public var volume: String?
    public var issue: String?
    public var pages: String?
    public var doi: String?
    public var url: String?
    public var source: Source

    public init(short: String, name: String, year: Int? = nil, kind: Kind, note: String? = nil, volume: String? = nil, issue: String? = nil,
                pages: String? = nil, doi: String? = nil, url: String? = nil, source: Source) {
        self.short = short
        self.name = name
        self.year = year
        self.kind = kind
        self.note = note
        self.volume = volume
        self.issue = issue
        self.pages = pages
        self.doi = doi
        self.url = url
        self.source = source
    }

    init(_ e: VenueTable.Entry, year: Int? = nil, note: String? = nil, source: Source) {
        self.init(short: e.short, name: e.name, year: year, kind: e.kind, note: note, source: source)
    }

    /// CVPR 2024
    public var label: String { year.map { "\(short) \($0)" } ?? short }

    /// CVPR 2024 · Oral
    public var fullLabel: String { note.map { "\(label) · \($0)" } ?? label }

    /// CCF 推荐目录里的等级。目录只针对正会长文和期刊论文：Workshop、Findings、短文不算
    public var ccf: String? {
        guard kind != .workshop, !isFindings, note?.localizedCaseInsensitiveContains("short paper") != true, note?.localizedCaseInsensitiveContains("demo") != true else { return nil }
        return VenueTable.entry(short: short, name: name)?.ccf
    }

    public var isFindings: Bool { note == "Findings" || short.hasSuffix("Findings") }

    /// 两条记录说的是不是同一个会议 / 期刊
    public func isSameVenue(_ o: Venue) -> Bool {
        kind == o.kind && (short.caseInsensitiveCompare(o.short) == .orderedSame || VenueTable.normalize(name) == VenueTable.normalize(o.name))
    }

    /// 和另一条同一出处的记录互补：已有的内容不变
    public func filled(from o: Venue) -> Venue {
        var v = self
        v.year = v.year ?? o.year
        v.note = v.note ?? o.note
        v.volume = v.volume ?? o.volume
        v.issue = v.issue ?? o.issue
        v.pages = v.pages ?? o.pages
        v.doi = v.doi ?? o.doi
        v.url = v.url ?? o.url
        return v
    }

    enum CodingKeys: String, CodingKey { case short, name, year, kind, note, volume, issue, pages, doi, url, source }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        short = try c.decode(String.self, forKey: .short)
        name = (try? c.decode(String.self, forKey: .name)) ?? short
        year = try? c.decode(Int.self, forKey: .year)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .conference
        note = try? c.decode(String.self, forKey: .note)
        volume = try? c.decode(String.self, forKey: .volume)
        issue = try? c.decode(String.self, forKey: .issue)
        pages = try? c.decode(String.self, forKey: .pages)
        doi = try? c.decode(String.self, forKey: .doi)
        url = try? c.decode(String.self, forKey: .url)
        source = (try? c.decode(Source.self, forKey: .source)) ?? .manual
    }
}

/// 一篇论文的发表信息
public struct Publication: Codable, Hashable, Sendable {
    /// 显示在列表里的出处；nil = 没有找到（按预印本显示）
    public var venue: Venue?
    /// 其他版本：例如会议论文后来又扩展成期刊
    public var others: [Venue] = []
    public var citations: Int?
    /// 上次联网查询的时间
    public var checkedAt: Date?
    /// 上次把所有来源（OpenAlex、Crossref、OpenReview）都查到的时间；nil = 还没有完整检索过。
    /// 自动的定期查询只问 OpenAlex，不算
    public var searchedAt: Date?
    /// 本地识别规则的版本；规则更新后会重新识别一次
    public var rules: Int = 0
    /// 手动改过：自动识别和联网查询都不再改动 venue
    public var manual = false

    public init() {}

    enum CodingKeys: String, CodingKey { case venue, others, citations, checkedAt, searchedAt, rules, manual }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        venue = try? c.decode(Venue.self, forKey: .venue)
        others = (try? c.decode([Venue].self, forKey: .others)) ?? []
        citations = try? c.decode(Int.self, forKey: .citations)
        checkedAt = try? c.decode(Date.self, forKey: .checkedAt)
        searchedAt = try? c.decode(Date.self, forKey: .searchedAt)
        rules = (try? c.decode(Int.self, forKey: .rules)) ?? 0
        manual = (try? c.decode(Bool.self, forKey: .manual)) ?? false
    }

    /// 合并新找到的记录。正会 / 期刊优先于 Workshop，其次先发表的在前；手动填写的不动
    public mutating func merge(_ found: [Venue]) {
        var all = ([venue].compactMap { $0 } + others)
        for f in found {
            if let i = all.firstIndex(where: { $0.isSameVenue(f) && ($0.year == nil || f.year == nil || abs($0.year! - f.year!) <= 1) }) {
                all[i] = all[i].filled(from: f)
            } else {
                all.append(f)
            }
        }
        if manual {
            // 手动填写的保持原样，只补空缺；手动标成预印本时，查到的只列在“其他版本”里
            guard let v = venue else {
                others = all
                return
            }
            venue = all.first { $0.isSameVenue(v) } ?? v
            others = all.filter { !$0.isSameVenue(v) }
            return
        }
        let order = all.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if (x.kind == .workshop) != (y.kind == .workshop) { return y.kind == .workshop }
            // 作者自己写明的出处优先于数据库
            let (p, q) = (x.source.isStated, y.source.isStated)
            if p != q { return p }
            if let i = x.year, let j = y.year, i != j { return i < j }
            return a.offset < b.offset
        }.map(\.element)
        venue = order.first
        others = Array(order.dropFirst())
    }
}

extension Publication {
    /// 写入本机识别的结果。识别规则更新后，旧规则得出的结果先去掉再重新识别
    /// - complete: 论文首页也读到了；没有读到时（PDF 还没下载完）下次再识别一次
    public mutating func applyLocal(_ found: [Venue], complete: Bool) {
        if complete, rules > 0, rules < VenueDetector.version {
            func stale(_ v: Venue) -> Bool { [.comment, .journalRef, .firstPage].contains(v.source) }
            others.removeAll(where: stale)
            if !manual, let v = venue, stale(v) { venue = nil }
        }
        merge(found)
        if complete { rules = VenueDetector.version }
    }

    /// 换成手动填写的出处；nil = 标成预印本。原来的出处留在“其他版本”里
    public mutating func setManually(_ v: Venue?) {
        var rest = ([venue].compactMap { $0 } + others).filter { $0.source != .manual }
        if let v { rest.removeAll { $0.isSameVenue(v) } }
        venue = v
        others = rest
        manual = true
    }

    /// 恢复自动识别：手动填写的去掉，其余重新排序
    public mutating func restoreAutomatic() {
        let all = ([venue].compactMap { $0 } + others).filter { $0.source != .manual }
        manual = false
        venue = nil
        others = []
        merge(all)
    }
}

extension Paper {
    /// 该不该自动联网查一次出处。只对 arXiv 论文：新论文两周查一次，已有出处或者很旧的两个月更新一次被引次数
    public func wantsVenueLookup(now: Date = Date()) -> Bool {
        guard origin == .arxiv, arxivId != nil else { return false }
        guard let last = publication?.checkedAt else { return true }
        let young = now.timeIntervalSince(published ?? addedAt) < 3 * 365 * 86400
        return now.timeIntervalSince(last) > (publication?.venue == nil && young ? 14 : 60) * 86400
    }

    /// 一键检索管不管这一篇：只管公开的论文（arXiv 论文，或者带 arXiv 编号 / DOI 的本地论文）。
    /// 没有编号的本地论文可能还没公开，标题不能不问就发出去；网页没有出处
    public var isPublicForVenueSearch: Bool { origin != .web && (arxivId != nil || doi != nil) }

    /// 一键检索的这个范围里有没有这一篇
    public func isInVenueSearch(_ scope: VenueSearchScope) -> Bool {
        guard isPublicForVenueSearch else { return false }
        switch scope {
        // 手动填过出处（或者手动标成预印本）的，不算“还没检索”
        case .unsearched: return publication?.searchedAt == nil && publication?.manual != true
        case .unpublished: return venue == nil && publication?.manual != true
        case .all: return true
        }
    }

    /// 从第一次提交到现在够久了，还没有出处时值得再按标题查一次
    public func isOldEnoughForTitleLookup(now: Date = Date()) -> Bool { now.timeIntervalSince(published ?? addedAt) > 120 * 86400 }
}

/// 一键检索的范围
public enum VenueSearchScope: String, Sendable, CaseIterable {
    /// 还没有完整检索过的
    case unsearched
    /// 还没有出处的（检索过也再查一次：录用结果可能是后来才出的）
    case unpublished
    case all
}

extension Venue.Source {
    /// 论文或 arXiv 页面上写明的
    var isStated: Bool { [.comment, .journalRef, .firstPage, .manual].contains(self) }
}

/// 会议 / 期刊名称对照表（数据在 VenueData.swift）
public enum VenueTable {
    public struct Entry: Hashable, Sendable {
        public var kind: Venue.Kind
        public var ccf: String?
        public var short: String
        public var name: String
        var aliases: [String]
    }

    public static let entries: [Entry] = {
        var out: [Entry] = []
        for line in (VenueData.extra + "\n" + VenueData.ccf).split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count >= 4, !f[2].isEmpty else { continue }
            let more = VenueData.aliases[f[2]] ?? []
            out.append(Entry(kind: f[0] == "J" ? .journal : .conference, ccf: f[1].isEmpty ? nil : f[1], short: f[2], name: f[3], aliases: Array(f.dropFirst(4)) + more))
        }
        return out
    }()

    /// 手动填写时的候选：简称开头相同的在前，其次是别名和全称里包含的；同类里 CCF 等级高的在前
    public static func suggest(_ text: String, limit: Int = 6) -> [Entry] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        func rank(_ e: Entry) -> Int? {
            let s = e.short.lowercased()
            if s == q { return 0 }
            if s.hasPrefix(q) { return 1 }
            if e.aliases.contains(where: { $0.lowercased().hasPrefix(q) }) { return 2 }
            return q.count >= 3 && (s.contains(q) || e.name.lowercased().contains(q)) ? 3 : nil
        }
        return entries.compactMap { e in rank(e).map { ($0, e) } }
            .sorted { ($0.0, $0.1.ccf ?? "Z", $0.1.short.count, $0.1.short) < ($1.0, $1.1.ccf ?? "Z", $1.1.short.count, $1.1.short) }
            .prefix(limit).map(\.1)
    }

    /// 小写、去标点、& 换成 and、去掉届次年份和出版方
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).replacingOccurrences(of: "&", with: " and ")
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.filter { !noise.contains($0) && !isOrdinal($0) }.joined(separator: " ")
    }

    private static let noise: Set<String> = {
        var s: Set<String> = ["ieee", "acm", "cvf", "rsj", "ifip", "the", "annual", "proceedings", "proc"]
        for a in ["twenty", "thirty", "forty", "fifty"] { s.insert(a); s.insert(a.dropLast() + "ieth") }
        for a in ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth"] { s.insert(a) }
        return s
    }()

    static func isOrdinal(_ w: String) -> Bool {
        guard let f = w.first, f.isNumber else { return false }
        let d = w.prefix { $0.isNumber }
        let rest = w.dropFirst(d.count)
        return (rest.isEmpty && d.count == 4) || ["st", "nd", "rd", "th"].contains(String(rest))
    }

    private static func shortKey(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }

    private static let shorts: [String: [Entry]] = {
        var m: [String: [Entry]] = [:]
        for e in entries {
            for s in Set(([e.short] + e.aliases.filter { !$0.contains(" ") || $0.count < 20 }).map(shortKey)) { m[s, default: []].append(e) }
        }
        return m
    }()

    /// 按简称找。同一简称对应几个时：给了全称按全称；否则正式简称优先于别名，会议优先于期刊；还分不清（如 FSE）就不猜
    public static func entry(short: String, name: String? = nil) -> Entry? {
        var list = shorts[shortKey(short)] ?? []
        if list.count > 1, let name { return list.first { normalize($0.name) == normalize(name) } }
        for narrow in [{ shortKey($0.short) == shortKey(short) }, { $0.kind == .conference }] as [(Entry) -> Bool] where list.count > 1 {
            let kept = list.filter(narrow)
            if !kept.isEmpty { list = kept }
        }
        return list.count == 1 ? list[0] : nil
    }

    /// 名称短语（长的在前）。会议允许出现在句子中间；期刊名太普通（Machine Learning）时必须整句相同
    private static let phrases: [(text: String, entry: Entry, loose: Bool)] = {
        var out: [(String, Entry, Bool)] = []
        for e in entries {
            for n in [e.name] + e.aliases.filter({ $0.contains(" ") }) {
                let t = normalize(n)
                guard t.contains(" ") || e.kind == .journal else { continue }
                let words = t.split(separator: " ")
                let named = ["conference", "symposium", "workshop", "meeting", "congress", "transactions", "journal", "letters", "systems", "magazine", "findings"].contains { w in words.contains { $0 == w } }
                out.append((t, e, words.count >= 3 && named))
            }
        }
        return out.sorted { $0.0.count > $1.0.count }
    }()

    private static let exactNames: [String: Entry] = {
        var m: [String: Entry] = [:]
        for p in phrases where m[p.text] == nil { m[p.text] = p.entry }
        return m
    }()

    /// 从一段文字里找会议或期刊的全称，取最长的
    public static func find(in text: String) -> Entry? {
        let t = normalize(text)
        guard !t.isEmpty else { return nil }
        if let e = exactNames[t] { return e }
        let padded = " " + t + " "
        for p in phrases where p.loose && p.text.count < padded.count {
            guard let r = padded.range(of: " " + p.text + " ") else { continue }
            // 后面紧接 and 的是另一个名字更长的会议：… on Machine Learning and Cybernetics
            if padded[r.upperBound...].hasPrefix("and ") || padded[r.upperBound...].hasPrefix("theory ") { continue }
            return p.entry
        }
        return nil
    }

    /// 出版物名称（Crossref / OpenAlex 给的 container title）对应哪一个
    public static func match(container: String) -> Entry? {
        let s = container.trimmingCharacters(in: .whitespacesAndNewlines)
        // 先看括号里的简称：… (CVPR)、… (ICRA 2024)
        if let r = s.range(of: #"\(([A-Za-z][A-Za-z&\- ]{1,14})(?:\s*['’]?\d{2,4})?\)"#, options: .regularExpression) {
            let inner = s[r].dropFirst().dropLast().replacingOccurrences(of: #"\s*['’]?\d{2,4}$"#, with: "", options: .regularExpression)
            if let e = entry(short: inner), e.kind == .conference || normalize(s).contains(normalize(e.name)) { return e }
        }
        return find(in: s) ?? entry(short: s)
    }
}
