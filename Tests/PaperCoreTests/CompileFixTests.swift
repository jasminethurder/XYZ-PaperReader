import Foundation
import Testing
@testable import PaperCore

@Suite("编译修复的保存和重新套用")
struct CompileFixTests {
    let base = (1...12).map { "line number \($0)" }.joined(separator: "\n")

    func fix(_ old: String, _ new: String, file: String = "main.tex") -> CompileFix {
        CompileFix(hunks: CompileFix.diff(old, new, file: file), engine: .xelatex)
    }

    @Test("改、删、加都能原样套用回去；没有改动就没有记录")
    func roundTrip() {
        var l = base.components(separatedBy: "\n")
        l[1] = "changed 2"
        l.remove(at: 5)
        l.insert(contentsOf: ["new a", "new b"], at: 9)
        l[0] = "first"
        let new = l.joined(separator: "\n")
        let f = fix(base, new)
        #expect(f.apply(to: base, file: "main.tex").text == new)
        #expect(f.apply(to: base, file: "main.tex").missed == 0)
        #expect(f.apply(to: base, file: "other.tex").text == base)
        #expect(CompileFix.diff(base, base, file: "x").isEmpty)
        for (a, b) in [("", "x"), ("a\nb", "a\nb\nc"), ("a\nb", "z\na\nb"), ("only line here", "another line")] {
            #expect(fix(a, b).apply(to: a, file: "main.tex").text == b)
        }
    }

    @Test("前面多出内容、旁边的译文变了，仍然找得到；改过的那几行本身变了就跳过")
    func drift() {
        let new = base.replacingOccurrences(of: "line number 7", with: "\\fixed{7}")
        let f = fix(base, new)
        let moved = "extra\nextra 2\n" + base.replacingOccurrences(of: "line number 8", with: "译文变了")
        let r = f.apply(to: moved, file: "main.tex")
        #expect(r.text.contains("\\fixed{7}") && r.text.contains("译文变了") && r.missed == 0)
        let gone = base.replacingOccurrences(of: "line number 7", with: "重新翻译的句子")
        #expect(f.apply(to: gone, file: "main.tex").text == gone)
        #expect(f.apply(to: gone, file: "main.tex").missed == 1)
    }

    @Test("内容重复的地方按前后文和行号认，认不准的不改")
    func ambiguous() {
        let text = "}\n\n}\n\n}\n\n}\n"
        var l = text.components(separatedBy: "\n")
        l[4] = "}}"
        let f = fix(text, l.joined(separator: "\n"))
        #expect(f.apply(to: text, file: "main.tex").text == l.joined(separator: "\n"))
        #expect(f.apply(to: "}\nfoo\n}\nbar", file: "main.tex").missed == 1)
    }

    @Test("报错的行号能换算回译文里的行号")
    func lineMap() {
        var l = base.components(separatedBy: "\n")
        l.insert(contentsOf: ["a", "b", "c"], at: 3)     // 第 4–6 行是新加的
        l.remove(at: 9)                                   // 原来的第 7 行
        let r = fix(base, l.joined(separator: "\n")).apply(to: base, file: "main.tex")
        #expect(r.originalLine(1) == 1 && r.originalLine(3) == 3)
        #expect(r.originalLine(7) == 4 && r.originalLine(9) == 6)
        #expect(r.originalLine(10) == 8 && r.originalLine(14) == 12)
    }

    @Test("可以单独去掉对中文字体设置的改动")
    func fonts() {
        let old = "\\usepackage[fontset=none]{ctex}\n\\setCJKmainfont{Songti SC}\nx\n\\usepackage{missing}\ny"
        let new = "\\usepackage[fontset=fandol]{ctex}\nx\ny"
        let f = fix(old, new)
        #expect(f.hunks.count == 2 && f.keepingFonts.hunks.count == 1)
        #expect(f.keepingFonts.apply(to: old, file: "main.tex").text == "\\usepackage[fontset=none]{ctex}\n\\setCJKmainfont{Songti SC}\nx\ny")
    }

    @Test("只写工程目录里面的源文件和图片")
    func safePaths() {
        #expect(CompileFix.isSafe("a.tex") && CompileFix.isSafe("sections/fig.pdf"))
        for bad in ["../a.tex", "/etc/a.tex", "a/../../b.sty", ".hidden/a.tex", "run.sh", "", "a//b.tex", "a.bbl"] { #expect(!CompileFix.isSafe(bad)) }
    }

    @Test("目录前后对比：记下改过的文件、新增的文件和换过的图片，编译生成的不算")
    func snapshot() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("fix-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        func write(_ n: String, _ s: String) throws {
            let u = dir.appendingPathComponent(n)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        try write("main.tex", base); try write("my.sty", "\\a\n\\b\n\\c"); try write("fig/a.png", "png")
        let a = CompileFix.snapshot(dir, mainName: "main.tex")
        try write("main.tex", base + "\nmore"); try write("my.sty", "\\a\n\\B\n\\c"); try write("fig/a.png", "new png"); try write("patch.sty", "x")
        try write("main.pdf", "pdf"); try write("main.aux", "aux"); try write("main.bbl", "bbl"); try write("f-eps-converted-to.pdf", "x")
        let b = CompileFix.snapshot(dir, mainName: "main.tex")
        let (f, over) = CompileFix.record(from: a, to: b, dir: dir, engine: .xelatex, preferred: nil, note: "n")
        #expect(!over && f.hunks.map(\.file) == ["main.tex", "my.sty"] && Set(f.files.keys) == ["fig/a.png", "patch.sty"])

        // 存下来、读回来，套用到干净的目录
        let u = dir.appendingPathComponent("compile_fix.json")
        try f.save(to: u)
        let g = try #require(CompileFix.load(u))
        #expect(g == f)
        try write("my.sty", "\\a\n\\b\n\\c"); try write("fig/a.png", "png"); try fm.removeItem(at: dir.appendingPathComponent("patch.sty"))
        #expect(g.applyFiles(in: dir, except: "main.tex") == 0)
        #expect(try String(contentsOf: dir.appendingPathComponent("my.sty"), encoding: .utf8) == "\\a\n\\B\n\\c")
        #expect(try String(contentsOf: dir.appendingPathComponent("fig/a.png"), encoding: .utf8) == "new png")
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("patch.sty").path))
    }
}
