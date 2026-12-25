import Foundation

/// 基于字节的 LaTeX 扫描工具。LaTeX 语法字符全部是 ASCII，因此可以安全地按 UTF-8 字节处理。
struct LatexScanner {
    let b: [UInt8]
    var n: Int { b.count }

    init(_ s: String) { b = Array(s.utf8) }
    init(bytes: [UInt8]) { b = bytes }

    static let backslash: UInt8 = 0x5C
    static let lbrace: UInt8 = 0x7B
    static let rbrace: UInt8 = 0x7D
    static let lbrack: UInt8 = 0x5B
    static let rbrack: UInt8 = 0x5D
    static let percent: UInt8 = 0x25
    static let dollar: UInt8 = 0x24
    static let newline: UInt8 = 0x0A
    static let space: UInt8 = 0x20
    static let tab: UInt8 = 0x09
    static let cr: UInt8 = 0x0D
    static let star: UInt8 = 0x2A
    static let amp: UInt8 = 0x26
    static let lparen: UInt8 = 0x28
    static let rparen: UInt8 = 0x29

    @inline(__always) static func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    @inline(__always) static func isSpace(_ c: UInt8) -> Bool { c == space || c == tab || c == cr }

    func string(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }

    /// 在 i 处（b[i] == '\\'）读取命令名，返回 (名称, 名称之后的位置)
    func commandName(at i: Int) -> (String, Int)? {
        guard i < n, b[i] == Self.backslash, i + 1 < n else { return nil }
        var j = i + 1
        if Self.isLetter(b[j]) {
            while j < n, Self.isLetter(b[j]) { j += 1 }
            return (string((i + 1)..<j), j)
        }
        return (string((i + 1)..<(i + 2)), i + 2)
    }

    /// 跳过空格和制表符（可选：跳过单个换行，但不跳过空行）
    func skipSpaces(_ i: Int, allowNewline: Bool = true) -> Int {
        var j = i
        var sawNewline = false
        while j < n {
            let c = b[j]
            if Self.isSpace(c) { j += 1; continue }
            if c == Self.newline && allowNewline && !sawNewline { sawNewline = true; j += 1; continue }
            break
        }
        return j
    }

    /// b[open] == '{'，返回匹配的 '}' 下标
    func matchingBrace(_ open: Int) -> Int? {
        guard open < n, b[open] == Self.lbrace else { return nil }
        var depth = 0
        var j = open
        while j < n {
            let c = b[j]
            if c == Self.backslash { j += 2; continue }
            if c == Self.lbrace { depth += 1 }
            else if c == Self.rbrace {
                depth -= 1
                if depth == 0 { return j }
            }
            j += 1
        }
        return nil
    }

    /// b[open] == '['，返回匹配的 ']'（跳过内部花括号组）
    func matchingBracket(_ open: Int) -> Int? {
        guard open < n, b[open] == Self.lbrack else { return nil }
        var j = open + 1
        var depth = 1
        while j < n {
            let c = b[j]
            if c == Self.backslash { j += 2; continue }
            if c == Self.lbrace { guard let e = matchingBrace(j) else { return nil }; j = e + 1; continue }
            if c == Self.lbrack { depth += 1 }
            if c == Self.rbrack { depth -= 1; if depth == 0 { return j } }
            // 方括号可选参数不应跨越空行
            if c == Self.newline, isBlankLineAhead(j) { return nil }
            j += 1
        }
        return nil
    }

    /// 从换行符 j 开始，后面是否紧跟空行（即段落分隔）
    func isBlankLineAhead(_ j: Int) -> Bool {
        guard j < n, b[j] == Self.newline else { return false }
        var k = j + 1
        while k < n, Self.isSpace(b[k]) { k += 1 }
        return k < n && b[k] == Self.newline
    }

    /// 读取 \begin{name} 中的环境名，i 指向 'begin'/'end' 命令之后的位置
    func envName(after i: Int) -> (String, Int)? {
        let j = skipSpaces(i, allowNewline: false)
        guard j < n, b[j] == Self.lbrace, let e = matchingBrace(j) else { return nil }
        let name = string((j + 1)..<e).trimmingCharacters(in: .whitespaces)
        return (name, e + 1)
    }

    /// 从 from 开始查找与 \begin{name} 匹配的 \end{name}，返回 \end{name} 结束之后的位置
    func findEnvEnd(_ name: String, from: Int, verbatim: Bool = false) -> Int? {
        let beginTag = Array("\\begin{\(name)}".utf8)
        let endTag = Array("\\end{\(name)}".utf8)
        var depth = 1
        var j = from
        while j < n {
            if b[j] == Self.backslash {
                if matches(endTag, at: j) {
                    depth -= 1
                    if depth == 0 { return j + endTag.count }
                    j += endTag.count
                    continue
                }
                if !verbatim, matches(beginTag, at: j) {
                    depth += 1
                    j += beginTag.count
                    continue
                }
                j += verbatim ? 1 : 2
                continue
            }
            j += 1
        }
        return nil
    }

    @inline(__always) func matches(_ seq: [UInt8], at i: Int) -> Bool {
        guard i + seq.count <= n else { return false }
        for k in 0..<seq.count where b[i + k] != seq[k] { return false }
        return true
    }

    /// 查找 \] 的位置（处理转义）
    func findDisplayMathEnd(from: Int) -> Int? {
        var j = from
        while j + 1 < n {
            if b[j] == Self.backslash {
                if b[j + 1] == Self.rbrack { return j }
                j += 2
                continue
            }
            j += 1
        }
        return nil
    }

    /// 查找 \) 的位置
    func findInlineParenEnd(from: Int) -> Int? {
        var j = from
        while j + 1 < n {
            if b[j] == Self.backslash {
                if b[j + 1] == Self.rparen { return j }
                j += 2
                continue
            }
            if b[j] == Self.newline, isBlankLineAhead(j) { return nil }
            j += 1
        }
        return nil
    }

    /// 查找行内公式结束的 '$'（不能跨越空行）
    func findInlineDollarEnd(from: Int) -> Int? {
        var j = from
        while j < n {
            let c = b[j]
            if c == Self.backslash { j += 2; continue }
            if c == Self.dollar { return j }
            if c == Self.newline, isBlankLineAhead(j) { return nil }
            if c == Self.lbrace, let e = matchingBrace(j) { j = e + 1; continue }
            j += 1
        }
        return nil
    }

    /// 查找 $$ 结束位置
    func findDoubleDollarEnd(from: Int) -> Int? {
        var j = from
        while j + 1 < n {
            if b[j] == Self.backslash { j += 2; continue }
            if b[j] == Self.dollar && b[j + 1] == Self.dollar { return j }
            j += 1
        }
        return nil
    }

    func indexOf(_ seq: [UInt8], from: Int) -> Int? {
        guard !seq.isEmpty else { return nil }
        var j = from
        while j + seq.count <= n {
            if b[j] == seq[0], matches(seq, at: j) { return j }
            j += 1
        }
        return nil
    }

    /// 查找第一个不在注释中的 \begin{document}
    func findBeginDocument() -> Int? {
        let tag = Array("\\begin{document}".utf8)
        var j = 0
        while j < n {
            let c = b[j]
            if c == Self.percent {
                while j < n, b[j] != Self.newline { j += 1 }
                continue
            }
            if c == Self.backslash {
                if matches(tag, at: j) { return j }
                j += 2
                continue
            }
            j += 1
        }
        return nil
    }

    func findEndDocument(from: Int) -> Int? {
        let tag = Array("\\end{document}".utf8)
        var j = from
        var last: Int? = nil
        while j < n {
            if b[j] == Self.percent { while j < n, b[j] != Self.newline { j += 1 }; continue }
            if b[j] == Self.backslash {
                if matches(tag, at: j) { last = j; break }
                j += 2
                continue
            }
            j += 1
        }
        return last
    }
}

// MARK: - 去除注释

enum LatexComments {
    static let verbatimEnvs: Set<String> = ["verbatim", "verbatim*", "Verbatim", "BVerbatim", "lstlisting", "minted", "alltt", "spverbatim", "filecontents", "filecontents*", "comment"]
    static let urlCommands: Set<String> = ["url", "href", "nolinkurl", "path"]

    /// 论文自己定义的代码环境（\lstnewenvironment、\newtcblisting 之类）。它们里面和 verbatim 一样是原文照登，
    /// 不能当成正文翻译：% 会被当成注释，\# 会原样印出来，一整段中文也不会换行
    static func definedVerbatim(in text: String) -> Set<String> {
        guard text.contains("lstnewenvironment") || text.contains("tcblisting") || text.contains("TCBListing") || text.contains("VerbatimEnvironment")
                || text.contains("newminted") || text.contains("newverbatim") else { return [] }
        let sc = LatexScanner(strip(text))
        let plain: Set<String> = ["lstnewenvironment", "newtcblisting", "renewtcblisting", "DeclareTCBListing", "NewTCBListing", "RenewTCBListing", "ProvideTCBListing",
                                  "DefineVerbatimEnvironment", "CustomVerbatimEnvironment", "newverbatim"]
        var out = Set<String>()
        var i = 0
        while i < sc.n {
            guard sc.b[i] == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) else { i += 1; continue }
            i = j
            guard plain.contains(name) || name == "newminted" else { continue }
            var k = sc.skipSpaces(j), option = ""
            if k < sc.n, sc.b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { option = sc.string((k + 1)..<e); k = sc.skipSpaces(e + 1) }
            guard k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) else { continue }
            let arg = sc.string((k + 1)..<e).trimmingCharacters(in: .whitespacesAndNewlines)
            let env = name == "newminted" ? (option.isEmpty ? arg + "code" : option) : arg
            if env.range(of: #"^[A-Za-z][A-Za-z0-9_-]*\*?$"#, options: .regularExpression) != nil { out.insert(env) }
        }
        return out
    }

    /// 源码目录里各个文件定义的代码环境
    static func definedVerbatim(under root: URL) -> Set<String> {
        var out = Set<String>()
        for f in FileManager.default.allFiles(under: root) where ["tex", "sty", "cls"].contains(f.pathExtension.lowercased()) {
            if let s = TextFile.read(f) { out.formUnion(definedVerbatim(in: s)) }
        }
        return out
    }

    /// 按 TeX 语义去掉注释：'%' 到行尾连同换行一起去掉，并跳过下一行的行首空白；
    /// 若下一行是空行则保留一个换行，以保证段落分隔不变。verbatim 类环境、\verb、\url 内部不处理。
    static func strip(_ s: String, verbatim: Set<String> = verbatimEnvs) -> String {
        let sc = LatexScanner(s)
        let b = sc.b
        let n = b.count
        var out = [UInt8]()
        out.reserveCapacity(n)
        var i = 0
        while i < n {
            let c = b[i]
            if c == LatexScanner.backslash {
                if let (name, j) = sc.commandName(at: i) {
                    if name == "begin", let (env, k) = sc.envName(after: j), verbatim.contains(env) {
                        let end = sc.findEnvEnd(env, from: k, verbatim: true) ?? n
                        out.append(contentsOf: b[i..<end])
                        i = end
                        continue
                    }
                    if name == "verb" || name == "lstinline" {
                        var k = j
                        if k < n, b[k] == LatexScanner.star { k += 1 }
                        if k < n {
                            let delim = b[k] == LatexScanner.lbrace ? LatexScanner.rbrace : b[k]
                            var m = k + 1
                            while m < n, b[m] != delim, b[m] != LatexScanner.newline { m += 1 }
                            let end = min(m + 1, n)
                            out.append(contentsOf: b[i..<end])
                            i = end
                            continue
                        }
                    }
                    if urlCommands.contains(name) {
                        let k = sc.skipSpaces(j, allowNewline: false)
                        if k < n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                            out.append(contentsOf: b[i...e])
                            i = e + 1
                            continue
                        }
                    }
                    out.append(contentsOf: b[i..<j])
                    i = j
                    continue
                }
                out.append(c)
                i += 1
                continue
            }
            if c == LatexScanner.percent {
                var j = i
                while j < n, b[j] != LatexScanner.newline { j += 1 }
                // j 指向换行或结尾
                var k = j + 1
                while k < n, LatexScanner.isSpace(b[k]) { k += 1 }
                if k < n, b[k] == LatexScanner.newline {
                    out.append(LatexScanner.newline)
                }
                // 如果注释独占一行且位于行首，之前已有换行，直接跳过
                i = min(k, n)
                continue
            }
            out.append(c)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
