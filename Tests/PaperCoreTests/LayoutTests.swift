import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PaperCore

/// 用 Core Text 画一份双栏的小论文，版面和真的论文一样：标题、作者、摘要、小节、公式、图注、参考文献
enum SamplePaper {
    static let abstract = "We study how a robot can learn to use tools from a small number of examples. The method is simple and it works well on many tasks that were not seen during training."
    static let intro = "Large models have changed the way that we build agents for the real world. In this paper we show that a small open model can be trained to act in real time, and that it does not need a closed model at test time. We describe the data, the training and the results in detail."
    static let method = "The policy takes an image and an instruction as the input and it returns a short plan with one tool call. We train the policy on expert traces first and then we improve it with reinforcement learning in simulation for a few hours."
    static let caption = "Figure 1. The overall pipeline of the method, from the input image to the tool call."

    static func write(to url: URL) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        func text(_ s: String, _ r: CGRect, size: CGFloat, bold: Bool = false, centered: Bool = false) {
            let font = CTFontCreateWithName((bold ? "TimesNewRomanPS-BoldMT" : "TimesNewRomanPSMT") as CFString, size, nil)
            let style = NSMutableParagraphStyle()
            style.alignment = centered ? .center : .justified
            style.minimumLineHeight = size * 1.2
            style.maximumLineHeight = size * 1.2
            let str = NSAttributedString(string: s, attributes: [.font: font, .paragraphStyle: style])
            CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(str), CFRange(), CGPath(rect: r, transform: nil), nil), ctx)
        }
        ctx.beginPDFPage(nil)
        text("Small Agents: Learning to Use Tools in Real Time", CGRect(x: 60, y: 690, width: 492, height: 30), size: 16, bold: true, centered: true)
        text("Ada Example and Bob Sample", CGRect(x: 60, y: 660, width: 492, height: 18), size: 11, centered: true)
        text("Abstract", CGRect(x: 55, y: 620, width: 240, height: 16), size: 12, bold: true, centered: true)
        text(abstract, CGRect(x: 55, y: 530, width: 240, height: 84), size: 10)
        text("1. Introduction", CGRect(x: 55, y: 490, width: 240, height: 16), size: 12, bold: true)
        text(intro, CGRect(x: 55, y: 380, width: 240, height: 104), size: 10)
        ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 317, y: 500, width: 240, height: 120))
        text(caption, CGRect(x: 317, y: 460, width: 240, height: 30), size: 9)
        text("2. Method", CGRect(x: 317, y: 420, width: 240, height: 16), size: 12, bold: true)
        text(method, CGRect(x: 317, y: 320, width: 240, height: 94), size: 10)
        text("L = x + y      (1)", CGRect(x: 380, y: 290, width: 150, height: 14), size: 10)
        ctx.endPDFPage()
        ctx.beginPDFPage(nil)
        text("References", CGRect(x: 55, y: 700, width: 240, height: 16), size: 12, bold: true)
        text("[1] A. Author and B. Writer. A study of the tools that robots use in the wild. In Conference on Robot Learning, 2025.", CGRect(x: 55, y: 640, width: 240, height: 52), size: 10)
        ctx.endPDFPage()
        ctx.closePDF()
    }
}

@Suite("没有 LaTeX 源码的 PDF", .serialized)
struct LayoutTests {
    func folder() throws -> PaperFiles {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = PaperFiles(dir: dir)
        SamplePaper.write(to: f.originalPDF)
        return f
    }

    var config: PipelineConfig {
        var c = PipelineConfig(typeset: TypesetOptions(fonts: .detectDefault()))
        c.useGlossary = false
        return c
    }

    func pipeline(_ f: PaperFiles) -> TextModePipeline {
        TextModePipeline(files: f, ctx: PaperContext(title: "Small Agents", authors: [], abstract: "", categories: []), config: config, makeTranslator: { _, _ in FakeUnitTranslator() }, progress: { _ in })
    }

    @Test("版面分析：标题、小节、正文、图注都认得出；作者、公式、参考文献不翻译")
    func analyze() throws {
        let f = try folder()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let l = PDFLayout.analyze(try #require(PDFDocument(url: f.originalPDF)))
        func texts(_ k: PDFLayout.Kind) -> [String] { l.blocks.filter { $0.kind == k }.map(\.text) }
        #expect(texts(.title) == ["Small Agents: Learning to Use Tools in Real Time"])
        #expect(texts(.heading) == ["Abstract", "1. Introduction", "2. Method", "References"])
        #expect(texts(.body) == [SamplePaper.abstract, SamplePaper.intro, SamplePaper.method])
        #expect(texts(.caption) == [SamplePaper.caption])
        #expect(!l.hasScans && l.coverage > 0.8)
    }

    @Test("中文 PDF：页数一样，译文是真的文字，原来的英文不在了，公式和参考文献还在；目录用译出的标题")
    func render() async throws {
        let f = try folder()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let out = try await pipeline(f).run()
        #expect(out.pdf != nil && out.failed == 0 && out.total == 9)
        #expect(out.titleZh?.hasPrefix("【译文】Small Agents") == true)
        #expect(out.abstractZh?.contains("We study how a robot") == true)
        let zh = try #require(PDFDocument(url: f.translatedPDF))
        #expect(zh.pageCount == 2)
        let page = (zh.page(at: 0)?.string ?? "").replacingOccurrences(of: "\n", with: "")
        #expect(page.components(separatedBy: "【译文】").count - 1 == 8)
        #expect(page.components(separatedBy: "Large models have changed").count == 2, "原文没有擦掉，会搜出两份")
        #expect(zh.page(at: 1)?.string?.contains("A study of the tools") == false, "有译文的页面是图片加译文")
        #expect(zh.outlineRoot?.numberOfChildren == 4)
        let b = try String(contentsOf: f.bilingual, encoding: .utf8)
        #expect(b.contains("\"math\":true") && b.contains("\"kind\":\"caption\""))
    }

    @Test("重新排版不翻译；译文对不上时说清楚")
    func renderOnly() async throws {
        let f = try folder()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await #expect(throws: (any Error).self) { try await pipeline(f).renderOnly() }
        _ = try await pipeline(f).run()
        try FileManager.default.removeItem(at: f.translatedPDF)
        #expect(try await pipeline(f).renderOnly().pdf != nil)
        #expect(FileManager.default.fileExists(atPath: f.translatedPDF.path))
    }

    @Test("行内公式：上下标、希腊字母；价格不当成公式")
    func math() {
        #expect(InlineMath.plain(#"损失 $\alpha x_{t}$ 很小"#) == "损失 αxt 很小")
        #expect(InlineMath.runs("$x_{t}$").contains { $0.text == "t" && $0.level == -1 })
        #expect(InlineMath.runs("$x^2$").contains { $0.text == "2" && $0.level == 1 })
        #expect(InlineMath.plain("从 $5 涨到 $8") == "从 $5 涨到 $8")
    }

    @Test("扫描页：识别出的行高忽大忽小时，同一段不会被拆开")
    func steady() {
        func line(_ t: String, _ y: CGFloat, _ size: CGFloat, width: CGFloat = 240) -> PDFLayout.Line {
            PDFLayout.Line(page: 0, rect: CGRect(x: 50, y: y, width: width, height: size), text: t, size: size, order: Int(800 - y), guessed: true)
        }
        let lines = [line("We study the way that robots learn to use", 700, 8.5), line("tools from a small number of the examples in", 688, 10.5), line("the wild and we show that it works on many", 676, 7.5),
                     line("tasks (x° € R) that were not seen by the model", 664, 11.5), line("during training.", 652, 7, width: 60), line("2. Related Work", 625, 10, width: 80)]
        let l = PDFLayout.build(pages: [.init(size: CGSize(width: 340, height: 1000), scanned: true, kept: [])], lines: [lines])
        #expect(l.blocks.map(\.kind) == [.body, .heading])
        #expect(l.blocks.first?.text.hasSuffix("during training.") == true)
    }
}

@Suite("补充材料")
struct SupplementTests {
    @Test("附加、从旧位置搬过来、翻译、接进对照、删除和撤销")
    func lifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-supp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root), files = store.files(for: "p1"), fm = FileManager.default
        try fm.createDirectory(at: files.oldSupplementsDir, withIntermediateDirectories: true)
        SamplePaper.write(to: files.originalPDF)
        // 1.3 及以前的位置
        SamplePaper.write(to: files.oldSupplementsDir.appendingPathComponent("00000001-AAAA.pdf"))
        #expect(files.supplements.map(\.id) == ["00000001-AAAA"])
        store.migrateSupplements("p1")
        #expect(files.supplements.map(\.url.lastPathComponent) == ["supplement.00000001-AAAA.pdf"])
        #expect(!fm.fileExists(atPath: files.oldSupplementsDir.path))
        #expect(files.supplements.allSatisfy { SyncDocs.isDoc($0.url.lastPathComponent) && SyncDocs.isDoc($0.segments.lastPathComponent) && !SyncDocs.isDoc($0.translated.lastPathComponent) })

        let extra = root.appendingPathComponent("附录 B.pdf")
        // 内容要和已有的不一样，否则会被当成重复附加
        let page = try #require(PDFDocument(url: files.originalPDF)?.page(at: 0))
        let one = PDFDocument()
        one.insert(page, at: 0)
        #expect(one.write(to: extra))
        #expect(try store.addSupplement(extra, to: "p1") == 1)
        #expect(files.supplements.map(\.title) == ["补充材料 1", "补充材料：附录 B"])

        var cfg = PipelineConfig(typeset: TypesetOptions(fonts: .detectDefault()))
        cfg.useGlossary = false
        let ctx = PaperContext(title: "Small Agents", authors: [], abstract: "", categories: [])
        _ = try await TextModePipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { _, _ in FakeUnitTranslator() }, progress: { _ in }).run()
        #expect(try await SupplementTranslator.run(files: files, ctx: ctx, config: cfg, makeTranslator: { _, _ in FakeUnitTranslator() }, progress: { _ in }) == 2)
        #expect(SupplementTranslator.pending(files).isEmpty)
        #expect(files.supplementPDFs(translated: true).allSatisfy { $0.lastPathComponent.hasSuffix(".zh.pdf") })
        func blocks() throws -> [BilingualExporter.Block] { try JSONDecoder().decode(BilingualExporter.Payload.self, from: Data(contentsOf: files.bilingual)).blocks }
        #expect(try blocks().filter { $0.kind == "divider" }.count == 2)
        // 补充材料的段落没有编号，不会和正文的混
        #expect(try blocks().filter { $0.key?.hasPrefix("s:") == true }.allSatisfy { $0.id == nil })
        #expect(PaperText.withSupplements(files: files).contains("===== 补充材料：附录 B ====="))

        // 别的 Mac 同步来译文、本机没有中文 PDF：只排版，不翻译
        try fm.removeItem(at: files.supplements[1].translated)
        try? fm.removeItem(at: files.supplements[1].work)
        final class Used: @unchecked Sendable { var translated = false }
        let used = Used()
        #expect(try await SupplementTranslator.run(files: files, ctx: ctx, config: cfg, makeTranslator: { _, _ in used.translated = true; return FakeUnitTranslator() }, progress: { _ in }) == 1)
        #expect(!used.translated)

        let undo = try store.removeSupplement("00000002-" + files.supplements[1].id.dropFirst(9), from: "p1")
        #expect(files.supplements.count == 1)
        #expect(try blocks().filter { $0.kind == "divider" }.count == 1)
        undo()
        #expect(files.supplements.map(\.title) == ["补充材料 1", "补充材料：附录 B"] && files.supplements[1].isTranslated)
    }
}

@Suite("跨论文对话")
struct ChatAcrossTests {
    @Test("篇幅：短的给够，用不完的匀给长的，总数不超")
    func shares() {
        #expect(ChatContext.shares([100, 1000, 5000], room: 3100) == [100, 1000, 2000])
        #expect(ChatContext.shares([10, 20], room: 1000) == [10, 20])
        #expect(ChatContext.shares([], room: 10) == [])
        #expect(ChatContext.shares([500, 500], room: -5) == [0, 0])
    }

    @Test("带编号的出处")
    func numbered() {
        let q = SourceQuotes.numbered("[2] we fine-tune a model")
        #expect(q?.number == 2 && q?.text == "we fine-tune a model")
        #expect(SourceQuotes.numbered("we fine-tune [2] a model") == nil)
        #expect(SourceQuotes.numbered("[2]") == nil)
    }

    @Test("提示词：只有一篇时和以前一样；几篇时写明编号和没给全的部分")
    func prompt() {
        let c = PaperContext(title: "Main", authors: ["A"], abstract: "abs", categories: [])
        let one = Prompts.chatDeveloper(c, fullText: "body", history: [])
        #expect(!one.contains("一起参考的论文") && !one.contains("[编号]"))
        let many = Prompts.chatDeveloper(c, fullText: "body", others: [ChatPaper(number: 3, ctx: PaperContext(title: "Other", authors: [], abstract: "", categories: []), text: "other body", note: "只放了前面约 40%")], history: [])
        #expect(many.contains("===== [3] Other =====") && many.contains("只放了前面约 40%") && many.contains("<src>[编号] 原文</src>"))
    }

    @Test("旧的对话文件没有参考论文，照样读得出；移除过的论文还占着编号")
    func storage() throws {
        let old = try JSONDecoder().decode(ChatHistory.self, from: Data(#"{"messages":[]}"#.utf8))
        #expect(old.refs == nil)
        var h = ChatHistory()
        h.refs = [ChatReference(id: "a", off: true), ChatReference(id: "b")]
        #expect(try JSONDecoder().decode(ChatHistory.self, from: JSONEncoder().encode(h)).refs == h.refs)
    }
}
