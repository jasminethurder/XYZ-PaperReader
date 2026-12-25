import Foundation
import CryptoKit

public enum UnitKind: String, Codable, Sendable {
    case paragraph, caption, title
}

public enum UnitState: String, Codable, Sendable {
    case pending    // 待翻译
    case done       // 已翻译并通过校验
    case failed     // 翻译失败（保留原文）
    case reverted   // 因编译错误回退为原文
}

/// 一个翻译单元：通常是一个段落或一个图表标题
public struct TransUnit: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var kind: UnitKind
    /// 发送给模型的文本：公式、引用、标签等已被替换为 [[Mn]] 占位符
    public var source: String
    public var translation: String?
    public var state: UnitState
    public var hash: String
    public var error: String?
    /// 按版面翻译的 PDF 里，这一段是小节标题
    public var role: String?
    public static let heading = "heading"

    public var isTranslated: Bool { state == .done && translation != nil }
}

/// 分段后的文档：模板 + 占位符表 + 翻译单元。渲染时把单元标记替换为译文，再还原占位符。
public struct SegmentedDocument: Codable, Sendable {
    public var version: Int = 2
    public var mainName: String
    public var template: String
    public var placeholders: [String: String]
    public var units: [TransUnit]

    public var translatableCount: Int { units.count }
    public var doneCount: Int { units.filter { $0.state == .done }.count }

    public static func load(_ url: URL) -> SegmentedDocument? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SegmentedDocument.self, from: $0) }
    }
}

/// 单元标记（私有区字符，不会出现在正常 LaTeX 中）
enum Marker {
    static let unitOpen: Character = "\u{E000}"
    static let unitClose: Character = "\u{E001}"
    static let spanStart: Character = "\u{E002}"
    static let spanStartClose: Character = "\u{E003}"
    static let spanEnd: Character = "\u{E004}"
    static func unit(_ id: Int) -> String { "\u{E000}\(id)\u{E001}" }
    static func placeholder(_ n: Int) -> String { "[[M\(n)]]" }
}

/// LaTeX 分段器
public final class LatexSegmenter {
    // 原子环境：内部不翻译（只翻译其中的 \caption）
    static let mathEnvs: Set<String> = [
        "equation", "equation*", "align", "align*", "alignat", "alignat*", "gather", "gather*", "multline", "multline*",
        "flalign", "flalign*", "eqnarray", "eqnarray*", "displaymath", "math", "dmath", "dmath*", "IEEEeqnarray", "IEEEeqnarray*",
        "split", "cases", "subequations*",
    ]
    static let captionEnvs: Set<String> = [
        "figure", "figure*", "table", "table*", "wrapfigure", "wraptable", "subfigure", "subtable", "algorithm", "algorithm*",
        "listing", "SCfigure", "SCtable", "sidewaysfigure", "sidewaystable", "longtable", "longtable*", "floatrow", "marginfigure", "margintable",
    ]
    static let otherAtomicEnvs: Set<String> = [
        "verbatim", "verbatim*", "Verbatim", "BVerbatim", "lstlisting", "minted", "comment", "alltt", "spverbatim", "filecontents", "filecontents*",
        "tikzpicture", "pgfpicture", "picture", "forest", "circuitikz", "axis", "tikzcd", "groupplot",
        "tabular", "tabular*", "tabularx", "tabulary", "tblr", "longtblr", "NiceTabular", "array", "supertabular",
        "algorithmic", "algorithmic*", "algorithmicx", "thebibliography", "icmlauthorlist", "authorlist", "pseudocode", "lstinputlisting",
    ]

    /// 完全遮蔽（连同参数）的命令：(可选参数最大个数, 必选参数个数, 必选参数可以是控制序列)
    static let fullMask: [String: (Int, Int, Bool)] = {
        var m: [String: (Int, Int, Bool)] = [:]
        let cites = ["cite", "citep", "citet", "citealp", "citealt", "citeauthor", "citeyear", "citeyearpar", "Cite", "Citep", "Citet",
                     "parencite", "textcite", "autocite", "footcite", "nocite", "citenum", "citetext", "Citeauthor", "fullcite", "smartcite", "supercite"]
        for c in cites { m[c] = (2, 1, false) }
        let refs = ["ref", "eqref", "autoref", "Autoref", "cref", "Cref", "pageref", "nameref", "vref", "Vref", "labelcref", "cpageref", "Cpageref", "subref", "Sref", "fref", "Fref"]
        for r in refs { m[r] = (1, 1, false) }
        for r in ["crefrange", "Crefrange"] { m[r] = (0, 2, false) }
        for c in ["label", "url", "nolinkurl", "path", "includegraphics", "includepdf", "includesvg", "input", "include", "subfile",
                  "vspace", "hspace", "stepcounter", "refstepcounter", "theoremstyle", "hypersetup", "captionsetup", "graphicspath",
                  "bibliography", "bibliographystyle", "addbibresource", "pagestyle", "thispagestyle", "pagenumbering", "color",
                  "author", "affiliation", "affil", "institute", "email", "address", "orcid", "icmlkeywords", "ensuremath",
                  "usepackage", "RequirePackage", "phantom", "hphantom", "vphantom", "printAffiliationsAndNotice", "linenumbers",
                  "titlerunning", "authorrunning", "keywords", "lstinputlisting", "inputminted", "doi", "pgfplotsset", "tikzset", "usetikzlibrary",
                  "markboth", "markright", "fancyhead", "fancyfoot", "setcitestyle", "bibpunct", "newpage", "icmltitlerunning", "acmConference", "acmYear", "acmDOI", "acmISBN", "copyrightyear", "setcopyright", "ccsdesc"] {
            m[c] = (1, 1, false)
        }
        m["newpage"] = (0, 0, false)
        m["linenumbers"] = (0, 0, false)
        for c in ["setlength", "addtolength", "setcounter", "addtocounter", "colorlet", "DeclareMathOperator", "icmlaffiliation",
                  "icmlcorrespondingauthor", "icmlsetsymbol", "icmlauthor", "rule", "import", "subimport", "settowidth", "settoheight", "newtheorem", "newlength"] {
            m[c] = (1, 2, true)
        }
        m["newlength"] = (0, 1, true)
        for c in ["newcommand", "renewcommand", "providecommand", "newcommand*", "DeclareRobustCommand"] { m[c] = (2, 2, true) }
        for c in ["newenvironment", "renewenvironment", "crefname", "Crefname", "definecolor", "addcontentsline"] { m[c] = (2, 3, false) }
        m["printbibliography"] = (1, 0, false)
        m["maketitle"] = (0, 0, false)
        m["tableofcontents"] = (0, 0, false)
        m["newif"] = (0, 1, true)
        return m
    }()

    /// 透明环境中需要一起遮蔽的参数：(可选参数个数, 必选参数个数)
    static let envArgSpecs: [String: (Int, Int)] = [
        "minipage": (2, 1), "multicols": (1, 1), "multicols*": (1, 1), "tcolorbox": (1, 0), "tcbraster": (1, 0),
        "itemize": (1, 0), "enumerate": (1, 0), "description": (1, 0), "adjustbox": (0, 1), "spacing": (0, 1),
        "list": (0, 2), "mdframed": (1, 0), "subequations": (0, 0), "columns": (1, 0), "column": (1, 1), "frame": (1, 0),
        "center": (0, 0), "flushleft": (0, 0), "flushright": (0, 0), "small": (0, 0), "footnotesize": (0, 0),
        "titlepage": (0, 0), "landscape": (0, 0), "sloppypar": (0, 0), "scope": (1, 0),
    ]

    /// 部分遮蔽：遮蔽命令及前 k 个必选参数，后续参数（文字）保留给模型翻译
    static let partialMask: [String: Int] = [
        "href": 1, "textcolor": 1, "colorbox": 1, "fcolorbox": 2, "hyperlink": 1, "hypertarget": 1, "captionof": 1,
        "foreignlanguage": 1, "resizebox": 2, "scalebox": 1, "raisebox": 1, "multicolumn": 2, "multirow": 2, "makebox": 0, "parbox": 1,
        "rotatebox": 1, "adjustbox": 1, "texorpdfstring": 0,
    ]

    private var placeholders: [String: String] = [:]
    private var units: [TransUnit] = []
    private var nextPH = 1
    private var nextUnit = 1

    /// 论文自己定义的代码环境：和 verbatim 一样整个原样保留
    private let ownVerbatim: Set<String>
    private func isVerbatim(_ env: String) -> Bool { LatexComments.verbatimEnvs.contains(env) || ownVerbatim.contains(env) }

    public init(ownVerbatim: Set<String> = []) { self.ownVerbatim = ownVerbatim }

    /// 对展开后的完整 LaTeX 文本分段
    public func segment(_ text: String, mainName: String) -> SegmentedDocument {
        let sc = LatexScanner(text)
        var template = ""
        if let bd = sc.findBeginDocument() {
            let preamble = sc.string(0..<bd)
            template += processPreamble(preamble)
            let bodyStart = bd + "\\begin{document}".utf8.count
            let ed = sc.findEndDocument(from: bodyStart) ?? sc.n
            template += "\\begin{document}"
            template += segmentBody(sc.string(bodyStart..<ed))
            template += sc.string(ed..<sc.n)
        } else {
            template = segmentBody(text)
        }
        return SegmentedDocument(mainName: mainName, template: template, placeholders: placeholders, units: units)
    }

    // MARK: 导言区：只翻译 \title{...} 和摘要（abstract 环境，或 \abstract{...}、\reportabstract{...} 这样的命令）

    /// 像一段正文：连续十几个单词，没有宏参数
    static func isProse(_ s: String) -> Bool {
        !s.contains("#") && s.range(of: #"(?:[A-Za-z][A-Za-z'’\-]*[,.;:]?\s+){12,}"#, options: .regularExpression) != nil
    }

    /// 摘要类命令后面的花括号参数（左、右花括号的位置）；参数不是正文的（宏定义）不算
    static func abstractArgument(_ sc: LatexScanner, name: String, after j: Int, isText: (String) -> Bool = isProse) -> (open: Int, close: Int)? {
        guard name.range(of: "abstract", options: .caseInsensitive) != nil else { return nil }
        var k = sc.skipSpaces(j)
        if k < sc.n, sc.b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { k = sc.skipSpaces(e + 1) }
        guard k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k), isText(sc.string((k + 1)..<e)) else { return nil }
        return (k, e)
    }

    /// \abstract{...} 这类命令里的摘要（译文也认）
    static func abstractCommand(in tex: String) -> String? {
        let sc = LatexScanner(tex)
        var i = 0
        while i < sc.n {
            guard sc.b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { i += 1; continue }
            if let (k, e) = abstractArgument(sc, name: name, after: j, isText: { !$0.contains("#") && $0.count > 80 }) { return sc.string((k + 1)..<e) }
            i = j
        }
        return nil
    }

    /// \title{…}、\icmltitle{…} 里的标题；重新定义 \title 的、里面没有文字的不算
    static func titleCommand(in tex: String) -> String? {
        let sc = LatexScanner(tex)
        var i = 0
        while i < sc.n {
            guard sc.b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { i += 1; continue }
            if name == "title" || name == "icmltitle" {
                var k = sc.skipSpaces(j)
                if k < sc.n, sc.b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { k = sc.skipSpaces(e + 1) }
                if k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    let t = sc.string((k + 1)..<e)
                    if !t.contains("#"), !t.contains("@"), LatexTitle.plain(t).filter(\.isLetter).count >= 4 { return t }
                }
            }
            i = j
        }
        return nil
    }

    /// 这个文件里写着摘要（而不是摘要的格式定义）
    static func holdsAbstract(_ text: String) -> Bool {
        let sc = LatexScanner(text)
        var i = 0
        while i < sc.n {
            guard sc.b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { i += 1; continue }
            if name == "begin", let (env, k) = sc.envName(after: j), env == "abstract", let end = sc.findEnvEnd(env, from: k), isProse(sc.string(k..<end)) { return true }
            if abstractArgument(sc, name: name, after: j) != nil { return true }
            i = j
        }
        return false
    }

    func processPreamble(_ pre: String) -> String {
        let sc = LatexScanner(pre)
        let b = sc.b
        var out = [UInt8]()
        out.reserveCapacity(b.count)
        var i = 0
        while i < sc.n {
            if b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) {
                if name == "title" || name == "icmltitle" {
                    var k = sc.skipSpaces(j)
                    if k < sc.n, b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { k = sc.skipSpaces(e + 1) }
                    if k < sc.n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                        let content = sc.string((k + 1)..<e)
                        out.append(contentsOf: b[i...k])
                        out.append(contentsOf: Array(makeUnitOrRaw(content, kind: .title).utf8))
                        out.append(LatexScanner.rbrace)
                        i = e + 1
                        continue
                    }
                }
                if name == "begin", let (env, k) = sc.envName(after: j), env == "abstract" {
                    if let end = sc.findEnvEnd(env, from: k) {
                        let innerEnd = end - "\\end{abstract}".utf8.count
                        out.append(contentsOf: b[i..<k])
                        out.append(contentsOf: Array(segmentBody(sc.string(k..<innerEnd)).utf8))
                        out.append(contentsOf: b[innerEnd..<end])
                        i = end
                        continue
                    }
                }
                if let (k, e) = Self.abstractArgument(sc, name: name, after: j) {
                    out.append(contentsOf: b[i...k])
                    out.append(contentsOf: Array(segmentBody(sc.string((k + 1)..<e)).utf8))
                    out.append(LatexScanner.rbrace)
                    i = e + 1
                    continue
                }
                out.append(contentsOf: b[i..<j])
                i = j
                continue
            }
            out.append(b[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: 正文：按空行分块（原子环境不拆开）

    func segmentBody(_ body: String) -> String {
        let sc = LatexScanner(body)
        let b = sc.b
        let n = b.count
        var result = ""
        var blockStart = 0
        var i = 0
        func flush(_ end: Int) {
            if end > blockStart {
                result += processBlock(sc.string(blockStart..<end))
            }
        }
        while i < n {
            let c = b[i]
            if c == LatexScanner.backslash {
                if i + 1 < n, b[i + 1] == LatexScanner.lbrack, let e = sc.findDisplayMathEnd(from: i + 2) { i = e + 2; continue }
                if let (name, j) = sc.commandName(at: i) {
                    if name == "begin", let (env, k) = sc.envName(after: j), isAtomic(env) {
                        let verb = isVerbatim(env)
                        if let end = sc.findEnvEnd(env, from: k, verbatim: verb) { i = end; continue }
                    }
                    // LaTeX3 代码不是文章，原样保留
                    if name == "ExplSyntaxOn" {
                        var k = j
                        while k < n, !(b[k] == LatexScanner.backslash && sc.commandName(at: k)?.0 == "ExplSyntaxOff") { k += 1 }
                        if k < n, let (_, e) = sc.commandName(at: k) {
                            flush(i)
                            result += sc.string(i..<e)
                            blockStart = e
                            i = e
                            continue
                        }
                    }
                    i = j
                    continue
                }
                i += 1
                continue
            }
            if c == LatexScanner.dollar, i + 1 < n, b[i + 1] == LatexScanner.dollar, let e = sc.findDoubleDollarEnd(from: i + 2) {
                i = e + 2
                continue
            }
            if c == LatexScanner.newline, sc.isBlankLineAhead(i) {
                // 找到空行分隔：[i, k) 是分隔符
                var k = i + 1
                while k < n {
                    var m = k
                    while m < n, LatexScanner.isSpace(b[m]) { m += 1 }
                    if m < n, b[m] == LatexScanner.newline { k = m + 1 } else { break }
                }
                flush(i)
                result += sc.string(i..<k)
                blockStart = k
                i = k
                continue
            }
            i += 1
        }
        flush(n)
        return result
    }

    func isAtomic(_ env: String) -> Bool {
        Self.mathEnvs.contains(env) || Self.captionEnvs.contains(env) || Self.otherAtomicEnvs.contains(env) || ownVerbatim.contains(env)
    }

    /// 处理一个块：遮蔽后若包含可翻译文字则生成翻译单元，否则原样保留（其中的图表标题仍会被翻译）
    func processBlock(_ block: String) -> String {
        // 拆出首尾空白
        let leading = block.prefix { $0.isWhitespace }
        let trailing = String(block.reversed().prefix { $0.isWhitespace }.reversed())
        let core = block.dropFirst(leading.count).dropLast(trailing.count)
        if core.isEmpty { return block }
        return String(leading) + makeUnitOrRaw(String(core), kind: .paragraph) + trailing
    }

    /// 遮蔽文本；若可翻译则返回单元标记，否则返回遮蔽后的文本（渲染时会还原）
    func makeUnitOrRaw(_ text: String, kind: UnitKind) -> String {
        let r = mask(text)
        if r.letters >= 4 && !r.hasAlignment && r.masked.trimmingCharacters(in: .whitespacesAndNewlines).count > 1 {
            let id = nextUnit
            nextUnit += 1
            units.append(TransUnit(id: id, kind: kind, source: r.masked, translation: nil, state: .pending, hash: Self.hash(r.masked, placeholders: r.used, table: placeholders)))
            return Marker.unit(id)
        }
        return r.masked
    }

    static func hash(_ masked: String, placeholders used: [Int], table: [String: String]) -> String {
        var h = SHA256()
        h.update(data: Data(masked.utf8))
        for p in used { h.update(data: Data((table[String(p)] ?? "").utf8)) }
        return h.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func addPlaceholder(_ content: String) -> String {
        let n = nextPH
        nextPH += 1
        placeholders[String(n)] = content
        return Marker.placeholder(n)
    }

    struct MaskResult {
        var masked: String
        var letters: Int
        var hasAlignment: Bool
        var used: [Int]
    }

    // MARK: 遮蔽

    func mask(_ text: String) -> MaskResult {
        let sc = LatexScanner(text)
        let b = sc.b
        let n = b.count
        var out = [UInt8]()
        out.reserveCapacity(n)
        var letters = 0
        var hasAlign = false
        var used: [Int] = []
        var i = 0

        func ph(_ r: Range<Int>, transform: ((String) -> String)? = nil) {
            var content = sc.string(r)
            if let transform { content = transform(content) }
            let p = addPlaceholder(content)
            used.append(nextPH - 1)
            out.append(contentsOf: Array(p.utf8))
        }

        while i < n {
            let c = b[i]
            if c == LatexScanner.backslash {
                guard i + 1 < n else { out.append(c); i += 1; continue }
                let d = b[i + 1]
                if d == LatexScanner.lbrack, let e = sc.findDisplayMathEnd(from: i + 2) { ph(i..<(e + 2)); i = e + 2; continue }
                if d == LatexScanner.lparen, let e = sc.findInlineParenEnd(from: i + 2) { ph(i..<(e + 2)); i = e + 2; continue }
                if LatexScanner.isLetter(d), let (name, j) = sc.commandName(at: i) {
                    if name == "begin" || name == "end" {
                        if let (env, k) = sc.envName(after: j) {
                            if name == "begin", isAtomic(env) {
                                let verb = isVerbatim(env)
                                if let end = sc.findEnvEnd(env, from: k, verbatim: verb) {
                                    if Self.captionEnvs.contains(env) {
                                        ph(i..<end) { self.extractCaptions($0) }
                                    } else {
                                        ph(i..<end)
                                    }
                                    i = end
                                    continue
                                }
                            }
                            // 透明环境的 \begin{...} / \end{...}（连同非文字参数一起遮蔽）
                            var endK = k
                            if name == "begin", let spec = Self.envArgSpecs[env] {
                                endK = consumeArgs(sc, from: k, maxOptional: spec.0, mandatory: spec.1, csAllowed: false)
                            }
                            ph(i..<endK)
                            i = endK
                            continue
                        }
                    }
                    if name == "verb" || name == "lstinline" {
                        var k = j
                        if k < n, b[k] == LatexScanner.star { k += 1 }
                        if k < n {
                            let delim = b[k] == LatexScanner.lbrace ? LatexScanner.rbrace : b[k]
                            var m = k + 1
                            while m < n, b[m] != delim, b[m] != LatexScanner.newline { m += 1 }
                            let end = min(m + 1, n)
                            ph(i..<end); i = end; continue
                        }
                    }
                    if name == "def" || name == "gdef" || name == "edef" || name == "xdef" {
                        // \def\name<params>{body}
                        var k = j
                        if let (_, k2) = sc.commandName(at: sc.skipSpaces(k)) { k = k2 }
                        while k < n, b[k] != LatexScanner.lbrace, b[k] != LatexScanner.newline { k += 1 }
                        if k < n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) { ph(i..<(e + 1)); i = e + 1; continue }
                    }
                    if name == "let" {
                        var k = sc.skipSpaces(j)
                        if let (_, k2) = sc.commandName(at: k) { k = sc.skipSpaces(k2) }
                        if k < n, b[k] == 0x3D { k = sc.skipSpaces(k + 1) }  // '='
                        if let (_, k3) = sc.commandName(at: k) { k = k3 }
                        ph(i..<k); i = k; continue
                    }
                    if let spec = Self.fullMask[name] {
                        let end = consumeArgs(sc, from: j, maxOptional: spec.0, mandatory: spec.1, csAllowed: spec.2)
                        ph(i..<end); i = end; continue
                    }
                    if name == "hyperref" {
                        var k = j
                        if k < n, b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { k = e + 1 }
                        ph(i..<k); i = k; continue
                    }
                    if let count = Self.partialMask[name] {
                        let end = consumeArgs(sc, from: j, maxOptional: 2, mandatory: count, csAllowed: false)
                        ph(i..<end); i = end; continue
                    }
                    // 其他命令：原样保留，交给模型
                    out.append(contentsOf: b[i..<j])
                    i = j
                    continue
                }
                // 转义字符：\% \& \_ \\ 等
                out.append(contentsOf: b[i..<(i + 2)])
                i += 2
                continue
            }
            if c == LatexScanner.dollar {
                if i + 1 < n, b[i + 1] == LatexScanner.dollar, let e = sc.findDoubleDollarEnd(from: i + 2) {
                    ph(i..<(e + 2)); i = e + 2; continue
                }
                if let e = sc.findInlineDollarEnd(from: i + 1) {
                    ph(i..<(e + 1)); i = e + 1; continue
                }
                out.append(c); i += 1; continue
            }
            if c == LatexScanner.amp { hasAlign = true }
            if LatexScanner.isLetter(c) { letters += 1 }
            out.append(c)
            i += 1
        }
        return MaskResult(masked: String(decoding: out, as: UTF8.self), letters: letters, hasAlignment: hasAlign, used: used)
    }

    /// 消耗命令参数，返回结束位置。可选参数只在必选参数之前/之间消耗，避免吃掉正文中的方括号。
    func consumeArgs(_ sc: LatexScanner, from start: Int, maxOptional: Int, mandatory: Int, csAllowed: Bool) -> Int {
        let b = sc.b
        let n = sc.n
        var k = start
        if k < n, b[k] == LatexScanner.star { k += 1 }
        var opts = 0
        var mands = 0
        while true {
            if mands >= mandatory {
                // 无必选参数的命令：只消耗紧邻的可选参数
                if mandatory == 0, opts < maxOptional, k < n, b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) {
                    k = e + 1; opts += 1; continue
                }
                break
            }
            let s = sc.skipSpaces(k, allowNewline: true)
            if opts < maxOptional, s < n, b[s] == LatexScanner.lbrack, let e = sc.matchingBracket(s) {
                k = e + 1; opts += 1; continue
            }
            if s < n, b[s] == LatexScanner.lbrace, let e = sc.matchingBrace(s) {
                k = e + 1; mands += 1; continue
            }
            if csAllowed, s < n, b[s] == LatexScanner.backslash, let (_, e) = sc.commandName(at: s) {
                k = e; mands += 1; continue
            }
            break
        }
        return k
    }

    /// 在图表环境中提取 \caption{...} 生成单独的翻译单元
    func extractCaptions(_ env: String) -> String {
        let sc = LatexScanner(env)
        let b = sc.b
        let n = b.count
        var out = [UInt8]()
        out.reserveCapacity(n)
        var i = 0
        while i < n {
            if b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) {
                if name == "caption" || name == "subcaption" || name == "captionof" || name == "subcaptionbox" {
                    var k = j
                    if k < n, b[k] == LatexScanner.star { k += 1 }
                    if name == "captionof" {
                        let s = sc.skipSpaces(k)
                        if s < n, b[s] == LatexScanner.lbrace, let e = sc.matchingBrace(s) { k = e + 1 }
                    }
                    var s = sc.skipSpaces(k)
                    if s < n, b[s] == LatexScanner.lbrack, let e = sc.matchingBracket(s) { s = sc.skipSpaces(e + 1) }
                    if s < n, b[s] == LatexScanner.lbrace, let e = sc.matchingBrace(s) {
                        let content = sc.string((s + 1)..<e)
                        out.append(contentsOf: b[i...s])
                        out.append(contentsOf: Array(makeUnitOrRaw(content, kind: .caption).utf8))
                        out.append(LatexScanner.rbrace)
                        i = e + 1
                        continue
                    }
                }
                if name == "begin", let (env2, k) = sc.envName(after: j), isVerbatim(env2) {
                    let end = sc.findEnvEnd(env2, from: k, verbatim: true) ?? n
                    out.append(contentsOf: b[i..<end]); i = end; continue
                }
                out.append(contentsOf: b[i..<j])
                i = j
                continue
            }
            out.append(b[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
