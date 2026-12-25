import Foundation
import Testing
@testable import PaperCore

private func makeProject(_ files: [String: String]) throws -> (LatexProject, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-" + UUID().uuidString)
    for (name, text) in files {
        let u = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
    }
    return (try LatexProject.detect(root: dir), dir)
}

private let prose = "Robot use agents turn large models into controllers that observe the scene, reason about the task, call tools and verify the outcome of every action."

@Suite("中文标题：自定义命令写的名字")
struct TitleMacroTests {
    @Test("对照原标题求出命令代表的文字")
    func values() {
        #expect(LatexTitle.translated(#"\method：机器人智能体"#, original: "OpenRUA: Robot Agents", source: #"\method: Robot Agents"#) == "OpenRUA：机器人智能体")
        #expect(LatexTitle.translated(#"成功率提高 \up{}，词元减少 \down"#, original: "Success up 14%, tokens down 65%", source: #"Success up \up{}, tokens down \down"#) == "成功率提高 14%，词元减少 65%")
        // 没有原文可对照时也不能只剩一个冒号
        #expect(LatexTitle.translated(#"\method：机器人智能体"#, original: "OpenRUA: Robot Agents") == "OpenRUA：机器人智能体")
    }

    @Test("认得出丢了名字、混进断字参数的标题")
    func broken() {
        #expect(LatexTitle.looksBroken("：机器人智能体", original: "OpenRUA: Robot Agents"))
        #expect(LatexTitle.looksBroken("=10000 机器人智能体", original: "Robot Agents"))
        #expect(!LatexTitle.looksBroken("OpenRUA：机器人智能体", original: "OpenRUA: Robot Agents"))
        #expect(LatexTitle.plain(#"\hyphenpenalty=10000\exhyphenpenalty=10000 Robot Agents"#) == "Robot Agents")
    }
}

@Suite("标题不在导言区")
struct BodyTitleTests {
    private func translated(_ d: SegmentedDocument, _ map: (String) -> String) -> SegmentedDocument {
        var d = d
        for i in d.units.indices { d.units[i].translation = map(d.units[i].source); d.units[i].state = .done }
        return d
    }

    @Test("\\twocolumn[\\icmltitle{…}]、写在 \\begin{document} 后面的 \\title：和别的内容在同一段里也取得出来")
    func body() {
        for head in ["\\twocolumn[\n  \\icmltitle{Fast-RUA: Post-Training a Real-Time Agent}\n  \\vskip 0.1in\n]", "\\title{Fast-RUA: Post-Training a Real-Time Agent}\n\\maketitle"] {
            let doc = LatexSegmenter().segment("\\documentclass{a}\n\\begin{document}\n\(head)\n\n\(prose)\n\\end{document}", mainName: "m.tex")
            let zh = translated(doc) { $0.replacingOccurrences(of: "Fast-RUA: Post-Training a Real-Time Agent", with: "Fast-RUA：实时智能体的后训练") }
            #expect(zh.sourceTitleTex == "Fast-RUA: Post-Training a Real-Time Agent", "\(head)")
            #expect(zh.translatedTitleTex == "Fast-RUA：实时智能体的后训练", "\(head)")
        }
    }

    @Test("标题写在导言区引入的文件里也要翻译；重新定义 \\title 的宏文件不动")
    func included() throws {
        let (p, dir) = try makeProject(["main.tex": "\\documentclass{article}\n\\input{macros}\n\\input{meta/info}\n\\begin{document}\n\(prose)\n\\end{document}\n",
                                        "macros.tex": "\\renewcommand{\\title}[1]{\\gdef\\@title{#1}}\n\\newcommand{\\show}{\\title{\\@title}}\n", "meta/info.tex": "\\title{Toward Unified Harness\\\\ Pre-Training}\n\\newcommand{\\url}{x}\n"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = try p.segmented()
        #expect(doc.units.filter { $0.kind == .title }.map(\.source) == ["Toward Unified Harness\\\\ Pre-Training"])
        #expect(try p.flatten().contains("\\input{macros}"))
    }

    @Test("中文标点旁边不留换行带来的空格")
    func spaces() {
        #expect(LatexTitle.plain("更优的动作： \\\\ GPT-6 智能体") == "更优的动作：GPT-6 智能体")
        #expect(LatexTitle.plain("A: B, C") == "A: B, C")
    }
}

@Suite("摘要写在导言区")
struct PreambleAbstractTests {
    @Test("\\abstract{…}、\\reportabstract{\\input{…}}、\\input 进来的 abstract 环境都要翻译")
    func forms() throws {
        for (main, other) in [
            ("\\documentclass{article}\n\\abstract{\(prose)}\n\\begin{document}\nHi\n\\end{document}\n", [:]),
            ("\\documentclass{article}\n\\reportabstract{\\input{abs}}\n\\begin{document}\nHi\n\\end{document}\n", ["abs.tex": prose]),
            ("\\documentclass{article}\n\\input{sec/abs}\n\\begin{document}\nHi\n\\end{document}\n", ["sec/abs.tex": "\\begin{abstract}\n\(prose)\n\\end{abstract}\n"]),
        ] as [(String, [String: String])] {
            let (p, dir) = try makeProject(other.merging(["main.tex": main]) { a, _ in a })
            defer { try? FileManager.default.removeItem(at: dir) }
            let doc = try p.segmented()
            #expect(doc.units.contains { $0.source.contains("Robot use agents") }, "\(main)")
            #expect(doc.render(translated: false).text == (try p.flatten()))
        }
    }

    @Test("宏定义文件、摘要的格式定义不展开也不翻译")
    func definitions() throws {
        let macros = "\\newcommand{\\abstractfont}[1]{\\textbf{#1}}\n\\renewenvironment{abstract}{\\begin{center}}{\\end{center}}\n"
        let (p, dir) = try makeProject(["main.tex": "\\documentclass{article}\n\\input{macros}\n\\begin{document}\n\(prose)\n\\end{document}\n", "macros.tex": macros])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try p.flatten().contains("\\input{macros}"))
        #expect(try p.segmented().units.count == 1)
    }

    @Test("译好的摘要能取出来")
    func extract() {
        let zh = String(repeating: "机器人智能体观察场景并调用工具。", count: 8)
        #expect(TranslationPipeline.extractAbstract("\\documentclass{a}\\abstract{\(zh)}\\begin{document}x") == zh)
    }
}

@Suite("论文自己起的名字")
struct NamesTests {
    @Test("各种缩写宏包的定义")
    func acronyms() {
        let s = #"""
        \DeclareAcronym{method}{short = AuroRUA, long = AuroRUA, first-style = short}
        \DeclareAcronym{reft}{long = {reflective, fine-tuning}, short = {ReF\textsuperscript{2}T}}
        \newacronym[plural=MLLMs]{mllm}{MLLM}{multimodal large language model}
        \acro{rl}[RL]{reinforcement learning}
        \acrodef{GPU}{graphics processing unit}
        """#
        #expect(LatexNames.acronyms(in: s) == [#"\ac{method}"#: "AuroRUA", #"\ac{reft}"#: #"ReF\textsuperscript{2}T"#, #"\ac{mllm}"#: "MLLM", #"\ac{rl}"#: "RL", #"\ac{GPU}"#: "GPU"])
    }

    @Test("摘要里的方法名、缩写、带参数的命令换成文字，引用和公式的壳去掉")
    func plain() {
        let names = [#"\method"#: #"\textsc{Open\base}\xspace"#, #"\base"#: "RUA", #"\up"#: "提高 #1\\%", #"\ac{vlm}"#: "VLM", #"\loop"#: #"\loop"#]
        #expect(LatexNames.plainText(#"\looseness=-1 我们提出 \method{}，一种训练 \acp{vlm} 的方法~\cite{a,b}。"# + "\n" + #"成功率\up{14}，快 $60\times$。\loop"#, names)
            == "我们提出 OpenRUA，一种训练 VLM 的方法。成功率提高 14%，快 60×。")
        let circled = [#"\circled"#: #"\tikz[baseline=(char.base)]{\node[shape=circle,draw] (char) {#1};}"#]
        #expect(LatexNames.plainText(#"\circled{1} 代码见 \url{https://a.io/x_y~z}。"#, circled) == "1 代码见 https://a.io/x_y~z。")
        // 不认识的缩写留着原来的键，不会丢字
        #expect(LatexNames.plainText(#"用 \ac{xyz} 训练"#, names) == "用 xyz 训练")
    }

    @Test("双语对照打开时补上缩写")
    func localized() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("names-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("source"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"\documentclass{article}\DeclareAcronym{rl}{short = RL, long = reinforcement learning}\begin{document}x\end{document}"#
            .write(to: dir.appendingPathComponent("source/main.tex"), atomically: true, encoding: .utf8)
        var used: [String: Any] = ["blocks": [["en": #"We use \ac{rl}."#]], "macros": [String: String]()], unused: [String: Any] = ["blocks": [["en": "Nothing."]], "macros": [String: String]()]
        BilingualExporter.localize(&used, paperDir: dir)
        BilingualExporter.localize(&unused, paperDir: dir)
        #expect(used["macros"] as? [String: String] == [#"\ac{rl}"#: "RL"])
        #expect(unused["macros"] as? [String: String] == [:])
    }
}

@Suite("自定义的代码环境")
struct OwnVerbatimTests {
    @Test("认得各种定义方式，注释掉的不算")
    func names() {
        let s = #"""
        \lstnewenvironment{promptblock}{\lstset{style=x}}{}
        \newtcblisting[auto counter]{promptbox}[2][]{listing only,title={#2}}
        \DefineVerbatimEnvironment{code}{Verbatim}{fontsize=\small}
        \newminted{python}{}
        \newminted[shell]{bash}{}
        % \lstnewenvironment{gone}{}{}
        \newtcolorbox{note}{}
        """#
        #expect(LatexComments.definedVerbatim(in: s) == ["promptblock", "promptbox", "code", "pythoncode", "shell"])
    }

    @Test("里面的 % 不是注释，整段原样保留、不翻译")
    func kept() throws {
        let block = "\\begin{promptblock}\n# Task: reach 50% of the goal, then stop and report the result to the user\n\\end{promptblock}"
        let (p, dir) = try makeProject([
            "style.sty": "\\lstnewenvironment{promptblock}{}{}\n",
            "main.tex": "\\documentclass{article}\n\\usepackage{style}\n\\begin{document}\n\(prose)\n\n\(block)\n\\end{document}\n",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = try p.segmented()
        #expect(doc.render(translated: false).text.contains(block))
        #expect(!doc.units.contains { $0.source.contains("Task:") })
    }

    @Test("LaTeX3 代码原样保留")
    func expl() {
        let code = "\\ExplSyntaxOn\n\\cs_new:Npn \\my_rank:n #1 { \\fp_eval:n { round ( #1 ) } some words that look like text here }\n\n\\tl_new:N \\l_my_tl\n\\ExplSyntaxOff"
        let doc = LatexSegmenter().segment("\\documentclass{a}\n\\begin{document}\n\(prose)\n\n\(code)\n\n\(prose) Again.\n\\end{document}", mainName: "m.tex")
        #expect(doc.units.count == 2 && doc.render(translated: false).text.contains(code))
    }
}

@Suite("重新整理段落")
struct RegroupTests {
    @Test("同一段沿用原来的编号，新出现的接在后面")
    func ids() {
        let old = LatexSegmenter().segment("\\documentclass{a}\n\\begin{document}\n\(prose)\n\nSecond paragraph with $x$ and more words.\n\\end{document}", mainName: "m.tex")
        var fresh = LatexSegmenter().segment("\\documentclass{a}\n\\abstract{\(prose) Summary with $y$.}\n\\begin{document}\n\(prose)\n\nSecond paragraph with $x$ and more words.\n\\end{document}", mainName: "m.tex")
        let text = fresh.render(translated: false).text
        TranslationPipeline.keepIDs(of: old, in: &fresh)
        #expect(fresh.render(translated: false).text == text)
        for u in old.units {
            let same = fresh.units.first { $0.id == u.id }
            #expect(same.map { TranslationPipeline.reuseKey($0.source, table: fresh.placeholders) } == TranslationPipeline.reuseKey(u.source, table: old.placeholders))
        }
        #expect(fresh.units.first { $0.source.contains("Summary") }?.id == old.units.map(\.id).max()! + 1)
    }

    @Test("译文里反斜杠后面直接跟中文标点或汉字：去掉反斜杠；换行 \\\\ 和正常命令不动")
    func strayBackslash() {
        #expect(TranslationValidator.dropStrayBackslashes(#"评估 \methodname\，重点"#) == #"评估 \methodname，重点"#)
        #expect(TranslationValidator.dropStrayBackslashes(#"\name\ 在 50\% 上\\中文 \（注\）"#) == #"\name\ 在 50\% 上\\中文 （注）"#)
        let plain = #"\textbf{粗体} \cite{a}"#
        #expect(TranslationValidator.dropStrayBackslashes(plain) == plain)
    }
}

@Suite("XeLaTeX 下的字体和图表位置")
struct XeTeXLayoutTests {
    @Test("环绕的图放不下时可以顺延；大写的、不是环绕的不动")
    func wraps() {
        #expect(LatexInjector.looseWraps(#"\begin{wrapfigure}{r}{0.5\linewidth}"#) == #"\begin{wrapfigure}{R}{0.5\linewidth}"#)
        #expect(LatexInjector.looseWraps(#"\begin{wraptable}[12]{l}[10pt]{5cm}"#) == #"\begin{wraptable}[12]{L}[10pt]{5cm}"#)
        for s in [#"\begin{wrapfigure}{R}{3cm}"#, #"\begin{tabular}{r}{x}"#, #"\begin{minipage}{l}"#] { #expect(LatexInjector.looseWraps(s) == s) }
    }

    @Test("掉出页面底部的高度；写死位置的图表放开后行号不变")
    func floats() {
        let log = "Overfull \\vbox (159.13312pt too high) has occurred while \\output is active []\nOverfull \\vbox (3.0pt too high) detected at line 9\n"
        #expect(abs(LatexCompiler.spill(log) - 159.13312) < 0.001)
        #expect(LatexCompiler.spill("Overfull \\hbox (200pt too wide)") == 0)
        #expect(LatexInjector.freeFloats("\\begin{figure}[H]\n\\begin{table*}[H]\n\\begin{figure}[t]\n") == "\\begin{figure}[!htbp]\n\\begin{table*}[!htbp]\n\\begin{figure}[t]\n")
    }

    @Test("只在主文件注入字体设置；pdfTeX 专用的写法去掉")
    func adapt() {
        let out = LatexInjector.inject("\\documentclass{article}\n\\pdfoutput=1\n\\begin{document}x\\end{document}", engine: .xelatex, options: TypesetOptions(fonts: .detectDefault()))
        #expect(!out.contains("\\pdfoutput=1"))
        #expect(out.contains("\\PRrm") && out.contains("ctex"))
        #expect(!LatexInjector.inject("\\documentclass{article}\n\\begin{document}x\\end{document}", engine: .pdflatex, options: TypesetOptions(fonts: .detectDefault())).contains("\\PRrm"))
    }
}
