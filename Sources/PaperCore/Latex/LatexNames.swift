import Foundation

/// 论文自己起的名字：自定义命令（`\method` = AuroRUA）和缩写宏包（`\ac{rl}` = RL）。
/// 不换成它们代表的文字，摘要里就会变成“我们提出 ，一种……”，双语对照里会显示成“method”。
///
/// 两种都放在同一张表里：命令的键是 `\method`，缩写的键是 `\ac{rl}`。
public enum LatexNames {
    /// 取缩写的命令（acronym、acro、glossaries 宏包）
    static let acronymCommands: Set<String> = [
        "ac", "Ac", "acs", "Acs", "acl", "Acl", "acf", "Acf", "acp", "Acp", "acsp", "Acsp", "aclp", "Aclp", "acfp", "Acfp",
        "gls", "Gls", "glspl", "Glspl", "acrshort", "acrshortpl", "acrlong", "acrlongpl", "acrfull", "acrfullpl",
    ]

    static func key(_ acronym: String) -> String { "\\ac{\(acronym)}" }

    /// 源码里定义的缩写，键是 `\ac{rl}`，值是简称
    static func acronyms(in tex: String) -> [String: String] {
        let sc = LatexScanner(tex)
        var out: [String: String] = [:], i = 0
        /// 从 k 开始依次读：花括号或方括号里的内容
        func group(_ k: Int, bracket: Bool = false) -> (text: String, end: Int)? {
            let k = sc.skipSpaces(k)
            guard k < sc.n, sc.b[k] == (bracket ? LatexScanner.lbrack : LatexScanner.lbrace), let e = bracket ? sc.matchingBracket(k) : sc.matchingBrace(k) else { return nil }
            return (sc.string((k + 1)..<e).trimmingCharacters(in: .whitespacesAndNewlines), e + 1)
        }
        while i < sc.n {
            guard sc.b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { i += 1; continue }
            i = j
            switch name {
            case "DeclareAcronym":
                guard let k = group(j), let body = group(k.end) else { continue }
                if let s = value("short", in: body.text) { out[key(k.text)] = s }
                i = body.end
            case "newacronym":
                let from = group(j, bracket: true)?.end ?? j
                guard let k = group(from), let short = group(k.end) else { continue }
                out[key(k.text)] = short.text
                i = short.end
            case "acro", "acrodef", "newacro":
                guard let k = group(j) else { continue }
                let short = group(k.end, bracket: true)
                guard group(short?.end ?? k.end) != nil else { continue }
                out[key(k.text)] = short?.text ?? k.text
                i = short?.end ?? k.end
            default: break
            }
        }
        return out.filter { !$0.value.contains("#") }
    }

    /// `short = {RL}, long = …` 里的一项
    private static func value(_ name: String, in body: String) -> String? {
        var depth = 0, item = "", items: [String] = []
        for ch in body {
            if ch == "{" { depth += 1 } else if ch == "}" { depth -= 1 }
            if ch == ",", depth == 0 { items.append(item); item = "" } else { item.append(ch) }
        }
        for it in items + [item] {
            guard let eq = it.firstIndex(of: "="), it[..<eq].trimmingCharacters(in: .whitespacesAndNewlines) == name else { continue }
            var v = it[it.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if v.hasPrefix("{"), v.hasSuffix("}") { v = String(v.dropFirst().dropLast()) }
            return v.isEmpty ? nil : v
        }
        return nil
    }

    /// 把名字换成它代表的内容。定义里又用到别的名字的，一层层换下去
    static func expand(_ tex: String, _ table: [String: String]) -> String {
        guard !table.isEmpty else { return tex }
        var s = tex
        for _ in 0..<6 {
            guard let next = expandOnce(s, table), next.utf8.count < 200_000 else { break }
            s = next
        }
        return s
    }

    private static func expandOnce(_ tex: String, _ table: [String: String]) -> String? {
        let sc = LatexScanner(tex)
        var out = [UInt8](), i = 0, changed = false
        while i < sc.n {
            guard sc.b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { out.append(sc.b[i]); i += 1; continue }
            var end = j, text: String?
            if acronymCommands.contains(name) {
                let k = j < sc.n && sc.b[j] == LatexScanner.star ? j + 1 : j
                if k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    text = table[key(sc.string((k + 1)..<e).trimmingCharacters(in: .whitespaces))]
                    end = e + 1
                }
            } else if var v = table["\\" + name], v != "\\" + name {
                // 画出来的符号（带圈的数字）：只留参数里的字
                if v.contains("\\tikz") || v.contains("\\begin{tikzpicture}") { v = (1...9).filter { v.contains("#\($0)") }.map { "#\($0)" }.joined(separator: " ") }
                // 带参数的：\V{RATE} 这种，把参数填进去
                var ok = true
                for n in 1...9 where v.contains("#\(n)") {
                    let k = sc.skipSpaces(end)
                    guard k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) else { ok = false; break }
                    v = v.replacingOccurrences(of: "#\(n)", with: sc.string((k + 1)..<e))
                    end = e + 1
                }
                if ok { text = v }
            }
            if let text {
                out.append(contentsOf: Array("{\(text)}".utf8))
                changed = true
                i = end
            } else {
                out.append(contentsOf: sc.b[i..<j])
                i = j
            }
        }
        return changed ? String(decoding: out, as: UTF8.self) : nil
    }

    /// 一段正文（LaTeX）→ 纯文字：引用、脚注、环境的壳去掉，名字换成它代表的文字
    static func plainText(_ tex: String, _ table: [String: String]) -> String {
        var s = expand(tex, table)
        // 网址是正文的一部分（“代码见 …”），里面的 _ % 不是 LaTeX 的特殊字符
        let url = try! NSRegularExpression(pattern: #"\\(?:url|nolinkurl)\s*\{([^{}]*)\}"#)
        for m in url.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let whole = Range(m.range, in: s), let a = Range(m.range(at: 1), in: s) else { continue }
            let u = s[a].replacingOccurrences(of: #"(?<!\\)([%&#_$])"#, with: #"\\$1"#, options: .regularExpression).replacingOccurrences(of: "~", with: #"\textasciitilde "#)
            s.replaceSubrange(whole, with: u)
        }
        for p in [#"~?\\(?:[cC]ite[a-zA-Z]*|parencite|textcite|autocite)\*?(?:\[[^\]]*\])*\{[^{}]*\}"#, #"\\(?:begin|end)\{[^{}]*\}(?:\[[^\]]*\])?"#] {
            s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        return LatexTitle.plain(s)
    }
}
