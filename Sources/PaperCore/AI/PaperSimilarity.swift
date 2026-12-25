import Foundation

/// 论文两两之间有多像（标题、摘要、一句话总结的 TF-IDF 余弦）。全在本机计算，不联网。
///
/// 用在三处：给 Codex 挑“库里和新论文相关的论文”、没有 Codex 时按最像的论文归类、把库里的论文聚成几簇作为新领域的线索。
public struct PaperSimilarity: Sendable {
    public let ids: [String]
    private let vectors: [[String: Double]]
    private let at: [String: Int]

    public init(_ papers: [Paper]) {
        ids = papers.map(\.id)
        at = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var counts = papers.map { p -> [String: Double] in
            var c: [String: Double] = [:]
            func add(_ text: String, _ weight: Double) {
                let words = TextSimilarity.words(text)
                for w in words { c[w, default: 0] += weight }
                // 相邻两个词（robot-use、world model）比单个词更能说明方向
                for (a, b) in zip(words, words.dropFirst()) { c[a + " " + b, default: 0] += weight }
            }
            add(p.title, 3)
            add(p.abstract, 1)
            add(p.tldr ?? "", 1)
            return c
        }
        var df: [String: Double] = [:]
        for c in counts { for w in c.keys { df[w, default: 0] += 1 } }
        let n = Double(papers.count)
        for i in counts.indices {
            var sum = 0.0
            for (w, f) in counts[i] {
                guard df[w]! > 1 else { counts[i][w] = nil; continue }
                let v = (1 + log(f)) * log(1 + n / df[w]!)
                counts[i][w] = v
                sum += v * v
            }
            let k = sum > 0 ? 1 / sum.squareRoot() : 0
            for w in counts[i].keys { counts[i][w]! *= k }
        }
        vectors = counts
    }

    func score(_ i: Int, _ j: Int) -> Double {
        let (a, b) = vectors[i].count < vectors[j].count ? (vectors[i], vectors[j]) : (vectors[j], vectors[i])
        var s = 0.0
        for (w, v) in a { if let u = b[w] { s += v * u } }
        return s
    }

    public func score(_ a: String, _ b: String) -> Double {
        guard let i = at[a], let j = at[b] else { return 0 }
        return score(i, j)
    }

    /// 最像的几篇，由近到远
    public func nearest(to id: String, among pool: Set<String>? = nil, limit: Int, floor: Double = 0.02) -> [(id: String, score: Double)] {
        guard let i = at[id] else { return [] }
        return ids.indices.filter { $0 != i && (pool?.contains(ids[$0]) ?? true) }
            .map { (id: ids[$0], score: score(i, $0)) }
            .filter { $0.score >= floor }
            .sorted { ($0.score, $1.id) > ($1.score, $0.id) }
            .prefix(limit).map { $0 }
    }

    /// 平均链接的层次聚类：每次合并平均相似度最高的两簇，低于 threshold 就停。只返回够大的簇，大的在前
    public func clusters(among pool: Set<String>? = nil, threshold: Double = 0.1, minSize: Int = 3) -> [[String]] {
        let members = ids.indices.filter { pool?.contains(ids[$0]) ?? true }
        guard members.count >= minSize else { return [] }
        var groups = members.map { [$0] }
        // sum[a][b] = 两簇之间所有论文对的相似度之和
        var sum = members.map { i in members.map { j in i == j ? 0 : score(i, j) } }
        while groups.count > 1 {
            var best = (-1, -1), top = threshold
            for a in groups.indices {
                for b in (a + 1)..<max(a + 1, groups.count) {
                    let avg = sum[a][b] / Double(groups[a].count * groups[b].count)
                    if avg > top { top = avg; best = (a, b) }
                }
            }
            guard best.0 >= 0 else { break }
            let (a, b) = best
            groups[a] += groups[b]
            for k in groups.indices where k != a && k != b {
                sum[a][k] += sum[b][k]
                sum[k][a] = sum[a][k]
            }
            groups.remove(at: b)
            sum.remove(at: b)
            for k in sum.indices { sum[k].remove(at: b) }
        }
        return groups.filter { $0.count >= minSize }.sorted { ($0.count, $1[0]) > ($1.count, $0[0]) }.map { $0.map { ids[$0] } }
    }

    /// 没有 Codex 时的归类：看它和每个文件夹里最像的三篇有多像。不够像、或者两个文件夹分不出高下时返回空
    public func folder(for id: String, index: LibraryIndex, papers: [Paper], floor: Double = 0.17, margin: Double = 1.4) -> (id: String, score: Double)? {
        var members: [String: [String]] = [:]
        let topics = Set(index.collections.filter { !FilingRules.isStatusFolder($0.name) }.map(\.id))
        for p in papers where p.id != id { for c in p.collections where topics.contains(c) { members[c, default: []].append(p.id) } }
        let ranked = members.map { c, list -> (id: String, score: Double) in
            let top = list.map { score(id, $0) }.sorted(by: >).prefix(3)
            // 只有一两篇的文件夹按三篇平均，不让单独一篇碰巧相似的论文说了算
            return (c, top.reduce(0, +) / 3)
        }.sorted { ($0.score, $1.id) > ($1.score, $0.id) }
        guard let first = ranked.first, first.score >= floor else { return nil }
        if ranked.count > 1, first.score < ranked[1].score * margin { return nil }
        return first
    }
}

public enum FilingRules {
    /// “待精读”“稍后读”这类表示阅读计划的文件夹不是研究主题，不往里自动归类
    public static func isStatusFolder(_ name: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        return ["待精读", "待读", "精读", "稍后", "重要", "已读", "在读", "未读", "收藏", "todo", "to read", "reading list", "inbox"].contains { n.contains($0) }
    }
}
