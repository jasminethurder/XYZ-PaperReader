import Foundation

/// 用一批论文去找相似的新论文（Semantic Scholar 的推荐接口）。
/// 不看关键词，看的是论文内容和引用关系，所以能找到换了说法的工作。只发送公开论文的 arXiv 编号
public enum SimilarPapers {
    public static let label = "和文件夹里的论文相似"

    static let endpoint = URL(string: "https://api.semanticscholar.org/recommendations/v1/papers")!

    /// - Parameters:
    ///   - ids: arXiv 编号，新加入的在前
    ///   - since: 只要这一天之后的
    ///   - unlike: 不感兴趣的，当反例
    public static func find(ids: [String], unlike: [String] = [], since: Date, limit: Int = 40) async throws -> [RadarItem] {
        guard !ids.isEmpty else { return [] }
        var c = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "fields", value: "title,abstract,authors,externalIds,publicationDate"), .init(name: "limit", value: "100")]
        let body = try JSONSerialization.data(withJSONObject: ["positivePaperIds": ids.prefix(50).map { "ArXiv:\($0)" },
                                                               "negativePaperIds": unlike.prefix(10).map { "ArXiv:\($0)" }])
        let (data, resp) = try await HTTPClient.shared.post(c.url!, json: body)
        switch resp.statusCode {
        case 200: return Array(parse(data).filter { ($0.date ?? .distantPast) >= since }.prefix(limit))
        // 论文太新，对方还没有收录
        case 400, 404: return []
        case 429: throw PipelineError.aborted("Semantic Scholar 现在请求太多，过一会儿再试")
        default: throw PipelineError.aborted("Semantic Scholar 返回 \(resp.statusCode)")
        }
    }

    static func parse(_ data: Data) -> [RadarItem] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = o["recommendedPapers"] as? [[String: Any]] else { return [] }
        var out: [RadarItem] = [], seen = Set<String>()
        for p in list {
            // 只要在 arXiv 上的：能直接加入文献库，也不会混进没有全文的条目
            guard let title = p["title"] as? String, let ids = p["externalIds"] as? [String: Any],
                  let raw = ids["ArXiv"] as? String, let a = ArxivID.parse(raw)?.base, seen.insert(a).inserted else { continue }
            var it = RadarItem(id: RadarItem.id(arxiv: a), kind: .paper, title: title, url: "https://arxiv.org/abs/\(a)", source: "arXiv")
            it.arxivId = a
            it.summary = p["abstract"] as? String ?? ""
            it.authors = (p["authors"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            it.date = (p["publicationDate"] as? String).flatMap { RadarSources.dayFormatter.date(from: $0) } ?? month(of: a)
            it.matched = [label]
            it.reason = label
            // 对方按相似程度排好了：越靠前分越高
            it.score = max(3, 7 - Double(out.count) * 0.1)
            out.append(it)
        }
        return out
    }

    /// 没有给日期时，用编号里的年月（2612.31345 → 2026 年 12 月最后一天，宁可留下）
    static func month(of arxiv: String) -> Date? {
        guard arxiv.range(of: #"^\d{4}\.\d+"#, options: .regularExpression) != nil,
              let y = Int(arxiv.prefix(2)), let mo = Int(arxiv.dropFirst(2).prefix(2)), (1...12).contains(mo) else { return nil }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c.date(from: DateComponents(year: 2000 + y, month: mo + 1, day: 1))?.addingTimeInterval(-86400)
    }
}
