import Foundation
import Testing
@testable import PaperCore

/// 每个测试用一个独立的临时文献库
private func tempLibrary() throws -> (LibraryStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = LibraryStore(root: root)
    store.prepare()
    return (store, root)
}

@Suite("文献库存储")
struct LibraryStoreTests {
    @Test("异步保存与同步保存按调用顺序落盘")
    func writeOrdering() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Paper(id: "local-a", origin: .local, title: "first")
        store.save(p)
        p.title = "second"
        try store.saveSync(p)
        store.flush()
        #expect(store.loadAllPapers().first?.title == "second")

        p.title = "third"
        try store.saveSync(p)
        p.title = "fourth"
        store.save(p)
        store.flush()
        #expect(store.loadAllPapers().first?.title == "fourth")
    }

    @Test("paper.json 损坏时从 .bak 恢复，并保留损坏文件")
    func recoverFromBackup() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Paper(id: "local-b", origin: .local, title: "v1")
        try store.saveSync(p)
        p.title = "v2"
        try store.saveSync(p)   // 第二次保存时把 v1 备份为 .bak
        let meta = store.files(for: p.id).metadata
        try Data("{ not json".utf8).write(to: meta)

        let result = store.loadLibrary()
        #expect(result.recovered == ["local-b"])
        #expect(result.unreadable.isEmpty)
        #expect(result.papers.first?.title == "v1")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: meta.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.hasPrefix("paper.json.corrupt-") })
    }

    @Test("没有备份的损坏文件：列为无法读取，不删除")
    func unreadableWithoutBackup() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let p = Paper(id: "local-c", origin: .local, title: "x")
        try store.saveSync(p)
        let meta = store.files(for: p.id).metadata
        try Data("garbage".utf8).write(to: meta)
        let result = store.loadLibrary()
        #expect(result.unreadable == ["local-c"])
        #expect(FileManager.default.fileExists(atPath: meta.path))
    }

    @Test("library.json 损坏且无备份：报告并移到一旁，避免被空数据覆盖")
    func corruptIndex() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{{{".utf8).write(to: store.indexURL)
        let result = store.loadLibrary()
        #expect(result.indexCorrupted)
        #expect(!FileManager.default.fileExists(atPath: store.indexURL.path))
    }
}

@Suite("标注解码")
struct AnnotationDecodingTests {
    @Test("单条坏数据不影响其它标注")
    func lenientList() throws {
        let json = """
        [{"id":"a","kind":"highlight","page":1,"rects":[],"colorHex":"#FFD84D","text":"ok","note":"","createdAt":"2026-01-01T00:00:00Z"},
         {"id":"b","kind":"some-new-kind","page":"oops"},
         42]
        """
        let list = try #require(PaperAnnotation.decodeList(Data(json.utf8)))
        #expect(list.map(\.id) == ["a", "b"])
        #expect(list[1].kind == .highlight)
        #expect(list[1].page == 0)
    }

    @Test("整体无法解析时返回 nil（调用方应保留原文件）")
    func notAList() {
        #expect(PaperAnnotation.decodeList(Data("{\"x\":1}".utf8)) == nil)
    }
}

@Suite("译文复用")
struct TranslationReuseTests {
    func unit(_ id: Int, _ source: String, _ translation: String? = nil) -> TransUnit {
        TransUnit(id: id, kind: .paragraph, source: source, translation: translation,
                  state: translation == nil ? .pending : .done, hash: StableHash.hex(source))
    }

    @Test("占位符重新编号后仍能复用，并换成新编号")
    func renumberedReuse() {
        let old = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$a$", "2": "$b$"],
                                    units: [unit(1, "Let [[M1]] and [[M2]] be numbers.", "设 [[M1]] 和 [[M2]] 为数。")])
        // 前文插入了一个新公式：同样的段落里编号变成了 M3、M4
        var new = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$z$", "3": "$a$", "4": "$b$"],
                                    units: [unit(1, "New [[M1]] here."), unit(2, "Let [[M3]] and [[M4]] be numbers.")])
        let reused = TranslationPipeline.reuseTranslations(from: old, into: &new, plain: false)
        #expect(reused == 1)
        #expect(new.units[1].translation == "设 [[M3]] 和 [[M4]] 为数。")
        #expect(new.units[0].state == .pending)
    }

    @Test("占位符内容变了（公式被修改）就不复用")
    func changedFormulaNotReused() {
        let old = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$a$"],
                                    units: [unit(1, "Let [[M1]] be a number.", "设 [[M1]] 为一个数。")])
        var new = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["5": "$a^2$"],
                                    units: [unit(1, "Let [[M5]] be a number.")])
        #expect(TranslationPipeline.reuseTranslations(from: old, into: &new, plain: false) == 0)
    }

    @Test("译文里出现映射之外的编号时放弃重编号")
    func renumberRejectsUnknown() {
        #expect(TranslationPipeline.renumber("[[M1]] 与 [[M9]]", map: [1: 3]) == nil)
        #expect(TranslationPipeline.renumber("[[M1]] 与 [[M2]]", map: [1: 3, 2: 4]) == "[[M3]] 与 [[M4]]")
    }
}

@Suite("其它")
struct MiscTests {
    @Test("稳定哈希跨进程一致")
    func stableHash() {
        #expect(StableHash.hex("abc", bytes: 4) == "ba7816bf")
    }

    @Test("Codex 错误分类：限流可重试，额度用尽不重试")
    func errorClassification() {
        #expect(CodexError.turnFailed("Rate limit reached, please retry").isRateLimited)
        #expect(!CodexError.turnFailed("Rate limit reached, please retry").isQuotaOrAuth)
        #expect(CodexError.turnFailed("You've hit your usage limit").isQuotaOrAuth)
        #expect(TranslationPipeline.isFatal(CodexError.turnFailed("You've hit your usage limit")))
        #expect(!TranslationPipeline.isFatal(CodexError.turnFailed("Rate limit reached")))
        #expect(!TranslationPipeline.isFatal(CodexError.stalled(240)))
    }
}

// MARK: - P1

import PDFKit
import CoreText

/// 用 CoreText 生成一份测试 PDF：每页若干段文字，自上而下排列
private func makePDF(_ pages: [[String]]) throws -> PDFDocument {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = try #require(CGDataConsumer(data: data))
    let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
    for paras in pages {
        ctx.beginPDFPage(nil)
        var y: CGFloat = 740
        for para in paras {
            let attr = NSAttributedString(string: para, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let fs = CTFramesetterCreateWithAttributedString(attr)
            let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil, CGSize(width: 500, height: 2000), nil)
            let path = CGPath(rect: CGRect(x: 56, y: y - size.height - 2, width: 500, height: size.height + 2), transform: nil)
            CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(), path, nil), ctx)
            y -= size.height + 40
        }
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return try #require(PDFDocument(data: data as Data))
}

@Suite("对照模式段落对齐")
struct AlignmentTests {
    @Test("从 LaTeX 中取出用于定位的文字")
    func needles() {
        #expect(PDFAligner.needle("We study \\textbf{robust} learning [[M1]] in noisy settings.") == "westudyrobustlearning")
        // 占位符、未知命令处断开，取第一段足够长的文字
        #expect(PDFAligner.needle("[[M1]] Hi \\method{} we propose a new approach to sampling") == "weproposeanewapproachtosampling")
        #expect(PDFAligner.needle("我们提出了一种新的采样方法，[[M1]] 并证明") == "我们提出了一种新的采样方法")
        #expect(PDFAligner.needle("[[M1]] [[M2]]") == nil)
    }

    @Test("在两份分页不同的 PDF 之间找到对应段落，并按段落映射位置")
    func alignAndMap() throws {
        let en = [
            "We study robust learning in noisy settings with many samples and few labels.",
            "Our method combines contrastive pretraining with a calibrated classifier head.",
            "Experiments on three benchmarks show consistent improvements over strong baselines.",
            "We further analyze failure cases and discuss limitations of the approach.",
        ]
        let zh = [
            "我们研究在样本众多而标签稀少的噪声环境中的鲁棒学习问题。",
            "我们的方法将对比预训练与经过校准的分类头结合起来。",
            "在三个基准上的实验表明该方法相对强基线有稳定的提升。",
            "我们进一步分析失败案例，并讨论该方法的局限性。",
        ]
        let original = try makePDF([[en[0], en[1]], [en[2], en[3]]])
        let translated = try makePDF([[zh[0]], [zh[1], zh[2]], [zh[3]]])
        let pairs = (0..<4).map { PDFAligner.Pair(unit: $0 + 1, source: en[$0], translation: zh[$0]) }
        let al = PDFAligner.align(original: original, translated: translated, pairs: pairs)
        try #require(al.anchors.count == 4)
        #expect(al.anchors.map(\.a.page) == [0, 0, 1, 1])
        #expect(al.anchors.map(\.b.page) == [0, 1, 1, 2])
        // 原文第 3 段的位置映射到中文第 3 段
        let third = al.anchors[2]
        #expect(abs(al.map(third.a.position, from: .a) - third.b.position) < 0.001)
        #expect(abs(al.map(third.b.position, from: .b) - third.a.position) < 0.001)
        // 映射单调、端点合理
        #expect(al.map(0, from: .a) == 0)
        var last = -1.0
        for k in 0...40 {
            let v = al.map(Double(k) / 20, from: .a)
            #expect(v >= last)
            last = v
        }
        #expect(last < Double(al.pageCountB))
        // 点击原文第 2 段中间：对应锚点是第 2 段
        let second = al.anchors[1].a
        #expect(al.anchor(containingPage: second.page, offset: second.offset + 0.01, x: 0.5, side: .a)?.unit == 2)
    }

    @Test("双栏：滚动只用纵向单调的锚点，点击按“页 → 栏 → 位置”的阅读顺序定位")
    func twoColumn() {
        func spot(_ page: Int, _ y: Double, _ x: Double) -> PDFAlignment.Spot { .init(page: page, offset: y, x: x, location: 0, length: 1) }
        // 左栏 3 段、右栏 2 段（右栏的开头在纵向上“回跳”）
        let anchors: [PDFAlignment.Anchor] = [
            .init(unit: 1, a: spot(0, 0.1, 0.1), b: spot(0, 0.1, 0.1)),
            .init(unit: 2, a: spot(0, 0.4, 0.1), b: spot(0, 0.5, 0.1)),
            .init(unit: 3, a: spot(0, 0.7, 0.1), b: spot(1, 0.1, 0.1)),
            .init(unit: 4, a: spot(0, 0.15, 0.55), b: spot(1, 0.4, 0.1)),
            .init(unit: 5, a: spot(0, 0.6, 0.55), b: spot(1, 0.8, 0.1)),
        ]
        let al = PDFAlignment(anchors: anchors, pageCountA: 1, pageCountB: 2)
        let chainA = al.scrollAnchors.map(\.a.position)
        #expect(chainA == chainA.sorted())
        #expect(al.scrollAnchors.count >= 3)
        // 点在右栏中部 → 第 4 段；点在左栏底部 → 第 3 段
        #expect(al.anchor(containingPage: 0, offset: 0.3, x: 0.7, side: .a)?.unit == 4)
        #expect(al.anchor(containingPage: 0, offset: 0.8, x: 0.2, side: .a)?.unit == 3)
        // 在中文 PDF（单栏）第 2 页中部 → 第 4 段
        #expect(al.anchor(containingPage: 1, offset: 0.5, x: 0.9, side: .b)?.unit == 4)
    }
}

@Suite("筛选与智能分类")
struct FilterTests {
    func paper(year: Int?, status: ReadingStatus = .unread, translated: Bool = false, rating: Int = 0, starred: Bool = false) -> Paper {
        var p = Paper(id: UUID().uuidString, origin: .local, title: "t")
        if let year { p.published = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 6, day: 1)) }
        p.status = status
        p.translation.status = translated ? .done : .none
        p.rating = rating
        p.starred = starred
        return p
    }

    @Test("各项条件")
    func matches() {
        var f = PaperFilter()
        #expect(f.isEmpty && f.matches(paper(year: nil)))
        f.yearFrom = 2023
        #expect(!f.matches(paper(year: 2022)) && f.matches(paper(year: 2024)) && !f.matches(paper(year: nil)))
        f.yearTo = 2024
        #expect(!f.matches(paper(year: 2025)))
        f = PaperFilter()
        f.statuses = [.reading, .finished]
        #expect(!f.matches(paper(year: nil)) && f.matches(paper(year: nil, status: .reading)))
        f = PaperFilter()
        f.translated = .no
        #expect(f.matches(paper(year: nil)) && !f.matches(paper(year: nil, translated: true)))
        f = PaperFilter()
        f.minRating = 4
        f.starredOnly = true
        #expect(!f.matches(paper(year: nil, rating: 5)) && f.matches(paper(year: nil, rating: 4, starred: true)))
        #expect(f.summary == ["4 星以上", "收藏"])
    }

    @Test("智能分类：搜索词 + 筛选，旧数据缺字段也能读")
    func smart() throws {
        var f = PaperFilter()
        f.translated = .yes
        let sc = SmartCollection(name: "s", query: "diffusion  model", filter: f)
        var p = paper(year: 2024, translated: true)
        p.title = "Diffusion Model Distillation"
        #expect(sc.matches(p, blob: p.searchBlob))
        p.translation.status = .none
        #expect(!sc.matches(p, blob: p.searchBlob))
        let decoded = try JSONDecoder().decode(LibraryIndex.self, from: Data(#"{"version":1,"collections":[],"smartCollections":[{"name":"x"}]}"#.utf8))
        #expect(decoded.smartCollections.first?.name == "x")
        #expect(decoded.smartCollections.first?.filter.isEmpty == true)
    }
}

@Suite("笔记页码链接")
struct NoteLinkTests {
    @Test("“第 N 页”变成链接，代码块里不变")
    func linkify() {
        let md = "> 摘录\n> —— 第 3 页\n\n（第 12 页（中文 PDF））\n```\n第 5 页\n```"
        let out = NoteLinks.linkify(md)
        #expect(out.contains("[第 3 页](pr-page:original:3)"))
        #expect(out.contains("[第 12 页（中文 PDF）](pr-page:translated:12)"))
        #expect(out.contains("```\n第 5 页\n```"))
        #expect(NoteLinks.parse("pr-page:translated:12")! == ("translated", 12))
        #expect(NoteLinks.parse("pr-page:original:0") == nil)
    }
}

// MARK: - 网页导入

@Suite("网页导入")
struct WebImportTests {
    static let sampleJSON = #"""
    {"url":"https://example.com/blog/report","title":"Report X: Understand More","subtitle":"A subtitle here","authors":["Example Team"],
     "date":"2026-11-23T08:00:00.000Z","siteName":"example.com","description":"","bibtex":"","pdfURL":"","arxivId":"","lang":"en",
     "blocks":[
      {"k":"fig","img":"https://example.com/a.png","video":"https://example.com/v.mp4","caption":"Demo video of the robot."},
      {"k":"h","level":2,"text":"Introduction"},
      {"k":"p","text":"We study robust learning with many robots and few labels in the real world."},
      {"k":"li","text":"First contribution of the work."},
      {"k":"fig","link":"https://example.com/chart.html","caption":"Interactive scaling chart."},
      {"k":"code","text":"pip install x"},
      {"k":"table","text":"A | B\n1 | 2","caption":"Results table."},
      {"k":"p","text":"12.5"},
      {"k":"h","level":2,"text":"References"},
      {"k":"li","text":"Some paper (2025)","ref":true},
      {"k":"newkind","text":"unknown block kinds are kept as text"}
     ]}
    """#

    func doc() throws -> WebDocument { try JSONDecoder().decode(WebDocument.self, from: Data(Self.sampleJSON.utf8)) }

    @Test("解析提取结果、需要翻译的内容、引用信息")
    func model() throws {
        let d = try doc()
        #expect(d.bibtex == nil && d.pdfURL == nil && d.arxivId == nil)
        #expect(d.publishedDate != nil)
        let keys = d.translatableItems.map(\.key)
        // 标题、副标题、视频说明、标题、段落、列表项、图注、表注、“References” 标题；不含代码、表格内容、纯数字、参考文献条目
        #expect(keys == ["title", "subtitle", "c0", "t1", "t2", "t3", "c4", "c6", "t8"])
        #expect(d.citation.contains("@misc{") && d.citation.contains("url = {https://example.com/blog/report}"))
        #expect(d.fullText.contains("## Introduction"))
    }

    @Test("链接规范化：去掉跟踪参数与锚点，ID 稳定")
    func urls() {
        let u = WebURL.normalize("https://x2robot.com/blogs/wall-oss-1-en/?utm_source=chatgpt.com#top")
        #expect(u?.absoluteString == "https://x2robot.com/blogs/wall-oss-1-en/")
        #expect(WebURL.normalize("example.com/a?id=3&utm_medium=x")?.absoluteString == "https://example.com/a?id=3")
        #expect(WebURL.normalize("not a url") == nil)
        #expect(WebURL.paperId(for: u!) == WebURL.paperId(for: WebURL.normalize("https://x2robot.com/blogs/wall-oss-1-en/?utm_source=x")!))
    }

    /// 生成一张测试用的 PNG 图片
    func writePNG(to url: URL) throws {
        let ctx = try #require(CGContext(data: nil, width: 400, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 240))
        let img = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test("排成原文 PDF 与中文 PDF：分页、图片、文字可提取")
    func render() throws {
        var d = try doc()
        // 加长正文，确保跨页
        for k in 0..<40 { d.blocks.insert(.init(k: "p", text: "Paragraph \(k) about calibrated contrastive learning under label noise, repeated to fill the page with enough text for pagination."), at: 3) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-web-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try writePNG(to: dir.appendingPathComponent("0.png"))
        d.blocks[0].image = "0.png"
        let en = dir.appendingPathComponent("en.pdf")
        let pages = try WebPDFRenderer.render(d, imagesDir: dir, to: en)
        #expect(pages >= 2)
        let enDoc = try #require(PDFDocument(url: en))
        #expect(enDoc.pageCount == pages)
        #expect(enDoc.string?.contains("Report X: Understand More") == true)
        #expect(enDoc.string?.contains("Paragraph 39") == true)

        let zh = dir.appendingPathComponent("zh.pdf")
        try WebPDFRenderer.render(d, imagesDir: dir, translations: ["title": "报告 X：理解更多", "t\(1 + 40)": "引言"], to: zh)
        let zhText = try #require(PDFDocument(url: zh)?.string)
        #expect(zhText.contains("报告 X：理解更多"))
        #expect(zhText.contains("引言"))
    }

    @Test("网页文章的翻译流程：双语对照 + 中文 PDF + 分段文件")
    func pipeline() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-webpipe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = PaperFiles(dir: dir)
        try FileManager.default.createDirectory(at: files.webImagesDir, withIntermediateDirectories: true)
        var d = try doc()
        try writePNG(to: files.webImagesDir.appendingPathComponent("0.png"))
        d.blocks[0].image = "0.png"
        try d.save(to: files.webDocument)
        try WebPDFRenderer.render(d, imagesDir: files.webImagesDir, to: files.originalPDF)

        var cfg = PipelineConfig(typeset: TypesetOptions(fonts: CJKFontSet.detectDefault()))
        cfg.useGlossary = false
        let pipeline = TextModePipeline(files: files, ctx: PaperContext(title: d.title, authors: d.authors, abstract: "", categories: []),
                                        config: cfg, makeTranslator: { _, _ in FakeUnitTranslator() }, progress: { _ in })
        let outcome = try await pipeline.run()
        #expect(outcome.total == 9 && outcome.failed == 0)
        #expect(outcome.pdf != nil)
        #expect(outcome.titleZh == "【译文】Report X: Understand More")
        let zhText = try #require(PDFDocument(url: files.translatedPDF)?.string)
        #expect(zhText.contains("【译文】We study robust learning"))
        let bilingual = try String(contentsOf: files.bilingual, encoding: .utf8)
        #expect(bilingual.contains("\"kind\":\"img\"") && bilingual.contains("\"kind\":\"video\"") && bilingual.contains("\"kind\":\"code\""))
        #expect(bilingual.contains("\"kind\":\"ref\""))
        #expect(FileManager.default.fileExists(atPath: files.segments.path))
    }
}

@Suite("领域追踪")
struct RadarTests {
    @Test("关键词匹配：连字符、复数、缩写整词、中文、排除词")
    func matcher() {
        let m = TopicMatcher(keywords: ["vision-language-action", "VLA", "world action model", "robot policy", "具身智能"], excludes: ["autonomous driving"])
        #expect(m.matches("A Vision Language Action model") == ["vision-language-action"])
        #expect(m.matches("Scaling VLAs to 500B") == ["VLA"])
        #expect(m.matches("VLAD descriptors for retrieval").isEmpty)
        #expect(m.matches("Looped World-Action Models") == ["world action model"])
        #expect(m.matches("Generalist robot policies") == ["robot policy"])
        #expect(m.matches("面向具身智能的大模型") == ["具身智能"])
        #expect(m.excluded("End-to-end Autonomous Driving with VLA"))
        // 标题命中 3 分，正文命中 1 分且最多 4 分
        let (s, matched) = m.score(title: "HOG-WAM world action model", body: "VLA vision-language-action robot policy")
        #expect(s == 3 + 3)
        #expect(matched.count == 4)
    }

    @Test("arXiv 查询由关键词和分类生成，中文关键词不参与")
    func arxivQuery() {
        let t = ResearchTopic(name: "x", keywords: ["world action model", "VLA", "具身"], arxivCategories: ["cs.RO", "cs.AI"])
        #expect(t.arxivSearchQuery == #"(abs:"world action model" OR abs:VLA) AND (cat:cs.RO OR cat:cs.AI)"#)
        var c = t
        c.arxivQuery = "ti:WAM"
        #expect(c.arxivSearchQuery == "ti:WAM")
        #expect(ResearchTopic(name: "y", keywords: ["具身"]).arxivSearchQuery == nil)
    }

    @Test("方向配置缺字段时用默认值，旧数据不丢")
    func lenientTopic() throws {
        let json = #"{"id":"t1","name":"VLA","keywords":["VLA"],"days":500}"#
        let t = try JSONDecoder().decode(ResearchTopic.self, from: Data(json.utf8))
        #expect(t.name == "VLA" && t.useArxiv && t.useHFDaily && t.picks == 12 && t.days == 90)
        #expect(ResearchTopic.defaults.count == 3)
        let data = try JSONEncoder().encode(ResearchTopic.defaults)
        #expect(try JSONDecoder().decode([ResearchTopic].self, from: data).map(\.id) == ResearchTopic.defaults.map(\.id))
    }

    @Test("RSS 与 Atom 解析")
    func feeds() {
        let rss = """
        <?xml version="1.0"?><rss version="2.0"><channel><title>Blog</title>
        <item><title><![CDATA[Introducing GPT-9]]></title><link>https://openai.com/index/gpt-9</link>
        <description><![CDATA[<p>Our <b>best</b> model &amp; more.</p>]]></description><pubDate>Tue, 24 Nov 2026 13:00:00 GMT</pubDate></item>
        <item><title>No date</title><link>/relative/post</link></item>
        </channel></rss>
        """
        let r = FeedParser.parse(Data(rss.utf8), base: URL(string: "https://openai.com/news/rss.xml")!)
        #expect(r.count == 2)
        #expect(r[0].title == "Introducing GPT-9" && r[0].summary == "Our best model & more.")
        #expect(r[0].date != nil)
        #expect(r[1].link == "https://openai.com/relative/post" && r[1].date == nil)
        let atom = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Q</title>
        <entry><title>Qwen4 release</title><link rel="alternate" href="https://qwen.ai/blog/qwen4"/><link rel="enclosure" href="https://x/y.png"/>
        <updated>2026-11-20T08:00:00Z</updated><summary>We release Qwen4.</summary><author><name>Qwen Team</name></author></entry></feed>
        """
        let a = FeedParser.parse(Data(atom.utf8), base: URL(string: "https://qwen.ai/feed.xml")!)
        #expect(a.count == 1)
        #expect(a[0].link == "https://qwen.ai/blog/qwen4" && a[0].authors == ["Qwen Team"] && a[0].date != nil)
    }

    @Test("新闻列表网页：只取同一栏目的文章链接，第一个够长的文字当标题")
    func pageLinks() {
        let html = """
        <a href="/news/announcements">Announcements</a>
        <a href="/news/claude-9"><span>Product</span><h3>Introducing Claude 9 and the new agent SDK</h3><p>Today we are releasing Claude 9, our most capable model so far with much better coding.</p><time>Nov 24, 2026</time></a>
        <a href="https://other.com/news/x">Some other site article title here</a>
        <a href="/careers">Join us at the company</a>
        <a href="/news/claude-9#top">Introducing Claude 9 and the new agent SDK</a>
        """
        let links = RadarSources.extractLinks(html: html, page: URL(string: "https://www.anthropic.com/news")!)
        #expect(links.count == 1)
        #expect(links[0].url == "https://www.anthropic.com/news/claude-9")
        #expect(links[0].title == "Introducing Claude 9 and the new agent SDK")
        #expect(links[0].summary.hasPrefix("Today we are releasing"))
        #expect(links[0].date.map { RadarSources.dayFormatter.string(from: $0) } == "2026-11-24")
        #expect(RadarSources.titleFromSlug("https://a.com/news/claude-frontier-academy") == "Claude frontier academy")
    }

    @Test("同一次发布的模型版本合并成一条")
    func modelVariants() {
        let d = Date()
        func m(_ id: String, _ likes: Int) -> RadarSources.HFModel { .init(id: id, likes: likes, downloads: 10, created: d, pipeline: nil, variants: []) }
        let g = RadarSources.groupVariants([m("org/Kimi-K4-Instruct", 50), m("org/Kimi-K4", 900), m("org/Kimi-K4-FP8", 30),
                                            m("org/Qwen5-VL-8B-Instruct", 5), m("org/Qwen5-VL-32B", 7), m("org/MiniMax-H3-Image-PE", 3),
                                            m("org/MiniMax-H3-Image", 100)])
        #expect(g.count == 3)
        let kimi = g.first { $0.id == "org/Kimi-K4" }
        #expect(kimi?.likes == 900 && kimi?.variants.count == 2)
        #expect(g.contains { $0.id.hasPrefix("org/Qwen5-VL") && $0.variants.count == 1 })
        #expect(g.contains { $0.id == "org/MiniMax-H3-Image" && $0.variants == ["org/MiniMax-H3-Image-PE"] })
    }

    @Test("清理 arXiv 摘要里的 LaTeX 标记")
    func latex() {
        #expect(RadarSources.stripLatex(#"We introduce \textbf{WorldLeague} with \emph{60 tasks}, 71.8\% of runs"#) == "We introduce WorldLeague with 60 tasks, 71.8% of runs")
        #expect(RadarSources.stripLatex("RoboEvo$^2$ and M$^{2}$AdaptVLA") == "RoboEvo² and M²AdaptVLA")
        #expect(RadarSources.stripLatex(#"$\pi_0$ policy"#) == "π₀ policy")
        #expect(RadarSources.stripLatex("$π_0$: A Vision-Language-Action Flow Model") == "π₀: A Vision-Language-Action Flow Model")
        #expect(RadarSources.stripLatex(#"$\pi_{0.5}$ and $x_{ij}$"#) == "π_0.5 and x_ij")
        #expect(RadarSources.stripLatex("plain text") == "plain text")
    }

    @Test("HF 每日论文解析")
    func hfDaily() {
        let json = #"[{"paper":{"id":"2611.25595","title":"LoopedWAM:\n Looped World Action Models","summary":"We  propose.","upvotes":5,"authors":[{"name":"A"},{"name":"B"}],"publishedAt":"2026-11-18T19:00:00.000Z","ai_keywords":["World Action Models"]},"organization":{"name":"x","fullname":"X Lab"}}]"#
        let r = RadarSources.parseHFDaily(Data(json.utf8))
        #expect(r.count == 1)
        #expect(r[0].title == "LoopedWAM: Looped World Action Models" && r[0].summary == "We propose." && r[0].authors == ["A", "B"])
        #expect(r[0].org == "X Lab" && r[0].published != nil && r[0].keywords == ["World Action Models"])
    }

    func paper(_ id: String, _ title: String, upvotes: Int? = nil, authors: [String] = []) -> RadarItem {
        var it = RadarItem(id: RadarItem.id(arxiv: id), kind: .paper, title: title, url: "https://arxiv.org/abs/\(id)", source: "arXiv")
        it.arxivId = id
        it.upvotes = upvotes
        it.authors = authors
        it.date = Date()
        return it
    }

    @Test("打分：去掉文献库里已有的和不感兴趣的，热度与作者加分")
    func ranking() {
        let topic = ResearchTopic(name: "VLA", keywords: ["VLA", "world action model"], days: 14)
        let cands: [RadarEngine.Candidate] = [
            .init(item: paper("1", "A VLA model")),
            .init(item: paper("2", "A VLA model with many likes", upvotes: 120)),
            .init(item: paper("3", "VLA already in library")),
            .init(item: paper("4", "VLA dismissed")),
            .init(item: paper("5", "World action model by a known author", authors: ["Chelsea Finn"])),
        ]
        let lib = RadarLibraryContext(arxivIds: ["3"], urls: [], authors: ["chelsea finn"])
        let (ranked, skipped) = RadarEngine.rank(cands, topic: topic, library: lib, exclude: [RadarItem.id(arxiv: "4")], now: Date())
        #expect(skipped == 1)
        #expect(ranked.map(\.arxivId) == ["2", "5", "1"])
        #expect(ranked[0].reason?.contains("120 赞") == true)
        #expect(ranked[1].reason?.contains("Chelsea Finn") == true)
    }

    @Test("规则精选给文章 / 新模型留名额")
    func quota() {
        var items = (0..<20).map { i -> RadarItem in var p = paper("p\(i)", "paper \(i)"); p.score = 20 - Double(i); return p }
        for i in 0..<4 {
            var post = RadarItem(id: "url:\(i)", kind: .post, title: "Introducing model \(i)", url: "https://x.com/\(i)", source: "Blog")
            post.score = 5 - Double(i) * 0.1
            items.append(post)
        }
        let picks = RadarEngine.ruleBasedPicks(items, count: 12)
        #expect(picks.count == 12)
        #expect(picks.filter { $0.kind == .post }.count == 4)
        let cands = RadarEngine.curationCandidates(items, limit: 15)
        #expect(cands.count == 15 && cands.filter { $0.kind == .post }.count == 4)
    }

    @Test("AI 精选结果：低分丢弃、联网补充去重、解析容错")
    func curation() throws {
        let cands = [paper("1", "A"), paper("2", "B"), paper("3", "C")]
        let text = """
        好的，结果如下：
        ```json
        {"overview":"VLA 在扩大规模。","picks":[{"index":1,"score":5,"titleZh":"乙","tldr":"做了 B。","reason":"很重要"},
        {"index":0,"score":2,"titleZh":"甲","tldr":"","reason":""},{"index":9,"score":5,"titleZh":"越界","tldr":"","reason":""},
        {"index":1,"score":4,"titleZh":"重复","tldr":"","reason":""}],
        "extra":[{"title":"Claude 9","url":"https://www.anthropic.com/news/claude-9?utm_source=x","source":"Anthropic","date":"2026-11-24","tldr":"新模型","reason":"大厂发布"},
        {"title":"dup","url":"https://arxiv.org/abs/3","source":"arXiv","date":"","tldr":"","reason":""}]}
        ```
        """
        let r = try #require(Prompts.parseRadar(text))
        #expect(r.overview == "VLA 在扩大规模。")
        let out = RadarEngine.applyCuration(r, candidates: cands, library: RadarLibraryContext(), exclude: [], limit: 10)
        #expect(out.map(\.id) == [RadarItem.id(arxiv: "2"), "url:https://www.anthropic.com/news/claude-9"])
        #expect(out[0].titleZh == "乙" && out[0].aiScore == 5 && out[0].reason == "很重要")
        let claude = try #require(out.first { $0.kind == .post })
        #expect(claude.url == "https://www.anthropic.com/news/claude-9" && claude.aiScore == 4 && claude.date != nil)
        // 候选里已经有的 arXiv 论文（3 号不在 picks 里，但在候选中）不作为补充重复加入
        #expect(!out.contains { $0.arxivId == "3" })
    }

    @Test("新一轮精选替换旧推荐，保留稍后读和已加入")
    func merge() {
        var st = TopicState()
        var a = paper("1", "A"); a.status = .later
        var b = paper("2", "B"); b.status = .new; b.seen = true
        var c = paper("3", "C"); c.status = .added
        let d = paper("4", "D")
        st.items = [a, b, c, d]
        st.merge(picks: [paper("2", "B"), paper("5", "E"), paper("1", "A again")])
        #expect(st.items.map(\.arxivId) == ["2", "5", "1", "3"])
        #expect(st.items[0].seen)
        #expect(st.items.first { $0.arxivId == "1" }?.status == .later)
        #expect(st.unseenCount == 1)
    }

    @Test("领域追踪数据保存在文献库的 radar 目录")
    func store() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-radar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let s = RadarStore(libraryRoot: root)
        #expect(s.loadTopics().count == 3)
        var t = ResearchTopic.defaults[1]
        t.days = 7
        s.saveTopics([t])
        #expect(s.loadTopics().map(\.days) == [7])
        var st = TopicState()
        st.items = [paper("1", "A")]
        st.summary = "## 综述"
        s.saveState(st, for: t.id)
        let back = s.loadState(t.id)
        #expect(back.items.count == 1 && back.summary == "## 综述")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("radar/\(t.id).json").path))
    }
}

@Suite("中文字体注入")
struct CJKFontInjectTests {
    let fonts = CJKFontSet(main: "Songti SC", mainBold: "Songti SC Bold", italic: "Kaiti SC", sans: "PingFang SC", sansBold: "PingFang SC Semibold", mono: "STHeiti")

    @Test func injectGuardsFontDefaults() {
        let tex = "\\documentclass{article}\n\\begin{document}\nx\n\\end{document}\n"
        let out = LatexInjector.inject(tex, engine: .xelatex, options: TypesetOptions(fonts: fonts))
        let save = out.range(of: "\\clist_gclear:N \\g__fontspec_default_fontopts_clist")
        let ctex = out.range(of: "]{ctex}")
        let mono = out.range(of: "\\setCJKmonofont{STHeiti}")
        let load = out.range(of: "\\setbox0=\\hbox{\\sffamily 中\\ttfamily 中}")
        let restore = out.range(of: "\\clist_gset_eq:NN \\g__fontspec_default_fontopts_clist \\g__paperreader_fontopts_clist")
        #expect(save != nil && ctex != nil && mono != nil && load != nil && restore != nil)
        if let save, let ctex, let mono, let load, let restore {
            #expect(save.lowerBound < ctex.lowerBound && ctex.lowerBound < mono.lowerBound && mono.lowerBound < load.lowerBound && load.lowerBound < restore.lowerBound)
        }
        let fandol = LatexInjector.inject(tex, engine: .xelatex, options: TypesetOptions(fonts: .fandol))
        #expect(fandol.contains("fontset=fandol") && fandol.contains("\\g__paperreader_fontopts_clist"))
        #expect(!LatexInjector.inject(tex, engine: .pdflatex, options: TypesetOptions(fonts: fonts)).contains("fontopts"))
    }

    @Test func pdftexOnlySettingsUnderXeLaTeX() {
        // WorldLeague 的写法：\documentclass 之前就设置 \pdfminorversion；axessibility 在 XeLaTeX 下也会用 \pdfglyphtounicode
        let tex = "\\pdfminorversion=7\\relax\n\\pdfoutput=1 % for arXiv\n\\documentclass{article}\n\\AddToHook{package/axessibility/after}{\\pdfminorversion=7\\relax}\n\\begin{document}\nx\n\\end{document}\n"
        let x = LatexInjector.inject(tex, engine: .xelatex, options: TypesetOptions(fonts: fonts))
        #expect(x.hasPrefix("%% ===== PaperReader：XeLaTeX 下补上 pdfTeX"))
        #expect(x.contains("\\ifdefined\\pdfglyphtounicode\\else\\def\\pdfglyphtounicode#1#2{}\\fi"))
        #expect(!x.contains("\\pdfminorversion=7\\relax\n\\documentclass"))   // 单独一行的设置删掉
        #expect(!x.contains("\\pdfoutput=1"))
        #expect(x.contains("{\\pdfminorversion=7\\relax}"))                        // 宏里的留着，靠补上的定义
        #expect(!x.contains("\\newcount\\pdfoutput"))
        let p = LatexInjector.inject(tex, engine: .pdflatex, options: TypesetOptions(fonts: fonts))
        #expect(!p.contains("XeLaTeX 下补上") && p.hasPrefix("\\pdfminorversion=7\\relax"))
    }

    @Test func detectsFailedCJKFonts() {
        // 真实日志片段（XCharter 设置了 Extension=.otf 后），含 79 字符硬换行
        let log = """
        ./main.tex:6: Package fontspec Error: 
        (fontspec)                The font "Songti SC" cannot be found; this may be
        (fontspec)                but usually is not a fontspec bug.
        ./main.tex:348: Font TU/SongtiSC(0)/b/n/9="[Songti SC Bold.otf]/OT" at 9.0pt no
        t loadable: Metric (TFM) file or installed font not found.
        ./main.tex:851: Font TU/SongtiSC(0)/m/it/9="[Kaiti SC.otf]/OT" at 9.0pt not loa
        dable: Metric (TFM) file or installed font not found.
        ./main.tex:900: Font TU/lmr/m/n/10="[MyLatin.otf]/OT" at 10.0pt not loadable: Metric (TFM) file or installed font not found.
        The font "Some Paper Font" cannot be found
        """
        #expect(CJKDoctor.failedCJKFonts(in: log, fonts: fonts) == ["Kaiti SC", "Songti SC", "Songti SC Bold"])
        #expect(CJKDoctor.failedCJKFonts(in: "Output written on main.pdf (3 pages).", fonts: fonts).isEmpty)
        #expect(CJKDoctor.failedCJKFonts(in: "The font \"FandolSong-Regular\" cannot be found", fonts: .fandol) == ["FandolSong-Regular"])

        let errors = LatexCompiler.parseErrors(log, mainName: "main.tex")
        let fontErrors = errors.filter { CJKDoctor.isFontLoadError($0.message, fonts: fonts) }
        #expect(fontErrors.compactMap(\.line) == [6, 348, 851])
        #expect(!CJKDoctor.isFontLoadError("main.tex:12: Undefined control sequence.\nl.12 \\foo 中文", fonts: fonts))
    }
}

@Suite("文件夹")
struct FolderTests {
    /// 机器人(VLA(π 系列), 仿真)、大模型
    func sample() -> LibraryIndex {
        var ix = LibraryIndex()
        ix.collections = [
            PaperCollection(id: "llm", name: "大模型", order: 1),
            PaperCollection(id: "robot", name: "机器人", order: 0),
            PaperCollection(id: "sim", name: "仿真", order: 1, parentId: "robot"),
            PaperCollection(id: "vla", name: "VLA", order: 0, parentId: "robot"),
            PaperCollection(id: "pi", name: "π 系列", order: 0, parentId: "vla"),
        ]
        return ix
    }

    func paper(_ id: String, _ folders: [String], year: Int? = nil, category: String? = nil) -> Paper {
        var p = Paper(id: id, origin: .arxiv, title: id)
        p.collections = folders
        p.primaryCategory = category
        if let year { p.published = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 6, day: 15)) }
        return p
    }

    @Test("旧的 library.json（没有上级字段）照常读取，都在顶层")
    func legacyIndex() throws {
        let json = ##"{"version":1,"collections":[{"id":"a","name":"待精读","icon":"bookmark","colorHex":"#E5609B","order":0},{"id":"b","name":"我的方向","icon":"brain","colorHex":"#5B7CFA","order":1}],"tagColors":{}}"##
        let ix = try JSONDecoder().decode(LibraryIndex.self, from: Data(json.utf8))
        #expect(ix.folderTree().map(\.id) == ["a", "b"])
        #expect(ix.folderTree().allSatisfy { $0.depth == 0 && !$0.hasChildren })
        // 写出再读回，嵌套关系保留
        var nested = ix
        nested.moveFolder("b", into: "a")
        let back = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(nested))
        #expect(back.folderPath("b") == "待精读 / 我的方向")
    }

    @Test("树的顺序、层级、收起、路径和范围")
    func tree() {
        let ix = sample()
        #expect(ix.folderTree().map(\.id) == ["robot", "vla", "pi", "sim", "llm"])
        #expect(ix.folderTree().map(\.depth) == [0, 1, 2, 1, 0])
        #expect(ix.folderTree(collapsed: ["vla"]).map(\.id) == ["robot", "vla", "sim", "llm"])
        #expect(ix.folderTree(collapsed: ["vla"])[1].hasChildren)
        #expect(ix.folderPath("pi") == "机器人 / VLA / π 系列")
        #expect(ix.folderScope("vla") == ["vla", "pi"])
    }

    @Test("上级丢失或互相包含时仍然看得到每个文件夹")
    func brokenParents() {
        var ix = sample()
        ix.collections[0].parentId = "不存在"
        ix.collections[1].parentId = "pi"   // robot → pi → vla → robot
        #expect(Set(ix.folderTree().map(\.id)) == ["llm", "robot", "sim", "vla", "pi"])
        #expect(ix.folderTree().count == 5)
    }

    @Test("移动：不能移进自己的下级；同级内排序")
    func move() {
        var ix = sample()
        ix.moveFolder("robot", into: "pi")
        #expect(ix.folderParent("robot") == nil)
        ix.moveFolder("sim", into: "robot", before: "vla")
        #expect(ix.folderChildren(of: "robot").map(\.id) == ["sim", "vla"])
        ix.moveFolder("llm", into: nil, before: "robot")
        #expect(ix.folderChildren(of: nil).map(\.id) == ["llm", "robot"])
        ix.moveFolder("pi", into: nil)
        #expect(ix.folderChildren(of: nil).map(\.id) == ["llm", "robot", "pi"])
    }

    @Test("删除文件夹：子文件夹移到上一级")
    func remove() {
        var ix = sample()
        #expect(ix.removeFolder("vla") == "robot")
        #expect(ix.folderChildren(of: "robot").map(\.id) == ["pi", "sim"])
        #expect(ix.removeFolder("robot") == nil)
        #expect(ix.folderChildren(of: nil).map(\.id) == ["pi", "sim", "llm"])
    }

    @Test("列表分组：每篇只出现一次，组内保持顺序，未归类放最后")
    func grouping() {
        let ix = sample()
        let ps = [paper("1", ["llm", "pi"]), paper("2", []), paper("3", ["pi"]), paper("4", ["已删除的"]), paper("5", ["robot"])]
        let g = PaperGrouping.folder.groups(ps, index: ix)
        #expect(g.map(\.title) == ["机器人", "机器人 / VLA / π 系列", "未归类"])
        #expect(g.map { $0.papers.map(\.id) } == [["5"], ["1", "3"], ["2", "4"]])
        #expect(g.flatMap(\.papers).count == ps.count)
        // 正在看“大模型”时，1 归到大模型
        #expect(PaperGrouping.folder.groups([ps[0]], index: ix, scope: "llm").map(\.title) == ["大模型"])
        let y = PaperGrouping.year.groups([paper("a", [], year: 2024), paper("b", []), paper("c", [], year: 2026)], index: ix)
        #expect(y.map(\.title) == ["2026", "2024", "年份未知"])
        let c = PaperGrouping.category.groups([paper("a", []), paper("b", [], category: "cs.CV"), paper("c", [], category: "cs.RO"), paper("d", [], category: "cs.RO")], index: ix)
        #expect(c.map(\.title) == ["cs.RO", "cs.CV", "其他（网页、本地文件）"])
    }

    @Test("自动归类：沿用已有文件夹（不分大小写），只新建缺的，子文件夹沿用上级颜色")
    func ensureFolder() {
        var ix = sample()
        let a = ix.ensureFolder(["机器人", "vla"])
        #expect(a.id == "vla" && a.created.isEmpty)
        let b = ix.ensureFolder(["机器人", "世界模型"], palette: ["#111111"])
        #expect(b.created.count == 1 && ix.folderPath(b.id!) == "机器人 / 世界模型")
        #expect(ix.collections.first { $0.id == b.id }?.colorHex == ix.collections.first { $0.id == "robot" }?.colorHex)
        let c = ix.ensureFolder(["HOI", "零样本"], palette: ["#111111", "#222222", "#333333"])
        #expect(c.created.count == 2 && ix.findFolder(["hoi", "零样本"]) == c.id)
        #expect(ix.ensureFolder([]).id == nil)
        // 名称里带斜杠也能正确区分层级
        let d = ix.ensureFolder(["VLA / 世界动作模型"])
        #expect(ix.folderParent(d.id!) == nil && ix.folderNames(d.id!) == ["VLA / 世界动作模型"])
    }
}

@Suite("arXiv 备用来源")
struct ArxivFallbackTests {
    /// 记录请求时刻，按预设的状态码返回
    actor Server {
        var codes: [Int]
        var headers: [String: String] = [:]
        private(set) var log: [(start: Date, end: Date)] = []
        private(set) var running = 0, maxRunning = 0
        init(_ codes: [Int], headers: [String: String] = [:]) { self.codes = codes; self.headers = headers }
        func handle(_ url: URL) async -> (Data, HTTPURLResponse) {
            running += 1; maxRunning = max(maxRunning, running)
            let t = Date()
            try? await Task.sleep(nanoseconds: 40_000_000)
            running -= 1
            log.append((t, Date()))
            let code = codes.isEmpty ? 200 : codes.removeFirst()
            return (Data("ok".utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
    }
    let url = URL(string: "https://example.org/api")!
    func stateFile() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString).json") }

    @Test("闸门：同时来的请求一个一个走，两次之间有间隔")
    func gateSerializes() async throws {
        let s = Server([])
        let gate = ArxivGate(stateURL: nil, gap: 0.1) { await s.handle($0) }
        try await withThrowingTaskGroup(of: Data.self) { g in
            for _ in 0..<4 { g.addTask { try await gate.data(from: url) } }
            for try await d in g { #expect(String(decoding: d, as: UTF8.self) == "ok") }
        }
        let log = await s.log
        #expect(await s.maxRunning == 1 && log.count == 4)
        for (a, b) in zip(log, log.dropFirst()) { #expect(b.start.timeIntervalSince(a.end) >= 0.09) }
    }

    @Test("闸门：被拒后停手，排队的和重启后的都不再请求；到时间恢复")
    func gateBlocks() async throws {
        let f = stateFile()
        defer { try? FileManager.default.removeItem(at: f) }
        let s = Server([403])
        let gate = ArxivGate(stateURL: f, gap: 0, cooldown: 0.6) { await s.handle($0) }
        let a = Task { try await gate.data(from: url) }, b = Task { try await gate.data(from: url) }
        for t in [a, b] { await #expect(throws: ArxivBlocked.self) { try await t.value } }
        #expect(await s.log.count == 1)
        // 新的闸门（相当于重启 App）读到同一个状态
        let again = ArxivGate(stateURL: f, gap: 0, cooldown: 0.6) { await s.handle($0) }
        await #expect(throws: ArxivBlocked.self) { try await again.data(from: url) }
        #expect(await s.log.count == 1)
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(try await again.data(from: url).count == 2)
    }

    @Test("闸门：服务器要求等更久时照做；其他错误不停手")
    func gateRetryAfter() async throws {
        let f = stateFile()
        defer { try? FileManager.default.removeItem(at: f) }
        let s = Server([500, 429], headers: ["Retry-After": "7200"])
        let gate = ArxivGate(stateURL: f, gap: 0, cooldown: 1) { await s.handle($0) }
        await #expect(throws: HTTPError.self) { try await gate.data(from: url) }
        #expect(await gate.blockedUntil == nil)
        await #expect(throws: ArxivBlocked.self) { try await gate.data(from: url) }
        let until = try #require(await gate.blockedUntil)
        #expect(until.timeIntervalSinceNow > 7000)
    }

    @Test("查询语句：取出检索词、分类和与或关系；不支持的写法返回 nil")
    func parseQuery() throws {
        let hoi = try #require(ArxivQueryTerms.parse(#"(abs:"human-object interaction" OR abs:HOI) AND (cat:cs.CV OR cat:cs.RO)"#))
        #expect(hoi.terms.map(\.text) == ["human-object interaction", "HOI"] && !hoi.matchAll && hoi.categories == ["cs.CV", "cs.RO"])
        #expect(hoi.matches(title: "Zero-shot HOI", abstract: "") && !hoi.matches(title: "Cohoist", abstract: "other"))
        let words = try #require(ArxivQueryTerms.parse("all:diffusion AND all:policy"))
        #expect(words.matchAll && words.matches(title: "Diffusion", abstract: "a policy") && !words.matches(title: "Diffusion", abstract: ""))
        let titles = try #require(ArxivQueryTerms.parse("(ti:Qwen OR ti:Kimi) AND cat:cs.CL"))
        #expect(!titles.matches(title: "A study", abstract: "We use Qwen"))
        #expect(ArxivQueryTerms.parse("au:Bengio") == nil && ArxivQueryTerms.parse("abs:a ANDNOT abs:b") == nil && ArxivQueryTerms.parse("cat:cs.CV") == nil)
        // 内置方向都能转换
        for t in ResearchTopic.defaults { #expect(ArxivQueryTerms.parse(t.arxivSearchQuery!) != nil) }
    }

    @Test("OpenAlex 地址：只限 arXiv 来源，不带任何个人信息；特殊符号不会破坏过滤条件")
    func openAlexURL() throws {
        let q = try #require(ArxivQueryTerms.parse(#"abs:"a, b|c" OR abs:HOI"#))
        let u = ArxivFallback.openAlexURL(q, since: Date(timeIntervalSince1970: 1_790_000_000), page: 2)
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(items["filter"] == #"title_and_abstract.search:"a  b c"|"HOI",locations.source.id:S4306400194,from_publication_date:2026-09-21"#)
        #expect(items["mailto"] == nil && items["api_key"] == nil && items["cursor"] == nil && items["page"] == "2")
    }

    @Test("OpenAlex：还原摘要；修订日期和将来日期按编号改回首次提交的月份")
    func openAlexParse() throws {
        let now = RadarSources.dayFormatter.date(from: "2026-12-02")!
        let json = #"{"meta":{"count":431},"results":[{"title":"A  Title","publication_date":"2026-12-07","locations":[{"landing_page_url":null},{"landing_page_url":"https://arxiv.org/abs/2611.30607"}],"authorships":[{"author":{"display_name":"Li Wei"}}],"abstract_inverted_index":{"We":[0],"HOI":[2],"study":[1]}},{"title":"旧论文","publication_date":"2026-11-22","locations":[{"landing_page_url":"http://arxiv.org/abs/2603.07516"}]},{"title":"不在 arXiv","publication_date":"2026-11-22","locations":[]}]}"#
        let (list, total) = try #require(ArxivFallback.parseOpenAlex(Data(json.utf8), now: now))
        #expect(total == 431 && list.map(\.id.base) == ["2611.30607", "2603.07516"])
        #expect(list[0].title == "A Title" && list[0].abstract == "We study HOI" && list[0].authors == ["Li Wei"])
        #expect(list.map { RadarSources.dayFormatter.string(from: $0.published!) } == ["2026-11-30", "2026-03-31"])
        // 旧论文的新版本不算最近的论文
        #expect(ArxivFallback.merge(list + list, since: now.addingTimeInterval(-30 * 86400)).map(\.id.base) == ["2611.30607"])
        #expect(ArxivFallback.parseOpenAlex(Data("<html>".utf8), now: now) == nil)
    }

    @Test("OpenAlex 翻页：第二页被拒时保留第一页，并报告没取全")
    func openAlexPaging() async throws {
        let q = try #require(ArxivQueryTerms.parse("abs:HOI"))
        let page = Data(#"{"meta":{"count":401},"results":[{"title":"HOI","publication_date":"2026-11-25","locations":[{"landing_page_url":"https://arxiv.org/abs/2611.30607"}]}]}"#.utf8)
        let now = RadarSources.dayFormatter.date(from: "2026-12-02")!, since = now.addingTimeInterval(-30 * 86400)
        let partial = await ArxivFallback.openAlex(q, since: since, now: now) { u in
            if u.absoluteString.contains("&page=2") { throw HTTPError.status(401, u) }
            return page
        }
        #expect(partial.list.count == 1 && partial.error is HTTPError)
        let full = await ArxivFallback.openAlex(q, since: since, now: now) { _ in page }
        #expect(full.list.count == 3 && full.error == nil)   // 401 篇 → 3 页
        let bad = await ArxivFallback.openAlex(q, since: since, now: now) { _ in Data("<html>".utf8) }
        #expect(bad.list.isEmpty && bad.error != nil)
    }

    @Test("arXiv RSS：只留新提交和交叉列出的，去掉摘要前缀和作者机构")
    func rss() {
        func entry(_ id: String, _ type: String) -> String {
            "<entry><id>oai:arXiv.org:\(id)v1</id><title>T \(id)</title><summary>arXiv:\(id)v1 Announce Type: \(type) \nAbstract: We study HOI.</summary><category term=\"cs.CV\"/><category term=\"cs.RO\"/><published>2026-12-02T00:00:00-05:00</published><arxiv:announce_type>\(type)</arxiv:announce_type><dc:creator>Li Wei (NTU, SG), Ana Silva</dc:creator></entry>"
        }
        let xml = "<feed xmlns:arxiv=\"a\" xmlns:dc=\"d\">" + entry("2612.00001", "new") + entry("2601.00002", "replace") + entry("2612.00003", "cross") + "</feed>"
        let r = AtomFeedParser.parseRSS(Data(xml.utf8))
        #expect(r.map(\.id.base) == ["2612.00001", "2612.00003"])
        #expect(r[0].abstract == "We study HOI." && r[0].authors == ["Li Wei", "Ana Silva"] && r[0].primaryCategory == "cs.CV" && r[0].published != nil)
    }

    @Test("摘要页：取出标题、作者、日期、分类")
    func absPage() throws {
        let html = #"<meta name="citation_title" content="HOI &amp; MLLM" /><meta name="citation_author" content="Rabasseda, Oriol" /><meta name="citation_author" content="Li, Wei" /><meta name="citation_date" content="2026/10/13" /><meta name="citation_abstract" content="Some  abstract." /><td class="tablecell subjects"><span class="primary-subject">Computer Vision and Pattern Recognition (cs.CV)</span>; Robotics (cs.RO)</td>"#
        let m = try #require(ArxivFallback.parseAbsPage(html, id: ArxivID(base: "2610.18161")))
        #expect(m.title == "HOI & MLLM" && m.authors == ["Oriol Rabasseda", "Wei Li"] && m.abstract == "Some abstract." && m.categories == ["cs.CV", "cs.RO"])
        #expect(m.published.map(RadarSources.dayFormatter.string) == "2026-10-13")
        #expect(ArxivFallback.parseAbsPage("<html>403</html>", id: ArxivID(base: "2610.18161")) == nil)
    }
}
