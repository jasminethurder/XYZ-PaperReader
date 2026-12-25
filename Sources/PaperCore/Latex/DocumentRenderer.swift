import Foundation

/// 渲染结果：最终 LaTeX 文本 + 每个翻译单元在输出中的行号范围（用于把编译错误定位到单元）
public struct RenderedDocument: Sendable {
    public var text: String
    public var spans: [(unit: Int, startLine: Int, endLine: Int)]

    /// 找到包含某行的最内层单元
    public func unit(atLine line: Int) -> Int? {
        var best: (Int, Int)? = nil  // (unit, size)
        for s in spans where s.startLine <= line && line <= s.endLine {
            let size = s.endLine - s.startLine
            if best == nil || size < best!.1 { best = (s.unit, size) }
        }
        return best?.0
    }
}

public extension SegmentedDocument {
    /// 渲染 LaTeX。translated=true 时使用译文（未通过校验或被回退的单元使用原文）。
    func render(translated: Bool) -> RenderedDocument {
        var index: [Int: Int] = [:]
        for (k, u) in units.enumerated() { index[u.id] = k }
        var out = [UInt8]()
        out.reserveCapacity(template.utf8.count * 2)
        var spans: [(Int, Int, Int)] = []
        var line = 1

        func emit(_ s: String, depth: Int) {
            let b = Array(s.utf8)
            let n = b.count
            var i = 0
            while i < n {
                let c = b[i]
                // 单元标记 U+E000 = EE 80 80, U+E001 = EE 80 81
                if c == 0xEE, i + 2 < n, b[i + 1] == 0x80, b[i + 2] == 0x80 {
                    var j = i + 3
                    var num = 0
                    while j < n, b[j] >= 0x30, b[j] <= 0x39 { num = num * 10 + Int(b[j] - 0x30); j += 1 }
                    if j + 2 < n, b[j] == 0xEE, b[j + 1] == 0x80, b[j + 2] == 0x81, let k = index[num], depth < 16 {
                        let u = units[k]
                        let text = (translated && u.state == .done) ? (u.translation.map(TranslationValidator.dropStrayBackslashes) ?? u.source) : u.source
                        let start = line
                        emit(text, depth: depth + 1)
                        spans.append((u.id, start, line))
                        i = j + 3
                        continue
                    }
                }
                // 占位符 [[M123]]
                if c == 0x5B, i + 3 < n, b[i + 1] == 0x5B, b[i + 2] == 0x4D {
                    var j = i + 3
                    var num = 0
                    var digits = 0
                    while j < n, b[j] >= 0x30, b[j] <= 0x39 { num = num * 10 + Int(b[j] - 0x30); j += 1; digits += 1 }
                    if digits > 0, j + 1 < n, b[j] == 0x5D, b[j + 1] == 0x5D, let content = placeholders[String(num)], depth < 16 {
                        emit(content, depth: depth + 1)
                        i = j + 2
                        continue
                    }
                }
                if c == 0x0A { line += 1 }
                out.append(c)
                i += 1
            }
        }
        emit(template, depth: 0)
        return RenderedDocument(text: String(decoding: out, as: UTF8.self), spans: spans.map { (unit: $0.0, startLine: $0.1, endLine: $0.2) })
    }

    /// 按文档顺序列出单元 ID（标题等嵌套单元出现在其所在位置）
    func unitOrder() -> [Int] {
        var order: [Int] = []
        var seen = Set<Int>()
        var index: [Int: Int] = [:]
        for (k, u) in units.enumerated() { index[u.id] = k }
        func walk(_ s: String, depth: Int) {
            guard depth < 16 else { return }
            let b = Array(s.utf8)
            let n = b.count
            var i = 0
            while i < n {
                let c = b[i]
                if c == 0xEE, i + 2 < n, b[i + 1] == 0x80, b[i + 2] == 0x80 {
                    var j = i + 3
                    var num = 0
                    while j < n, b[j] >= 0x30, b[j] <= 0x39 { num = num * 10 + Int(b[j] - 0x30); j += 1 }
                    if j + 2 < n, b[j] == 0xEE, b[j + 1] == 0x80, b[j + 2] == 0x81, let k = index[num] {
                        // 先访问单元内部的嵌套内容（如图注不会在段落里），再记录自身
                        if !seen.contains(num) { seen.insert(num); order.append(num) }
                        walk(units[k].source, depth: depth + 1)
                        i = j + 3
                        continue
                    }
                }
                if c == 0x5B, i + 3 < n, b[i + 1] == 0x5B, b[i + 2] == 0x4D {
                    var j = i + 3
                    var num = 0
                    var digits = 0
                    while j < n, b[j] >= 0x30, b[j] <= 0x39 { num = num * 10 + Int(b[j] - 0x30); j += 1; digits += 1 }
                    if digits > 0, j + 1 < n, b[j] == 0x5D, b[j + 1] == 0x5D, let content = placeholders[String(num)] {
                        walk(content, depth: depth + 1)
                        i = j + 2
                        continue
                    }
                }
                i += 1
            }
        }
        walk(template, depth: 0)
        // 兜底：没走到的单元追加在后面
        for u in units where !seen.contains(u.id) { order.append(u.id) }
        return order
    }

    /// 把单元中的占位符还原为原始 LaTeX（用于展示/全文）
    func restore(_ masked: String) -> String {
        var tmp = self
        tmp.template = masked
        return tmp.render(translated: true).text
    }

    /// 译好的标题对应的原文，用来看自定义命令代表什么
    var sourceTitleTex: String? {
        titleUnit.flatMap { $0.kind == .title ? restore($0.source) : LatexSegmenter.titleCommand(in: restore($0.source)) }
    }

    /// 译好的标题（占位符已还原）
    var translatedTitleTex: String? {
        guard let u = titleUnit, let t = u.translation.map(restore) else { return nil }
        return u.kind == .title ? t : LatexSegmenter.titleCommand(in: t)
    }

    /// 写着标题的那一段。标题不在导言区时（\twocolumn[\icmltitle{…}]），它是正文里的一个普通段落
    private var titleUnit: TransUnit? {
        let done = units.filter { $0.state == .done && $0.translation != nil }
        return done.first { $0.kind == .title } ?? done.first { LatexSegmenter.titleCommand(in: restore($0.source)) != nil }
    }

    /// 正文纯 LaTeX（去掉导言区），用于给 AI 作为上下文
    func bodyText(translated: Bool = false) -> String {
        let full = render(translated: translated).text
        if let r = full.range(of: "\\begin{document}") {
            var body = String(full[r.upperBound...])
            if let e = body.range(of: "\\end{document}", options: .backwards) { body = String(body[..<e.lowerBound]) }
            return body
        }
        return full
    }
}

// MARK: - 译文校验

public enum TranslationValidator {
    static let placeholderRegex = try! NSRegularExpression(pattern: #"[\[［【]\s*[\[［【]\s*[Mm]\s*(\d+)\s*[\]］】]\s*[\]］】]"#)
    static let canonicalPlaceholder = try! NSRegularExpression(pattern: #"\[\[M(\d+)\]\]"#)
    static let boldMarkdown = try! NSRegularExpression(pattern: #"\*\*([^*\n]{1,200})\*\*"#)

    public struct Outcome {
        public var text: String?
        public var problem: String?
    }

    static func placeholderIDs(_ s: String, regex: NSRegularExpression = canonicalPlaceholder) -> [Int] {
        let ns = s as NSString
        return regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { Int(ns.substring(with: $0.range(at: 1))) }
    }

    /// 统计未转义字符数量
    static func countUnescaped(_ s: String, _ ch: UInt8) -> Int {
        let b = Array(s.utf8)
        var i = 0, count = 0
        while i < b.count {
            if b[i] == 0x5C { i += 2; continue }
            if b[i] == ch { count += 1 }
            i += 1
        }
        return count
    }

    static func escapeUnescaped(_ s: String, _ ch: UInt8, with replacement: String) -> String {
        let b = Array(s.utf8)
        var out = [UInt8]()
        out.reserveCapacity(b.count + 16)
        var i = 0
        let rep = Array(replacement.utf8)
        while i < b.count {
            if b[i] == 0x5C {
                out.append(b[i])
                if i + 1 < b.count { out.append(b[i + 1]) }
                i += 2
                continue
            }
            if b[i] == ch { out.append(contentsOf: rep) } else { out.append(b[i]) }
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func braceBalance(_ s: String) -> Int {
        countUnescaped(s, 0x7B) - countUnescaped(s, 0x7D)
    }

    static func cjkCount(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { $0 + ((0x4E00...0x9FFF).contains($1.value) ? 1 : 0) }
    }

    static func letterCount(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { $0 + (($1.value >= 65 && $1.value <= 90) || ($1.value >= 97 && $1.value <= 122) ? 1 : 0) }
    }

    static func count(_ needle: String, in s: String) -> Int {
        s.components(separatedBy: needle).count - 1
    }

    /// 原文的 \name\ ，译过来常变成 \name\，：反斜杠后面直接跟着中文标点或汉字不是合法的命令，整段会编译失败。去掉这个反斜杠
    static func dropStrayBackslashes(_ s: String) -> String {
        let b = Array(s.utf8)
        var out = [UInt8](), i = 0
        out.reserveCapacity(b.count)
        while i < b.count {
            guard b[i] == 0x5C, i + 1 < b.count else { out.append(b[i]); i += 1; continue }
            // U+3000 以后的字符：首字节 E3–EF（U+E000 的单元标记除外，它是 EE）
            if (0xE3...0xE9).contains(b[i + 1]) || b[i + 1] == 0xEF { i += 1; continue }
            out.append(b[i])
            out.append(b[i + 1])
            i += 2
        }
        return out.count == b.count ? s : String(decoding: out, as: UTF8.self)
    }

    /// 纯文本译文的校验
    public static func validatePlain(source: String, translation raw: String) -> Outcome {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            t = t.replacingOccurrences(of: #"^```[a-zA-Z]*\n?"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"\n?```$"#, with: "", options: .regularExpression)
        }
        if t.isEmpty { return Outcome(text: nil, problem: "译文为空") }
        if letterCount(source) >= 40 && cjkCount(t) == 0 { return Outcome(text: nil, problem: "译文中没有中文") }
        return Outcome(text: t, problem: nil)
    }

    /// 校验并修复译文
    public static func validate(source: String, translation raw: String) -> Outcome {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉可能的代码块包裹
        if t.hasPrefix("```") {
            t = t.replacingOccurrences(of: #"^```[a-zA-Z]*\n?"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"\n?```$"#, with: "", options: .regularExpression)
        }
        if t.isEmpty { return Outcome(text: nil, problem: "译文为空") }

        // 规范化占位符写法
        let ns = t as NSString
        t = placeholderRegex.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns.length), withTemplate: "[[M$1]]")

        let srcIDs = placeholderIDs(source).sorted()
        let dstIDs = placeholderIDs(t).sorted()
        if srcIDs != dstIDs {
            let missing = Set(srcIDs).subtracting(dstIDs).sorted().prefix(6).map { "[[M\($0)]]" }
            let extra = Set(dstIDs).subtracting(srcIDs).sorted().prefix(6).map { "[[M\($0)]]" }
            var msg = "占位符不一致"
            if !missing.isEmpty { msg += "，缺少 " + missing.joined(separator: " ") }
            if !extra.isEmpty { msg += "，多出 " + extra.joined(separator: " ") }
            if missing.isEmpty && extra.isEmpty { msg += "（有占位符重复）" }
            return Outcome(text: nil, problem: msg)
        }

        // Markdown 加粗 → \textbf
        let ns2 = t as NSString
        t = boldMarkdown.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns2.length), withTemplate: "\\\\textbf{$1}")

        t = dropStrayBackslashes(t)

        // 特殊字符转义
        for (ch, rep) in [(UInt8(0x25), "\\%"), (UInt8(0x26), "\\&"), (UInt8(0x23), "\\#")] {
            if countUnescaped(t, ch) > countUnescaped(source, ch) { t = escapeUnescaped(t, ch, with: rep) }
        }
        if countUnescaped(t, 0x5F) > countUnescaped(source, 0x5F) { t = escapeUnescaped(t, 0x5F, with: "\\_") }
        if countUnescaped(t, 0x24) > countUnescaped(source, 0x24) {
            return Outcome(text: nil, problem: "译文中出现了新的 $ 数学符号，请使用占位符而不是自己写公式")
        }

        if braceBalance(t) != braceBalance(source) {
            return Outcome(text: nil, problem: "花括号不配对")
        }
        for cmd in ["\\item", "\\section", "\\subsection", "\\paragraph", "\\footnote"] {
            let a = count(cmd, in: source), b = count(cmd, in: t)
            if a != b {
                // \subsection 也包含 \section 子串，按包含关系计数是一致的
                return Outcome(text: nil, problem: "命令 \(cmd) 的数量不一致（原文 \(a)，译文 \(b)）")
            }
        }

        // 确认确实翻译成了中文
        let letters = letterCount(source.replacingOccurrences(of: #"\\[a-zA-Z]+"#, with: "", options: .regularExpression))
        if letters >= 30 && cjkCount(t) == 0 {
            return Outcome(text: nil, problem: "译文中没有中文")
        }
        // 长度检查：中文通常为英文字符数的 0.3~0.8
        if letters > 200 && t.count < source.count / 8 {
            return Outcome(text: nil, problem: "译文过短，可能被截断")
        }
        return Outcome(text: t, problem: nil)
    }
}
