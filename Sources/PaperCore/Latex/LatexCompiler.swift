import Foundation
import CoreText

public enum TeXEngine: String, Codable, CaseIterable, Sendable, Identifiable {
    case xelatex, pdflatex, tectonic
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .xelatex: return "XeLaTeX + ctex（推荐）"
        case .pdflatex: return "pdfLaTeX + CJKutf8（兼容）"
        case .tectonic: return "Tectonic（免安装 TeX）"
        }
    }
}

/// 中文字体配置
public struct CJKFontSet: Codable, Hashable, Sendable {
    public var main: String
    public var mainBold: String?
    public var italic: String?
    public var sans: String
    public var sansBold: String?
    public var mono: String

    public static let candidatesMain = ["Songti SC", "STSong", "Source Han Serif SC", "Noto Serif CJK SC", "Source Han Serif CN", "SimSun", "FandolSong"]
    public static let candidatesSans = ["PingFang SC", "Heiti SC", "STHeiti", "Source Han Sans SC", "Noto Sans CJK SC", "Microsoft YaHei", "FandolHei"]
    public static let candidatesItalic = ["Kaiti SC", "STKaiti", "LXGW WenKai", "KaiTi", "FandolKai"]

    public static func availableFamilies() -> Set<String> {
        Set((CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? [])
    }

    /// 所有已安装的中文字体（用于设置界面选择）
    /// TeX Live 自带的 Fandol 字体（任何装了 ctex 的 TeX 都有，作为最后的兜底）
    public static let fandol = CJKFontSet(main: "Fandol", mainBold: nil, italic: nil, sans: "Fandol", sansBold: nil, mono: "Fandol")
    public var isFandol: Bool { main == "Fandol" }

    public var summary: String {
        isFandol ? "Fandol（TeX 自带）" : "正文 \(main)、标题 \(sans)、强调 \(italic ?? main)、等宽 \(mono)"
    }

    public static func installedCJKFamilies() -> [String] {
        let all = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        let keywords = ["Song", "Kai", "Hei", "PingFang", "Fang", "Ming", "Yuan", "Han", "CJK", "WenKai", "SC", "GB", "宋", "黑", "楷", "仿"]
        return all.filter { name in keywords.contains { name.contains($0) } }.sorted()
    }

    public static func detectDefault() -> CJKFontSet {
        let fams = availableFamilies()
        let main = candidatesMain.first { fams.contains($0) } ?? "Songti SC"
        let sans = candidatesSans.first { fams.contains($0) } ?? main
        let italic = candidatesItalic.first { fams.contains($0) }
        return CJKFontSet(
            main: main,
            mainBold: main == "Songti SC" ? "Songti SC Bold" : nil,
            italic: italic,
            sans: sans,
            sansBold: sans == "PingFang SC" ? "PingFang SC Semibold" : nil,
            mono: fams.contains("STHeiti") ? "STHeiti" : sans
        )
    }
}

/// 版式选项
public struct TypesetOptions: Codable, Hashable, Sendable {
    public var fonts: CJKFontSet
    public var lineSpread: Double = 1.0   // 行距倍数（中文可适当加大）
    public var keepEnglishTitle: Bool = true  // 标题下方保留英文原题
    public init(fonts: CJKFontSet, lineSpread: Double = 1.0) {
        self.fonts = fonts
        self.lineSpread = lineSpread
    }
}

// MARK: - 注入中文支持

public enum LatexInjector {
    static let pdfPrimitiveLine = try! NSRegularExpression(
        pattern: #"^[ \t]*\\(pdfoutput|pdfminorversion|pdfoptionpdfminorversion|pdfsuppresswarningpagegroup|pdfcompresslevel|pdfobjcompresslevel|pdfimageresolution|pdfpkresolution|pdfgentounicode|pdfinclusioncopyfonts)\s*=?\s*\d*[ \t]*(\\relax)?[ \t]*(%.*)?$"#,
        options: [.anchorsMatchLines])
    static let pdftexOption = try! NSRegularExpression(pattern: #"(\\(?:usepackage|documentclass|RequirePackage|PassOptionsToPackage)\s*\[[^\]]*?)\bpdftex\b,?"#)

    /// 注入内容的版本（改动注入方式时加一，让“原文编译检查”的缓存失效）
    public static let version = 5

    private static let pxNumber = #"[-+]?\s*(?:\d+\.?\d*|\.\d+)"#
    /// 这些位置后面跟的是长度，不是正文
    private static let pxRules: [NSRegularExpression] = {
        let lengths = "kern|hskip|vskip|raise|lower|moveleft|moveright|parskip|parindent|baselineskip|lineskip|leftskip|rightskip"
            + "|tabcolsep|arraycolsep|arrayrulewidth|fboxsep|fboxrule|columnsep|itemsep|parsep|topsep|partopsep|labelsep"
            + "|abovecaptionskip|belowcaptionskip|abovedisplayskip|belowdisplayskip|textfloatsep|floatsep|intextsep|dbltextfloatsep|dblfloatsep"
        let opt = #"(?:\[[^\]{}]*\]\s*)"#
        let before: [(String, String)] = [
            (#"\\(?:vspace|hspace|addvspace|enlargethispage)\*?\s*\{\s*"#, #"(?=\s*\})"#),
            (#"\\\\\*?\s*\[\s*"#, #"(?=\s*\])"#),
            (#"\\(?:setlength|addtolength)\s*(?:\{\s*\\[A-Za-z@]+\s*\}|\\[A-Za-z@]+)\s*\{\s*"#, #"(?=\s*\})"#),
            (#"\\(?:"# + lengths + #")\s*=?\s*"#, #"(?![A-Za-z])"#),
            // 键值：[width=100px, height=50px]、line width=1px
            (#"[\[,{]\s*[A-Za-z][A-Za-z ]*=\s*"#, #"(?=\s*[,\]}])"#),
            (#"\\rule\s*\[\s*"#, #"(?=\s*\])"#),
            (#"\\rule\s*"# + opt + #"?\{\s*"#, #"(?=\s*\})"#),
            (#"\\rule\s*"# + opt + #"?\{[^{}]*\}\s*\{\s*"#, #"(?=\s*\})"#),
            (#"\\raisebox\s*\{\s*"#, #"(?=\s*\})"#),
            (#"\\parbox\s*"# + opt + #"*\{\s*"#, #"(?=\s*\})"#),
            (#"\\begin\s*\{minipage\}\s*"# + opt + #"*\{\s*"#, #"(?=\s*\})"#),
            (#"\\resizebox\*?\s*\{\s*"#, #"(?=\s*\})"#),
            (#"\\resizebox\*?\s*\{[^{}]*\}\s*\{\s*"#, #"(?=\s*\})"#),
            (#"\\(?:makebox|framebox|addlinespace)\s*\[\s*"#, #"(?=\s*\])"#),
        ]
        return before.map { try! NSRegularExpression(pattern: "(" + $0.0 + pxNumber + #")\s*px"# + $0.1) }
    }()

    /// XeTeX 没有 px 这个长度单位（pdfTeX 才有）：\vspace{-20px} 会报错，还把 “px” 两个字母排进正文。
    /// 在明确是长度的位置把它换成等价的 bp（pdfTeX 里默认 1px = 1bp），正文里的 “224px” 不动
    static func pxToBp(_ tex: String) -> String {
        guard tex.contains("px") else { return tex }
        var s = tex
        for rule in pxRules {
            s = rule.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "$1bp")
        }
        return s
    }

    /// 去掉只有 pdfTeX 认识的设置（XeTeX 下没有 \pdfoutput 等原语）
    static func withoutPdfTeX(_ tex: String) -> String {
        var s = pdfPrimitiveLine.stringByReplacingMatches(in: tex, range: NSRange(location: 0, length: (tex as NSString).length), withTemplate: "")
        s = s.replacingOccurrences(of: #"\pdfoutput=1"#, with: "")
        s = pdftexOption.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "$1")
        s = s.replacingOccurrences(of: "\\usepackage[pdftex]{graphicx}", with: "\\usepackage{graphicx}")
        // 模板声明“只能用 pdfLaTeX”时会直接停止编译
        s = s.replacingOccurrences(of: #"\\RequirePDFTeX(?![A-Za-z])"#, with: "", options: .regularExpression)
        return pxToBp(s)
    }

    private static let mapLine = try! NSRegularExpression(pattern: #"\\pdfmapline\s*\{\s*[-+=]?\s*([^\s<{}]+)[^{}]*?<\s*([^\s<>{}]+\.(?:ttf|otf))[^{}]*\}"#, options: .caseInsensitive)
    private static let anyMapLine = try! NSRegularExpression(pattern: #"\\pdfmap(?:line|file)\s*\{[^{}]*\}"#)
    private static let fontShape = try! NSRegularExpression(pattern: #"(\\DeclareFontShape\s*(?:\{[^{}]*\}\s*){4})\{([^{}]*)\}"#)

    /// \pdfmapline 里登记的字体：TeX 字体名 → 字体文件
    static func mappedFonts(_ tex: String) -> [String: String] {
        var out: [String: String] = [:]
        for m in mapLine.matches(in: tex, range: NSRange(tex.startIndex..., in: tex)) {
            if let k = Range(m.range(at: 1), in: tex), let v = Range(m.range(at: 2), in: tex) { out[String(tex[k])] = String(tex[v]) }
        }
        return out
    }

    /// 模板自带的 TTF 字体（NVIDIA、一些实验室的报告模板）按 pdfTeX 的办法登记：\pdfmapline 把 .tfm 对应到 .ttf。
    /// XeTeX 不认，会在写 PDF 时崩溃，于是整篇退回 pdfLaTeX，用没有粗体、缺字的旧宋体排中文。改成让 XeTeX 直接读字体文件
    static func nativeFonts(_ tex: String, _ fonts: [String: String]) -> String {
        var s = tex
        for (n, m) in anyMapLine.matches(in: tex, range: NSRange(tex.startIndex..., in: tex)).enumerated().reversed() {
            if let r = Range(m.range, in: s) { s.replaceSubrange(r, with: n == 0 && !fonts.isEmpty ? XeTeXFonts.nativeT1 : "") }
        }
        guard !fonts.isEmpty else { return s }
        let names = fonts.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let use = try! NSRegularExpression(pattern: #"(?<=^|[>\s\]*])(?:[^\s<>{}\[\]]*/)?("# + names + #")(?=\s*(?:<|$))"#)
        for m in fontShape.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range(at: 2), in: s) else { continue }
            var body = String(s[r])
            for u in use.matches(in: body, range: NSRange(body.startIndex..., in: body)).reversed() {
                guard let whole = Range(u.range, in: body), let n = Range(u.range(at: 1), in: body), let file = fonts[String(body[n])] else { continue }
                body.replaceSubrange(whole, with: "\"[\(file)]:mapping=tex-text\"")
            }
            s.replaceSubrange(r, with: body)
        }
        return s
    }

    /// 主文件以外的 .cls、.sty、.fd、.tex 也要改（只改编译用的那一份，不动源码），并在 main（主文件所在目录）放上常用字体的定义
    static func adaptFiles(in dir: URL, main: URL) {
        for (name, text) in XeTeXFonts.definitions {
            let u = main.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: u.path) { try? TextFile.write(text, to: u) }
        }
        guard let e = FileManager.default.enumerator(atPath: dir.path) else { return }
        var texts: [(url: URL, text: String)] = [], fonts: [String: String] = [:]
        for case let rel as String in e {
            guard ["tex", "ltx", "sty", "cls", "clo", "fd", "def"].contains((rel as NSString).pathExtension.lowercased()),
                  let size = e.fileAttributes?[.size] as? Int, size < 3_000_000 else { continue }
            let u = dir.appendingPathComponent(rel)
            guard let t = TextFile.read(u) else { continue }
            texts.append((u, t))
            fonts.merge(mappedFonts(t)) { a, _ in a }
        }
        for (u, t) in texts {
            let n = nativeFonts(withoutPdfTeX(t), fonts)
            if n != t { try? TextFile.write(n, to: u) }
        }
    }

    /// XeLaTeX 下没有 pdfTeX 的输出设置命令，但论文或宏包可能直接使用（例如 axessibility 的 accsupp 模式会设置
    /// \pdfcompresslevel、读入 glyphtounicode.tex），每处都报“未定义”，错误多到 100 个时 TeX 直接停止，只剩一页空白。
    /// 这些命令只影响 pdfTeX 怎样写 PDF，对 XeLaTeX 没有意义：补上空的定义（放在文件最前面，\documentclass 之前也可能用到）。
    /// 不补 \pdfoutput：有些宏包靠它是否存在判断是不是 pdfTeX。
    static let pdftexShims = """
    %% ===== PaperReader：XeLaTeX 下补上 pdfTeX 专有的输出设置命令 =====
    \\ifdefined\\XeTeXversion
    \\ifdefined\\pdfminorversion\\else\\newcount\\pdfminorversion\\fi
    \\ifdefined\\pdfoptionpdfminorversion\\else\\newcount\\pdfoptionpdfminorversion\\fi
    \\ifdefined\\pdfcompresslevel\\else\\newcount\\pdfcompresslevel\\fi
    \\ifdefined\\pdfobjcompresslevel\\else\\newcount\\pdfobjcompresslevel\\fi
    \\ifdefined\\pdfgentounicode\\else\\newcount\\pdfgentounicode\\fi
    \\ifdefined\\pdfsuppresswarningpagegroup\\else\\newcount\\pdfsuppresswarningpagegroup\\fi
    \\ifdefined\\pdfinclusioncopyfonts\\else\\newcount\\pdfinclusioncopyfonts\\fi
    \\ifdefined\\pdfimageresolution\\else\\newcount\\pdfimageresolution\\fi
    \\ifdefined\\pdfpkresolution\\else\\newcount\\pdfpkresolution\\fi
    \\ifdefined\\pdfglyphtounicode\\else\\def\\pdfglyphtounicode#1#2{}\\fi
    \\ifdefined\\pdfinterwordspaceon\\else\\def\\pdfinterwordspaceon{}\\fi
    \\ifdefined\\pdfinterwordspaceoff\\else\\def\\pdfinterwordspaceoff{}\\fi
    \\fi
    %% ===== 结束 =====

    """

    /// 有些模板会全局设置 fontspec 的默认选项，例如 XCharter 宏包（Google / DeepMind 模板）在 XeLaTeX 下设置
    /// \defaultfontfeatures{Extension=.otf}，之后的中文字体会被当成文件名“Songti SC.otf”查找而找不到，全文变成方块。
    /// 设置中文字体期间暂时清空这些默认选项；xeCJK 的黑体、等宽字体第一次用到时才载入，所以在这里先用一次。
    static let saveFontDefaults = """
    \(XeTeXFonts.saveDefaults)
    \\ExplSyntaxOn
    \\clist_gclear_new:N \\g__paperreader_fontopts_clist
    \\clist_if_exist:NT \\g__fontspec_default_fontopts_clist
      {
        \\clist_gset_eq:NN \\g__paperreader_fontopts_clist \\g__fontspec_default_fontopts_clist
        \\clist_gclear:N \\g__fontspec_default_fontopts_clist
      }
    \\ExplSyntaxOff
    """
    static let restoreFontDefaults = """
    \\setbox0=\\hbox{\\sffamily 中\\ttfamily 中}
    \\ExplSyntaxOn
    \\clist_if_exist:NT \\g__fontspec_default_fontopts_clist
      { \\clist_gset_eq:NN \\g__fontspec_default_fontopts_clist \\g__paperreader_fontopts_clist }
    \\ExplSyntaxOff
    \(XeTeXFonts.restoreDefaults)
    """

    /// 文字环绕的图写成 {r} 是“就放在这里”，中文版分页变了，常常放到一半掉出页面底部，下一页还空出一条。
    /// 大写的 {R} 只有一个区别：这一页放不下时顺延到下一页。行号不变
    static func looseWraps(_ tex: String) -> String {
        guard tex.contains("wrap") else { return tex }
        let re = try! NSRegularExpression(pattern: #"(\\begin\{wrap(?:figure|table|float)\}(?:\{[A-Za-z]+\})?(?:\s*\[[^\]\n]*\])?\s*)\{([rlio])\}(?=\s*[\[{])"#)
        let ns = tex as NSString
        var out = "", last = 0
        for m in re.matches(in: tex, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += ns.substring(with: m.range(at: 1)) + "{" + ns.substring(with: m.range(at: 2)).uppercased() + "}"
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// 把写死位置的图表（[H]、[H!]）改成可以浮动，行号不变
    static func freeFloats(_ tex: String) -> String {
        tex.replacingOccurrences(of: #"(\\begin\{(?:figure|table)\*?\})\s?\[!?H!?\]"#, with: "$1[!htbp]", options: .regularExpression)
    }

    /// 在 \documentclass 之后插入中文支持
    public static func inject(_ tex: String, engine: TeXEngine, options: TypesetOptions) -> String {
        var s = tex
        if engine != .pdflatex {
            s = nativeFonts(withoutPdfTeX(s), mappedFonts(s))
        }
        guard let insertAt = documentClassEnd(s) else { return s }
        let block: String
        let f = options.fonts
        let spread = abs(options.lineSpread - 1.0) > 0.001 ? "\n\\linespread{\(String(format: "%.2f", options.lineSpread))}" : ""
        switch engine {
        case .xelatex, .tectonic:
            var mainOpts: [String] = []
            if let b = f.mainBold { mainOpts.append("BoldFont={\(b)}") }
            if let it = f.italic { mainOpts.append("ItalicFont={\(it)}") }
            var sansOpts: [String] = []
            if let b = f.sansBold { sansOpts.append("BoldFont={\(b)}") }
            let mo = mainOpts.isEmpty ? "" : "[\(mainOpts.joined(separator: ","))]"
            let so = sansOpts.isEmpty ? "" : "[\(sansOpts.joined(separator: ","))]"
            if f.isFandol {
                block = """

                %% ===== PaperReader：中文支持（Fandol 字体） =====
                \\PassOptionsToPackage{quiet}{xeCJK}
                \(saveFontDefaults)
                \\usepackage[UTF8,scheme=plain,fontset=fandol]{ctex}
                \(restoreFontDefaults)
                \\providecommand{\\pdfinfo}[1]{}\(spread)
                %% ===== 结束 =====

                """
                break
            }
            block = """

            %% ===== PaperReader：中文支持 =====
            \\PassOptionsToPackage{quiet}{xeCJK}
            \(saveFontDefaults)
            \\usepackage[UTF8,scheme=plain,fontset=none]{ctex}
            \\setCJKmainfont\(mo){\(f.main)}
            \\setCJKsansfont\(so){\(f.sans)}
            \\setCJKmonofont{\(f.mono)}
            \(restoreFontDefaults)
            \\providecommand{\\pdfinfo}[1]{}\(spread)
            %% ===== 结束 =====

            """
        case .pdflatex:
            block = """

            %% ===== PaperReader：中文支持 =====
            \\usepackage{CJKutf8}
            %% ===== 结束 =====

            """
        }
        var out = s
        let idx = out.utf8.index(out.utf8.startIndex, offsetBy: insertAt)
        out.insert(contentsOf: block, at: idx)
        if engine != .pdflatex { out = pdftexShims + out }
        if engine == .pdflatex {
            if let r = out.range(of: "\\begin{document}") {
                out.replaceSubrange(r, with: "\\begin{document}\\begin{CJK}{UTF8}{gbsn}")
            }
            if let r = out.range(of: "\\end{document}", options: .backwards) {
                out.replaceSubrange(r, with: "\\end{CJK}\\end{document}")
            }
        }
        return out
    }

    /// \documentclass[...]{...} 结束位置（UTF-8 字节偏移）
    static func documentClassEnd(_ s: String) -> Int? {
        let sc = LatexScanner(s)
        let tag = Array("\\documentclass".utf8)
        var i = 0
        while i < sc.n {
            if sc.b[i] == LatexScanner.percent { while i < sc.n, sc.b[i] != LatexScanner.newline { i += 1 }; continue }
            if sc.b[i] == LatexScanner.backslash, sc.matches(tag, at: i) {
                var k = sc.skipSpaces(i + tag.count)
                if k < sc.n, sc.b[k] == LatexScanner.lbrack {
                    // 选项可能跨多行
                    var depth = 0
                    while k < sc.n {
                        if sc.b[k] == LatexScanner.lbrack { depth += 1 }
                        if sc.b[k] == LatexScanner.rbrack { depth -= 1; if depth == 0 { k += 1; break } }
                        k += 1
                    }
                    k = sc.skipSpaces(k)
                }
                if k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) {
                    // 若后面紧跟 [日期] 也一并跳过
                    var end = e + 1
                    if end < sc.n, sc.b[end] == LatexScanner.lbrack, let e2 = sc.matchingBracket(end) { end = e2 + 1 }
                    return end
                }
                return nil
            }
            if sc.b[i] == LatexScanner.backslash { i += 2; continue }
            i += 1
        }
        return nil
    }
}

// MARK: - TeX 环境检测

public struct TeXToolchain: Sendable {
    public var xelatex: String?
    public var pdflatex: String?
    public var bibtex: String?
    public var biber: String?
    public var tectonic: String?

    public init(xelatex: String? = nil, pdflatex: String? = nil, bibtex: String? = nil, biber: String? = nil, tectonic: String? = nil) {
        self.xelatex = xelatex
        self.pdflatex = pdflatex
        self.bibtex = bibtex
        self.biber = biber
        self.tectonic = tectonic
    }

    public static func detect() -> TeXToolchain {
        let env = ShellEnvironment.shared
        let bundledTectonic = AppPaths.toolsDirectory.appendingPathComponent("tectonic").path
        return TeXToolchain(
            xelatex: env.which("xelatex"),
            pdflatex: env.which("pdflatex"),
            bibtex: env.which("bibtex"),
            biber: env.which("biber"),
            tectonic: env.which("tectonic") ?? (FileManager.default.isExecutableFile(atPath: bundledTectonic) ? bundledTectonic : nil)
        )
    }

    public var available: [TeXEngine] {
        var r: [TeXEngine] = []
        if xelatex != nil { r.append(.xelatex) }
        if tectonic != nil { r.append(.tectonic) }
        if pdflatex != nil { r.append(.pdflatex) }
        return r
    }

    public var hasAny: Bool { !available.isEmpty }
}

// MARK: - 编译

public struct CompileError: Sendable, Hashable {
    public var line: Int?
    public var message: String
}

public struct CompileResult: Sendable {
    public var engine: TeXEngine
    public var pdf: URL?
    public var log: String
    public var errors: [CompileError]
    public var duration: TimeInterval
    public var pageCount: Int
    public var succeeded: Bool { pdf != nil && pageCount > 0 }
}

public enum LatexCompiler {
    /// 一页里装不下、掉出页面底部的高度（pt），取最严重的一处。每一遍编译都会报，只看数值
    static func spill(_ log: String) -> Double {
        let re = try! NSRegularExpression(pattern: #"Overfull \\vbox \(([\d.]+)pt too high\) has occurred while \\output is active"#)
        return re.matches(in: log, range: NSRange(log.startIndex..., in: log)).compactMap { Range($0.range(at: 1), in: log).flatMap { Double(log[$0]) } }.max() ?? 0
    }

    /// 编译工程目录中的主文件。会自动按需运行 bibtex/biber 并多次编译以解决交叉引用。
    public static func compile(dir: URL, mainName: String, engine: TeXEngine, toolchain: TeXToolchain,
                               hadBbl: Bool, timeout: TimeInterval = 240,
                               onStage: (@Sendable (String) -> Void)? = nil) async -> CompileResult {
        let start = Date()
        let base = (mainName as NSString).deletingPathExtension
        let pdfURL = dir.appendingPathComponent(base + ".pdf")
        let logURL = dir.appendingPathComponent(base + ".log")
        try? FileManager.default.removeItem(at: pdfURL)
        var env = ShellEnvironment.shared.environment
        env["max_print_line"] = "1000"
        env["error_line"] = "254"
        env["half_error_line"] = "238"
        var fullLog = ""

        func runEngine(_ exe: String, _ pass: Int) async -> Bool {
            // 已取消就不再启动新的一遍（调用方会检查取消并抛出）
            if Task.isCancelled { return false }
            onStage?("编译第 \(pass) 遍")
            let args = ["-interaction=nonstopmode", "-file-line-error", "-no-shell-escape", mainName]
            let r = try? await ProcessRunner.run(exe, args, cwd: dir, environment: env, timeout: timeout, captureOutput: false)
            if let r, r.timedOut { fullLog += "\n[编译超时]\n" }
            return r != nil
        }

        switch engine {
        case .tectonic:
            guard let exe = toolchain.tectonic else {
                return CompileResult(engine: engine, pdf: nil, log: "未找到 tectonic", errors: [CompileError(line: nil, message: "未找到 tectonic")], duration: 0, pageCount: 0)
            }
            onStage?("Tectonic 编译中（首次需下载宏包）")
            let r = try? await ProcessRunner.run(exe, ["--keep-logs", "--keep-intermediates", "--chatter", "minimal", mainName], cwd: dir, environment: env, timeout: max(timeout, 900))
            fullLog = (r?.stdout ?? "") + "\n" + (r?.stderr ?? "")
            if let l = TextFile.read(logURL) { fullLog += "\n" + l }
        case .xelatex, .pdflatex:
            guard let exe = engine == .xelatex ? toolchain.xelatex : toolchain.pdflatex else {
                return CompileResult(engine: engine, pdf: nil, log: "未找到 \(engine.rawValue)", errors: [CompileError(line: nil, message: "未找到 \(engine.rawValue)")], duration: 0, pageCount: 0)
            }
            _ = await runEngine(exe, 1)
            if Task.isCancelled {
                return CompileResult(engine: engine, pdf: nil, log: "[已取消]", errors: [], duration: Date().timeIntervalSince(start), pageCount: 0)
            }
            // 参考文献
            let aux = TextFile.read(dir.appendingPathComponent(base + ".aux")) ?? ""
            let bcf = dir.appendingPathComponent(base + ".bcf")
            if FileManager.default.fileExists(atPath: bcf.path), let biber = toolchain.biber, !hadBbl {
                onStage?("处理参考文献（biber）")
                let r = try? await ProcessRunner.run(biber, [base], cwd: dir, environment: env, timeout: 120)
                fullLog += "\n[biber]\n" + (r?.stdout.suffix(3000) ?? "")
            } else if aux.contains("\\bibdata"), let bibtex = toolchain.bibtex, !hadBbl {
                onStage?("处理参考文献（bibtex）")
                let r = try? await ProcessRunner.run(bibtex, [base], cwd: dir, environment: env, timeout: 120)
                fullLog += "\n[bibtex]\n" + (r?.stdout.suffix(3000) ?? "")
            }
            _ = await runEngine(exe, 2)
            let log2 = TextFile.read(logURL) ?? ""
            if log2.contains("Rerun to get") || log2.contains("Label(s) may have changed") || log2.contains("Rerun LaTeX") {
                _ = await runEngine(exe, 3)
            }
            fullLog = (TextFile.read(logURL) ?? "") + fullLog
        }

        let errors = parseErrors(fullLog, mainName: mainName)
        let pages = pageCount(pdfURL)
        let exists = FileManager.default.fileExists(atPath: pdfURL.path) && pages > 0
        return CompileResult(engine: engine, pdf: exists ? pdfURL : nil, log: fullLog, errors: errors, duration: Date().timeIntervalSince(start), pageCount: pages)
    }

    /// 只编译一遍（用于样张检查）
    public static func compileOnce(dir: URL, mainName: String, engine: TeXEngine, toolchain: TeXToolchain, timeout: TimeInterval = 120) async -> CompileResult {
        let start = Date()
        let base = (mainName as NSString).deletingPathExtension
        let pdfURL = dir.appendingPathComponent(base + ".pdf")
        try? FileManager.default.removeItem(at: pdfURL)
        let env = ShellEnvironment.shared.environment
        var out = ""
        switch engine {
        case .tectonic:
            if let exe = toolchain.tectonic {
                let r = try? await ProcessRunner.run(exe, ["--keep-logs", "--chatter", "minimal", mainName], cwd: dir, environment: env, timeout: timeout)
                out = (r?.stdout ?? "") + "\n" + (r?.stderr ?? "")
            }
        case .xelatex, .pdflatex:
            if let exe = engine == .xelatex ? toolchain.xelatex : toolchain.pdflatex {
                _ = try? await ProcessRunner.run(exe, ["-interaction=nonstopmode", "-file-line-error", "-no-shell-escape", mainName], cwd: dir, environment: env, timeout: timeout, captureOutput: false)
            }
        }
        let log = (TextFile.read(dir.appendingPathComponent(base + ".log")) ?? "") + out
        let pages = pageCount(pdfURL)
        return CompileResult(engine: engine, pdf: pages > 0 ? pdfURL : nil, log: log, errors: parseErrors(log, mainName: mainName), duration: Date().timeIntervalSince(start), pageCount: pages)
    }

    /// 解析 TeX 日志中的错误（需要 -file-line-error）
    public static func parseErrors(_ log: String, mainName: String) -> [CompileError] {
        var errors: [CompileError] = []
        let lines = log.components(separatedBy: "\n")
        let fileLine = try! NSRegularExpression(pattern: #"^(?:\./)?([^:\s]+\.(?:tex|sty|cls|bbl|aux)):(\d+):\s*(.*)$"#)
        var i = 0
        while i < lines.count {
            let l = lines[i]
            let ns = l as NSString
            if let m = fileLine.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) {
                let file = ns.substring(with: m.range(at: 1))
                let lineNo = Int(ns.substring(with: m.range(at: 2)))
                var msg = ns.substring(with: m.range(at: 3))
                // 附带上下文
                var ctx: [String] = []
                var j = i + 1
                while j < lines.count, j < i + 4 {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("l.") || t.hasPrefix("<") || t.isEmpty == false { ctx.append(lines[j]) }
                    if t.hasPrefix("l.") { break }
                    j += 1
                }
                if !ctx.isEmpty { msg += "\n" + ctx.joined(separator: "\n") }
                let onMain = (file as NSString).lastPathComponent == mainName
                errors.append(CompileError(line: onMain ? lineNo : nil, message: "\(file):\(lineNo.map(String.init) ?? "?"): \(msg)"))
            } else if l.hasPrefix("! ") {
                errors.append(CompileError(line: nil, message: l))
            }
            i += 1
        }
        // 去重
        var seen = Set<String>()
        return errors.filter { seen.insert($0.message).inserted }
    }

    public static func pageCount(_ pdf: URL) -> Int {
        guard FileManager.default.fileExists(atPath: pdf.path),
              let doc = CGPDFDocument(pdf as CFURL) else { return 0 }
        return doc.numberOfPages
    }
}
