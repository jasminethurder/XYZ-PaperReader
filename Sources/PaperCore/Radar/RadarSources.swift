import Foundation

// MARK: - 各来源的抓取

public enum RadarSources {
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func day(_ d: Date) -> String { dayFormatter.string(from: d) }

    static func get(_ url: URL) async throws -> Data {
        let (data, resp) = try await HTTPClient.shared.data(from: url)
        guard (200..<300).contains(resp.statusCode) else { throw HTTPError.status(resp.statusCode, url) }
        return data
    }

    // MARK: arXiv

    public struct ArxivHarvest: Sendable {
        public var papers: [ArxivMetadata]
        /// 用了备用来源时的说明
        public var note: String?
    }

    /// 最近的论文：优先用一小时内的缓存，再用 arXiv 接口；接口不可用时改用备用来源
    public static func arxiv(query: String, since: Date, cacheDir: URL? = nil, now: Date = Date()) async throws -> ArxivHarvest {
        let days = Int(now.timeIntervalSince(since) / 86400)
        let cache = cacheDir?.appendingPathComponent("arxiv-\(StableHash.hex("\(days)|\(query)", bytes: 8)).json")
        if let cache, let t = (try? cache.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           now.timeIntervalSince(t) < 3600, let d = try? Data(contentsOf: cache), let list = try? JSONDecoder().decode([ArxivMetadata].self, from: d) {
            return ArxivHarvest(papers: list)
        }
        do {
            let list = try await arxivAPI(query: query, since: since)
            if let cache, !list.isEmpty {
                try? FileManager.default.ensureDirectory(cache.deletingLastPathComponent())
                try? JSONEncoder().encode(list).write(to: cache, options: .atomic)
            }
            return ArxivHarvest(papers: list)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            let reason = (error as? ArxivBlocked).map { "接口暂时拒绝访问（\(ArxivBlocked.clock($0.until)) 后再用）" } ?? "接口不可用（\(RadarEngine.describe(error))）"
            do {
                let r = try await ArxivFallback.recent(query: query, since: since, now: now)
                return ArxivHarvest(papers: r.papers, note: "\(reason)，这次改用 OpenAlex 和 arXiv RSS，最近几天的论文可能不全" + (r.gap.map { "；" + $0 } ?? ""))
            } catch let second {
                throw ArxivError.unavailable("\(reason)；备用来源也失败：\(RadarEngine.describe(second))")
            }
        }
    }

    /// 按提交时间倒序取最近的论文，直到超出时间范围（最多 3 页 × 200 篇）
    static func arxivAPI(query: String, since: Date) async throws -> [ArxivMetadata] {
        var out: [ArxivMetadata] = []
        for page in 0..<3 {
            var comps = URLComponents(string: ArxivClient.apiBase)!
            comps.queryItems = [
                URLQueryItem(name: "search_query", value: query),
                URLQueryItem(name: "start", value: String(page * 200)),
                URLQueryItem(name: "max_results", value: "200"),
                URLQueryItem(name: "sortBy", value: "submittedDate"),
                URLQueryItem(name: "sortOrder", value: "descending"),
            ]
            let entries = AtomFeedParser.parse(try await ArxivGate.shared.data(from: comps.url!))
            out += entries.filter { ($0.published ?? .distantPast) >= since }
            if entries.count < 200 { break }
            if let last = entries.last?.published, last < since { break }
        }
        return out
    }

    // MARK: Hugging Face 每日论文

    public struct HFDailyPaper: Codable, Sendable {
        public var arxivId: String
        public var title: String
        public var summary: String
        public var upvotes: Int
        public var authors: [String]
        public var published: Date?
        public var keywords: [String]
        public var org: String?
    }

    /// since 到今天每一天的 HF 每日论文（过去的日期会缓存在磁盘上）
    public static func hfDaily(since: Date, cacheDir: URL?) async throws -> [HFDailyPaper] {
        var days: [String] = []
        var d = since
        let now = Date()
        while d <= now.addingTimeInterval(86400) && days.count < 92 {
            days.append(dayFormatter.string(from: d))
            d = d.addingTimeInterval(86400)
        }
        // 最多同时请求 4 天；个别日期失败不影响其他日期，全部失败才报错
        let results = await withTaskGroup(of: Result<[HFDailyPaper], Error>.self) { group -> [Result<[HFDailyPaper], Error>] in
            var out: [Result<[HFDailyPaper], Error>] = []
            var it = days.makeIterator()
            func add(_ day: String) {
                group.addTask {
                    do { return .success(try await hfDailyDay(day, cacheDir: cacheDir)) } catch { return .failure(error) }
                }
            }
            for _ in 0..<4 { if let day = it.next() { add(day) } }
            while let r = await group.next() {
                out.append(r)
                if let day = it.next() { add(day) }
            }
            return out
        }
        var all: [HFDailyPaper] = []
        var lastError: Error?
        for r in results {
            switch r {
            case .success(let list): all += list
            case .failure(let e): lastError = e
            }
        }
        if all.isEmpty, let lastError { throw lastError }
        // 同一篇可能出现在几天里，保留点赞最多的那条
        var best: [String: HFDailyPaper] = [:]
        for p in all where best[p.arxivId].map({ $0.upvotes < p.upvotes }) ?? true { best[p.arxivId] = p }
        return Array(best.values)
    }

    static func hfDailyDay(_ day: String, cacheDir: URL?) async throws -> [HFDailyPaper] {
        let cacheFile = cacheDir?.appendingPathComponent("hf-daily-\(day).json")
        // 两天以前的日期内容基本不变了，用缓存
        let isOld = dayFormatter.date(from: day).map { Date().timeIntervalSince($0) > 3 * 86400 } ?? false
        if isOld, let f = cacheFile, let data = try? Data(contentsOf: f), let cached = try? JSONDecoder().decode([HFDailyPaper].self, from: data) {
            return cached
        }
        let url = URL(string: "https://huggingface.co/api/daily_papers?date=\(day)&limit=100")!
        let data = try await get(url)
        let list = parseHFDaily(data)
        if isOld, let f = cacheFile, let enc = try? JSONEncoder().encode(list) {
            try? FileManager.default.ensureDirectory(f.deletingLastPathComponent())
            try? enc.write(to: f, options: .atomic)
        }
        return list
    }

    public static func parseHFDaily(_ data: Data) -> [HFDailyPaper] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { e in
            guard let p = e["paper"] as? [String: Any], let id = p["id"] as? String, let title = p["title"] as? String else { return nil }
            let authors = (p["authors"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            let org = ((p["organization"] as? [String: Any]) ?? (e["organization"] as? [String: Any])).flatMap { ($0["fullname"] as? String) ?? ($0["name"] as? String) }
            let published = (p["publishedAt"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
            return HFDailyPaper(arxivId: id, title: stripLatex(clean(title)), summary: stripLatex(clean(p["summary"] as? String ?? "")),
                                upvotes: p["upvotes"] as? Int ?? 0, authors: authors, published: published,
                                keywords: p["ai_keywords"] as? [String] ?? [], org: org)
        }
    }

    /// 清理多余的缓存（超过 60 天的）
    public static func pruneCache(_ dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for f in files {
            let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if Date().timeIntervalSince(d) > 60 * 86400 { try? FileManager.default.removeItem(at: f) }
        }
    }

    // MARK: RSS / Atom

    public struct FeedEntry: Sendable, Hashable {
        public var title: String
        public var link: String
        public var summary: String
        public var date: Date?
        public var authors: [String]
    }

    public static func feed(_ url: URL) async throws -> [FeedEntry] {
        FeedParser.parse(try await get(url), base: url)
    }

    // MARK: Hugging Face 机构的新模型

    public struct HFModel: Sendable, Hashable {
        public var id: String
        public var likes: Int
        public var downloads: Int
        public var created: Date?
        public var pipeline: String?
        /// 同一次发布的其他版本（量化版、Base 版等）
        public var variants: [String]
    }

    public static func hfModels(org: String, since: Date) async throws -> [HFModel] {
        let o = org.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        var comps = URLComponents(string: "https://huggingface.co/api/models")!
        comps.queryItems = [
            URLQueryItem(name: "author", value: o),
            URLQueryItem(name: "sort", value: "createdAt"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "40"),
        ]
        let data = try await get(comps.url!)
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let models: [HFModel] = arr.compactMap { m in
            guard let id = (m["id"] as? String) ?? (m["modelId"] as? String) else { return nil }
            if (m["private"] as? Bool) == true { return nil }
            let created = (m["createdAt"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
            return HFModel(id: id, likes: m["likes"] as? Int ?? 0, downloads: m["downloads"] as? Int ?? 0, created: created,
                           pipeline: m["pipeline_tag"] as? String, variants: [])
        }.filter { ($0.created ?? .distantPast) >= since }
        return groupVariants(models)
    }

    /// 量化版、Base / Instruct 等算同一次发布，合并成一条（取名字最短的作为代表）
    static func groupVariants(_ models: [HFModel]) -> [HFModel] {
        let suffixes = ["fp8", "fp16", "bf16", "int4", "int8", "gguf", "awq", "gptq", "mlx", "4bit", "8bit", "w4a16", "w8a8",
                        "nvfp4", "mxfp4", "base", "instruct", "chat", "thinking", "it", "hf", "dynamic", "preview"]
        let sizeRe = try! NSRegularExpression(pattern: #"[-_]a?\d+(\.\d+)?[bmk](?=$|[-_])"#)
        func family(_ id: String) -> String {
            var name = id.lowercased()
            // 参数规模：Qwen3-VL-8B、Qwen3-235B-A22B 算同一系列
            name = sizeRe.stringByReplacingMatches(in: name, range: NSRange(location: 0, length: (name as NSString).length), withTemplate: "")
            var changed = true
            while changed {
                changed = false
                for s in suffixes where name.hasSuffix("-" + s) || name.hasSuffix("_" + s) {
                    name = String(name.dropLast(s.count + 1)); changed = true
                }
            }
            return name
        }
        var groups: [String: [HFModel]] = [:]
        var order: [String] = []
        // 名字短的先处理，MiniMax-H3-Image-PE 归到 MiniMax-H3-Image 下
        for m in models.sorted(by: { family($0.id).count < family($1.id).count }) {
            var f = family(m.id)
            if let parent = order.first(where: { f.hasPrefix($0 + "-") }) { f = parent }
            if groups[f] == nil { order.append(f) }
            groups[f, default: []].append(m)
        }
        order.sort { (groups[$0]?.compactMap(\.created).min() ?? .distantPast) > (groups[$1]?.compactMap(\.created).min() ?? .distantPast) }
        return order.compactMap { f in
            guard let g = groups[f], var lead = g.min(by: { $0.id.count < $1.id.count }) else { return nil }
            lead.likes = g.map(\.likes).max() ?? lead.likes
            lead.downloads = g.map(\.downloads).reduce(0, +)
            lead.created = g.compactMap(\.created).min() ?? lead.created
            lead.variants = g.map(\.id).filter { $0 != lead.id }
            return lead
        }
    }

    // MARK: 新闻列表网页

    public struct PageLink: Sendable, Hashable {
        public var url: String
        public var title: String
        public var summary: String
        public var date: Date?
    }

    /// 列表页上的文章链接，再用网站的 sitemap.xml 补上日期（以及列表页上没露出来的新文章）
    public static func pageLinks(_ url: URL) async throws -> [PageLink] {
        async let pageData = get(url)
        async let sitemap = sitemapEntries(for: url)
        let html = String(decoding: try await pageData, as: UTF8.self)
        var links = extractLinks(html: html, page: url)
        let dated = await sitemap
        guard !dated.isEmpty else { return links }
        let lastmod = Dictionary(dated.map { ($0.url, $0.date) }, uniquingKeysWith: { a, _ in a })
        for i in links.indices where links[i].date == nil { links[i].date = lastmod[links[i].url] }
        let known = Set(links.map(\.url))
        // sitemap 里最近更新、列表页上没有的文章：标题用网址里的名字
        for e in dated.sorted(by: { $0.date > $1.date }).prefix(40) where !known.contains(e.url) {
            links.append(PageLink(url: e.url, title: titleFromSlug(e.url), summary: "", date: e.date))
        }
        return links
    }

    /// 网站 sitemap 中与列表页同一栏目的网址和更新时间（取不到就返回空）
    static func sitemapEntries(for page: URL) async -> [(url: String, date: Date)] {
        guard let scheme = page.scheme, let host = page.host, let root = URL(string: "\(scheme)://\(host)/sitemap.xml") else { return [] }
        var prefix = page.path
        if !prefix.hasSuffix("/") { prefix += "/" }
        func parse(_ data: Data) -> (urls: [(String, Date?)], children: [String]) {
            let x = String(decoding: data, as: UTF8.self)
            let re = try! NSRegularExpression(pattern: #"<(url|sitemap)>\s*<loc>\s*([^<\s]+)\s*</loc>(?:\s*<lastmod>\s*([^<\s]+)\s*</lastmod>)?"#)
            let ns = x as NSString
            var urls: [(String, Date?)] = [], children: [String] = []
            for m in re.matches(in: x, range: NSRange(location: 0, length: ns.length)) {
                let loc = decodeEntities(ns.substring(with: m.range(at: 2)))
                if ns.substring(with: m.range(at: 1)) == "sitemap" { children.append(loc); continue }
                let d = m.range(at: 3).location == NSNotFound ? nil : FeedParser.parseDate(ns.substring(with: m.range(at: 3)))
                urls.append((loc, d))
            }
            return (urls, children)
        }
        guard let data = try? await get(root) else { return [] }
        var (urls, children) = parse(data)
        // sitemap 索引：只看名字像新闻 / 博客的子 sitemap（最多 3 个）
        if urls.isEmpty, !children.isEmpty {
            let key = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            let picked = children.filter { c in let l = c.lowercased(); return l.contains(key) || l.contains("news") || l.contains("blog") || l.contains("post") }.prefix(3)
            for c in picked { if let u = URL(string: c), let d = try? await get(u) { urls += parse(d).urls } }
        }
        return urls.compactMap { loc, d in
            guard let d, let u = URL(string: loc), u.host == host, u.path.hasPrefix(prefix), u.path.count > prefix.count + 3 else { return nil }
            return (scheme + "://" + host + u.path, d)
        }
    }

    /// 网址最后一段转成标题：claude-frontier-academy → Claude frontier academy
    static func titleFromSlug(_ url: String) -> String {
        let slug = URL(string: url)?.lastPathComponent ?? url
        let words = slug.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// 网页中指向同一栏目下文章的链接，例如 /news 页面里的 /news/xxx
    public static func extractLinks(html: String, page: URL) -> [PageLink] {
        let re = try! NSRegularExpression(pattern: #"<a\s[^>]*?href\s*=\s*["']([^"'#]+)["'][^>]*>(.*?)</a>"#,
                                          options: [.caseInsensitive, .dotMatchesLineSeparators])
        var prefix = page.path
        if !prefix.hasSuffix("/") { prefix += "/" }
        let ns = html as NSString
        var seen = Set<String>()
        var out: [PageLink] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let href = ns.substring(with: m.range(at: 1))
            guard let u = URL(string: href, relativeTo: page)?.absoluteURL, u.host == page.host else { continue }
            let path = u.path
            guard path.hasPrefix(prefix), path.count > prefix.count + 3 else { continue }
            let key = u.scheme! + "://" + u.host! + path
            // 文字块：按标签切开
            let inner = ns.substring(with: m.range(at: 2))
            let parts = inner.replacingOccurrences(of: #"<[^>]+>"#, with: "\u{1}", options: .regularExpression)
                .components(separatedBy: "\u{1}")
                .map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let date = parts.lazy.compactMap { parseLooseDate($0) }.first
            let texts = parts.filter { parseLooseDate($0) == nil && $0.count >= 4 }
            // 第一个够长的文字块当标题（分类标签、日期一般更短）
            guard let title = texts.first(where: { $0.count >= 16 }) else { continue }
            guard seen.insert(key).inserted else { continue }
            let rest = texts.filter { $0 != title && $0.count > 30 }.joined(separator: " ")
            out.append(PageLink(url: key, title: title, summary: String(rest.prefix(600)), date: date))
        }
        return out
    }

    // MARK: 文本工具

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        let map = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&apos;": "'",
                   "&nbsp;": " ", "&#8217;": "’", "&#8216;": "‘", "&#8220;": "“", "&#8221;": "”", "&#8211;": "–", "&#8212;": "—",
                   "&rsquo;": "’", "&lsquo;": "‘", "&ldquo;": "“", "&rdquo;": "”", "&ndash;": "–", "&mdash;": "—", "&hellip;": "…"]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        // 其他数字实体
        let re = try! NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);")
        let ns = t as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            let num = ns.substring(with: m.range(at: 2))
            if let v = UInt32(num, radix: hex ? 16 : 10), let sc = Unicode.Scalar(v) { result.unicodeScalars.append(sc) }
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    /// arXiv 标题 / 摘要里的 LaTeX 标记：\textbf{X} → X，\% → %，$^2$ → ^2
    public static func stripLatex(_ s: String) -> String {
        guard s.contains("\\") || s.contains("$") else { return s }
        var t = s
        let re = try! NSRegularExpression(pattern: #"\\(?:textbf|textit|emph|texttt|textsc|textrm|mathrm|mathbf|mathit|mathcal|text|url|href)\{([^{}]*)\}"#)
        for _ in 0..<3 {
            let ns = t as NSString
            let next = re.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns.length), withTemplate: "$1")
            if next == t { break }
            t = next
        }
        for (a, b) in [("\\%", "%"), ("\\&", "&"), ("\\_", "_"), ("\\#", "#"), ("~", " "), ("``", "“"), ("''", "”"), ("\\times", "×"), ("\\sim", "~"), ("\\approx", "≈"), ("\\leq", "≤"), ("\\geq", "≥")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        // 行内公式：只在内容很短（如 $^2$、$\pi_0$）时展开成普通文字：π₀、²
        let math = try! NSRegularExpression(pattern: #"\$([^$]{1,24})\$"#)
        let ns = t as NSString
        var out = ""
        var last = 0
        for m in math.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += plainMath(ns.substring(with: m.range(at: 1)))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static let greek: [(String, String)] = [
        ("alpha", "α"), ("beta", "β"), ("gamma", "γ"), ("delta", "δ"), ("epsilon", "ε"), ("varepsilon", "ε"), ("theta", "θ"),
        ("lambda", "λ"), ("mu", "μ"), ("pi", "π"), ("rho", "ρ"), ("sigma", "σ"), ("tau", "τ"), ("phi", "φ"), ("varphi", "φ"),
        ("chi", "χ"), ("psi", "ψ"), ("omega", "ω"), ("Delta", "Δ"), ("Gamma", "Γ"), ("Omega", "Ω"), ("Phi", "Φ"), ("infty", "∞"),
    ]
    static let subscripts: [Character: Character] = ["0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉", "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎"]
    static let superscripts: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ"]

    /// 很短的行内公式转成普通文字：\pi_0 → π₀，^{2} → ²；转不了的上下标保留 _ / ^
    static func plainMath(_ s: String) -> String {
        var t = s
        // 长的命令名先替换（varepsilon 在 epsilon 之前）
        for (k, v) in greek.sorted(by: { $0.0.count > $1.0.count }) {
            t = t.replacingOccurrences(of: "\\" + k, with: v)
        }
        // _{...} 整组，或 _ 后的单个字符
        let script = try! NSRegularExpression(pattern: #"([_^])(?:\{([^{}]*)\}|(.))"#)
        let ns = t as NSString
        var out = ""
        var last = 0
        for m in script.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let mark = ns.substring(with: m.range(at: 1))
            let table = mark == "_" ? subscripts : superscripts
            let body = ns.substring(with: m.range(at: 2).location != NSNotFound ? m.range(at: 2) : m.range(at: 3))
            if !body.isEmpty && body.allSatisfy({ table[$0] != nil }) {
                out += String(body.map { table[$0]! })
            } else {
                out += mark + body
            }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "").replacingOccurrences(of: "\\", with: "")
    }

    /// 去掉 HTML 标签、合并空白
    public static func clean(_ s: String) -> String {
        var t = s
        if t.contains("<") { t = t.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression) }
        t = decodeEntities(t)
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let looseFormats: [DateFormatter] = ["MMM d, yyyy", "MMMM d, yyyy", "d MMM yyyy", "d MMMM yyyy", "yyyy-MM-dd", "yyyy/MM/dd"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = $0
        return f
    }

    /// 网页上的日期文字，例如 “Nov 24, 2026”
    static func parseLooseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 8, t.count <= 20, t.contains(where: \.isNumber) else { return nil }
        for f in looseFormats { if let d = f.date(from: t) { return d } }
        return nil
    }
}

// MARK: - RSS / Atom 解析

final class FeedParser: NSObject, XMLParserDelegate {
    private var entries: [RadarSources.FeedEntry] = []
    private var inItem = false
    private var inAuthor = false
    private var text = ""
    private var title = "", link = "", summary = "", content = "", date = "", authors: [String] = []
    private var altLink: String?
    private let base: URL

    init(base: URL) { self.base = base }

    static func parse(_ data: Data, base: URL) -> [RadarSources.FeedEntry] {
        let p = FeedParser(base: base)
        let x = XMLParser(data: data)
        x.delegate = p
        x.shouldProcessNamespaces = false
        x.parse()
        return p.entries
    }

    static let rfc822: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z",
                                          "EEE, d MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z",
                                          "EEE, dd MMM yyyy"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        return f
    }

    static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if let d = RadarSources.iso.date(from: t) ?? RadarSources.isoPlain.date(from: t) { return d }
        for f in rfc822 { if let d = f.date(from: t) { return d } }
        return RadarSources.dayFormatter.date(from: String(t.prefix(10)))
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item", "entry":
            inItem = true
            title = ""; link = ""; summary = ""; content = ""; date = ""; authors = []; altLink = nil
        case "author", "dc:creator":
            inAuthor = true
        case "link" where inItem:
            // Atom：<link href="…" rel="alternate"/>
            if let href = attributes["href"] {
                let rel = attributes["rel"] ?? "alternate"
                if rel == "alternate" && altLink == nil { altLink = href }
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { text += String(decoding: CDATABlock, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }
        guard inItem else { return }
        switch name {
        case "title": title = v
        case "link": if !v.isEmpty { link = v }
        case "description", "summary": summary = v
        case "content:encoded", "content": if content.isEmpty { content = v }
        case "pubDate", "published", "dc:date": if date.isEmpty || name != "dc:date" { date = v }
        case "updated": if date.isEmpty { date = v }
        case "name" where inAuthor: if !v.isEmpty { authors.append(v) }
        case "dc:creator": if !v.isEmpty { authors.append(v) }; inAuthor = false
        case "author": if authors.isEmpty, !v.isEmpty, !v.contains("@") { authors.append(v) }; inAuthor = false
        case "item", "entry":
            inItem = false
            let raw = link.isEmpty ? (altLink ?? "") : link
            guard !title.isEmpty, !raw.isEmpty, let u = URL(string: raw, relativeTo: base)?.absoluteURL else { return }
            let body = RadarSources.clean(summary.isEmpty ? content : summary)
            entries.append(RadarSources.FeedEntry(title: RadarSources.clean(title), link: u.absoluteString,
                                                  summary: String(body.prefix(1200)), date: Self.parseDate(date), authors: authors))
        default: break
        }
    }
}
