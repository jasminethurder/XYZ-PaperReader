import Foundation

// MARK: - 领域追踪：关注的研究方向

/// 一个关注的研究方向。“搜索近期精选”按这里的关键词和来源去找最近的论文、博客和新模型。
public struct ResearchTopic: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    /// 关注点：用一两句话说明具体关心什么（给 AI 精选和综述看，越具体越准）
    public var focus: String
    /// 关键词：标题或摘要里出现就算相关（不区分大小写，连字符和空格等价）
    public var keywords: [String]
    /// 排除词：出现就不推荐
    public var excludes: [String]
    public var useArxiv: Bool
    /// arXiv 分类，例如 cs.RO（为空表示不限）
    public var arxivCategories: [String]
    /// 自定义 arXiv 查询（高级语法，例如 ti:"technical report" AND cat:cs.CL）；为空时由关键词生成
    public var arxivQuery: String
    /// Hugging Face 每日论文（社区精选，带点赞数）
    public var useHFDaily: Bool
    /// 其他来源：官方博客 RSS、Hugging Face 机构的新模型、新闻列表网页
    public var sources: [TopicSource]
    /// 只看最近多少天
    public var days: Int
    /// 精选多少条
    public var picks: Int
    /// AI 精选时联网搜索补充（例如没有 RSS 的新模型发布）
    public var webSearch: Bool
    /// 除了按关键词找，再让 Codex 自己联网搜一遍论文：能找到用词不同、但意思对得上的
    public var codexSearch: Bool
    /// 对应的文献库文件夹：从这个方向加入的论文直接放进去，文件夹里的论文都算这个方向的
    public var folderId: String?
    /// 跟着文件夹走：名称、标准、关键词都来自那个文件夹（nil = 只是对应，内容由用户自己定）
    public var link: FolderLink?

    public init(id: String = "topic-" + UUID().uuidString.prefix(8).lowercased(), name: String, icon: String = "scope",
                focus: String = "", keywords: [String] = [], excludes: [String] = [], useArxiv: Bool = true,
                arxivCategories: [String] = [], arxivQuery: String = "", useHFDaily: Bool = true,
                sources: [TopicSource] = [], days: Int = 14, picks: Int = 12, webSearch: Bool = false,
                codexSearch: Bool = true, folderId: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.focus = focus
        self.keywords = keywords
        self.excludes = excludes
        self.useArxiv = useArxiv
        self.arxivCategories = arxivCategories
        self.arxivQuery = arxivQuery
        self.useHFDaily = useHFDaily
        self.sources = sources
        self.days = days
        self.picks = picks
        self.webSearch = webSearch
        self.codexSearch = codexSearch
        self.folderId = folderId
    }

    enum CodingKeys: String, CodingKey {
        case id, name, icon, focus, keywords, excludes, useArxiv, arxivCategories, arxivQuery, useHFDaily, sources, days, picks, webSearch, codexSearch, folderId, link
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? "未命名方向"
        icon = (try? c.decode(String.self, forKey: .icon)) ?? "scope"
        focus = (try? c.decode(String.self, forKey: .focus)) ?? ""
        keywords = (try? c.decode([String].self, forKey: .keywords)) ?? []
        excludes = (try? c.decode([String].self, forKey: .excludes)) ?? []
        useArxiv = (try? c.decode(Bool.self, forKey: .useArxiv)) ?? true
        arxivCategories = (try? c.decode([String].self, forKey: .arxivCategories)) ?? []
        arxivQuery = (try? c.decode(String.self, forKey: .arxivQuery)) ?? ""
        useHFDaily = (try? c.decode(Bool.self, forKey: .useHFDaily)) ?? true
        sources = (try? c.decode([TopicSource].self, forKey: .sources)) ?? []
        days = max(1, min(90, (try? c.decode(Int.self, forKey: .days)) ?? 14))
        picks = max(3, min(40, (try? c.decode(Int.self, forKey: .picks)) ?? 12))
        webSearch = (try? c.decode(Bool.self, forKey: .webSearch)) ?? false
        codexSearch = (try? c.decode(Bool.self, forKey: .codexSearch)) ?? true
        folderId = try? c.decode(String.self, forKey: .folderId)
        link = try? c.decode(FolderLink.self, forKey: .link)
    }

    /// arXiv 查询语句：自定义查询优先，否则 (关键词 OR …) AND (分类 OR …)
    public var arxivSearchQuery: String? {
        let custom = arxivQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        // 中文关键词在 arXiv 上搜不到，只用英文的
        let terms = keywords.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !TopicMatcher.containsCJK($0) }
            .map { k -> String in
                // 引号和括号是查询语法的一部分：关键词里带着（例如 SE(3) diffusion）会把整条查询弄坏
                let cleaned = k.replacingOccurrences(of: "\"", with: "")
                    .replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
                    .split(separator: " ").joined(separator: " ")
                return cleaned.contains(" ") || cleaned.contains("-") ? "abs:\"\(cleaned)\"" : "abs:\(cleaned)"
            }
        guard !terms.isEmpty else { return nil }
        var q = "(" + terms.joined(separator: " OR ") + ")"
        let cats = arxivCategories.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !cats.isEmpty { q += " AND (" + cats.map { "cat:\($0)" }.joined(separator: " OR ") + ")" }
        return q
    }
}

/// 除 arXiv 和 HF 每日论文以外的来源
public struct TopicSource: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// RSS / Atom 订阅（官方博客）
        case feed
        /// Hugging Face 机构最近发布的模型，例如 deepseek-ai
        case hfOrg
        /// 没有 RSS 的新闻列表网页，例如 anthropic.com/news（只看新出现的链接）
        case page

        public var label: String {
            switch self {
            case .feed: return "RSS 订阅"
            case .hfOrg: return "HF 新模型"
            case .page: return "新闻列表网页"
            }
        }
        public var placeholder: String {
            switch self {
            case .feed: return "https://openai.com/news/rss.xml"
            case .hfOrg: return "deepseek-ai"
            case .page: return "https://www.anthropic.com/news"
            }
        }
    }

    public var id: String
    public var kind: Kind
    /// 订阅地址 / 机构名 / 网页地址
    public var value: String
    /// 显示名称
    public var name: String
    public var enabled: Bool

    public init(kind: Kind, value: String, name: String, enabled: Bool = true) {
        self.id = "src-" + UUID().uuidString.prefix(8).lowercased()
        self.kind = kind
        self.value = value
        self.name = name
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case id, kind, value, name, enabled }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? "src-" + UUID().uuidString.prefix(8).lowercased()
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .feed
        value = (try? c.decode(String.self, forKey: .value)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
    }

    public var displayName: String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { return n }
        if kind == .hfOrg { return "Hugging Face · \(value)" }
        return URL(string: value)?.host ?? value
    }
}

// MARK: - 默认的三个方向

public extension ResearchTopic {
    static let defaults: [ResearchTopic] = [
        ResearchTopic(
            id: "topic-agentic-robot", name: "具身智能 Agent", icon: "figure.walk",
            focus: "具身智能体（agentic robot）：用大模型 / 多模态大模型做机器人的任务规划、推理、工具调用与长程任务执行，包括人形机器人、移动操作、机器人上的 agent 框架与评测。",
            keywords: ["embodied agent", "agentic robot", "agentic robotics", "robot agent", "embodied AI", "embodied intelligence",
                       "embodied reasoning", "embodied planning", "humanoid", "mobile manipulation", "long-horizon manipulation",
                       "robot task planning", "embodied foundation model", "robot-use agent", "frontier model as policy", "具身智能"],
            arxivCategories: ["cs.RO", "cs.AI", "cs.CV", "cs.LG"],
            days: 14, picks: 12),
        ResearchTopic(
            id: "topic-vla-wam", name: "VLA / 世界动作模型", icon: "hand.raised",
            focus: "机器人基础模型：视觉-语言-动作模型（VLA，例如 π0、OpenVLA、RT-2、GR00T 一类），世界动作模型（World Action Model，WAM，联合预测未来画面与动作）和用于机器人的世界模型，以及动作表示、扩散 / 流匹配策略、跨本体泛化、真机数据与后训练。",
            keywords: ["vision-language-action", "VLA", "world action model", "WAM", "world model", "robot foundation model",
                       "generalist robot policy", "robot policy", "diffusion policy", "flow matching policy", "action tokenizer",
                       "action chunking", "cross-embodiment", "imitation learning", "robot manipulation"],
            arxivCategories: ["cs.RO"],
            days: 14, picks: 12),
        ResearchTopic(
            id: "topic-llm", name: "大模型前沿", icon: "sparkles",
            focus: "前沿大模型的最新进展：GPT、Claude、Gemini、Kimi、DeepSeek、Qwen、GLM、MiniMax 等新模型发布与技术报告，推理模型、强化学习后训练（RLVR）、智能体与代码能力、长上下文、MoE 架构与高效训练推理。比起普通的小改进，更关心大厂新模型和影响力大的工作。",
            keywords: ["large language model", "LLM", "reasoning model", "technical report", "GPT", "Claude", "Gemini", "Kimi",
                       "DeepSeek", "Qwen", "GLM", "MiniMax", "Llama", "mixture of experts", "MoE", "RLVR", "reinforcement learning",
                       "test-time scaling", "long context", "agentic coding", "coding agent", "pretraining", "post-training"],
            arxivCategories: ["cs.CL", "cs.AI", "cs.LG"],
            arxivQuery: "(ti:\"technical report\" OR ti:DeepSeek OR ti:Kimi OR ti:Qwen OR ti:GPT OR ti:Claude OR ti:Gemini OR ti:GLM OR ti:MiniMax OR ti:Llama) AND (cat:cs.CL OR cat:cs.AI OR cat:cs.LG)",
            sources: [
                TopicSource(kind: .feed, value: "https://openai.com/news/rss.xml", name: "OpenAI News"),
                TopicSource(kind: .feed, value: "https://deepmind.google/blog/rss.xml", name: "Google DeepMind"),
                TopicSource(kind: .page, value: "https://www.anthropic.com/news", name: "Anthropic News"),
                TopicSource(kind: .feed, value: "https://qwenlm.github.io/blog/index.xml", name: "Qwen Blog"),
                TopicSource(kind: .hfOrg, value: "deepseek-ai", name: "DeepSeek"),
                TopicSource(kind: .hfOrg, value: "moonshotai", name: "Kimi（Moonshot）"),
                TopicSource(kind: .hfOrg, value: "Qwen", name: "Qwen"),
                TopicSource(kind: .hfOrg, value: "zai-org", name: "GLM（智谱）"),
                TopicSource(kind: .hfOrg, value: "MiniMaxAI", name: "MiniMax"),
            ],
            days: 14, picks: 15, webSearch: true),
    ]
}

// MARK: - 关键词匹配

/// 关键词匹配：先把文本规范成“小写字母数字 + 单个空格”，再按整词匹配（允许复数 s）。
/// 这样 vision-language-action 和 Vision Language Action 等价，VLA 不会匹配到 VLAD。
public struct TopicMatcher: Sendable {
    struct Term: Sendable {
        let raw: String
        let norm: String
        let cjk: Bool
    }
    let terms: [Term]
    let excludes: [Term]

    public init(keywords: [String], excludes: [String] = []) {
        func make(_ list: [String]) -> [Term] {
            var seen = Set<String>()
            return list.compactMap { k in
                let n = Self.normalize(k).trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty, seen.insert(n).inserted else { return nil }
                return Term(raw: k.trimmingCharacters(in: .whitespaces), norm: n, cjk: Self.containsCJK(n))
            }
        }
        self.terms = make(keywords)
        self.excludes = make(excludes)
    }

    public init(_ topic: ResearchTopic) { self.init(keywords: topic.keywords, excludes: topic.excludes) }

    public var isEmpty: Bool { terms.isEmpty }

    /// 规范化：小写、去掉重音、非字母数字变空格、首尾补空格
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = " "
        var lastSpace = true
        for ch in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) {
                out.unicodeScalars.append(ch)
                lastSpace = false
            } else if !lastSpace {
                out += " "
                lastSpace = true
            }
        }
        if !lastSpace { out += " " }
        return out
    }

    public static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    func hit(_ t: Term, in normText: String) -> Bool {
        if t.cjk { return normText.contains(t.norm.trimmingCharacters(in: .whitespaces)) }
        if normText.contains(" \(t.norm) ") { return true }
        // 复数：model → models，policy → policies
        if normText.contains(" \(t.norm)s ") || normText.contains(" \(t.norm)es ") { return true }
        if t.norm.hasSuffix("y"), normText.contains(" \(t.norm.dropLast())ies ") { return true }
        return false
    }

    /// 命中的关键词（原样返回，按定义顺序）
    public func matches(_ text: String) -> [String] {
        let n = Self.normalize(text)
        return terms.filter { hit($0, in: n) }.map(\.raw)
    }

    public func excluded(_ text: String) -> Bool {
        guard !excludes.isEmpty else { return false }
        let n = Self.normalize(text)
        return excludes.contains { hit($0, in: n) }
    }

    /// 相关度：标题命中每个 3 分（最多 9 分），只在正文命中的每个 1 分（最多 4 分）。
    /// 正文封顶是因为摘要里常把 GPT、Claude 等当作对比基线顺带一提。
    public func score(title: String, body: String) -> (score: Double, matched: [String]) {
        let t = Self.normalize(title), b = Self.normalize(body)
        var inTitle = 0.0, inBody = 0.0
        var matched: [String] = []
        for term in terms {
            if hit(term, in: t) { inTitle += 3; matched.append(term.raw) }
            else if hit(term, in: b) { inBody += 1; matched.append(term.raw) }
        }
        return (min(9, inTitle) + min(4, inBody), matched)
    }
}
