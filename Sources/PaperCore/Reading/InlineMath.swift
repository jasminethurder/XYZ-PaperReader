import Foundation

/// 把译文里的行内公式（$x_{t}$ 这样简单的 LaTeX）变成可以直接排版的文字：希腊字母和符号换成 Unicode，上下标标出高低
public enum InlineMath {
    public struct Run: Equatable, Sendable {
        public var text: String
        /// 1 上标，-1 下标，0 正常
        public var level = 0
        public var italic = false
        public init(_ text: String, level: Int = 0, italic: Bool = false) { self.text = text; self.level = level; self.italic = italic }
    }

    /// 一段文字 → 若干截。没有成对的 $ 时原样返回
    public static func runs(_ s: String) -> [Run] {
        var out: [Run] = [], plain = "", i = s.startIndex
        func flush() { if !plain.isEmpty { out.append(Run(plain)); plain = "" } }
        while i < s.endIndex {
            let c = s[i]
            if c == "\\", let n = s.index(i, offsetBy: 1, limitedBy: s.endIndex), n < s.endIndex, "$%&#_".contains(s[n]) {
                plain.append(s[n]); i = s.index(after: n); continue
            }
            if c == "$" {
                let double = s[i...].hasPrefix("$$"), from = s.index(i, offsetBy: double ? 2 : 1)
                // 公式不会太长，也不会以空格开头后面跟数字（那是价格）
                if let end = s[from...].firstIndex(of: "$"), s.distance(from: from, to: end) <= 240, end > from, !(s[from].isNumber && s[s.index(before: end)] == " ") {
                    flush()
                    out += math(String(s[from..<end]))
                    i = s.index(after: end)
                    if double, i < s.endIndex, s[i] == "$" { i = s.index(after: i) }
                    continue
                }
            }
            plain.append(c)
            i = s.index(after: i)
        }
        flush()
        return out
    }

    public static func plain(_ s: String) -> String { runs(s).map(\.text).joined() }

    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "times": "×", "cdot": "·", "cdots": "⋯", "ldots": "…", "dots": "…", "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "cup": "∪", "cap": "∩", "leq": "≤", "le": "≤",
        "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "sim": "∼", "simeq": "≃", "equiv": "≡", "propto": "∝", "pm": "±", "mp": "∓", "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔", "Rightarrow": "⇒",
        "mapsto": "↦", "infty": "∞", "partial": "∂", "nabla": "∇", "sum": "∑", "prod": "∏", "int": "∫", "forall": "∀", "exists": "∃", "ell": "ℓ", "odot": "⊙", "otimes": "⊗", "oplus": "⊕", "circ": "∘", "star": "⋆", "ast": "∗",
        "langle": "⟨", "rangle": "⟩", "mid": "|", "vert": "|", "Vert": "‖", "|": "‖", "{": "{", "}": "}", "%": "%", "&": "&", "_": "_", "#": "#", "$": "$", "top": "⊤", "bot": "⊥", "prime": "′", "degree": "°", "ll": "≪", "gg": "≫",
        "quad": "  ", "qquad": "    ", ",": " ", ";": " ", ":": " ", " ": " ", "!": "", "wedge": "∧", "vee": "∨", "neg": "¬", "emptyset": "∅", "varnothing": "∅", "dagger": "†", "triangleq": "≜", "checkmark": "✓", "\\": " ",
    ]
    static let double: [Character: String] = ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "E": "𝔼", "P": "ℙ", "Q": "ℚ", "C": "ℂ", "I": "𝕀", "1": "𝟙"]
    static let script: [Character: String] = ["L": "ℒ", "N": "𝒩", "D": "𝒟", "S": "𝒮", "A": "𝒜", "T": "𝒯", "O": "𝒪", "M": "ℳ", "B": "ℬ", "C": "𝒞", "E": "ℰ", "F": "ℱ", "G": "𝒢", "H": "ℋ", "I": "ℐ", "J": "𝒥", "K": "𝒦",
                                              "P": "𝒫", "Q": "𝒬", "R": "ℛ", "U": "𝒰", "V": "𝒱", "W": "𝒲", "X": "𝒳", "Y": "𝒴", "Z": "𝒵"]
    static let accents: [String: String] = ["hat": "\u{0302}", "widehat": "\u{0302}", "tilde": "\u{0303}", "widetilde": "\u{0303}", "bar": "\u{0304}", "overline": "\u{0304}", "dot": "\u{0307}", "ddot": "\u{0308}", "vec": "\u{20D7}"]
    static let functions: Set<String> = ["max", "min", "log", "exp", "sin", "cos", "tan", "arg", "argmax", "argmin", "lim", "sup", "inf", "det", "dim", "Pr", "ln", "tanh", "softmax"]

    /// 公式（不含两边的 $）
    static func math(_ s: String) -> [Run] {
        var p = Parser(Array(s))
        return merge(p.parse(level: 0, upright: false, until: nil))
    }

    static func merge(_ runs: [Run]) -> [Run] {
        var out: [Run] = []
        for r in runs where !r.text.isEmpty {
            if let l = out.last, l.level == r.level, l.italic == r.italic { out[out.count - 1].text += r.text } else { out.append(r) }
        }
        return out
    }

    struct Parser {
        let c: [Character]
        var i = 0
        init(_ c: [Character]) { self.c = c }

        /// 一个花括号里的内容，或者一个符号
        mutating func argument(level: Int, upright: Bool) -> [Run] {
            while i < c.count, c[i] == " " { i += 1 }
            guard i < c.count else { return [] }
            if c[i] == "{" { i += 1; return parse(level: level, upright: upright, until: "}") }
            if c[i] == "\\" { return command(level: level, upright: upright) }
            let r = letter(c[i], level: level, upright: upright)
            i += 1
            return [r]
        }

        func letter(_ ch: Character, level: Int, upright: Bool) -> Run {
            if ch == "-" { return Run("−", level: level) }
            return Run(String(ch), level: level, italic: !upright && ch.isASCII && ch.isLetter)
        }

        mutating func command(level: Int, upright: Bool) -> [Run] {
            i += 1
            guard i < c.count else { return [] }
            var name = ""
            if c[i].isLetter { while i < c.count, c[i].isLetter { name.append(c[i]); i += 1 } } else { name = String(c[i]); i += 1 }
            if let s = InlineMath.symbols[name] { return [Run(s, level: level)] }
            if InlineMath.functions.contains(name) { return [Run(name, level: level)] }
            func text(_ r: [Run]) -> String { r.map(\.text).joined() }
            switch name {
            case "text", "mathrm", "operatorname", "textrm", "mathsf", "texttt", "mathtt", "textsf", "mbox", "textit", "emph", "textsc":
                return argument(level: level, upright: true)
            case "mathbf", "boldsymbol", "bm", "textbf", "mathit": return argument(level: level, upright: upright)
            case "mathbb": return argument(level: level, upright: true).map { r in Run(r.text.map { InlineMath.double[$0] ?? String($0) }.joined(), level: r.level) }
            case "mathcal", "mathscr", "mathfrak": return argument(level: level, upright: true).map { r in Run(r.text.map { InlineMath.script[$0] ?? String($0) }.joined(), level: r.level) }
            case "frac", "tfrac", "dfrac":
                let a = argument(level: level, upright: upright), b = argument(level: level, upright: upright)
                func wrap(_ r: [Run]) -> [Run] { text(r).count > 1 ? [Run("(", level: level)] + r + [Run(")", level: level)] : r }
                return wrap(a) + [Run("/", level: level)] + wrap(b)
            case "sqrt":
                let a = argument(level: level, upright: upright)
                return [Run("√", level: level)] + (text(a).count > 1 ? [Run("(", level: level)] + a + [Run(")", level: level)] : a)
            case "left", "right", "big", "Big", "bigl", "bigr", "Bigl", "Bigr", "displaystyle", "limits", "nolimits":
                if i < c.count, c[i] == "." { i += 1 }
                return []
            default:
                if let a = InlineMath.accents[name] {
                    var r = argument(level: level, upright: upright)
                    if let k = r.indices.last { r[k].text += a }
                    return r
                }
                return [Run(name, level: level)]
            }
        }

        mutating func parse(level: Int, upright: Bool, until end: Character?) -> [Run] {
            var out: [Run] = []
            while i < c.count {
                let ch = c[i]
                if ch == end { i += 1; break }
                switch ch {
                case "\\": out += command(level: level, upright: upright)
                case "{": i += 1; out += parse(level: level, upright: upright, until: "}")
                case "}": i += 1
                case "_": i += 1; out += argument(level: level == 0 ? -1 : level, upright: upright)
                case "^":
                    i += 1
                    let r = argument(level: level == 0 ? 1 : level, upright: upright)
                    out += r.map { $0.text == "∘" ? Run("°", level: 0) : $0 }
                case "'": i += 1; out.append(Run("′", level: level))
                case "~": i += 1; out.append(Run(" ", level: level))
                default:
                    if "=<>≈≤≥∈".contains(ch), level == 0 { out.append(Run(" \(ch) ")) ; i += 1; while i < c.count, c[i] == " " { i += 1 } } else {
                        if ch == " " { i += 1; continue }    // 公式里的空格不算数
                        out.append(letter(ch, level: level, upright: upright)); i += 1
                    }
                }
            }
            return out
        }
    }
}
