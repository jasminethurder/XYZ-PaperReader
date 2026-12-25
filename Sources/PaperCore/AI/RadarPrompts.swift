import Foundation

/// AI 精选的结果
public struct RadarCuration: Codable, Sendable {
    public struct Pick: Codable, Sendable {
        public var index: Int
        public var score: Int
        public var titleZh: String
        public var tldr: String
        public var reason: String
    }
    /// 联网搜到的补充内容（候选列表里没有的）
    public struct Extra: Codable, Sendable {
        public var title: String
        public var url: String
        public var source: String
        public var date: String
        public var tldr: String
        public var reason: String
    }
    public var overview: String
    public var picks: [Pick]
    public var extra: [Extra]
}

/// 综述 / 精选时提供给 AI 的文献库论文
public struct RadarLibraryPaper: Sendable {
    public var title: String
    public var year: Int?
    public var status: String
    public var starred: Bool
    public var rating: Int
    public var tldr: String?
    public var note: String?

    public init(title: String, year: Int?, status: String, starred: Bool, rating: Int, tldr: String?, note: String?) {
        self.title = title
        self.year = year
        self.status = status
        self.starred = starred
        self.rating = rating
        self.tldr = tldr
        self.note = note
    }

    var line: String {
        var s = "- \(title)"
        if let year { s += "（\(year)）" }
        var tags = [status]
        if starred { tags.append("收藏") }
        if rating > 0 { tags.append("\(rating) 星") }
        s += " [\(tags.joined(separator: "，"))]"
        if let t = tldr, !t.isEmpty { s += "：\(t.prefix(80))" }
        if let n = note, !n.isEmpty { s += "（用户备注：\(n.prefix(40))）" }
        return s
    }
}

public extension Prompts {
    static let radarBase = """
    你是一位紧跟 AI 前沿的资深研究顾问，帮用户从最近的论文、官方博客和新模型里挑出真正值得读的内容。判断标准：对这个方向的重要性和新意、作者 / 机构的影响力、社区热度（HF 点赞数）、与用户关注点和已读文献的相关程度。宁缺毋滥，不要因为凑数而推荐平庸的工作。全部用简体中文，专有名词（模型名、方法名、数据集名）保留英文。只输出 JSON，不要运行任何命令。
    """

    static func dateText(_ d: Date?) -> String {
        guard let d else { return "日期未知" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func radarCuration(topic: ResearchTopic, candidates: [RadarItem], library: [RadarLibraryPaper], scope: String = "", now: Date = Date()) -> String {
        var s = """
        【方向】\(topic.name)
        【用户的关注点】\(topic.focus.isEmpty ? "（未填写）" : topic.focus)\(scope.isEmpty ? "" : "\n【这个领域收什么、不收什么】\(scope)\n候选里有些是按相似程度找来的，不一定属于这个领域：不符合上面这条定义的一律不要选，即使它很热门。")
        【关键词】\(topic.keywords.joined(separator: "、"))
        【今天】\(dateText(now))，只看最近 \(topic.days) 天。

        """
        if !library.isEmpty {
            s += "\n【用户文献库里这个方向的论文】（用来判断用户的兴趣和已经读过什么，不要重复推荐这些）\n"
            s += library.prefix(30).map(\.line).joined(separator: "\n") + "\n"
        }
        s += "\n【候选内容】共 \(candidates.count) 条，编号从 0 开始：\n"
        for (i, c) in candidates.enumerated() {
            var line = "\n[\(i)] (\(c.kind.label)) \(c.title)\n来源：\(c.source)；日期：\(dateText(c.date))"
            if let up = c.upvotes, up > 0 { line += "；HF 赞 \(up)" }
            if let org = c.org { line += "；机构：\(org)" }
            if !c.authors.isEmpty { line += "\n作者：\(c.authors.prefix(6).joined(separator: ", "))\(c.authors.count > 6 ? " 等" : "")" }
            let summary = c.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty { line += "\n简介：\(summary.prefix(700))" }
            s += line + "\n"
        }
        s += """

        【任务】
        1. 从候选中挑出最值得读的最多 \(topic.picks) 条放进 picks（按推荐程度从高到低）。每条给出：
           - index：候选编号
           - score：1–5 分（5 = 必读的重要工作 / 重大发布；4 = 很值得读；3 = 可以看看）；低于 3 分的不要放进来
           - titleZh：中文标题（简洁准确，模型名等保留英文）
           - tldr：一句话说清它做了什么、结果如何（不超过 60 字，具体，不写空话）
           - reason：为什么推荐给这位用户（不超过 40 字，例如与用户关注点或已读论文的关系、影响力、新意）
        2. overview：用 2–3 句话概括这段时间这个方向最主要的动态（基于候选内容，不超过 150 字）。
        """
        if topic.webSearch {
            s += """

            3. 请联网搜索最近 \(topic.days) 天内这个方向的重要动态（尤其是大厂新模型发布、重要技术报告、官方博客），把候选列表里没有的最多 6 条放进 extra：title（原标题）、url（原文链接，必须真实可访问）、source（来源网站或机构）、date（yyyy-MM-dd）、tldr、reason。不确定真实存在的不要写。
            """
        } else {
            s += "\n3. extra 输出空数组。"
        }
        return s
    }

    static let radarSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "overview": ["type": "string"],
            "picks": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "index": ["type": "integer"],
                        "score": ["type": "integer"],
                        "titleZh": ["type": "string"],
                        "tldr": ["type": "string"],
                        "reason": ["type": "string"],
                    ],
                    "required": ["index", "score", "titleZh", "tldr", "reason"],
                    "additionalProperties": false,
                ],
            ],
            "extra": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string"],
                        "url": ["type": "string"],
                        "source": ["type": "string"],
                        "date": ["type": "string"],
                        "tldr": ["type": "string"],
                        "reason": ["type": "string"],
                    ],
                    "required": ["title", "url", "source", "date", "tldr", "reason"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["overview", "picks", "extra"],
        "additionalProperties": false,
    ]

    /// 解析 AI 精选结果（容忍代码块包裹和前后多余文字）
    static func parseRadar(_ text: String) -> RadarCuration? {
        guard let json = extractJSONObject(text), let data = json.data(using: .utf8) else { return nil }
        if let r = try? JSONDecoder().decode(RadarCuration.self, from: data) { return r }
        // 宽松解析：缺字段时补默认值
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let picks: [RadarCuration.Pick] = (obj["picks"] as? [[String: Any]] ?? []).compactMap { p in
            guard let i = (p["index"] as? Int) ?? (p["index"] as? String).flatMap({ Int($0) }) else { return nil }
            return RadarCuration.Pick(index: i, score: p["score"] as? Int ?? 3, titleZh: p["titleZh"] as? String ?? "",
                                      tldr: p["tldr"] as? String ?? "", reason: p["reason"] as? String ?? "")
        }
        let extra: [RadarCuration.Extra] = (obj["extra"] as? [[String: Any]] ?? []).compactMap { e in
            guard let t = e["title"] as? String, let u = e["url"] as? String else { return nil }
            return RadarCuration.Extra(title: t, url: u, source: e["source"] as? String ?? "", date: e["date"] as? String ?? "",
                                       tldr: e["tldr"] as? String ?? "", reason: e["reason"] as? String ?? "")
        }
        return RadarCuration(overview: obj["overview"] as? String ?? "", picks: picks, extra: extra)
    }

    /// 文本里第一个完整的 JSON 对象
    static func extractJSONObject(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escape = false
        for i in text[start...].indices {
            let ch = text[i]
            if inString {
                if escape { escape = false } else if ch == "\\" { escape = true } else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(text[start...i]) }
            default: break
            }
        }
        return nil
    }

    // MARK: 领域综述

    static let radarSummaryBase = """
    你是一位资深的科研导师，熟悉 AI 各方向的发展脉络，擅长帮研究生梳理一个领域的全貌并指出值得投入的方向。表述具体、有信息量，不写空话套话；引用具体工作时写出名称（论文 / 模型名）。不确定的事实不要编造。用简体中文、Markdown 格式输出，不要运行任何命令。
    """

    static func radarSummaryRequest(topic: ResearchTopic, library: [RadarLibraryPaper], recent: [RadarItem], now: Date = Date()) -> String {
        var s = """
        请为我关注的研究方向写一份“领域综述”，帮我快速把握这个方向的全貌、最新进展，以及我自己的阅读覆盖情况。

        【方向】\(topic.name)
        【我的关注点】\(topic.focus.isEmpty ? "（未填写）" : topic.focus)
        【关键词】\(topic.keywords.joined(separator: "、"))
        【今天】\(dateText(now))

        """
        if library.isEmpty {
            s += "\n【我的文献库】这个方向还没有论文。\n"
        } else {
            s += "\n【我的文献库里这个方向的论文】共 \(library.count) 篇：\n" + library.prefix(60).map(\.line).joined(separator: "\n") + "\n"
        }
        if !recent.isEmpty {
            s += "\n【最近 \(topic.days) 天的精选内容】\n"
            for c in recent.prefix(25) {
                var line = "- (\(c.kind.label)) \(c.titleZh ?? c.title)（\(dateText(c.date))，\(c.source)）"
                if let t = c.tldr ?? (c.summary.isEmpty ? nil : String(c.summary.prefix(160))) { line += "：\(t)" }
                s += line + "\n"
            }
        }
        s += """

        请按下面的结构输出（使用 Markdown 二级标题，每节都要有实质内容）：

        ## 一句话现状
        这个方向目前处在什么阶段、主要矛盾是什么（不超过 80 字）。

        ## 主要技术路线
        3–6 条主流路线。每条写：核心思想、代表工作（优先引用我文献库里的论文，标注「库内」）、优势与局限。

        ## 最近的重要进展
        结合最近的精选内容，按重要性列出 3–8 条，说明它们推动了什么。

        ## 我的阅读覆盖情况
        我的文献库覆盖了哪些路线，明显缺少哪些重要路线或经典工作。

        ## 开放问题与研究机会
        3–6 个仍未解决、值得投入的问题，尽量具体。

        ## 接下来建议读
        5–8 篇（可以是我库里待读的、最近精选里的，或者我缺的经典工作），每篇一句话说明为什么。
        """
        if topic.webSearch {
            s += "\n\n可以联网搜索补充最新信息（例如最近发布的新模型），引用时附上链接。"
        }
        return s
    }
}
