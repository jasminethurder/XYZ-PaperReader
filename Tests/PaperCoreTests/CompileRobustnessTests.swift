import Foundation
import Testing
@testable import PaperCore

@Suite("编译更稳：可选参数里的 \\input、px 单位")
struct CompileRobustnessTests {
    private func project(_ files: [String: String]) throws -> (LatexProject, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flatten-" + UUID().uuidString)
        for (name, text) in files {
            let u = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
        }
        return (try LatexProject.detect(root: dir), dir)
    }

    @Test("\\twocolumn[ … \\input{图} … ]：图里的 ] 不能提前结束参数，内联时包进花括号")
    func inputInsideOptionalArgument() throws {
        let (p, dir) = try project([
            "main.tex": "\\documentclass{article}\n\\begin{document}\n\\twocolumn[\n  \\title{T}\n  \\input{sec/teaser}\n  \\vskip 0.1in\n]\n\\input{sec/intro}\n\\end{document}\n",
            "sec/teaser.tex": "\\begin{center}\n  \\includegraphics[width=\\textwidth]{fig}\n\\end{center}\n",
            "sec/intro.tex": "\\section{Intro}\nSee \\cite[p.~3]{x} and $[0, 1)$.\n",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let flat = try p.flatten()
        #expect(flat.contains("{\\begin{center}\n  \\includegraphics[width=\\textwidth]{fig}\n\\end{center}\n}"))
        // 参数合上之后的 \input 照常内联，不多包一层
        #expect(flat.contains("]\n\\section{Intro}\nSee \\cite[p.~3]{x}"))
        #expect(!flat.contains("{\\section"))
    }

    @Test("正文里的 [1]、区间 [0, 1) 不算没合上的可选参数；没有 ] 的文件也不包")
    func noWrapOutsideOptionalArgument() throws {
        let (p, dir) = try project([
            "main.tex": "\\documentclass{article}\n\\begin{document}\nIn $[0, 1)$ and [1.\n\\input{a}\n\\twocolumn[\\input{b}]\n\\end{document}\n",
            "a.tex": "Text \\cite[p.~3]{x}.\n",
            "b.tex": "\\title{T}\n",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let flat = try p.flatten()
        #expect(flat.contains("and [1.\nText \\cite[p.~3]{x}.\n"))
        #expect(flat.contains("\\twocolumn[\\title{T}\n]"))
    }

    @Test("px 只在明确是长度的位置换成 bp")
    func pxLengths() {
        let cases: [(String, String)] = [
            (#"\vspace{-20px}"#, #"\vspace{-20bp}"#),
            (#"\hspace*{ 3.5 px }"#, #"\hspace*{ 3.5bp }"#),
            (#"a \\[4px] b"#, #"a \\[4bp] b"#),
            (#"\setlength{\parskip}{6px}"#, #"\setlength{\parskip}{6bp}"#),
            (#"\setlength\tabcolsep{2px}"#, #"\setlength\tabcolsep{2bp}"#),
            (#"\includegraphics[width=100px, height=50px]{a}"#, #"\includegraphics[width=100bp, height=50bp]{a}"#),
            (#"\draw[line width=1px] (0,0);"#, #"\draw[line width=1bp] (0,0);"#),
            (#"\rule[-2px]{10px}{.5px}"#, #"\rule[-2bp]{10bp}{.5bp}"#),
            (#"\kern-2px x \hskip 3px y \parindent=0px"#, #"\kern-2bp x \hskip 3bp y \parindent=0bp"#),
            (#"\begin{minipage}[t]{120px}"#, #"\begin{minipage}[t]{120bp}"#),
            (#"\resizebox{200px}{!}{x}"#, #"\resizebox{200bp}{!}{x}"#),
        ]
        for (a, b) in cases { #expect(LatexInjector.pxToBp(a) == b) }
        // 正文和数学里的不动
        for keep in [
            #"images of 224px are resized to 448 px."#,
            #"\textbf{224px} & \multicolumn{2}{c}{512px}"#,
            #"$W = 1920px$ and \noindent 224px inputs"#,
            #"\parbox{5cm}{about 30px wide}"#,
        ] { #expect(LatexInjector.pxToBp(keep) == keep) }
    }

    @Test("只有 XeTeX 系的引擎才换：pdfLaTeX 本来就认识 px")
    func pxOnlyForXeTeX() {
        let tex = "\\documentclass{article}\n\\begin{document}\n\\vspace{-20px}\n\\end{document}\n"
        let opts = TypesetOptions(fonts: CJKFontSet.detectDefault())
        #expect(LatexInjector.inject(tex, engine: .xelatex, options: opts).contains("\\vspace{-20bp}"))
        #expect(LatexInjector.inject(tex, engine: .tectonic, options: opts).contains("\\vspace{-20bp}"))
        #expect(LatexInjector.inject(tex, engine: .pdflatex, options: opts).contains("\\vspace{-20px}"))
    }

    @Test("重新整理后多包了一对花括号的段落：原来的译文照样用上，花括号补在同样的位置")
    func reuseWrappedTranslation() {
        func doc(_ source: String, _ translation: String?) -> SegmentedDocument {
            var d = LatexSegmenter().segment("\\documentclass{article}\n\\begin{document}\nHello world, this is a paragraph of text.\n\\end{document}\n", mainName: "main.tex")
            d.units[0].source = source
            d.units[0].translation = translation
            d.units[0].state = translation == nil ? .pending : .done
            d.placeholders = ["1": "\\begin{center}", "2": "\\end{center}"]
            return d
        }
        // 右花括号在原来那一段的末尾之后，后面只多出间距命令
        let old = doc("\\vskip 0.2in\n  [[M1]]\n  Overview of the method.\n[[M2]]", "\\vskip 0.2in\n  [[M1]]\n  方法概览。\n[[M2]]")
        var fresh = doc("\\vskip 0.2in\n  {[[M1]]\n  Overview of the method.\n[[M2]]\n}\n  \\vskip 0.1in\n]", nil)
        #expect(TranslationPipeline.reuseWrapped(from: old, into: &fresh) == 1)
        #expect(fresh.units[0].translation == "\\vskip 0.2in\n  {[[M1]]\n  方法概览。\n[[M2]]\n}\n  \\vskip 0.1in\n]")
        // 右花括号在段落中间
        let old2 = doc("Before [[M1]] middle text [[M2]] after the group.", "之前 [[M1]] 中间的文字 [[M2]] 这一组之后。")
        var fresh2 = doc("Before {[[M1]] middle text [[M2]]} after the group.", nil)
        #expect(TranslationPipeline.reuseWrapped(from: old2, into: &fresh2) == 1)
        #expect(fresh2.units[0].translation == "之前 {[[M1]] 中间的文字 [[M2]]} 这一组之后。")
        // 多出来的是正文：不能套用
        var other = doc("\\vskip 0.2in\n  {[[M1]]\n  Overview of the method.\n[[M2]]\n} And one more sentence.", nil)
        #expect(TranslationPipeline.reuseWrapped(from: old, into: &other) == 0)
        #expect(other.units[0].translation == nil)
    }
}
