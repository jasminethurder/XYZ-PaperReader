import Foundation

/// 联网查询正式出处和被引次数。
/// - OpenAlex：按 arXiv 编号批量查，一次最多 40 篇
/// - Crossref：按 DOI，或者按标题 + 作者严格核对
/// - OpenReview：只在用户点“查询”时，用它的公开搜索按标题查一次（ICLR / NeurIPS / CoRL 等，带 Oral、Spotlight）
/// 请求里只有公开论文的编号、DOI 和标题，不带账号、邮箱或任何密钥
public enum VenueLookup {
    public struct Query: Sendable, Hashable {
        public var id: String
        public var arxivId: String?
        public var doi: String?
        public var title: String
        public var authors: [String]

        public init(id: String, arxivId: String?, doi: String?, title: String, authors: [String]) {
            self.id = id
            self.arxivId = arxivId
            self.doi = doi
            self.title = title
            self.authors = authors
        }

        public init(_ p: Paper) { self.init(id: p.id, arxivId: p.arxivId, doi: p.doi, title: p.displayTitle, authors: p.authors) }
    }

    public struct Found: Sendable, Equatable {
        public var venues: [Venue] = []
        public var citations: Int?
        /// 至少有一个来源正常返回；全部失败时不记“已查询”，下次再试
        public var answered = false
        /// 这一轮该查的来源都正常返回了（`run` 填写）。完整检索时据此记“已检索”：有来源没查到就下次再查
        public var complete = false

        mutating func add(_ o: Found) {
            for v in o.venues {
                if let i = venues.firstIndex(where: { $0.isSameVenue(v) && ($0.year == nil || v.year == nil || abs($0.year! - v.year!) <= 1) }) { venues[i] = venues[i].filled(from: v) } else { venues.append(v) }
            }
            if let c = o.citations { citations = max(citations ?? 0, c) }
            answered = answered || o.answered
        }
    }

    static let openAlexGate = gate("OpenAlex", "openalex-api.json")
    static let crossrefGate = gate("Crossref", "crossref-api.json")
    static let openReviewGate = gate("OpenReview", "openreview-api.json", gap: 2)

    private static func gate(_ site: String, _ file: String, gap: TimeInterval = 1.1) -> ArxivGate {
        ArxivGate(stateURL: AppPaths.supportDirectory.appendingPathComponent(file), site: site, gap: gap, cooldown: 3600) {
            try await HTTPClient.shared.data(from: $0, retryStatus: false)
        }
    }

    // MARK: 标题核对

    /// 标题里只留字母和数字，用来比较是否同一篇
    static func titleKey(_ s: String) -> String {
        RadarSources.stripLatex(s).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    static func sameTitle(_ a: String, _ b: String) -> Bool {
        let x = titleKey(a), y = titleKey(b)
        guard x.count >= 8, y.count >= 8 else { return !x.isEmpty && x == y }
        if x == y { return true }
        // 副标题写法不同：一个是另一个的开头，而且长度接近
        let (s, l) = x.count < y.count ? (x, y) : (y, x)
        return s.count >= 24 && l.hasPrefix(s) && Double(s.count) / Double(l.count) > 0.85
    }

    static func familyKey(_ name: String) -> String {
        let n = Citation.split(name).family
        return n.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).filter(\.isLetter)
    }

    /// 至少有一位作者的姓对得上；任何一边没有作者信息时不能确认
    static func shareAuthor(_ a: [String], _ b: [String]) -> Bool {
        let x = Set(a.map(familyKey).filter { $0.count > 1 }), y = Set(b.map(familyKey).filter { $0.count > 1 })
        return !x.isDisjoint(with: y)
    }

    // MARK: OpenAlex

    static func openAlexURL(_ arxivIds: [String]) -> URL {
        var c = URLComponents(string: "https://api.openalex.org/works")!
        c.queryItems = [URLQueryItem(name: "filter", value: "doi:" + arxivIds.map { "10.48550/arxiv.\($0.lowercased())" }.joined(separator: "|")),
                        URLQueryItem(name: "per-page", value: "100"),
                        URLQueryItem(name: "select", value: "doi,title,publication_year,cited_by_count,locations,primary_location,biblio")]
        return c.url!
    }

    private struct AlexResponse: Decodable {
        struct Source: Decodable { var display_name: String?; var type: String? }
        struct Location: Decodable { var landing_page_url: String?; var version: String?; var source: Source? }
        struct Biblio: Decodable { var volume: String?; var issue: String?; var first_page: String?; var last_page: String? }
        struct Work: Decodable {
            var doi: String?
            var title: String?
            var publication_year: Int?
            var cited_by_count: Int?
            var locations: [Location]?
            var primary_location: Location?
            var biblio: Biblio?
        }
        var results: [Work]
    }

    /// 返回 arXiv 编号 → 结果
    static func parseOpenAlex(_ data: Data, queries: [Query]) -> [String: Found]? {
        guard let r = try? JSONDecoder().decode(AlexResponse.self, from: data) else { return nil }
        var out: [String: Found] = [:]
        for w in r.results {
            let urls = (w.locations ?? []).compactMap(\.landing_page_url) + [w.doi].compactMap { $0 }
            let ids = Set(urls.compactMap { u -> String? in
                guard u.range(of: "arxiv", options: .caseInsensitive) != nil else { return nil }
                let tail = u.replacingOccurrences(of: #"^.*(abs/|arxiv\.)(?=\d|[a-z\-]+(\.[a-z]{2})?/\d)"#, with: "", options: [.regularExpression, .caseInsensitive])
                return ArxivID.parse(tail)?.base.lowercased()
            })
            for q in queries {
                guard let a = q.arxivId?.lowercased(), ids.contains(a), let t = w.title, sameTitle(t, q.title) else { continue }
                var f = Found(citations: w.cited_by_count, answered: true)
                for l in w.locations ?? [] {
                    guard l.version == "publishedVersion", let s = l.source, let name = s.display_name,
                          ["journal", "conference"].contains(s.type ?? ""), name.range(of: "arxiv", options: .caseInsensitive) == nil else { continue }
                    let first = l.landing_page_url == w.primary_location?.landing_page_url
                    guard var v = published(container: [name], event: nil, type: s.type == "journal" ? "journal-article" : "proceedings-article",
                                            year: first ? yearOf(l.landing_page_url, reported: w.publication_year) : yearOf(l.landing_page_url, reported: nil), source: .openAlex) else { continue }
                    if let u = l.landing_page_url {
                        if let d = doi(in: u) { v.doi = d } else { v.url = u }
                    }
                    if first, v.kind == .journal {
                        v.volume = w.biblio?.volume
                        v.issue = w.biblio?.issue
                    }
                    if first, let a = w.biblio?.first_page, let b = w.biblio?.last_page, a != b || v.kind == .conference { v.pages = a == b ? a : "\(a)–\(b)" }
                    f.add(Found(venues: [v]))
                }
                if out[a] == nil { out[a] = f } else { out[a]!.add(f) }
            }
        }
        return out
    }

    /// 数据库里的年份是出版年份。PMLR 的 CoRL 论文集常在次年初出版，按卷号换算回会议年份
    static func yearOf(_ url: String?, reported: Int?) -> Int? {
        guard let url else { return reported }
        let corl = ["v78": 2017, "v87": 2018, "v100": 2019, "v155": 2020, "v164": 2021, "v205": 2022, "v229": 2023, "v270": 2024, "v305": 2025]
        if let r = url.range(of: #"mlr\.press/v\d+"#, options: .regularExpression), let y = corl[String(url[r].split(separator: "/").last ?? "")] { return y }
        if let r = url.range(of: #"(neurips\.cc|nips\.cc)/paper(_files/paper)?/\d{4}"#, options: .regularExpression), let y = Int(url[r].suffix(4)) { return y }
        return reported
    }

    static func doi(in url: String) -> String? {
        guard let r = url.range(of: #"10\.\d{4,9}/\S+"#, options: .regularExpression) else { return nil }
        let d = String(url[r]).lowercased()
        return d.hasPrefix("10.48550/") ? nil : d
    }

    public static func openAlex(_ queries: [Query]) async throws -> [String: Found] {
        let ids = queries.compactMap(\.arxivId)
        guard !ids.isEmpty else { return [:] }
        guard let r = parseOpenAlex(try await openAlexGate.data(from: openAlexURL(ids)), queries: queries) else { throw ArxivError.unavailable("OpenAlex 返回了无法解析的数据") }
        return r
    }

    // MARK: Crossref

    private static let crossrefFields = "DOI,title,container-title,type,issued,event,author,volume,issue,page,is-referenced-by-count"

    static func crossrefURL(doi: String) -> URL? {
        doi.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))).flatMap { URL(string: "https://api.crossref.org/works/\($0)") }
    }

    static func crossrefURL(title: String, author: String?) -> URL {
        var c = URLComponents(string: "https://api.crossref.org/works")!
        c.queryItems = [URLQueryItem(name: "query.bibliographic", value: title), URLQueryItem(name: "rows", value: "8"), URLQueryItem(name: "select", value: crossrefFields)]
        if let author { c.queryItems?.append(URLQueryItem(name: "query.author", value: author)) }
        return c.url!
    }

    struct CrossrefItem: Decodable {
        struct Author: Decodable { var given: String?; var family: String?; var name: String? }
        struct DateParts: Decodable { var parts: [[Int?]]?; enum CodingKeys: String, CodingKey { case parts = "date-parts" }; var year: Int? { parts?.first?.first ?? nil } }
        struct Event: Decodable { var name: String?; var acronym: String?; var start: DateParts? }
        var doi: String?
        var title: [String]?
        var container: [String]?
        var type: String?
        var issued: DateParts?
        var event: Event?
        var author: [Author]?
        var volume: String?
        var issue: String?
        var page: String?
        var cited: Int?
        enum CodingKeys: String, CodingKey { case doi = "DOI", title, container = "container-title", type, issued, event, author, volume, issue, page, cited = "is-referenced-by-count" }
    }

    static func parseCrossref(_ data: Data) -> [CrossrefItem]? {
        struct One: Decodable { var message: CrossrefItem }
        struct Many: Decodable { struct M: Decodable { var items: [CrossrefItem] }; var message: M }
        if let m = try? JSONDecoder().decode(Many.self, from: data) { return m.message.items }
        return (try? JSONDecoder().decode(One.self, from: data)).map { [$0.message] }
    }

    /// 只认标题一致、作者对得上的正式出版物。预印本、补充材料不算
    static func crossrefVenues(_ items: [CrossrefItem], query q: Query) -> Found {
        var f = Found(answered: true)
        for i in items {
            guard let t = i.title?.first, sameTitle(t, q.title), ["journal-article", "proceedings-article", "book-chapter"].contains(i.type ?? "") else { continue }
            let authors = (i.author ?? []).compactMap { a in a.family.map { [a.given, $0].compactMap { $0 }.joined(separator: " ") } ?? a.name }
            guard q.authors.isEmpty || shareAuthor(authors, q.authors) else { continue }
            guard var v = published(container: i.container ?? [], event: (i.event?.name, i.event?.acronym, i.event?.start?.year), type: i.type ?? "", year: i.issued?.year, source: .crossref) else { continue }
            v.doi = i.doi?.lowercased()
            if v.kind == .journal {
                v.volume = i.volume
                v.issue = i.issue
            }
            v.pages = i.page?.replacingOccurrences(of: "-", with: "–")
            f.add(Found(venues: [v], citations: i.cited))
        }
        return f
    }

    /// thorough：已经按 DOI 查到时，仍按标题再找一次（会议论文后来扩展成期刊的情况）
    public static func crossref(_ q: Query, doi: String? = nil, thorough: Bool = false) async throws -> Found {
        var found = Found()
        if let d = doi ?? q.doi, let u = crossrefURL(doi: d) {
            do {
                if let items = parseCrossref(try await crossrefGate.data(from: u)) {
                    found = crossrefVenues(items, query: q)
                    if !found.venues.isEmpty, !thorough { return found }
                }
            } catch HTTPError.status(404, _) {}
        }
        guard titleKey(q.title).count >= 8 else {
            found.answered = true
            return found
        }
        // 团队名（Octo Model Team）在 Crossref 里通常没有，用第一位真人作者
        let first = AuthorNames.clean(q.authors).first { !AuthorNames.isGroup($0) }.map { Citation.split($0).family }
        guard let items = parseCrossref(try await crossrefGate.data(from: crossrefURL(title: q.title, author: first))) else { throw ArxivError.unavailable("Crossref 返回了无法解析的数据") }
        found.add(crossrefVenues(items, query: q))
        return found
    }

    // MARK: OpenReview

    static func openReviewURL(_ title: String) -> URL {
        var c = URLComponents(string: "https://api2.openreview.net/notes/search")!
        c.queryItems = [URLQueryItem(name: "term", value: title), URLQueryItem(name: "type", value: "terms"), URLQueryItem(name: "content", value: "title"),
                        URLQueryItem(name: "group", value: "all"), URLQueryItem(name: "source", value: "forum"), URLQueryItem(name: "limit", value: "12")]
        return c.url!
    }

    static func parseOpenReview(_ data: Data, query q: Query) -> Found? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let notes = root["notes"] as? [[String: Any]] else { return nil }
        var f = Found(answered: true)
        for n in notes {
            let c = n["content"] as? [String: Any] ?? [:]
            func value(_ k: String) -> Any? { (c[k] as? [String: Any])?["value"] ?? c[k] }
            guard let t = value("title") as? String, sameTitle(t, q.title), let venue = value("venue") as? String else { continue }
            let authors = value("authors") as? [String] ?? []
            guard q.authors.isEmpty || shareAuthor(authors, q.authors) else { continue }
            guard var v = openReviewVenue(venue, id: value("venueid") as? String ?? "") else { continue }
            if let forum = n["forum"] as? String, (value("venueid") as? String)?.hasPrefix("dblp.org") != true { v.url = "https://openreview.net/forum?id=\(forum)" }
            f.add(Found(venues: [v]))
        }
        return f
    }

    /// “ICLR 2024 oral”“NeurIPS 2025 poster”“Accepted by TMLR”“CVPR 2026 Workshop X Poster”；投稿中、撤稿、拒稿、CoRR 不算
    static func openReviewVenue(_ s: String, id: String) -> Venue? {
        let bad = #"submi|withdraw|reject|under review|decision pending|corr\b|public article|archive"#
        guard s.range(of: bad, options: [.regularExpression, .caseInsensitive]) == nil, id.range(of: #"withdrawn|rejected|submission|under_review|journals/corr"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let year = s.range(of: #"20\d\d"#, options: .regularExpression).flatMap { Int(s[$0]) }
        let head = s.replacingOccurrences(of: #"^Accepted (by|at|to) "#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*20\d\d.*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let base = head.replacingOccurrences(of: #"\s*\(?(short papers?|long papers?|findings|main|industry track)\)?$"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard let e = VenueTable.entry(short: base) ?? VenueTable.match(container: base) ?? VenueTable.match(container: head) else { return nil }
        var v = Venue(e, year: year, source: .openReview)
        if s.range(of: "workshop", options: .caseInsensitive) != nil || id.range(of: "workshop", options: .caseInsensitive) != nil { return VenueDetector.asWorkshop(v) }
        if s.range(of: "findings", options: .caseInsensitive) != nil { v.note = "Findings" } else { v.note = VenueDetector.note(in: "", near: s) }
        return v
    }

    public static func openReview(_ q: Query) async throws -> Found {
        guard let f = parseOpenReview(try await openReviewGate.data(from: openReviewURL(q.title)), query: q) else { throw ArxivError.unavailable("OpenReview 返回了无法解析的数据") }
        return f
    }

    /// 在浏览器里搜索（接口要求人机验证时用）
    public static func openReviewSearchPage(_ title: String) -> URL {
        var c = URLComponents(string: "https://openreview.net/search")!
        c.queryItems = [URLQueryItem(name: "term", value: title), URLQueryItem(name: "content", value: "title"), URLQueryItem(name: "group", value: "all"), URLQueryItem(name: "source", value: "forum")]
        return c.url!
    }

    // MARK: 整个流程

    /// 依次查 OpenAlex（成批）和 Crossref（需要时逐篇）。每查完一篇回调一次，中途取消也能留下已有结果。
    /// - crossref: 这一篇要不要再查 Crossref（参数：查询、OpenAlex 已有的结果）
    /// - openReview: 只在用户手动查询单篇时为 true
    /// 返回没能查询的来源和原因
    public static func run(_ queries: [Query], crossref wanted: @Sendable (Query, Found) -> Bool, openReview manual: Bool = false,
                           each: @Sendable (Query, Found) async -> Void) async -> [String] {
        await run(queries, crossref: wanted, thorough: manual, openReviewIf: { _, _ in manual }, each: each)
    }

    /// - thorough: Crossref 按 DOI 查到之后还按标题再查一遍
    /// - openReviewIf: 这一篇要不要查 OpenReview（参数：查询、前两个来源已有的结果）
    public static func run(_ queries: [Query], crossref wanted: @Sendable (Query, Found) -> Bool, thorough: Bool,
                           openReviewIf review: @Sendable (Query, Found) -> Bool,
                           each: @Sendable (Query, Found) async -> Void) async -> [String] {
        await run(queries, crossref: wanted, thorough: thorough, openReviewIf: review, sources: .live, each: each)
    }

    /// 三个来源各自怎么查；测试里换成假的
    struct Sources: Sendable {
        var openAlex: @Sendable ([Query]) async throws -> [String: Found]
        var crossref: @Sendable (Query, String?, Bool) async throws -> Found
        var openReview: @Sendable (Query) async throws -> Found
        static let live = Sources(openAlex: { try await VenueLookup.openAlex($0) },
                                  crossref: { try await VenueLookup.crossref($0, doi: $1, thorough: $2) },
                                  openReview: { try await VenueLookup.openReview($0) })
    }

    static func run(_ queries: [Query], crossref wanted: @Sendable (Query, Found) -> Bool, thorough: Bool,
                    openReviewIf review: @Sendable (Query, Found) -> Bool, sources: Sources,
                    each: @Sendable (Query, Found) async -> Void) async -> [String] {
        var problems: [String] = []
        func note(_ e: Error) {
            let s = e.localizedDescription
            if !(e is CancellationError), !problems.contains(s) { problems.append(s) }
        }
        var alexDown = false, crossrefDown = false, reviewDown = false
        for start in stride(from: 0, to: queries.count, by: 40) {
            let batch = Array(queries[start..<min(start + 40, queries.count)])
            var base: [String: Found] = [:]
            if !alexDown, batch.contains(where: { $0.arxivId != nil }) {
                do { base = try await sources.openAlex(batch) } catch {
                    note(error)
                    alexDown = true
                }
            }
            for q in batch {
                if Task.isCancelled { return problems }
                var f = q.arxivId.flatMap { base[$0.lowercased()] } ?? Found()
                var complete = !(q.arxivId != nil && alexDown)
                // OpenAlex 正常返回、只是没收录这一篇：也算查过
                if q.arxivId != nil, !alexDown { f.answered = true }
                if wanted(q, f) {
                    if crossrefDown {
                        f.answered = false
                        complete = false
                    } else {
                        do { f.add(try await sources.crossref(q, f.venues.lazy.compactMap(\.doi).first, thorough)) } catch {
                            note(error)
                            // 超时之类只影响这一篇；被拒绝访问就不再继续
                            if error is ArxivBlocked { crossrefDown = true }
                            f.answered = false
                            complete = false
                        }
                    }
                }
                if review(q, f) {
                    if reviewDown { complete = false } else {
                        do { f.add(try await sources.openReview(q)) } catch {
                            note(error)
                            if error is ArxivBlocked { reviewDown = true }
                            complete = false
                        }
                    }
                }
                // 中途被停下的这一篇可能只查了一半
                f.complete = complete && !Task.isCancelled
                await each(q, f)
            }
        }
        return problems
    }

    // MARK: 出版物名称 → Venue

    static func published(container: [String], event: (name: String?, acronym: String?, year: Int?)?, type: String, year: Int?, source: Venue.Source) -> Venue? {
        let names = container.map { AtomFeedParser.clean(RadarSources.decodeEntities($0)) }.filter { !$0.isEmpty }
        let all = names + [event?.name].compactMap { $0 }
        // LNCS 等丛书名不是出处，用论文集自己的名字
        let useful = all.filter { $0.range(of: #"^(lecture notes in|communications in computer and|advances in intelligent systems|studies in computational|springer (tracts|proceedings)|smart innovation|ifip advances)"#, options: [.regularExpression, .caseInsensitive]) == nil }
        let blob = all.joined(separator: " ; ")
        var entry = useful.lazy.compactMap { VenueTable.match(container: $0) }.first
        if entry == nil, let a = event?.acronym?.replacingOccurrences(of: #"[\s'’\-]*\d{2,4}$"#, with: "", options: .regularExpression), !a.isEmpty { entry = VenueTable.entry(short: a) }
        // 论文集名字里的简称：Computer Vision – ECCV 2022
        if entry == nil {
            entry = useful.lazy.flatMap { $0.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init) }.filter { $0.count >= 4 && $0.filter(\.isUppercase).count >= 3 }.compactMap { VenueTable.entry(short: $0) }.first { $0.kind == .conference }
        }
        // 会议以名字里写的年份为准（论文集可能次年才出版）
        let named = all.lazy.compactMap { s in s.range(of: #"(?<!\d)(19[6-9]\d|20[0-4]\d)(?!\d)"#, options: .regularExpression).flatMap { Int(s[$0]) } }.first
        let isWorkshop = blob.range(of: #"\bworkshops?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        let isFindings = blob.range(of: #"\bfindings of\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        if let entry {
            var v = Venue(entry, year: entry.kind == .conference ? (named ?? event?.year ?? year) : year, source: source)
            if isFindings { v.note = "Findings" } else if isWorkshop, entry.kind == .conference, entry.name.range(of: "workshop", options: .caseInsensitive) == nil { v = VenueDetector.asWorkshop(v) }
            return v
        }
        guard let raw = useful.first ?? names.first else { return nil }
        let conference = type != "journal-article"
        // 对照表里没有：去掉年份届次，括号里有简称就用简称
        var name = raw.replacingOccurrences(of: #"^(19|20)\d\d\s+"#, with: "", options: .regularExpression)
        var short = name
        if let r = name.range(of: #"\(([A-Z][A-Za-z\-&]{1,11})\)\s*$"#, options: .regularExpression) {
            short = String(name[r]).trimmingCharacters(in: CharacterSet(charactersIn: "() "))
            name = name[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        } else if conference, let a = event?.acronym?.replacingOccurrences(of: #"[\s'’\-]*\d{2,4}$"#, with: "", options: .regularExpression), (2...12).contains(a.count) {
            short = a
        }
        let v = Venue(short: short, name: name, year: conference ? (named ?? event?.year ?? year) : year, kind: conference ? .conference : .journal, source: source)
        return isWorkshop && conference ? VenueDetector.asWorkshop(v) : v
    }
}
