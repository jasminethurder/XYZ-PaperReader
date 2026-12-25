import Foundation

/// AI 回答里的出处：模型把依据的原文句子抄在 `<src>…</src>` 里，
/// 界面把它显示成可点击的小标签，点一下跳到 PDF 里的那句话。
public enum SourceQuotes {
    static let pattern = try! NSRegularExpression(pattern: #"\s*<src>((?:(?!</?src>).)*)</src>"#, options: [.dotMatchesLineSeparators])

    /// 按出现顺序取出全部引文（去重）
    public static func extract(_ text: String) -> [String] {
        let ns = text as NSString
        var out: [String] = []
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let q = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty, !out.contains(q) { out.append(q) }
        }
        return out
    }

    /// 把每个出处换成别的写法（复制、加入笔记时用）。body 返回空串表示去掉。
    /// 没有配对的标签（模型漏写、回答被截断）只去掉标签，文字保留
    public static func replace(_ text: String, with body: (String) -> String) -> String {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += untagged(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            let q = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { out += body(q) }
            cursor = m.range.location + m.range.length
        }
        return out + untagged(ns.substring(from: cursor))
    }

    /// 几篇论文一起问时，出处前面有论文编号：“[2] 原文” → (2, 原文)
    public static func numbered(_ quote: String) -> (number: Int, text: String)? {
        guard let r = quote.range(of: #"^\[\d{1,3}\]\s*"#, options: .regularExpression) else { return nil }
        let text = String(quote[r.upperBound...])
        guard !text.isEmpty, let n = Int(quote[r].filter(\.isNumber)) else { return nil }
        return (n, text)
    }

    /// 回答中途停下时，去掉末尾还没抄完的引文
    public static func dropUnfinished(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*<src>(?:(?!</?src>)[\s\S])*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"</?(?:s(?:r(?:c)?)?)?$"#, with: "", options: .regularExpression)
    }

    private static func untagged(_ s: String) -> String {
        s.replacingOccurrences(of: "</?src>", with: "", options: .regularExpression)
    }
}
