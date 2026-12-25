import Foundation

public enum LatexProjectError: LocalizedError {
    case noMainFile
    case unreadable(String)
    public var errorDescription: String? {
        switch self {
        case .noMainFile: return "源码中找不到主 .tex 文件（包含 \\documentclass 和 \\begin{document}）"
        case .unreadable(let f): return "无法读取文件：\(f)"
        }
    }
}

/// LaTeX 工程：定位主文件，并把正文中 \input / \include 的文件展开成单个文件
public struct LatexProject: Sendable {
    public let root: URL
    public let mainFile: URL
    public var mainName: String { mainFile.lastPathComponent }
    /// 编译器提示（来自 arXiv 的 00README.json）
    public var compilerHint: String?
    /// 源码中是否自带 .bbl
    public var hasBbl: Bool
    /// 论文自己定义的代码环境
    var ownVerbatim: Set<String> = []
    var verbatim: Set<String> { LatexComments.verbatimEnvs.union(ownVerbatim) }
    /// 按这个工程的情况整理源码
    var segmenter: LatexSegmenter { LatexSegmenter(ownVerbatim: ownVerbatim) }

    /// 展开源码并分段
    public func segmented() throws -> SegmentedDocument { segmenter.segment(try flatten(), mainName: mainName) }

    public static func detect(root: URL) throws -> LatexProject {
        let fm = FileManager.default
        var hint: String? = nil
        var main: URL? = nil

        // 1. arXiv 的 00README.json
        let readme = root.appendingPathComponent("00README.json")
        if let data = try? Data(contentsOf: readme),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let sources = obj["sources"] as? [[String: Any]] {
                for s in sources where (s["usage"] as? String) == "toplevel" {
                    if let f = s["filename"] as? String {
                        let u = root.appendingPathComponent(f)
                        if fm.fileExists(atPath: u.path), u.pathExtension.lowercased() == "tex" { main = u; break }
                    }
                }
            }
            if let p = obj["process"] as? [String: Any], let c = p["compiler"] as? String { hint = c }
        }

        // 2. 扫描所有 .tex
        if main == nil {
            let texFiles = fm.allFiles(under: root).filter { $0.pathExtension.lowercased() == "tex" }
            var candidates: [(URL, Int)] = []
            for f in texFiles {
                guard let s = TextFile.read(f) else { continue }
                let stripped = LatexComments.strip(s)
                if stripped.contains("\\documentclass") && stripped.contains("\\begin{document}") {
                    candidates.append((f, s.utf8.count))
                }
            }
            let preferred = ["main.tex", "ms.tex", "paper.tex", "arxiv.tex", "article.tex", "manuscript.tex", "root.tex"]
            if let p = candidates.first(where: { preferred.contains($0.0.lastPathComponent.lowercased()) }) {
                main = p.0
            } else {
                // 优先根目录、其次体积最大
                let sorted = candidates.sorted { a, b in
                    let da = a.0.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL
                    let db = b.0.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL
                    if da != db { return da }
                    return a.1 > b.1
                }
                main = sorted.first?.0
            }
        }
        guard let mainFile = main else { throw LatexProjectError.noMainFile }
        let base = mainFile.deletingPathExtension().lastPathComponent
        let hasBbl = fm.fileExists(atPath: mainFile.deletingLastPathComponent().appendingPathComponent(base + ".bbl").path)
        return LatexProject(root: root, mainFile: mainFile, compilerHint: hint, hasBbl: hasBbl, ownVerbatim: LatexComments.definedVerbatim(under: root))
    }

    /// 展开后的完整主文件（注释已去除，正文中的 \input/\include 已内联）
    public func flatten() throws -> String {
        guard let raw = TextFile.read(mainFile) else { throw LatexProjectError.unreadable(mainName) }
        let text = LatexComments.strip(raw, verbatim: verbatim)
        let sc = LatexScanner(text)
        guard let bd = sc.findBeginDocument() else { return text }
        let preamble = sc.string(0..<bd)
        let body = sc.string(bd..<sc.n)
        var visited: Set<String> = [mainFile.standardizedFileURL.path]
        let head = expandAbstract(preamble, visited: &visited)
        let expanded = expandIncludes(body, baseDir: mainFile.deletingLastPathComponent(), depth: 0, visited: &visited)
        return head + expanded
    }

    /// 导言区里引入的文件一般是宏定义，不动；但不少模板把标题和摘要也放在导言区
    /// （\input{sections/abstract}、\abstract{\input{0_abstract}}），不展开就翻译不到
    func expandAbstract(_ preamble: String, visited: inout Set<String>) -> String {
        let include = try! NSRegularExpression(pattern: #"\\(?:input|include)\s*\{([^{}]+)\}"#)
        let opening = #"\\[A-Za-z]*[Aa]bstract[A-Za-z]*\s*(?:\[[^\]]*\]\s*)?\{\s*$"#
        var out = "", last = preamble.startIndex
        for m in include.matches(in: preamble, range: NSRange(preamble.startIndex..., in: preamble)) {
            guard let whole = Range(m.range, in: preamble), let name = Range(m.range(at: 1), in: preamble),
                  let url = resolve(String(preamble[name]), baseDir: mainFile.deletingLastPathComponent()), let text = TextFile.read(url) else { continue }
            let plain = LatexComments.strip(text)
            guard preamble[..<whole.lowerBound].range(of: opening, options: .regularExpression) != nil || LatexSegmenter.holdsAbstract(plain)
                    || LatexSegmenter.titleCommand(in: plain) != nil else { continue }
            out += preamble[last..<whole.lowerBound]
            out += expandIncludes(String(preamble[whole]), baseDir: mainFile.deletingLastPathComponent(), depth: 0, visited: &visited)
            last = whole.upperBound
        }
        return out + preamble[last...]
    }

    static let includeCommands: Set<String> = ["input", "include", "subfile", "subfileinclude"]

    func resolve(_ name: String, baseDir: URL) -> URL? {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.hasPrefix("\"") && n.hasSuffix("\"") && n.count >= 2 { n = String(n.dropFirst().dropLast()) }
        guard !n.isEmpty, !n.contains("\\") else { return nil }
        let fm = FileManager.default
        for dir in [root, baseDir] {
            for candidate in [n, n + ".tex"] {
                let u = dir.appendingPathComponent(candidate)
                if fm.fileExists(atPath: u.path), !fm.isDirectory(u) {
                    // 防止路径逃逸出源码目录
                    if u.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path) { return u }
                }
            }
        }
        return nil
    }

    func expandIncludes(_ text: String, baseDir: URL, depth: Int, visited: inout Set<String>) -> String {
        guard depth < 12 else { return text }
        let sc = LatexScanner(text)
        let b = sc.b
        let n = b.count
        var out = [UInt8]()
        out.reserveCapacity(n)
        var i = 0
        // 还没合上的可选参数，例如 \twocolumn[ … ]：记下它开始时的花括号层数
        var braces = 0
        var openOptional: [Int] = []
        var afterCommand = false
        while i < n {
            let c = b[i]
            if c == LatexScanner.backslash, let (name, j) = sc.commandName(at: i) {
                if name == "begin", let (env, k) = sc.envName(after: j), verbatim.contains(env) {
                    let end = sc.findEnvEnd(env, from: k, verbatim: true) ?? n
                    out.append(contentsOf: b[i..<end]); i = end; continue
                }
                if Self.includeCommands.contains(name) {
                    var k = sc.skipSpaces(j, allowNewline: false)
                    var argName: String? = nil
                    var end = k
                    if k < n, b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                        argName = sc.string((k + 1)..<e)
                        end = e + 1
                    } else if name == "input" {
                        // \input file 形式
                        var m = k
                        while m < n, !LatexScanner.isSpace(b[m]), b[m] != LatexScanner.newline, b[m] != LatexScanner.lbrace, b[m] != LatexScanner.backslash { m += 1 }
                        if m > k { argName = sc.string(k..<m); end = m }
                    }
                    if let argName, let url = resolve(argName, baseDir: baseDir), !visited.contains(url.standardizedFileURL.path),
                       var sub = TextFile.read(url) {
                        visited.insert(url.standardizedFileURL.path)
                        sub = LatexComments.strip(sub, verbatim: verbatim)
                        // 子文件（subfiles 包）只取正文
                        let ssc = LatexScanner(sub)
                        if let bd = ssc.findBeginDocument() {
                            let start = bd + "\\begin{document}".utf8.count
                            let stop = ssc.findEndDocument(from: start) ?? ssc.n
                            sub = ssc.string(start..<stop)
                        }
                        if let r = sub.range(of: "\\endinput") { sub = String(sub[..<r.lowerBound]) }
                        let expanded = expandIncludes(sub, baseDir: url.deletingLastPathComponent(), depth: depth + 1, visited: &visited)
                        if name == "include" || name == "subfileinclude" {
                            out.append(contentsOf: Array("\\clearpage\n".utf8))
                            out.append(contentsOf: Array(expanded.utf8))
                            out.append(contentsOf: Array("\n\\clearpage ".utf8))
                        } else if !openOptional.isEmpty, Self.hasBareClosingBracket(expanded) {
                            // 在 \twocolumn[ … ] 这样的可选参数里：\input 的文件原本是参数取完之后才读的，
                            // 里面的 ]（例如 \includegraphics[width=…]）不会提前结束参数。
                            // 内联之后会，所以用花括号包起来
                            out.append(LatexScanner.lbrace)
                            out.append(contentsOf: Array(expanded.utf8))
                            out.append(LatexScanner.rbrace)
                        } else {
                            out.append(contentsOf: Array(expanded.utf8))
                            // 文件末尾的换行与 TeX 的行为保持一致
                            if !expanded.hasSuffix("\n") { out.append(LatexScanner.space) }
                        }
                        i = end
                        k = end
                        afterCommand = false
                        continue
                    }
                }
                out.append(contentsOf: b[i..<j])
                i = j
                afterCommand = name.utf8.first.map(LatexScanner.isLetter) ?? false
                continue
            }
            switch c {
            case LatexScanner.lbrace:
                braces += 1
                afterCommand = false
            case LatexScanner.rbrace:
                braces -= 1
                while let top = openOptional.last, top > braces { openOptional.removeLast() }
                afterCommand = false
            case LatexScanner.lbrack:
                // 只认紧跟在命令后面的 [，正文里的 [1]、区间 [0, 1) 不算
                if afterCommand { openOptional.append(braces) }
                afterCommand = false
            case LatexScanner.rbrack:
                if openOptional.last == braces { openOptional.removeLast() }
                afterCommand = false
            case LatexScanner.space, LatexScanner.newline, 0x09, 0x2A:
                break
            default:
                afterCommand = false
            }
            out.append(c)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// 文本里有没有不在花括号里的 ]（\] 不算）
    static func hasBareClosingBracket(_ text: String) -> Bool {
        var depth = 0
        var escaped = false
        for c in text.utf8 {
            if escaped { escaped = false; continue }
            switch c {
            case LatexScanner.backslash: escaped = true
            case LatexScanner.lbrace: depth += 1
            case LatexScanner.rbrace: depth -= 1
            case LatexScanner.rbrack where depth <= 0: return true
            default: break
            }
        }
        return false
    }
}
