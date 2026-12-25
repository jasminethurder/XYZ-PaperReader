import Foundation

public enum ReadingStatus: String, Codable, CaseIterable, Sendable, Identifiable {
    case unread, reading, finished
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .unread: return "待读"
        case .reading: return "在读"
        case .finished: return "已读"
        }
    }
    public var symbol: String {
        switch self {
        case .unread: return "circle"
        case .reading: return "circle.lefthalf.filled"
        case .finished: return "checkmark.circle.fill"
        }
    }
}

public enum JobStatus: String, Codable, Sendable {
    case none, running, done, failed, cancelled
}

public enum TranslationMode: String, Codable, Sendable {
    case latex   // 翻译 LaTeX 源码并编译为中文 PDF
    case text    // 无源码时：基于 PDF 文本的双语文本
}

public struct TranslationInfo: Codable, Hashable, Sendable {
    public var status: JobStatus = .none
    public var progress: Double = 0
    public var stage: String?
    public var error: String?
    public var mode: TranslationMode?
    public var engine: String?
    public var model: String?
    public var totalUnits: Int = 0
    public var failedUnits: Int = 0
    public var revertedUnits: Int = 0
    public var updatedAt: Date?
    public var hasPDF: Bool = false
    public var hasBilingual: Bool = false
    /// 中文 PDF 是用哪一版排版规则编译的（LatexInjector.version；旧数据没有这个字段）
    public var typeset: Int?

    public init() {}

    enum CodingKeys: String, CodingKey { case status, progress, stage, error, mode, engine, model, totalUnits, failedUnits, revertedUnits, updatedAt, hasPDF, hasBilingual, typeset }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decode(JobStatus.self, forKey: .status)) ?? .none
        progress = (try? c.decode(Double.self, forKey: .progress)) ?? 0
        stage = try? c.decode(String.self, forKey: .stage)
        error = try? c.decode(String.self, forKey: .error)
        mode = try? c.decode(TranslationMode.self, forKey: .mode)
        engine = try? c.decode(String.self, forKey: .engine)
        model = try? c.decode(String.self, forKey: .model)
        totalUnits = (try? c.decode(Int.self, forKey: .totalUnits)) ?? 0
        failedUnits = (try? c.decode(Int.self, forKey: .failedUnits)) ?? 0
        revertedUnits = (try? c.decode(Int.self, forKey: .revertedUnits)) ?? 0
        updatedAt = try? c.decode(Date.self, forKey: .updatedAt)
        hasPDF = (try? c.decode(Bool.self, forKey: .hasPDF)) ?? false
        hasBilingual = (try? c.decode(Bool.self, forKey: .hasBilingual)) ?? false
        typeset = try? c.decode(Int.self, forKey: .typeset)
    }
}

public enum PaperOrigin: String, Codable, Sendable {
    case arxiv, local
    /// 从网页导入（技术报告、博客等）
    case web
}

public struct Paper: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var origin: PaperOrigin
    public var arxivId: String?
    public var arxivVersion: Int?
    public var title: String
    public var titleZh: String?
    public var authors: [String]
    public var abstract: String
    public var abstractZh: String?
    public var categories: [String]
    public var primaryCategory: String?
    public var published: Date?
    public var updated: Date?
    public var comment: String?
    public var journalRef: String?
    public var doi: String?
    public var addedAt: Date
    public var lastOpenedAt: Date?
    public var collections: [String]
    public var tags: [String]
    public var starred: Bool
    public var status: ReadingStatus
    public var rating: Int
    public var lastPage: [String: Int]
    /// 精确阅读位置：页码 + 页内偏移（0...1），例如 3.42 表示第 4 页的 42% 处
    public var readingPosition: [String: Double]
    /// 双语视图的阅读位置："块 key|块内比例"
    public var bilingualAnchor: String?
    /// 上次在这篇论文里选择的阅读模式（没有选过时按设置里的默认模式）
    public var readerMode: String?
    /// 阅读进度（0...1，最近一次阅读的位置占全文的比例）
    public var readProgress: Double?
    public var sourceKind: SourceKind?
    public var translation: TranslationInfo
    public var summaryStatus: JobStatus
    public var summaryUpdatedAt: Date?
    public var tldr: String?
    public var note: String?   // 列表中显示的简短备注
    /// 网页导入的论文：原网页地址
    public var sourceURL: String?
    /// 发表信息：会议 / 期刊、被引次数
    public var publication: Publication?
    /// 书架上的封面：空 = 按编号自动生成，正数 = 换过几张，-1 = 用论文首页
    public var coverVariant: Int?

    public init(id: String, origin: PaperOrigin, title: String) {
        self.id = id
        self.origin = origin
        self.title = title
        self.authors = []
        self.abstract = ""
        self.categories = []
        self.addedAt = Date()
        self.collections = []
        self.tags = []
        self.starred = false
        self.status = .unread
        self.rating = 0
        self.lastPage = [:]
        self.readingPosition = [:]
        self.translation = TranslationInfo()
        self.summaryStatus = .none
    }

    public var arxiv: ArxivID? { arxivId.map { ArxivID(base: $0, version: arxivVersion) } }
    public var year: Int? { published.map { Calendar(identifier: .gregorian).component(.year, from: $0) } }
    public var hasSource: Bool { sourceKind == .tarball || sourceKind == .singleTex }
    public var venue: Venue? { publication?.venue }

    public var authorsShort: String {
        switch authors.count {
        case 0: return "未知作者"
        case 1: return authors[0]
        case 2: return "\(authors[0]), \(authors[1])"
        default: return "\(authors[0]) 等 \(authors.count) 人"
        }
    }

    /// 显示用标题：arXiv 标题里的简单 LaTeX（如 $\pi_0$）转成普通文字 π₀
    public var displayTitle: String { title.isEmpty ? "未命名论文" : RadarSources.stripLatex(title) }

    enum CodingKeys: String, CodingKey {
        case id, origin, arxivId, arxivVersion, title, titleZh, authors, abstract, abstractZh, categories, primaryCategory
        case published, updated, comment, journalRef, doi, addedAt, lastOpenedAt, collections, tags, starred, status, rating
        case lastPage, readingPosition, bilingualAnchor, readerMode, readProgress, sourceKind, translation, summaryStatus, summaryUpdatedAt, tldr, note, sourceURL, publication, coverVariant
    }

    // 宽松解码：缺失字段使用默认值，保证不同版本之间的兼容
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        origin = (try? c.decode(PaperOrigin.self, forKey: .origin)) ?? .local
        arxivId = try? c.decode(String.self, forKey: .arxivId)
        arxivVersion = try? c.decode(Int.self, forKey: .arxivVersion)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        titleZh = try? c.decode(String.self, forKey: .titleZh)
        authors = AuthorNames.clean((try? c.decode([String].self, forKey: .authors)) ?? [])
        abstract = (try? c.decode(String.self, forKey: .abstract)) ?? ""
        abstractZh = try? c.decode(String.self, forKey: .abstractZh)
        categories = (try? c.decode([String].self, forKey: .categories)) ?? []
        primaryCategory = try? c.decode(String.self, forKey: .primaryCategory)
        published = try? c.decode(Date.self, forKey: .published)
        updated = try? c.decode(Date.self, forKey: .updated)
        comment = try? c.decode(String.self, forKey: .comment)
        journalRef = try? c.decode(String.self, forKey: .journalRef)
        doi = try? c.decode(String.self, forKey: .doi)
        addedAt = (try? c.decode(Date.self, forKey: .addedAt)) ?? Date()
        lastOpenedAt = try? c.decode(Date.self, forKey: .lastOpenedAt)
        collections = (try? c.decode([String].self, forKey: .collections)) ?? []
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        starred = (try? c.decode(Bool.self, forKey: .starred)) ?? false
        status = (try? c.decode(ReadingStatus.self, forKey: .status)) ?? .unread
        rating = (try? c.decode(Int.self, forKey: .rating)) ?? 0
        lastPage = (try? c.decode([String: Int].self, forKey: .lastPage)) ?? [:]
        readingPosition = (try? c.decode([String: Double].self, forKey: .readingPosition)) ?? [:]
        bilingualAnchor = try? c.decode(String.self, forKey: .bilingualAnchor)
        readerMode = try? c.decode(String.self, forKey: .readerMode)
        readProgress = try? c.decode(Double.self, forKey: .readProgress)
        sourceKind = try? c.decode(SourceKind.self, forKey: .sourceKind)
        translation = (try? c.decode(TranslationInfo.self, forKey: .translation)) ?? TranslationInfo()
        summaryStatus = (try? c.decode(JobStatus.self, forKey: .summaryStatus)) ?? .none
        summaryUpdatedAt = try? c.decode(Date.self, forKey: .summaryUpdatedAt)
        tldr = try? c.decode(String.self, forKey: .tldr)
        note = try? c.decode(String.self, forKey: .note)
        sourceURL = try? c.decode(String.self, forKey: .sourceURL)
        publication = try? c.decode(Publication.self, forKey: .publication)
        coverVariant = try? c.decode(Int.self, forKey: .coverVariant)
    }

    /// 用于搜索的文本（和 `PaperSearch.terms` 用同一种折叠方式）
    public var searchBlob: String {
        var parts: [String] = [title, abstract]
        parts.append(titleZh ?? "")
        parts.append(arxivId ?? "")
        parts.append(tldr ?? "")
        parts.append(note ?? "")
        parts.append(sourceURL ?? "")
        parts.append(contentsOf: authors)
        parts.append(contentsOf: tags)
        parts.append(contentsOf: categories)
        // 搜“CVPR 2024”“oral”“CCF-A”都能找到
        for v in [venue].compactMap({ $0 }) + (publication?.others ?? []) {
            parts.append(v.fullLabel)
            parts.append(v.name)
            if let c = v.ccf { parts.append("CCF-\(c)") }
        }
        let blob = QuickMatch.fold(parts.joined(separator: " "))
        return blob + (QuickMatch.latinizedGreek(QuickMatch.fold(title)).map { " " + $0 } ?? "")
    }
}

public struct PaperCollection: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var colorHex: String
    /// 在同级文件夹中的顺序
    public var order: Int
    /// 上级文件夹（nil = 顶层；旧数据没有这个字段）
    public var parentId: String?
    /// 这个领域收什么、不收什么。自动归类时给 Codex 看（旧数据没有这个字段）
    public var about: String?

    public init(id: String = UUID().uuidString, name: String, icon: String = "folder", colorHex: String = "#5B7CFA", order: Int = 0, parentId: String? = nil, about: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.order = order
        self.parentId = parentId
        self.about = about
    }
}

public extension PaperCollection {
    /// 空文献库第一次打开时自带的文件夹
    static var starters: [PaperCollection] {
        [PaperCollection(name: "待精读", icon: "bookmark", colorHex: "#E5609B", order: 0),
         PaperCollection(name: "我的方向", icon: "brain", colorHex: "#5B7CFA", order: 1)]
    }
}

public struct LibraryIndex: Codable, Sendable {
    public var version: Int = 1
    public var collections: [PaperCollection] = []
    public var tagColors: [String: String] = [:]
    /// 智能分类：保存下来的搜索词 + 筛选条件
    public var smartCollections: [SmartCollection] = []

    public init() {}

    enum CodingKeys: String, CodingKey { case version, collections, tagColors, smartCollections }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        collections = (try? c.decode([PaperCollection].self, forKey: .collections)) ?? []
        tagColors = (try? c.decode([String: String].self, forKey: .tagColors)) ?? [:]
        smartCollections = (try? c.decode([SmartCollection].self, forKey: .smartCollections)) ?? []
    }
}

// MARK: - 筛选与智能分类

/// 论文列表的筛选条件（空条件 = 不筛选）
public struct PaperFilter: Codable, Hashable, Sendable {
    public enum Translated: String, Codable, Sendable, CaseIterable { case any, yes, no }

    public var yearFrom: Int?
    public var yearTo: Int?
    /// 为空表示不限
    public var statuses: Set<ReadingStatus> = []
    public var translated: Translated = .any
    /// 0 表示不限
    public var minRating: Int = 0
    public var starredOnly = false
    /// 已正式发表 / 只有预印本
    public var publicationState: Translated = .any
    /// CCF 等级：A、B、C（空 = 不限）
    public var ccf: Set<String> = []
    /// 某个会议或期刊的简称
    public var venue: String?

    public init() {}

    public var isEmpty: Bool { self == PaperFilter() }

    public func matches(_ p: Paper) -> Bool {
        if yearFrom != nil || yearTo != nil {
            guard let y = p.year else { return false }
            if let a = yearFrom, y < a { return false }
            if let b = yearTo, y > b { return false }
        }
        if !statuses.isEmpty && !statuses.contains(p.status) { return false }
        switch translated {
        case .any: break
        case .yes: if p.translation.status != .done { return false }
        case .no: if p.translation.status == .done { return false }
        }
        if minRating > 0 && p.rating < minRating { return false }
        if starredOnly && !p.starred { return false }
        switch publicationState {
        case .any: break
        case .yes: if p.venue == nil { return false }
        case .no: if p.venue != nil { return false }
        }
        if !ccf.isEmpty && !(p.venue?.ccf.map(ccf.contains) ?? false) { return false }
        if let venue, p.venue?.short != venue { return false }
        return true
    }

    /// 简短描述（用于界面上的筛选摘要）
    public var summary: [String] {
        var parts: [String] = []
        switch (yearFrom, yearTo) {
        case let (a?, b?): parts.append(a == b ? "\(a) 年" : "\(a)–\(b) 年")
        case let (a?, nil): parts.append("\(a) 年以后")
        case let (nil, b?): parts.append("\(b) 年以前")
        default: break
        }
        if !statuses.isEmpty { parts.append(ReadingStatus.allCases.filter { statuses.contains($0) }.map(\.label).joined(separator: "/")) }
        if translated == .yes { parts.append("已翻译") }
        if translated == .no { parts.append("未翻译") }
        if minRating > 0 { parts.append("\(minRating) 星以上") }
        if starredOnly { parts.append("收藏") }
        if let venue { parts.append(venue) }
        if !ccf.isEmpty { parts.append("CCF " + ccf.sorted().joined(separator: "/")) }
        if publicationState == .yes { parts.append("已发表") }
        if publicationState == .no { parts.append("预印本") }
        return parts
    }

    enum CodingKeys: String, CodingKey { case yearFrom, yearTo, statuses, translated, minRating, starredOnly, publicationState, ccf, venue }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        yearFrom = try? c.decode(Int.self, forKey: .yearFrom)
        yearTo = try? c.decode(Int.self, forKey: .yearTo)
        statuses = (try? c.decode(Set<ReadingStatus>.self, forKey: .statuses)) ?? []
        translated = (try? c.decode(Translated.self, forKey: .translated)) ?? .any
        minRating = (try? c.decode(Int.self, forKey: .minRating)) ?? 0
        starredOnly = (try? c.decode(Bool.self, forKey: .starredOnly)) ?? false
        publicationState = (try? c.decode(Translated.self, forKey: .publicationState)) ?? .any
        ccf = (try? c.decode(Set<String>.self, forKey: .ccf)) ?? []
        venue = try? c.decode(String.self, forKey: .venue)
    }
}

public struct SmartCollection: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var query: String
    public var filter: PaperFilter

    public init(id: String = UUID().uuidString, name: String, icon: String = "line.3.horizontal.decrease.circle", query: String, filter: PaperFilter) {
        self.id = id
        self.name = name
        self.icon = icon
        self.query = query
        self.filter = filter
    }

    enum CodingKeys: String, CodingKey { case id, name, icon, query, filter }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decode(String.self, forKey: .name)) ?? "智能分类"
        icon = (try? c.decode(String.self, forKey: .icon)) ?? "line.3.horizontal.decrease.circle"
        query = (try? c.decode(String.self, forKey: .query)) ?? ""
        filter = (try? c.decode(PaperFilter.self, forKey: .filter)) ?? PaperFilter()
    }

    /// 搜索词按空格拆成多个词，全部命中才算匹配（与列表搜索一致）
    public func matches(_ p: Paper, blob: String) -> Bool {
        guard filter.matches(p) else { return false }
        return PaperSearch.matches(blob: blob, query: query)
    }
}

public enum PaperSearch {
    public static func terms(_ query: String) -> [String] {
        QuickMatch.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }
    public static func matches(blob: String, query: String) -> Bool {
        terms(query).allSatisfy { blob.contains($0) }
    }
}

// MARK: - 标注

public struct HighlightColor: Codable, Hashable, Sendable {
    public var hex: String
    public static let yellow = HighlightColor(hex: "#FFD84D")
    public static let green = HighlightColor(hex: "#7DDB8C")
    public static let blue = HighlightColor(hex: "#7FB8FF")
    public static let pink = HighlightColor(hex: "#FF8FB8")
    public static let purple = HighlightColor(hex: "#B99BFF")
    public static let all: [HighlightColor] = [.yellow, .green, .blue, .pink, .purple]
}

public enum AnnotationKind: String, Codable, Sendable {
    case highlight, underline, strike, note
}

public struct AnnotationRect: Codable, Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
}

public struct PaperAnnotation: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: AnnotationKind
    public var page: Int
    public var rects: [AnnotationRect]
    public var colorHex: String
    public var text: String     // 选中的原文
    public var note: String
    public var createdAt: Date
    /// 双语视图中的高亮：所在块、语言、字符偏移
    public var anchor: String?
    public var lang: String?
    public var start: Int?
    public var end: Int?

    public init(id: String = UUID().uuidString, kind: AnnotationKind, page: Int, rects: [AnnotationRect], colorHex: String, text: String, note: String = "",
                anchor: String? = nil, lang: String? = nil, start: Int? = nil, end: Int? = nil) {
        self.id = id
        self.kind = kind
        self.page = page
        self.rects = rects
        self.colorHex = colorHex
        self.text = text
        self.note = note
        self.createdAt = Date()
        self.anchor = anchor
        self.lang = lang
        self.start = start
        self.end = end
    }

    enum CodingKeys: String, CodingKey { case id, kind, page, rects, colorHex, text, note, createdAt, anchor, lang, start, end }

    // 宽松解码：字段缺失或类型变化时使用默认值，避免一条坏数据让整个标注文件失效
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        kind = (try? c.decode(AnnotationKind.self, forKey: .kind)) ?? .highlight
        page = (try? c.decode(Int.self, forKey: .page)) ?? 0
        rects = (try? c.decode([AnnotationRect].self, forKey: .rects)) ?? []
        colorHex = (try? c.decode(String.self, forKey: .colorHex)) ?? HighlightColor.yellow.hex
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        anchor = try? c.decode(String.self, forKey: .anchor)
        lang = try? c.decode(String.self, forKey: .lang)
        start = try? c.decode(Int.self, forKey: .start)
        end = try? c.decode(Int.self, forKey: .end)
    }

    /// 解码标注文件：逐条容错。返回 nil 表示文件整体无法解析（应保留原文件，不要覆盖）
    public static func decodeList(_ data: Data) -> [PaperAnnotation]? {
        struct Failable: Decodable {
            let value: PaperAnnotation?
            init(from decoder: Decoder) throws { value = try? PaperAnnotation(from: decoder) }
        }
        guard let list = try? JSONDecoder.iso.decode([Failable].self, from: data) else { return nil }
        return list.compactMap(\.value)
    }
}

/// 精炼总结（结构化输出）
public struct BriefSummary: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public var title: String
        public var detail: String
    }
    public var tldr: String
    public var problem: String
    public var method: String
    public var innovations: [Point]
    public var results: [String]
    public var limitations: [String]
    public var takeaway: String
    public var keywords: [String]
    public var rating: Int
    public var difficulty: String

    /// 转成 Markdown（复制 / 存入笔记）
    public var markdown: String {
        var s = "**一句话**：\(tldr)\n\n**问题**：\(problem)\n\n**方法**：\(method)\n\n**创新点**\n"
        for (k, p) in innovations.enumerated() { s += "\(k + 1). **\(p.title)**：\(p.detail)\n" }
        s += "\n**关键结果**\n" + results.map { "- \($0)" }.joined(separator: "\n")
        s += "\n\n**局限**\n" + limitations.map { "- \($0)" }.joined(separator: "\n")
        s += "\n\n**启发**：\(takeaway)\n\n**关键词**：\(keywords.joined(separator: "、"))　**推荐精读**：\(String(repeating: "★", count: max(0, min(5, rating))))\(String(repeating: "☆", count: max(0, 5 - min(5, rating))))　**难度**：\(difficulty)"
        return s
    }
}

// MARK: - 对话

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant, system }
    public var id: String
    public var role: Role
    public var text: String
    public var model: String?
    public var effort: String?
    public var createdAt: Date
    public var quote: String?      // 用户引用的选中文本
    public var failed: Bool
    /// 这一轮的用量（token），旧数据没有
    public var inputTokens: Int?
    public var outputTokens: Int?

    public init(id: String = UUID().uuidString, role: Role, text: String, model: String? = nil, effort: String? = nil, quote: String? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.model = model
        self.effort = effort
        self.createdAt = Date()
        self.quote = quote
        self.failed = false
    }

    enum CodingKeys: String, CodingKey { case id, role, text, model, effort, createdAt, quote, failed, inputTokens, outputTokens }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try? c.decode(Int.self, forKey: .inputTokens)
        outputTokens = try? c.decode(Int.self, forKey: .outputTokens)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        role = (try? c.decode(Role.self, forKey: .role)) ?? .user
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        model = try? c.decode(String.self, forKey: .model)
        effort = try? c.decode(String.self, forKey: .effort)
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        quote = try? c.decode(String.self, forKey: .quote)
        failed = (try? c.decode(Bool.self, forKey: .failed)) ?? false
    }
}

public struct ChatHistory: Codable, Sendable {
    public var messages: [ChatMessage] = []
    /// 一起参考的别的论文
    public var refs: [ChatReference]?
    public init() {}
}

/// 一篇论文的其他对话（当前对话仍存在 chat.json，旧版本照常读写，互不影响）
public struct ChatConversation: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var messages: [ChatMessage]
    public var updatedAt: Date
    /// 一起参考的别的论文
    public var refs: [ChatReference]?

    public init(id: String = UUID().uuidString, messages: [ChatMessage], updatedAt: Date = Date(), refs: [ChatReference]? = nil) {
        self.id = id
        self.refs = refs
        self.messages = messages
        self.updatedAt = updatedAt
    }

    /// 用第一个问题当标题
    public var title: String {
        let t = messages.first { $0.role == .user }?.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) ?? ""
        return t.isEmpty ? "空对话" : (t.count > 36 ? t.prefix(36) + "…" : t)
    }
}

public struct ChatArchive: Codable, Sendable {
    public var conversations: [ChatConversation] = []
    public init() {}
}

public struct GlossaryEntry: Codable, Hashable, Sendable, Identifiable {
    public var en: String
    public var zh: String
    public var id: String { en.lowercased() }
    public init(en: String, zh: String) { self.en = en; self.zh = zh }
}
