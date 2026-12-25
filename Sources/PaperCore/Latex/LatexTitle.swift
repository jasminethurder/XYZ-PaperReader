import Foundation

/// 标题（LaTeX）→ 能放进列表、标签里的一行文字。
///
/// 作者常在标题里塞标志图、调位置和字号的命令、项目主页网址。`LatexPlain.toPlain` 会把这些命令的参数当成文字留下
/// （“-0.15emfig/star.pdfVLMs 是…”），这里按命令区分：参数不是文字的整个去掉，包着文字的只留文字。
public enum LatexTitle {
    /// 命令 → 有几个花括号参数不是文字；`keep` 表示最后还有一个参数是文字
    private static let commands: [String: (drop: Int, keep: Bool)] = {
        var m: [String: (Int, Bool)] = [:]
        for c in ["includegraphics", "includesvg", "vspace", "hspace", "vskip", "hskip", "label", "ref", "eqref", "cref", "Cref", "autoref", "footnote", "footnotetext", "footnotemark",
                  "thanks", "url", "urlstyle", "color", "pagecolor", "input", "phantom", "hphantom", "vphantom", "thispagestyle", "pagestyle", "stepcounter", "linespread", "fontfamily", "fontseries"] { m[c] = (1, false) }
        for c in ["fontsize", "rule", "setlength", "addtolength", "setcounter", "addtocounter"] { m[c] = (2, false) }
        m["definecolor"] = (3, false)
        for c in ["raisebox", "scalebox", "rotatebox", "textcolor", "colorbox", "href", "hyperref", "texorpdfstring", "parbox", "resizebox*"] { m[c] = (1, true) }
        for c in ["resizebox", "fcolorbox"] { m[c] = (2, true) }
        return m
    }()

    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "theta": "θ", "lambda": "λ", "mu": "μ", "pi": "π", "rho": "ρ",
        "sigma": "σ", "tau": "τ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Pi": "Π",
        "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "times": "×", "cdot": "·", "rightarrow": "→", "to": "→", "leftrightarrow": "↔", "infty": "∞", "approx": "≈",
        "ss": "ß", "o": "ø", "O": "Ø", "l": "ł", "L": "Ł", "ae": "æ", "AE": "Æ", "oe": "œ", "aa": "å", "AA": "Å", "textendash": "–", "textemdash": "—", "ldots": "…", "dots": "…",
        "LaTeX": "LaTeX", "TeX": "TeX", "quad": " ", "qquad": " ", "newline": " ", "and": " ", "par": " ", "textsuperscript": "", "textasciitilde": "~", "texttildelow": "~", "textregistered": "®", "texttrademark": "™",
    ]
    private static let accents: [Character: Character] = ["'": "\u{301}", "`": "\u{300}", "^": "\u{302}", "\"": "\u{308}", "~": "\u{303}", "=": "\u{304}", ".": "\u{307}"]

    public static func plain(_ tex: String) -> String {
        var p = Parser(tex)
        var s = p.text(until: nil)
        s = s.replacingOccurrences(of: "``", with: "“").replacingOccurrences(of: "''", with: "”").replacingOccurrences(of: "---", with: "—").replacingOccurrences(of: "--", with: "–")
        return tighten(s)
    }

    /// 合并空白；两个汉字之间、中文标点旁边的空格来自换行，去掉
    public static func tighten(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[⺀-鿿！-｠“”])\s(?=[⺀-鿿！-｠“”])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[，。：；！？、（）])\s|\s(?=[，。：；！？、（）])"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 译文标题。
    /// - 作者自己定义的命令（`\harness` = OpenRUA、`\V{RATE}` = 14%）不认识，转成文字就丢了：
    ///   拿原文标题的 LaTeX 和 arXiv 上的标题对一遍，看每个命令代表哪几个字。
    /// - 名字有时画在图里（WorldLeague 的标志），文字里就没有了，从原标题冒号前补上
    public static func translated(_ tex: String, original: String, source: String? = nil) -> String {
        var t = plain(tex)
        if let source {
            let names = values(in: source, original: original)
            if !names.isEmpty { t = plain(substitute(tex, names)) }
        }
        // 自定义命令对不出来，留下一个光秃秃的冒号：同样从原标题补名字
        if let f = t.first, f == "：" || f == ":" {
            let rest = tighten(String(t.dropFirst()))
            guard let name = leadName(original) else { return rest }
            return name + "：" + rest
        }
        guard tex.contains("\\includegraphics") || tex.contains("\\includesvg"), !t.contains(where: { $0 == "：" || $0 == ":" }),
              let name = leadName(original), t.range(of: name, options: .caseInsensitive) == nil else { return t }
        return name + "：" + t
    }

    /// 原标题冒号前的名字（太长的是普通标题，不算）
    private static func leadName(_ original: String) -> String? {
        guard let colon = original.firstIndex(of: ":") else { return nil }
        let name = original[..<colon].trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && name.count <= 30 && name.split(separator: " ").count <= 3 ? name : nil
    }

    /// 只管字体、字号、排版的命令，本身不代表文字
    static let styles: Set<String> = [
        "textbf", "textit", "textsc", "textsf", "texttt", "textrm", "textnormal", "textup", "textmd", "textsl", "emph", "underline", "uline", "mbox", "hbox", "fbox", "text", "ensuremath",
        "mathbf", "mathrm", "mathit", "mathsf", "mathcal", "mathbb", "boldsymbol", "bm", "bf", "it", "sc", "sf", "tt", "rm", "em", "bfseries", "mdseries", "itshape", "scshape", "upshape",
        "sffamily", "ttfamily", "rmfamily", "normalfont", "selectfont", "tiny", "scriptsize", "footnotesize", "small", "normalsize", "large", "Large", "LARGE", "huge", "Huge",
        "centering", "raggedright", "raggedleft", "noindent", "protect", "xspace", "relax", "leavevmode", "boldmath", "unboldmath", "bigskip", "medskip", "smallskip", "hfill", "vfill",
        "linebreak", "nolinebreak", "pagebreak", "allowbreak", "break", "nobreak", "begingroup", "endgroup", "strut", "null", "maketitle", "title", "icmltitle", "makebox", "smash", "lowercase", "uppercase", "MakeUppercase",
    ]

    /// 作者自己定义的命令，连同紧跟着的花括号参数。`withArguments` 为 false 时参数留在外面（那是它包着的文字）
    private static func unknowns(_ tex: String, withArguments: Bool) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = [], i = tex.startIndex
        while let at = tex[i...].firstIndex(of: "\\") {
            var j = tex.index(after: at)
            while j < tex.endIndex, tex[j].isASCII, tex[j].isLetter { j = tex.index(after: j) }
            let name = String(tex[tex.index(after: at)..<j])
            guard !name.isEmpty else { i = j < tex.endIndex ? tex.index(after: j) : j; continue }
            i = j
            guard commands[name] == nil, commands[name + "*"] == nil, symbols[name] == nil, !styles.contains(name), !lengths.contains(name) else { continue }
            // \method{} 的空括号只是用来隔开后面的字
            while j < tex.endIndex, tex[j] == "{", let close = closing(tex, j), withArguments || tex.index(after: j) == close { j = tex.index(after: close) }
            out.append(at..<j)
            i = j
        }
        return out
    }

    private static func closing(_ s: String, _ open: String.Index) -> String.Index? {
        var depth = 0, i = open
        while i < s.endIndex {
            if s[i] == "\\" { i = s.index(i, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex; continue }
            if s[i] == "{" { depth += 1 } else if s[i] == "}" { depth -= 1; if depth == 0 { return i } }
            i = s.index(after: i)
        }
        return nil
    }

    /// 命令 → 它代表的文字：把命令当成空格子，用原标题去填
    static func values(in source: String, original: String) -> [String: String] {
        for withArguments in [true, false] {
            let at = unknowns(source, withArguments: withArguments)
            guard !at.isEmpty, at.count <= 6 else { continue }
            var tex = "", last = source.startIndex, keys: [String] = []
            for r in at {
                let key = String(source[r])
                if !keys.contains(key) { keys.append(key) }
                tex += source[last..<r.lowerBound] + String(blank(keys.firstIndex(of: key)!))
                last = r.upperBound
            }
            tex += source[last...]
            // 同一个命令出现第二次时要和第一次一样
            var pattern = "^\\s*", seen = Set<Int>()
            for ch in plain(tex) {
                if let v = ch.unicodeScalars.first?.value, v >= 0xE000, v < 0xE000 + 6 {
                    let n = Int(v - 0xE000)
                    pattern += seen.insert(n).inserted ? "(?<v\(n)>.{0,60}?)" : "\\k<v\(n)>"
                    pattern += "\\s*"
                } else if ch.isWhitespace { pattern += "\\s*" } else if ch.isLetter || ch.isNumber { pattern += NSRegularExpression.escapedPattern(for: String(ch)) } else {
                    // 标点的写法常常不一样（引号、连字符）
                    pattern += "[^\\p{L}\\p{N}]?\\s*"
                }
            }
            pattern += "\\s*$"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            // arXiv 的标题里也可能带着 $、\textbf 之类；里面的 % 就是百分号，不是注释
            let o = plain(original.replacingOccurrences(of: #"(?<!\\)%"#, with: #"\\%"#, options: .regularExpression))
            guard let m = re.firstMatch(in: o, range: NSRange(o.startIndex..., in: o)) else { continue }
            var out: [String: String] = [:]
            for (n, k) in keys.enumerated() {
                if let r = Range(m.range(withName: "v\(n)"), in: o) { out[k] = o[r].trimmingCharacters(in: .whitespaces) }
            }
            if out.values.contains(where: { !$0.isEmpty }) { return out }
        }
        return [:]
    }

    private static func blank(_ n: Int) -> Character { Character(UnicodeScalar(UInt32(0xE000 + n))!) }

    private static func substitute(_ tex: String, _ names: [String: String]) -> String {
        for withArguments in [true, false] {
            let at = unknowns(tex, withArguments: withArguments)
            guard at.contains(where: { names[String(tex[$0])] != nil }) else { continue }
            var out = "", last = tex.startIndex
            for r in at {
                out += tex[last..<r.lowerBound]
                // 用花括号隔开，免得 % 之类的字符又被当成命令
                out += names[String(tex[r])].map { "{" + $0.replacingOccurrences(of: #"([\\%&#_$])"#, with: #"\\$1"#, options: .regularExpression) + "}" } ?? String(tex[r])
                last = r.upperBound
            }
            return out + tex[last...]
        }
        return tex
    }

    /// 后面跟着数值的排版参数：\hyphenpenalty=10000
    private static let lengths: Set<String> = [
        "hyphenpenalty", "exhyphenpenalty", "tolerance", "pretolerance", "emergencystretch", "parskip", "parindent", "baselineskip", "lineskip", "lineskiplimit", "looseness", "linepenalty",
        "leftskip", "rightskip", "hangindent", "hangafter", "spaceskip", "xspaceskip", "clubpenalty", "widowpenalty", "interlinepenalty", "fboxsep", "fboxrule", "kern", "penalty", "adjdemerits", "doublehyphendemerits",
    ]

    /// 以前存下来的中文标题里有没有图片路径、尺寸、网址之类的残留
    public static func looksBroken(_ title: String) -> Bool {
        title.range(of: #"\.(pdf|png|jpe?g|eps|svg)|https?://|\d(em|ex|pt|cm|mm)(?![a-z])|^\s*-?\d*\.\d+\S*/|^\s*[：:，,=]|=\s*\d{4,}|[：，、；]\s"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 结合原标题判断：还多出一种残留，自定义命令的参数名（\V{POOLED_SR_REL} → POOLEDSRREL）
    public static func looksBroken(_ title: String, original: String) -> Bool {
        if looksBroken(title) { return true }
        var from = title.startIndex
        while let r = title.range(of: "[A-Z]{9,}", options: .regularExpression, range: from..<title.endIndex) {
            if original.range(of: title[r], options: .caseInsensitive) == nil { return true }
            from = r.upperBound
        }
        return false
    }

    /// 重新从分段文件取中文标题；没有分段文件或没译标题时返回 nil
    public static func rebuild(from segments: URL, original: String) -> String? {
        guard let data = try? Data(contentsOf: segments), let doc = try? JSONDecoder().decode(SegmentedDocument.self, from: data),
              let tex = doc.translatedTitleTex else { return nil }
        let t = translated(tex, original: original, source: doc.sourceTitleTex)
        return t.isEmpty ? nil : t
    }

    private struct Parser {
        let c: [Character]
        var i = 0
        init(_ s: String) { c = Array(s) }

        /// 读到 `stop`（不含）为止，返回可读的文字；花括号本身不留
        mutating func text(until stop: Character?) -> String {
            var out = ""
            while i < c.count {
                let ch = c[i]
                if ch == stop { return out }
                i += 1
                switch ch {
                case "{": out += text(until: "}"); if i < c.count { i += 1 }
                case "}", "$", "_": break
                case "^": break
                case "~": out += " "
                case "%": while i < c.count, c[i] != "\n" { i += 1 }
                case "\\": out += command()
                default: out.append(ch)
                }
            }
            return out
        }

        private mutating func command() -> String {
            guard i < c.count else { return "" }
            let ch = c[i]
            guard ch.isASCII, ch.isLetter else {
                i += 1
                switch ch {
                case "\\": option(); return " "
                case "%", "&", "#", "_", "$", "{", "}": return String(ch)
                case ",", ";", ":", " ", "\n", "/": return ch == "/" ? "" : " "
                case "!", "(", ")", "[", "]", "-": return ""
                default:
                    guard let mark = LatexTitle.accents[ch] else { return "" }
                    let base = c.indices.contains(i) && c[i] == "{" ? argument() : (c.indices.contains(i) ? next() : "")
                    let b = base == "ı" || base.isEmpty ? (base.isEmpty ? "" : "i") : base
                    return b.isEmpty ? "" : (String(b.first!) + String(mark) + b.dropFirst()).precomposedStringWithCanonicalMapping
                }
            }
            var name = ""
            while i < c.count, c[i].isASCII, c[i].isLetter { name.append(c[i]); i += 1 }
            if i < c.count, c[i] == "*" { i += 1 }
            if let spec = LatexTitle.commands[name] {
                options()
                for _ in 0..<spec.drop { skipArgument(); options() }
                return spec.keep ? argument() : ""
            }
            if name == "i" { return "ı" }
            if let s = LatexTitle.symbols[name] {
                // 命令名后面的空格不算文字：\pi 0 → π0
                if i < c.count, c[i] == " ", !s.isEmpty, s != " " { i += 1 }
                return s
            }
            if skipAssignment(LatexTitle.lengths.contains(name)) { return "" }
            // 换字体之类的命令：本身不留，后面花括号里的照常读
            options()
            while i < c.count, c[i] == " " { i += 1 }
            return ""
        }

        /// `=10000`、`=2pt plus 1fil`、`-1em`：给参数赋的值不是文字
        private mutating func skipAssignment(_ length: Bool) -> Bool {
            let start = i
            while i < c.count, c[i] == " " { i += 1 }
            let equal = i < c.count && c[i] == "="
            if equal { i += 1 }
            guard equal || length else { i = start; return false }
            while i < c.count, c[i] == " " { i += 1 }
            let number = i
            if i < c.count, c[i] == "-" || c[i] == "+" { i += 1 }
            while i < c.count, c[i].isASCII, c[i].isNumber || c[i] == "." { i += 1 }
            guard i > number else { i = start; return length }
            for u in ["pt", "em", "ex", "cm", "mm", "in", "bp", "sp"] where i + 1 < c.count && String(c[i...(i + 1)]) == u { i += 2; break }
            // 数值后面的一个空格是 TeX 用来收尾的
            if i < c.count, c[i] == " " { i += 1 }
            return true
        }

        private mutating func next() -> String { defer { i += 1 }; return c[i] == "\\" ? { i += 1; return command() }() : String(c[i]) }

        private mutating func spaces() { while i < c.count, c[i].isWhitespace { i += 1 } }

        /// 花括号参数里的文字
        private mutating func argument() -> String {
            let start = i
            spaces()
            guard i < c.count, c[i] == "{" else { i = start; return "" }
            i += 1
            let t = text(until: "}")
            if i < c.count { i += 1 }
            return t
        }

        private mutating func skipArgument() {
            let start = i
            spaces()
            guard i < c.count, c[i] == "{" else { i = start; return }
            var depth = 0
            while i < c.count {
                if c[i] == "\\" { i += 2; continue }
                if c[i] == "{" { depth += 1 } else if c[i] == "}" { depth -= 1 }
                i += 1
                if depth == 0 { return }
            }
        }

        private mutating func option() {
            let start = i
            spaces()
            guard i < c.count, c[i] == "[" else { i = start; return }
            while i < c.count, c[i] != "]" { i += 1 }
            if i < c.count { i += 1 }
        }

        private mutating func options() {
            while true {
                let before = i
                option()
                if i == before { return }
            }
        }
    }
}
