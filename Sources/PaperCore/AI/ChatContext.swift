import Foundation

/// 对话里一起参考的另一篇论文。编号按加入的先后（从 [2] 起，[1] 是正在读的这篇），移除以后编号不变，之前回答里的出处才对得上
public struct ChatReference: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// 已经移除：不再发给 AI，只用来认出之前回答里的编号
    public var off: Bool

    public init(id: String, off: Bool = false) { self.id = id; self.off = off }

    enum CodingKeys: String, CodingKey { case id, off }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        off = (try? c.decode(Bool.self, forKey: .off)) ?? false
    }
}

/// 一次对话给 AI 看的一篇论文
public struct ChatPaper: Sendable {
    public var number: Int
    public var ctx: PaperContext
    public var text: String
    /// 没有放进全文时说明放了什么
    public var note: String?

    public init(number: Int, ctx: PaperContext, text: String, note: String? = nil) {
        self.number = number
        self.ctx = ctx
        self.text = text
        self.note = note
    }
}

public enum ChatContext {
    /// 几篇论文加起来最多放多少字
    public static let budget = 480_000
    /// 正在读的这篇在有别的论文时最多占多少
    public static let mainBudget = 200_000
    /// 一次最多参考几篇
    public static let maxReferences = 20

    /// 剩下的篇幅均分；短的论文用不完的，匀给长的
    static func shares(_ lengths: [Int], room: Int) -> [Int] {
        var out = [Int](repeating: 0, count: lengths.count), left = max(0, room)
        let order = lengths.indices.sorted { lengths[$0] < lengths[$1] }
        for (k, i) in order.enumerated() {
            out[i] = min(lengths[i], left / (order.count - k))
            left -= out[i]
        }
        return out
    }

    /// 正在读的论文和一起参考的论文，按总篇幅裁好
    public static func assemble(main: String, others: [(number: Int, ctx: PaperContext, files: PaperFiles)]) -> (main: String, others: [ChatPaper]) {
        guard !others.isEmpty else { return (String(main.prefix(budget)), []) }
        let first = String(main.prefix(mainBudget))
        let texts = others.map { PaperText.withSupplements(files: $0.files) }
        let room = shares(texts.map(\.count), room: budget - first.count)
        return (first, others.indices.map { i in
            let o = others[i], t = texts[i]
            guard !t.isEmpty else { return ChatPaper(number: o.number, ctx: o.ctx, text: "", note: "只有摘要，全文还没有下载") }
            guard room[i] < t.count else { return ChatPaper(number: o.number, ctx: o.ctx, text: t) }
            // 放不下全文：有精读总结就先放总结，再放得下多少原文就放多少
            let summary = TextFile.read(o.files.summary).map { "（AI 精读总结，不是原文）\n" + $0 + "\n\n（原文开头部分）\n" } ?? ""
            let head = summary.count < room[i] / 2 ? summary : ""
            return ChatPaper(number: o.number, ctx: o.ctx, text: head + t.prefix(room[i] - head.count), note: "篇幅有限，只放了前面约 \(max(1, (room[i] - head.count) * 100 / t.count))%")
        })
    }
}
