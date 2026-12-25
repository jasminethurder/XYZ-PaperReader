import Foundation

/// 让 XeLaTeX 排出来的英文字体和原文一致。
///
/// 论文大多按 pdfLaTeX 写：`\usepackage{times}` 只说“用 ptm”，而 XeLaTeX 的编码（TU）里没有 ptm，
/// 会不声不响地换成 Latin Modern：英文、数字、参考文献都变了样，小型大写也没有了。
/// 这里给这些老字体补上 XeLaTeX 能用的定义，指向 TeX 自带的同款 OpenType 字体（TeX Gyre 等）
enum XeTeXFonts {
    private struct Face {
        var families: [String]
        /// 常规、斜体、粗体、粗斜体
        var files: [String]
        /// 宏包里记着缩放比例的命令
        var scale = ""
        var smallCaps = true
        var mono = false
    }

    private static func gyre(_ n: String) -> [String] { ["regular", "italic", "bold", "bolditalic"].map { "texgyre\(n)-\($0)" } }

    private static let faces: [Face] = [
        Face(families: ["ptm", "qtm", "ntxtlf", "txr"], files: gyre("termes")),
        Face(families: ["phv", "qhv", "txss"], files: gyre("heros"), scale: "Hv@scale"),
        Face(families: ["pcr", "qcr"], files: gyre("cursor"), mono: true),
        Face(families: ["ppl", "pplx", "pplj", "qpl", "pxr"], files: gyre("pagella")),
        Face(families: ["pbk", "qbk"], files: gyre("bonum")),
        Face(families: ["pnc", "qcs"], files: gyre("schola")),
        Face(families: ["pag", "qag"], files: gyre("adventor")),
        Face(families: ["zlmtt"], files: ["lmmono10-regular", "lmmono10-italic", "lmmonolt10-bold", "lmmonolt10-boldoblique"], scale: "zlmtt@scale", smallCaps: false, mono: true),
        Face(families: ["zi4"], files: ["Inconsolatazi4-Regular", "Inconsolatazi4-Regular", "Inconsolatazi4-Bold", "Inconsolatazi4-Bold"], scale: "zifour@scaled", smallCaps: false, mono: true),
    ]

    /// 要放进编译目录的字体定义：文件名 → 内容。TeX 用到某个字体时才会去读对应的文件，没用到就没有影响
    static let definitions: [String: String] = {
        var out: [String: String] = [:]
        for f in faces { for name in f.families { out["tu\(name).fd"] = definition(name, f) } }
        return out
    }()

    // .fd 文件里空格会被忽略，@ 是字母
    private static func definition(_ name: String, _ f: Face) -> String {
        let scaled = f.scale.isEmpty ? "\\let\\PRscale\\@empty"
            // inconsolata 记的是整个 s*[…]，其他的只记数字
            : f.scale == "zifour@scaled" ? "\\ifcsname \(f.scale)\\endcsname\\edef\\PRscale{\\csname \(f.scale)\\endcsname}\\else\\let\\PRscale\\@empty\\fi"
            : "\\ifcsname \(f.scale)\\endcsname\\edef\\PRscale{s*[\\csname \(f.scale)\\endcsname]}\\else\\let\\PRscale\\@empty\\fi"
        let map = f.mono ? "" : "mapping=tex-text"
        func shape(_ series: String, _ s: String, _ file: String, _ extra: String = "") -> String {
            let features = [map, extra].filter { !$0.isEmpty }.joined(separator: ";")
            return "\\DeclareFontShape{TU}{\(name)}{\(series)}{\(s)}{<->\\PRscale\"[\(file).otf]\(features.isEmpty ? "" : ":" + features)\"}{}"
        }
        var real: [String] = [], alias: [String] = []
        for (series, r, i) in [("m", 0, 1), ("b", 2, 3)] {
            real += [shape(series, "n", f.files[r]), shape(series, "it", f.files[i])]
            real += f.smallCaps ? [shape(series, "sc", f.files[r], "+smcp"), shape(series, "scit", f.files[i], "+smcp")]
                : ["\\DeclareFontShape{TU}{\(name)}{\(series)}{sc}{<->ssub*\(name)/\(series)/n}{}"]
            alias.append("\\DeclareFontShape{TU}{\(name)}{\(series)}{sl}{<->ssub*\(name)/\(series)/it}{}")
        }
        for s in ["n", "it", "sl", "sc"] { alias.append("\\DeclareFontShape{TU}{\(name)}{bx}{\(s)}{<->ssub*\(name)/b/\(s)}{}") }
        // 没装这套字体（精简版 TeX）就还是用 Latin Modern
        let plain = f.mono ? "lmtt" : f.families.contains("phv") ? "lmss" : "lmr"
        let missing = [("m", "n"), ("m", "it"), ("m", "sc"), ("b", "n"), ("b", "it"), ("b", "sc")].map { s, sh in
            "\\DeclareFontShape{TU}{\(name)}{\(s)}{\(sh)}{<->ssub*\(plain)/\(s == "b" ? "bx" : "m")/\(sh)}{}"
        }
        return """
        \\ProvidesFile{tu\(name).fd}
        \(scaled)
        \\DeclareFontFamily{TU}{\(name)}{\(f.mono ? "\\hyphenchar\\font=-1" : "")}
        \\begingroup\\suppressfontnotfounderror=1\\font\\PRtest="[\(f.files[0]).otf]"\\relax
        \\ifx\\PRtest\\nullfont\\gdef\\PRfound{0}\\else\\gdef\\PRfound{1}\\fi\\endgroup
        \\if1\\PRfound
        \(real.joined(separator: "\n"))
        \\else
        \(missing.joined(separator: "\n"))
        \\fi
        \(alias.joined(separator: "\n"))
        \\endinput

        """
    }

    // MARK: 模板设好的字体

    /// 载入中文支持时（fontspec）会把 \rmdefault 等重置成 Latin Modern，模板在 .cls 里设好的字体就没了：先记下来
    static let saveDefaults = "\\let\\PRrm\\rmdefault\\let\\PRsf\\sfdefault\\let\\PRtt\\ttdefault\\let\\PRenc\\encodingdefault"

    /// 再放回去。XeLaTeX 的编码里没有的字体（模板自带、只按 T1 声明的），编码也一起恢复
    static let restoreDefaults = """
    \\let\\rmdefault\\PRrm\\let\\sfdefault\\PRsf\\let\\ttdefault\\PRtt
    \\def\\PRtu#1{\\ifcsname TU+#1\\endcsname\\else\\edef\\PRfd{\\lowercase{\\def\\noexpand\\PRfd{tu#1.fd}}}\\PRfd\\IfFileExists{\\PRfd}{}{\\let\\encodingdefault\\PRenc}\\fi}
    \\PRtu{\\rmdefault}\\PRtu{\\sfdefault}\\PRtu{\\ttdefault}
    """

    // MARK: T1 编码里的符号

    /// 模板自带的字体改由 XeTeX 直接读取后，字符按 Unicode 排列，而 T1 编码里 § 在 159 号、š 在 178 号：
    /// 不改的话会显示成方框。前面是 T1 的位置，后面是 Unicode
    private static let symbols: [(String, Int, String)] = [
        ("textquotedblleft", 16, "201C"), ("textquotedblright", 17, "201D"), ("quotedblbase", 18, "201E"), ("guillemotleft", 19, "AB"), ("guillemotright", 20, "BB"),
        ("textendash", 21, "2013"), ("textemdash", 22, "2014"), ("textquoteleft", 96, "2018"), ("textquoteright", 39, "2019"),
        ("i", 25, "131"), ("j", 26, "237"), ("L", 138, "141"), ("l", 170, "142"), ("NG", 141, "14A"), ("ng", 173, "14B"), ("dj", 158, "111"), ("textsection", 159, "A7"),
        ("textexclamdown", 189, "A1"), ("textquestiondown", 190, "BF"), ("textsterling", 191, "A3"), ("OE", 215, "152"), ("oe", 247, "153"), ("ss", 255, "DF"),
    ]
    private static let accents: [(String, String, Int, String)] = [
        ("u", "A", 128, "102"), ("k", "A", 129, "104"), ("'", "C", 130, "106"), ("v", "C", 131, "10C"), ("v", "D", 132, "10E"), ("v", "E", 133, "11A"), ("k", "E", 134, "118"),
        ("u", "G", 135, "11E"), ("'", "N", 139, "143"), ("v", "N", 140, "147"), ("H", "O", 142, "150"), ("v", "R", 144, "158"), ("'", "S", 145, "15A"), ("v", "S", 146, "160"),
        ("c", "S", 147, "15E"), ("v", "T", 148, "164"), ("c", "T", 149, "162"), ("H", "U", 150, "170"), ("r", "U", 151, "16E"), ("\"", "Y", 152, "178"), ("'", "Z", 153, "179"),
        ("v", "Z", 154, "17D"), (".", "Z", 155, "17B"), (".", "I", 157, "130"), ("u", "a", 160, "103"), ("k", "a", 161, "105"), ("'", "c", 162, "107"), ("v", "c", 163, "10D"),
        ("v", "d", 164, "10F"), ("v", "e", 165, "11B"), ("k", "e", 166, "119"), ("u", "g", 167, "11F"), ("'", "n", 171, "144"), ("v", "n", 172, "148"), ("H", "o", 174, "151"),
        ("v", "r", 176, "159"), ("'", "s", 177, "15B"), ("v", "s", 178, "161"), ("c", "s", 179, "15F"), ("v", "t", 180, "165"), ("c", "t", 181, "163"), ("H", "u", 182, "171"),
        ("r", "u", 183, "16F"), ("\"", "y", 184, "FF"), ("'", "z", 185, "17A"), ("v", "z", 186, "17E"), (".", "z", 187, "17C"),
    ]

    static let nativeT1: String = {
        let s = symbols.map { "\\DeclareTextCommand{\\\($0.0)}{T1}{\\PRnative{\($0.1)}{\($0.2)}}" } + accents.map { "\\DeclareTextCompositeCommand{\\\($0.0)}{T1}{\($0.1)}{\\PRnative{\($0.2)}{\($0.3)}}" }
        return "\\protected\\def\\PRnative#1#2{\\ifnum\\XeTeXfonttype\\font>0 \\char\"#2\\relax\\else\\char#1\\relax\\fi}\\AtBeginDocument{\\ifcsname T@T1\\endcsname" + s.joined() + "\\fi}"
    }()
}
