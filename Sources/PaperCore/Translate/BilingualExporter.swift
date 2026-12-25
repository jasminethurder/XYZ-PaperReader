import Foundation

/// 把 LaTeX 片段转成纯文本（用于列表显示的中文标题、摘要等）
public enum LatexPlain {
    public static func toPlain(_ tex: String) -> String {
        var s = tex
        // 去掉常见无内容命令
        for pattern in [#"\\(label|ref|eqref|cref|Cref|autoref|cite[a-z]*|vspace|hspace|footnote|thanks)\*?(\[[^\]]*\])*\{[^{}]*\}"#,
                        #"\\(maketitle|centering|noindent|par|newline|bfseries|itshape|normalsize|small|large|Large|LARGE|huge|Huge|footnotesize|scriptsize|tiny|sffamily|rmfamily|ttfamily)\b"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\\\\(\[[^\]]*\])?"#, with: " ", options: .regularExpression)
        // \textbf{x} → x
        for _ in 0..<4 {
            s = s.replacingOccurrences(of: #"\\[a-zA-Z]+\*?(\[[^\]]*\])?\{([^{}]*)\}"#, with: "$2", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\\[a-zA-Z]+\*?"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "~", with: " ")
        s = s.replacingOccurrences(of: #"\\([%&#_$])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        s = s.replacingOccurrences(of: "``", with: "“").replacingOccurrences(of: "''", with: "”")
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 导出双语对照视图所需的 JSON
public enum BilingualExporter {
    public struct Block: Codable, Sendable {
        public var t: String           // "title" | "u"（翻译单元）| "raw"（公式/图表等）
        public var id: Int?
        public var kind: String?
        public var en: String
        public var zh: String?
        public var state: String?
        /// 稳定的块标识（用于高亮定位）
        public var key: String?
        /// 这一块是普通文字（公式写在 $…$ 里），不是 LaTeX：接在 LaTeX 论文后面的补充材料
        public var plain: Bool?
    }

    public struct Payload: Codable, Sendable {
        public var version = 1
        public var blocks: [Block]
        public var macros: [String: String]
        public var images: [String: String]
        public var baseURL: String
        public var labels: [String: String] = [:]
        public var cites: [String: String] = [:]
        public var plain = false
        /// 文字里的 $…$ 是公式
        public var math: Bool?
    }

    public static func export(_ doc: SegmentedDocument, to url: URL, sourceDir: URL, buildDir: URL) {
        var payload = build(doc, sourceDir: sourceDir)
        // 从编译生成的 .aux 中读取交叉引用编号和参考文献编号
        let base = (doc.mainName as NSString).deletingPathExtension
        for dir in [buildDir, sourceDir] {
            if let aux = TextFile.read(dir.appendingPathComponent(base + ".aux")) {
                let (labels, cites) = parseAux(aux)
                if !labels.isEmpty || !cites.isEmpty {
                    payload.labels = labels
                    payload.cites = cites
                    break
                }
            }
        }
        write(payload, to: url)
    }

    /// 把对照内容写进文件。和已有的一样（或者只差在图片路径是另一台 Mac 上的写法）就不动文件：
    /// 重新编译不会平白多出一次“改动”，让别的 Mac 再收一遍。
    public static func write(_ payload: Payload, to url: URL) {
        var payload = payload
        // 补充材料的译文接在最后，跟着正文一起写
        payload.blocks.removeAll { $0.key?.hasPrefix(supplementKey) == true }
        for s in PaperFiles(dir: url.deletingLastPathComponent()).supplements { payload.blocks += supplementBlocks(s) }
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let dir = url.deletingLastPathComponent()
        if let old = try? Data(contentsOf: url), JSONFile.sameContent(localized(old, paperDir: dir), localized(data, paperDir: dir)) { return }
        try? data.write(to: url, options: .atomic)
    }

    static let supplementKey = "s:"

    /// 一份补充材料的对照内容（还没翻译时为空）。单元编号留空：它们不在正文的 PDF 里
    static func supplementBlocks(_ s: PaperFiles.Supplement) -> [Block] {
        guard let doc = SegmentedDocument.load(s.segments) else { return [] }
        let key = supplementKey + s.id + ":"
        var out = [Block(t: "raw", kind: "divider", en: s.title, key: key + "0", plain: true)]
        out += layoutBlocks(doc).map { b in
            var b = b
            b.key = key + "\(b.id ?? 0)"
            b.id = nil
            b.plain = true
            if b.t == "title" { b.t = "u"; b.kind = "h2" }
            return b
        }
        return out
    }

    /// 补充材料翻译完、删掉以后，更新已有的对照内容
    public static func refreshSupplements(_ files: PaperFiles) {
        guard let d = try? Data(contentsOf: files.bilingual), let p = try? JSONDecoder().decode(Payload.self, from: d) else { return }
        write(p, to: files.bilingual)
    }

    /// 按版面翻译的 PDF：标题、小节、段落、图注
    static func layoutBlocks(_ doc: SegmentedDocument) -> [Block] {
        doc.units.map { u in
            let kind: String
            switch u.kind {
            case .title: kind = "h2"
            case _ where u.role == TransUnit.heading: kind = u.source.range(of: #"^\s*(?:\d{1,2}|[A-Z])\.\d"#, options: .regularExpression) != nil ? "h3" : "h2"
            case .caption: kind = "caption"
            default: kind = "plain"
            }
            return Block(t: u.kind == .title ? "title" : "u", id: u.id, kind: kind, en: u.source, zh: u.state == .done ? u.translation : nil, state: u.state.rawValue, key: "u\(u.id)")
        }
    }

    static func parseAux(_ aux: String) -> ([String: String], [String: String]) {
        var labels: [String: String] = [:]
        var cites: [String: String] = [:]
        let ns = aux as NSString
        let lre = try! NSRegularExpression(pattern: #"\\newlabel\{([^}]+)\}\{\{([^{}]*)\}"#)
        for m in lre.matches(in: aux, range: NSRange(location: 0, length: ns.length)) {
            let k = ns.substring(with: m.range(at: 1))
            let v = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "\\relax", with: "").trimmingCharacters(in: .whitespaces)
            if !v.isEmpty, labels[k] == nil { labels[k] = v }
        }
        let cre = try! NSRegularExpression(pattern: #"\\bibcite\{([^}]+)\}\{\{?([^{}]+)\}?"#)
        for m in cre.matches(in: aux, range: NSRange(location: 0, length: ns.length)) {
            cites[ns.substring(with: m.range(at: 1))] = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        }
        return (labels, cites)
    }

    public static func build(_ doc: SegmentedDocument, sourceDir: URL) -> Payload {
        var blocks: [Block] = []
        let byId = Dictionary(uniqueKeysWithValues: doc.units.map { ($0.id, $0) })
        let template = doc.template
        let bodyRange = template.range(of: "\\begin{document}")
        let preamble = bodyRange.map { String(template[..<$0.lowerBound]) } ?? ""
        var body = bodyRange.map { String(template[$0.upperBound...]) } ?? template
        if let e = body.range(of: "\\end{document}", options: .backwards) { body = String(body[..<e.lowerBound]) }

        func unitBlock(_ u: TransUnit, type: String) -> Block {
            Block(t: type, id: u.id, kind: u.kind.rawValue,
                  en: doc.restoreText(u.source, translated: false),
                  zh: u.state == .done ? doc.restoreText(u.translation ?? u.source, translated: true) : nil,
                  state: u.state.rawValue, key: (type == "title" ? "t" : "u") + String(u.id))
        }
        var rawCounter = 0
        func rawKey() -> String { rawCounter += 1; return "r\(rawCounter)" }

        // 导言区里的标题与摘要
        for piece in split(preamble) {
            if case .unit(let id) = piece, let u = byId[id] {
                blocks.append(unitBlock(u, type: u.kind == .title ? "title" : "u"))
            }
        }
        /// 段落中若嵌有独立公式/图表，就在这些位置拆开：公式前后的文字各自成行对齐，公式/图表只显示一次（横跨两栏）
        func unitBlocks(_ u: TransUnit) -> [Block] {
            let type = u.kind == .title ? "title" : "u"
            let whole = unitBlock(u, type: type)
            guard type == "u", u.state == .done, let tr = u.translation else { return [whole] }
            let ids = TranslationValidator.placeholderIDs(u.source).filter { doc.placeholders[String($0)].map(isBlockLevel) ?? false }
            guard !ids.isEmpty else { return [whole] }
            let set = Set(ids)
            guard TranslationValidator.placeholderIDs(tr).filter({ set.contains($0) }) == ids else { return [whole] }
            let enParts = splitAt(u.source, ids: ids)
            let zhParts = splitAt(tr, ids: ids)
            guard enParts.count == ids.count + 1, zhParts.count == enParts.count else { return [whole] }
            var out: [Block] = []
            for k in 0..<enParts.count {
                let en = enParts[k].trimmingCharacters(in: .whitespacesAndNewlines)
                let zh = zhParts[k].trimmingCharacters(in: .whitespacesAndNewlines)
                if isMeaningful(en) || isMeaningful(zh) {
                    out.append(Block(t: "u", id: u.id, kind: u.kind.rawValue,
                                     en: doc.restoreText(en, translated: false),
                                     zh: doc.restoreText(zh, translated: true), state: u.state.rawValue, key: "u\(u.id).\(k)"))
                }
                if k < ids.count {
                    let ph = Marker.placeholder(ids[k])
                    let en2 = doc.restoreText(ph, translated: false)
                    let zh2 = doc.restoreText(ph, translated: true)
                    out.append(Block(t: "raw", id: nil, kind: nil, en: en2, zh: zh2 == en2 ? nil : zh2, state: nil, key: "u\(u.id).f\(k)"))
                }
            }
            return out.isEmpty ? [whole] : out
        }

        for piece in split(body) {
            switch piece {
            case .unit(let id):
                if let u = byId[id] { blocks.append(contentsOf: unitBlocks(u)) }
            case .raw(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                let en = doc.restoreText(trimmed, translated: false)
                let zh = doc.restoreText(trimmed, translated: true)
                blocks.append(Block(t: "raw", id: nil, kind: nil, en: en, zh: zh == en ? nil : zh, state: nil, key: rawKey()))
            }
        }
        // 论文自己定义的代码环境，网页那边不认识：换成 verbatim
        for name in LatexComments.definedVerbatim(under: sourceDir) {
            func plain(_ s: String) -> String { s.replacingOccurrences(of: "\\begin{\(name)}", with: "\\begin{verbatim}").replacingOccurrences(of: "\\end{\(name)}", with: "\\end{verbatim}") }
            for k in blocks.indices where blocks[k].en.contains("{\(name)}") {
                blocks[k].en = plain(blocks[k].en)
                blocks[k].zh = blocks[k].zh.map(plain)
            }
        }
        let macros = sourceMacros(doc.restoreText(preamble, translated: false), sourceDir: sourceDir)
        let images = resolveImages(doc.render(translated: false).text, sourceDir: sourceDir)
        return Payload(blocks: blocks, macros: macros, images: images, baseURL: sourceDir.absoluteString)
    }

    static let blockEnvs: Set<String> = [
        "equation", "equation*", "align", "align*", "gather", "gather*", "multline", "multline*", "flalign", "flalign*",
        "alignat", "alignat*", "eqnarray", "eqnarray*", "displaymath", "dmath", "dmath*",
        "figure", "figure*", "table", "table*", "wrapfigure", "wraptable", "algorithm", "algorithm*", "SCfigure", "sidewaysfigure",
        "tabular", "tabular*", "tabularx", "longtable", "tikzpicture", "lstlisting", "verbatim", "minted", "algorithmic",
    ]

    /// 占位符内容是否为独立成块的公式/图表
    static func isBlockLevel(_ content: String) -> Bool {
        let t = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("\\[") || t.hasPrefix("$$") { return true }
        // 段落中单独出现的插图（非行内小图标）
        if t.hasPrefix("\\includegraphics") {
            return t.range(of: #"height\s*=\s*[\d.]+\s*(em|ex)"#, options: .regularExpression) == nil
        }
        guard t.hasPrefix("\\begin{"), let close = t.firstIndex(of: "}") else { return false }
        let env = String(t[t.index(t.startIndex, offsetBy: 7)..<close])
        return blockEnvs.contains(env) && t.hasSuffix("\\end{\(env)}")
    }

    static func splitAt(_ s: String, ids: [Int]) -> [String] {
        var parts: [String] = []
        var rest = Substring(s)
        for id in ids {
            guard let r = rest.range(of: Marker.placeholder(id)) else { return [] }
            parts.append(String(rest[..<r.lowerBound]))
            rest = rest[r.upperBound...]
        }
        parts.append(String(rest))
        return parts
    }

    static func isMeaningful(_ s: String) -> Bool {
        let stripped = s.replacingOccurrences(of: #"\[a-zA-Z]+\*?"#, with: "", options: .regularExpression)
        return stripped.rangeOfCharacter(from: .alphanumerics) != nil || s.contains("[[M")
    }

    enum Piece { case unit(Int), raw(String) }

    /// 按顶层单元标记拆分模板
    static func split(_ s: String) -> [Piece] {
        var pieces: [Piece] = []
        var raw = ""
        var it = s.startIndex
        while it < s.endIndex {
            let ch = s[it]
            if ch == Marker.unitOpen, let close = s[it...].firstIndex(of: Marker.unitClose),
               let id = Int(s[s.index(after: it)..<close]) {
                if !raw.isEmpty { pieces.append(.raw(raw)); raw = "" }
                pieces.append(.unit(id))
                it = s.index(after: close)
                continue
            }
            raw.append(ch)
            it = s.index(after: it)
        }
        if !raw.isEmpty { pieces.append(.raw(raw)) }
        return pieces
    }

    /// 导言区的宏定义，连同它 \input 的文件和随论文附带的 .sty。
    /// 方法名常常写在单独的 preamble.tex 里，漏掉的话对照视图里就没有名字了。
    /// 缩写宏包定义的缩写也在里面，键的写法见 LatexNames
    static func sourceMacros(_ preamble: String, sourceDir: URL) -> [String: String] {
        var out: [String: String] = [:], seen = Set<String>()
        let root = sourceDir.standardizedFileURL.path + "/"
        func read(_ name: String, _ ext: String) -> String? {
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            for f in n.lowercased().hasSuffix("." + ext) ? [n] : [n + "." + ext, n] {
                let u = sourceDir.appendingPathComponent(f).standardizedFileURL
                guard u.path.hasPrefix(root), seen.insert(u.path).inserted, let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 400_000,
                      let d = try? Data(contentsOf: u) else { continue }
                return stripComments(String(decoding: d, as: UTF8.self))
            }
            return nil
        }
        func walk(_ tex: String, _ depth: Int) {
            guard depth < 4 else { return }
            let head = tex.range(of: "\\begin{document}").map { String(tex[..<$0.lowerBound]) } ?? tex
            let re = try! NSRegularExpression(pattern: #"\\(input|include|usepackage|RequirePackage|documentclass|LoadClass)\s*(?:\[[^\]]*\])?\s*\{([^{}]+)\}"#)
            // 先读被引入的，自己写的定义以自己的为准
            for m in re.matches(in: head, range: NSRange(head.startIndex..., in: head)) {
                guard let c = Range(m.range(at: 1), in: head), let a = Range(m.range(at: 2), in: head) else { continue }
                let ext = head[c].hasPrefix("in") ? "tex" : head[c].lowercased().contains("class") ? "cls" : "sty"
                for name in ext == "tex" ? [String(head[a])] : head[a].components(separatedBy: ",") {
                    if let t = read(name, ext) { walk(t, depth + 1) }
                }
            }
            // 引入的文件里只要“一个名字代表几个字”的：改标准命令的、用到内部机制（带 @）的，网页上用不了，反而会让公式出错
            if head.contains("cro") { out.merge(LatexNames.acronyms(in: head)) { _, new in new } }
            out.merge(extractMacros(head).filter { depth == 0 || (!$0.value.contains("@") && !standard.contains(String($0.key.dropFirst()))) }) { _, new in new }
        }
        walk(preamble, 0)
        return out
    }

    private static let standard = LatexTitle.styles.union([
        "section", "subsection", "subsubsection", "paragraph", "subparagraph", "cite", "citep", "citet", "ref", "eqref", "cref", "Cref", "autoref", "label", "caption", "footnote", "item",
        "author", "date", "and", "thanks", "url", "href", "textcolor", "color", "abstract", "appendix", "refname", "bibname", "figurename", "tablename", "contentsname",
        "frac", "sqrt", "sum", "int", "prod", "left", "right", "big", "Big", "hat", "bar", "tilde", "vec", "dot", "overline", "tag", "not", "mod",
    ])

    private static func stripComments(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?<!\\)%[^\n]*"#, with: "", options: .regularExpression)
    }

    /// 以前导出的对照文件里漏了这些定义：打开时从源码补上（内容里真的用到、又没有定义的才补）
    static func addMissingMacros(_ payload: inout [String: Any], paperDir: URL) {
        guard let blocks = payload["blocks"] as? [[String: Any]] else { return }
        var macros = payload["macros"] as? [String: String] ?? [:]
        let dir = paperDir.appendingPathComponent("source"), fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        var found: [String: String] = [:]
        for n in names.sorted() where n.lowercased().hasSuffix(".tex") {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(n)), d.count < 2_000_000 else { continue }
            let tex = stripComments(String(decoding: d, as: UTF8.self))
            guard tex.contains("\\documentclass") else { continue }
            found.merge(sourceMacros(tex, sourceDir: dir)) { a, _ in a }
        }
        found = found.filter { macros[$0.key] == nil }
        guard !found.isEmpty else { return }
        var used = Set<String>()
        let re = try! NSRegularExpression(pattern: #"\\[A-Za-z]+"#)
        func scan(_ s: String) { for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert((s as NSString).substring(with: m.range)) } }
        for b in blocks { for k in ["en", "zh"] { if let s = b[k] as? String { scan(s) } } }
        // 定义里又用到别的定义
        var todo = used.filter { found[$0] != nil }, done = Set<String>()
        for k in found.keys where k.hasPrefix("\\ac{") && !used.isDisjoint(with: LatexNames.acronymCommands.map { "\\" + $0 }) { todo.insert(k) }
        while let n = todo.popFirst() {
            guard done.insert(n).inserted, let v = found[n] else { continue }
            macros[n] = v
            for m in re.matches(in: v, range: NSRange(v.startIndex..., in: v)) { todo.insert((v as NSString).substring(with: m.range)) }
        }
        if !done.isEmpty { payload["macros"] = macros }
    }

    /// 从导言区提取简单宏定义，供 KaTeX 使用
    public static func extractMacros(_ preamble: String) -> [String: String] {
        var macros: [String: String] = [:]
        let sc = LatexScanner(preamble)
        let b = sc.b
        var i = 0
        while i < sc.n {
            guard b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { i += 1; continue }
            var k = j
            if k < sc.n, b[k] == LatexScanner.star { k += 1 }
            switch name {
            case "newcommand", "renewcommand", "providecommand", "DeclareRobustCommand":
                k = sc.skipSpaces(k)
                var macroName: String?
                if k < sc.n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    macroName = sc.string((k + 1)..<e).trimmingCharacters(in: .whitespaces); k = e + 1
                } else if let (n2, e) = sc.commandName(at: k) {
                    macroName = "\\" + n2; k = e
                }
                k = sc.skipSpaces(k)
                var hasDefaultArg = false
                if k < sc.n, b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { k = sc.skipSpaces(e + 1) }
                if k < sc.n, b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { hasDefaultArg = true; k = sc.skipSpaces(e + 1) }
                if let mn = macroName, mn.hasPrefix("\\"), !hasDefaultArg, k < sc.n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    macros[mn] = sc.string((k + 1)..<e)
                    i = e + 1
                    continue
                }
            case "def":
                if let (n2, e) = sc.commandName(at: sc.skipSpaces(k)) {
                    let m = sc.skipSpaces(e, allowNewline: false)
                    if m < sc.n, b[m] == LatexScanner.lbrace, let e2 = sc.matchingBrace(m) {
                        macros["\\" + n2] = sc.string((m + 1)..<e2)
                        i = e2 + 1
                        continue
                    }
                }
            case "DeclareMathOperator":
                let star = j < sc.n && b[j] == LatexScanner.star
                k = sc.skipSpaces(k)
                var macroName: String?
                if k < sc.n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    macroName = sc.string((k + 1)..<e).trimmingCharacters(in: .whitespaces); k = e + 1
                } else if let (n2, e) = sc.commandName(at: k) { macroName = "\\" + n2; k = e }
                k = sc.skipSpaces(k)
                if let mn = macroName, k < sc.n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    macros[mn] = "\\operatorname\(star ? "*" : ""){\(sc.string((k + 1)..<e))}"
                    i = e + 1
                    continue
                }
            default: break
            }
            i = j
        }
        // 去掉明显不适用于数学模式的宏（包含 \text 颜色等仍可工作；包含 \newcommand 嵌套的跳过）
        return macros.filter { !$0.value.contains("\\newcommand") && !$0.value.contains("\\def") && $0.value.count < 400 }
    }

    /// 解析 \includegraphics 引用的图片文件
    static func resolveImages(_ tex: String, sourceDir: URL) -> [String: String] {
        var result: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"\\includegraphics\*?(?:\[[^\]]*\])?\{([^}]+)\}"#)
        let ns = tex as NSString
        var graphicsPaths: [String] = [""]
        let gp = try! NSRegularExpression(pattern: #"\\graphicspath\{((?:\{[^}]*\})+)\}"#)
        if let m = gp.firstMatch(in: tex, range: NSRange(location: 0, length: ns.length)) {
            let inner = ns.substring(with: m.range(at: 1))
            graphicsPaths += inner.components(separatedBy: "}").map { $0.replacingOccurrences(of: "{", with: "") }.filter { !$0.isEmpty }
        }
        let fm = FileManager.default
        for m in re.matches(in: tex, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if result[name] != nil { continue }
            search: for gpath in graphicsPaths {
                for ext in ["", ".png", ".jpg", ".jpeg", ".pdf", ".PNG", ".JPG", ".eps"] {
                    let u = sourceDir.appendingPathComponent(gpath).appendingPathComponent(name + ext)
                    if fm.fileExists(atPath: u.path), !fm.isDirectory(u) {
                        result[name] = u.absoluteString
                        break search
                    }
                }
            }
        }
        return result
    }
}

public extension SegmentedDocument {
    /// 还原占位符/单元（可选择是否使用译文）
    func restoreText(_ masked: String, translated: Bool) -> String {
        var tmp = self
        tmp.template = masked
        return tmp.render(translated: translated).text
    }
}

// MARK: 插图地址换算

public extension BilingualExporter {
    /// 双语对照文件里的插图地址，是生成它的那台 Mac 上的绝对路径。文献库搬过位置、或者这份文件是从另一台 Mac
    /// 同步来的，地址就对不上了：打开时按这篇论文在本机的文件夹换算。不在论文文件夹里面的地址去掉。
    /// 只改内存里的这一份，不改文件（文件要和别的 Mac 上的保持一样）。
    static func localize(_ payload: inout [String: Any], paperDir: URL) {
        if let images = payload["images"] as? [String: Any] {
            var out: [String: String] = [:]
            for (name, value) in images {
                if let s = value as? String, let u = rebase(s, paperDir: paperDir) { out[name] = u }
            }
            payload["images"] = out
        }
        if let base = payload["baseURL"] as? String {
            payload["baseURL"] = rebase(base, paperDir: paperDir) ?? paperDir.absoluteString
        }
        addMissingMacros(&payload, paperDir: paperDir)
    }

    /// 内容不用换算时原样返回
    static func localized(_ data: Data, paperDir: URL) -> Data {
        guard var payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        let before = (payload["images"] as? [String: String]) ?? [:], base = payload["baseURL"] as? String, macros = (payload["macros"] as? [String: String]) ?? [:]
        localize(&payload, paperDir: paperDir)
        if (payload["images"] as? [String: String]) == before, payload["baseURL"] as? String == base, (payload["macros"] as? [String: String]) ?? [:] == macros { return data }
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? data
    }

    /// “…/papers/<论文>/source/fig.png” → 本机这篇论文文件夹里的同一个文件
    static func rebase(_ string: String, paperDir: URL) -> String? {
        guard let old = URL(string: string), old.isFileURL else { return nil }
        let id = paperDir.lastPathComponent
        let parts = old.standardizedFileURL.pathComponents
        var cut = parts.indices.dropFirst().first { parts[$0] == id && parts[$0 - 1] == "papers" }
        if cut == nil { cut = parts.firstIndex(of: id) }
        guard let cut, cut + 1 < parts.count else { return nil }
        var url = paperDir
        for part in parts[(cut + 1)...] {
            if part == ".." || part == "/" || part.isEmpty { return nil }
            url.appendPathComponent(part)
        }
        let out = url.absoluteString
        // 原来是目录地址（以 / 结尾）的，换算后也保持
        return string.hasSuffix("/") && !out.hasSuffix("/") ? out + "/" : out
    }
}
