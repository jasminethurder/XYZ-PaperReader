import Foundation
import PaperCore
import PDFKit

// 命令行调试工具：
//   prtool fetch <arxiv链接> <论文目录>
//   prtool segment <论文目录> [显示的单元数]
//   prtool build <论文目录> --fake            （假翻译 + 编译，用于测试排版）
//   prtool translate <论文目录> [--model m] [--effort e] [--limit N] [--concurrency N]
//   prtool align <论文目录>                    （对照模式的段落对齐，打印锚点）
//   prtool find <文献库目录> <要找的话>           （⌘K 的全文查找，只读）
//   prtool paragraphs <论文目录>               （段落地图：原文 / 译文 PDF 里每一段覆盖的文字）
//   prtool macros <论文目录>                   （打开双语对照时会从源码补上哪些自定义命令）
//   prtool titles <文献库目录>                  （重新取中文标题，只列出和现在不一样的，不写回）
//   prtool refs <pdf>                         （引用链接 → 参考文献条目）
//   prtool venue <arXiv 编号…> [--openreview]    （查出处：备注 / 期刊引用 + OpenAlex、Crossref，只用公开编号）
//   prtool update [--current 1.1.0] [--download]   （查 GitHub 上的最新版本；--download 下载并检查，不安装）
//   prtool rebuild <论文目录>                  （只重新编译中文 PDF，不重新翻译）
//   prtool graph <文献库目录>                   （星图的数据，只读，不联网）
//   prtool radar <vla|llm|agentic> [--days 14]   （领域追踪：抓取并按规则排序；--posts 只看文章与新模型，--prompt 打印精选提示词）
//   prtool topic "一句话" [--revise <方向>]        （一句话新建或修改追踪方向，会调用 Codex，不保存）
//   prtool file <文献库目录> [论文 ID…]          （自动归类 + 发现新领域试运行，默认归类所有未归类的论文，只打印方案；--local 不用 Codex，--discover 通看全库）
//   prtool scout "要找什么" [--days N] [--effort e]  （让 Codex 联网搜一个领域的论文，并到 arXiv 逐条核对，不加入文献库）
//   prtool cluster <文献库目录>                 （按用词相近聚类，并用留一法检查本地归类的准确率，不联网）
//   prtool models
//   prtool ask "问题" [--model m] [--effort e]
//   prtool chat <论文目录> "问题" ["追问" …] [--model m] [--effort e]   （和 app 里的论文对话同样的提示词，检查引文能否定位）

setvbuf(stdout, nil, _IONBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func fail(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(1)
}

func ctx(_ files: PaperFiles) -> PaperContext {
    if let data = try? Data(contentsOf: files.metadata), let p = try? JSONDecoder.iso.decode(Paper.self, from: data) {
        return PaperContext(title: p.title, authors: p.authors, abstract: p.abstract, categories: p.categories)
    }
    return PaperContext(title: "", authors: [], abstract: "", categories: [])
}

await ShellEnvironment.shared.load()
HTTPClient.shared.configure(mode: .automatic, custom: "")

guard let cmd = args.first else {
    print("用法见源码注释")
    exit(0)
}

switch cmd {
case "fetch":
    guard args.count >= 3, let id = ArxivID.parse(args[1]) else { fail("用法：prtool fetch <arxiv> <dir>") }
    let dir = URL(fileURLWithPath: args[2])
    let files = PaperFiles(dir: dir)
    try FileManager.default.ensureDirectory(dir)
    let meta = try await ArxivClient.fetchMetadata(id)
    print("标题：\(meta.title)\n作者：\(meta.authors.joined(separator: ", "))\n分类：\(meta.categories)")
    var p = Paper(id: dir.lastPathComponent, origin: .arxiv, title: meta.title)
    p.arxivId = meta.id.base; p.arxivVersion = meta.id.version; p.authors = meta.authors; p.abstract = meta.abstract
    p.categories = meta.categories; p.primaryCategory = meta.primaryCategory; p.published = meta.published
    try await ArxivClient.downloadPDF(meta.id, to: files.originalPDF) { f in print(String(format: "PDF %.0f%%", f * 100)) }
    let kind = try await ArxivClient.downloadSource(meta.id, into: files.sourceDir, workDir: dir)
    p.sourceKind = kind
    try JSONEncoder.pretty.encode(p).write(to: files.metadata)
    print("源码类型：\(kind)")

case "segment":
    guard args.count >= 2 else { fail("用法：prtool segment <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let project = try LatexProject.detect(root: files.sourceDir)
    let t0 = Date()
    let flat = try project.flatten()
    let doc = try project.segmented()
    print("主文件 \(project.mainName)，hasBbl=\(project.hasBbl)，展开后 \(flat.utf8.count) 字节，耗时 \(String(format: "%.3f", Date().timeIntervalSince(t0)))s")
    let chars = doc.units.reduce(0) { $0 + $1.source.count }
    print("单元 \(doc.units.count) 个，总字符 \(chars)，占位符 \(doc.placeholders.count) 个")
    let kinds = Dictionary(grouping: doc.units, by: { $0.kind.rawValue }).mapValues(\.count)
    print("类型分布：\(kinds)")
    // 往返校验：不翻译时渲染应与展开后的原文一致
    let back = doc.render(translated: false).text
    print("往返一致：\(back == flat)")
    if back != flat {
        let a = Array(flat.utf8), b = Array(back.utf8)
        var i = 0
        while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
        print("首个差异位置 \(i)：\n原：\(String(decoding: a[max(0, i - 80)..<min(a.count, i + 80)], as: UTF8.self))\n新：\(String(decoding: b[max(0, i - 80)..<min(b.count, i + 80)], as: UTF8.self))")
    }
    let show = Int(args.count > 2 ? args[2] : "6") ?? 6
    for id in doc.unitOrder().prefix(show) {
        if let u = doc.units.first(where: { $0.id == id }) {
            print("\n--- 单元 #\(u.id) [\(u.kind.rawValue)] \(u.source.count) 字符")
            print(u.source.prefix(600))
        }
    }
    try JSONEncoder().encode(doc).write(to: files.segments)

case "similar":
    // 用几篇公开论文找相似的新论文（只发送 arXiv 编号）
    guard args.count >= 2 else { fail("用法：prtool similar <arXiv 编号…>") }
    for it in try await SimilarPapers.find(ids: Array(args.dropFirst()), since: Date().addingTimeInterval(-30 * 86400)) {
        print("\(it.date.map { RadarSources.day($0) } ?? "?") \(it.arxivId ?? "") \(it.title)")
    }

case "missed":
    // 只读：旧版本漏掉没翻、现在认得出来的段落数
    guard args.count >= 2 else { fail("用法：prtool missed <论文目录…>") }
    for d in args.dropFirst() { print("\(URL(fileURLWithPath: d).lastPathComponent)：\(TranslationPipeline.missedUnits(PaperFiles(dir: URL(fileURLWithPath: d)))) 段") }

case "build", "translate":
    guard args.count >= 2 else { fail("用法：prtool \(cmd) <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let fake = args.contains("--fake")
    var cfg = PipelineConfig(typeset: TypesetOptions(fonts: CJKFontSet.detectDefault()))
    cfg.model = option("--model")
    cfg.effort = option("--effort") ?? "low"
    cfg.concurrency = Int(option("--concurrency") ?? "4") ?? 4
    cfg.useGlossary = !fake && !args.contains("--no-glossary")
    cfg.retranslateAll = args.contains("--fresh")
    if let e = option("--engine") { cfg.preferredEngine = TeXEngine(rawValue: e) }
    let limit = Int(option("--limit") ?? "") ?? Int.max
    let context = ctx(files)
    let pipeline = TranslationPipeline(files: files, ctx: context, config: cfg, makeTranslator: { glossary in
        if fake { return FakeUnitTranslator() }
        let base = Prompts.translationBase(context, glossary: glossary, style: "")
        return LimitedTranslator(inner: CodexUnitTranslator(baseInstructions: base, model: cfg.model, effort: cfg.effort), limit: limit)
    }, progress: { p in
        print(String(format: "[%3.0f%%] %@ %d/%d 失败 %d", p.fraction * 100, p.stage, p.done, p.total, p.failed))
    })
    let t0 = Date()
    // 网页导入的文章走纯文本流水线（按网页结构翻译、排版中文 PDF）
    let outcome: PipelineOutcome
    if FileManager.default.fileExists(atPath: files.webDocument.path) || !FileManager.default.fileExists(atPath: files.sourceDir.path) {
        var tcfg = cfg
        tcfg.useGlossary = false
        let text = TextModePipeline(files: files, ctx: context, config: tcfg, makeTranslator: { kind, glossary in
            if fake { return FakeUnitTranslator() }
            return CodexUnitTranslator(baseInstructions: Prompts.textTranslationBase(context, glossary: glossary, kind: kind), model: cfg.model, effort: cfg.effort)
        }, progress: { p in print(String(format: "[%3.0f%%] %@ %d/%d", p.fraction * 100, p.stage, p.done, p.total)) })
        outcome = try await text.run()
    } else {
        outcome = try await pipeline.run()
    }
    print("\n结果：PDF=\(outcome.pdf?.path ?? "无") 引擎=\(outcome.engine?.rawValue ?? "-") 单元=\(outcome.total) 失败=\(outcome.failed) 回退=\(outcome.reverted) 耗时=\(Int(Date().timeIntervalSince(t0)))s")
    if let t = outcome.titleZh { print("中文标题：\(t)") }
    if let a = outcome.abstractZh { print("中文摘要：\(a.prefix(300))") }
    for e in outcome.compileErrors.prefix(10) { print("错误：\(e.prefix(300))") }
    if let m = outcome.message { print(m) }

case "rebuild":
    // 只重新编译中文 PDF（不重新翻译），回退过的段落会重新尝试
    guard args.count >= 2 else { fail("用法：prtool rebuild <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    var cfg = PipelineConfig(typeset: TypesetOptions(fonts: CJKFontSet.detectDefault()))
    if let e = option("--engine") { cfg.preferredEngine = TeXEngine(rawValue: e) }
    let pipeline = TranslationPipeline(files: files, ctx: ctx(files), config: cfg, makeTranslator: { _ in FakeUnitTranslator() }, progress: { p in
        print(String(format: "[%3.0f%%] %@", p.fraction * 100, p.stage))
    })
    let t0 = Date()
    let outcome = try await pipeline.rebuildOnly()
    print("\n结果：PDF=\(outcome.pdf?.path ?? "无") 引擎=\(outcome.engine?.rawValue ?? "-") 单元=\(outcome.total) 失败=\(outcome.failed) 回退=\(outcome.reverted) 耗时=\(Int(Date().timeIntervalSince(t0)))s")
    if let m = outcome.message { print(m) }

case "bilingual":
    guard args.count >= 2 else { fail("用法：prtool bilingual <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let doc = try JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments))
    let project = try LatexProject.detect(root: files.sourceDir)
    let mainDir = files.buildDir.appendingPathComponent(project.mainFile.relativePath(from: files.sourceDir)).deletingLastPathComponent()
    BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: mainDir)
    let payload = try JSONDecoder().decode(BilingualExporter.Payload.self, from: Data(contentsOf: files.bilingual))
    let kinds = Dictionary(grouping: payload.blocks, by: { $0.t }).mapValues(\.count)
    print("块：\(payload.blocks.count) \(kinds)，标签 \(payload.labels.count)，引用 \(payload.cites.count)，图片 \(payload.images.count)")

case "brief":
    guard args.count >= 2 else { fail("用法：prtool brief <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let context = ctx(files)
    let text = String(PaperText.fullText(files: files).prefix(120_000))
    var opts = CodexThreadOptions(model: option("--model"), baseInstructions: Prompts.briefBase, lean: true)
    opts.reasoningSummary = "none"
    let t0 = Date()
    let r = try await CodexService.shared.complete(Prompts.briefRequest(context, fullText: text), options: opts, effort: option("--effort") ?? "medium",
                                                   outputSchema: Prompts.briefSchema, timeout: 900)
    guard let b = Prompts.parseBrief(r.text) else { fail("无法解析：\(r.text.prefix(500))") }
    try JSONEncoder.pretty.encode(b).write(to: files.summaryBrief, options: .atomic)
    print(b.markdown)
    print("\n耗时 \(Int(Date().timeIntervalSince(t0)))s，输入 \(r.inputTokens) tokens，输出 \(r.outputTokens) tokens")

case "cjk":
    var preferred = CJKFontSet.detectDefault()
    if args.contains("--fandol") { preferred = .fandol }
    if let m = option("--main") { preferred.main = m; preferred.mainBold = nil }
    if let sf = option("--sans") { preferred.sans = sf; preferred.sansBold = nil }
    if let it = option("--italic") { preferred.italic = it }
    print("首选字体：\(preferred.summary)")
    let t0 = Date()
    let report = await CJKDoctor.runFullCheck(preferred: preferred, useCache: false)
    for e in report.toolchain.available {
        let pk = report.packages[e] ?? []
        print("\n[\(e.rawValue)] 宏包：" + pk.map { "\($0.file)\($0.found ? "✓" : "✗")" }.joined(separator: " "))
        if let p = report.probes[e] { print("  样张：\(p.summary)（字体：\(p.fonts.summary)）") }
        print("  可用：\(report.usable[e]?.summary ?? "否")")
    }
    if let b = report.best { print("\n推荐：\(b.0.rawValue) + \(b.1.summary)") }
    let hint = CJKDoctor.fixHint(report)
    if !hint.isEmpty { print("建议：\(hint)") }
    print("耗时 \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")

case "import":
    guard args.count >= 3 else { fail("用法：prtool import <文件或文件夹> <论文目录>") }
    let src = URL(fileURLWithPath: args[1])
    let files = PaperFiles(dir: URL(fileURLWithPath: args[2]))
    let work = URL(fileURLWithPath: args[2] + "-work")
    try FileManager.default.ensureDirectory(work)
    let item = try await LocalImporter.analyze(src, workDir: work)
    switch item {
    case .pdf(let u): print("PDF：\(u.lastPathComponent)，前两页 \(LocalImporter.pdfHead(u).count) 字符")
    case .unsupported(_, let why): print("不支持：\(why)")
    case .latex(let root, let pdf, let single):
        print("LaTeX 工程：根目录 \(root.lastPathComponent)，附带 PDF：\(pdf?.lastPathComponent ?? "无")，单文件：\(single?.lastPathComponent ?? "否")")
        try LocalImporter.copyProject(from: root, singleTex: single, to: files.sourceDir)
        let copied = FileManager.default.allFiles(under: files.sourceDir).map { $0.relativePath(from: files.sourceDir) }.sorted()
        print("复制了 \(copied.count) 个文件：\(copied.prefix(12).joined(separator: ", "))\(copied.count > 12 ? " …" : "")")
        let project = try LatexProject.detect(root: files.sourceDir)
        let meta = LocalImporter.metadata(project: project)
        print("主文件：\(project.mainName)\n标题：\(meta.title)\n作者：\(meta.authors.joined(separator: "; "))\n摘要：\(meta.abstract.prefix(160))…")
        if let pdf { try? FileManager.default.copyItem(at: pdf, to: files.originalPDF) }
        if !FileManager.default.fileExists(atPath: files.originalPDF.path) {
            let (u, msg) = await LocalImporter.compileOriginal(files: files, project: project) { print("  " + $0) }
            print(u != nil ? "原文 PDF：\(LatexCompiler.pageCount(u!)) 页" : "原文 PDF 失败：\(msg)")
        }
        var p = Paper(id: files.dir.lastPathComponent, origin: .local, title: meta.title)
        p.authors = meta.authors; p.abstract = meta.abstract; p.sourceKind = .tarball
        try JSONEncoder.pretty.encode(p).write(to: files.metadata)
    }
    try? FileManager.default.removeItem(at: work)

case "align":
    guard args.count >= 2 else { fail("用法：prtool align <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    guard let data = try? Data(contentsOf: files.segments), let seg = try? JSONDecoder().decode(SegmentedDocument.self, from: data) else { fail("没有 segments.json") }
    guard let a = PDFDocument(url: files.originalPDF), let b = PDFDocument(url: files.translatedPDF) else { fail("缺少 original.pdf 或 translated.pdf") }
    let pairs = PDFAligner.pairs(from: seg)
    let t0 = Date()
    let al = PDFAligner.align(original: a, translated: b, pairs: pairs)
    print("段落 \(pairs.count)，锚点 \(al.anchors.count)（滚动用 \(al.scrollAnchors.count)），原文 \(al.pageCountA) 页，中文 \(al.pageCountB) 页，用时 \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    for x in al.anchors { print(String(format: "  单元 %3d  原文 %6.3f  中文 %6.3f", x.unit, x.a.position, x.b.position)) }
    let missing = Set(pairs.map(\.unit)).subtracting(al.anchors.map(\.unit)).sorted()
    if !missing.isEmpty { print("未找到：\(missing)") }

case "paragraphs":
    guard args.count >= 2 else { fail("用法：prtool paragraphs <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    guard let seg = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)) else { fail("没有分段文件") }
    for (name, url, translated) in [("原文", files.originalPDF, false), ("译文", files.translatedPDF, true)] {
        guard let doc = PDFDocument(url: url) else { print("\(name)：没有 PDF"); continue }
        let texts = PDFAligner.texts(from: seg, translated: translated)
        let t0 = Date()
        let index = PDFTextIndex(doc)
        let t1 = Date()
        let map = ParagraphMap.build(index, texts: texts)
        let covered = map.pieces.values.flatMap { $0 }.reduce(0) { $0 + $1.length }
        let total = (0..<doc.pageCount).reduce(0) { $0 + ((doc.page(at: $1)?.string ?? "") as NSString).length }
        print(String(format: "%@：%d / %d 段，覆盖 %d%% 的文字，索引 %.2fs，定位 %.2fs", name, map.pieces.count, texts.count, covered * 100 / max(total, 1), t1.timeIntervalSince(t0), Date().timeIntervalSince(t1)))
        // 鼠标停在段首、段尾时，能不能认出是哪一段
        var hit = 0, tried = 0, slowest = 0.0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let t = Date()
            let lines = map.lines(on: page, index: i)
            slowest = max(slowest, Date().timeIntervalSince(t))
            for (unit, list) in map.pieces {
                for p in list where p.page == i {
                    for k in [p.location, p.end - 1] {
                        guard let b = page.selection(for: NSRange(location: k, length: 1))?.bounds(for: page), b.width > 0 else { continue }
                        tried += 1
                        if lines.unit(at: CGPoint(x: b.midX, y: b.midY)) == unit { hit += 1 }
                    }
                }
            }
        }
        print(String(format: "      段首段尾命中 %d / %d，最慢的一页 %.1f ms", hit, tried, slowest * 1000))
        if args.contains("--verbose") {
            for t in texts {
                guard let list = map.pieces[t.unit] else { print("  u\(t.unit) ✗ \(t.latex.prefix(60))"); continue }
                let s = list.map { p in ((doc.page(at: p.page)?.string ?? "") as NSString).substring(with: NSRange(location: p.location, length: p.length)) }.joined(separator: " ‖ ").replacingOccurrences(of: "\n", with: " ")
                print("  u\(t.unit) p\(list.map { String($0.page + 1) }.joined(separator: ",")) \(s.prefix(46)) … \(s.suffix(36))")
            }
        }
    }

case "refs":
    guard args.count >= 2, let doc = PDFDocument(url: URL(fileURLWithPath: args[1])) else { fail("用法：prtool refs <pdf>") }
    var seen: Set<String> = []
    var named = 0, plain = 0, missed: [String] = []
    for i in 0..<doc.pageCount {
        for a in doc.page(at: i)?.annotations ?? [] {
            guard let dest = (a.action as? PDFActionGoTo)?.destination ?? a.destination else { continue }
            let name = PDFReferences.destinationName(a)
            if name == nil { plain += 1 } else { named += 1 }
            let key = name ?? "p\(dest.page.map { doc.index(for: $0) } ?? -1) \(Int(dest.point.x)),\(Int(dest.point.y))"
            guard seen.insert(key).inserted else { continue }
            if let e = PDFReferences.entry(for: a, destination: dest) {
                print("\(key)\n   题：\(e.title ?? "—")  年：\(e.year.map(String.init) ?? "—")  arXiv：\(e.arxivId ?? "—")  DOI：\(e.doi ?? "—")")
                if args.contains("--verbose") { print("   \(e.text)") }
            } else if name?.hasPrefix("cite") == true {
                missed.append(key)
            }
        }
    }
    print("有名称的链接 \(named)，没有名称的 \(plain)，cite 链接没取出条目的：\(missed)")

case "find":
    // prtool find <文献库目录> <要找的话>：⌘K 的全文查找（正文、译文、精读、笔记、标注），只读
    guard args.count >= 3 else { fail("用法：prtool find <文献库目录> <要找的话>") }
    let root = URL(fileURLWithPath: args[1])
    let papersDir = FileManager.default.fileExists(atPath: root.appendingPathComponent("papers").path) ? root.appendingPathComponent("papers") : root
    let dirs = (try? FileManager.default.contentsOfDirectory(at: papersDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    let began = Date()
    var total = 0
    for d in dirs.sorted(by: { $0.path < $1.path }) {
        let hits = LibraryTextSearch.search(args[2], paperId: d.lastPathComponent, files: PaperFiles(dir: d))
        total += hits.count
        for h in hits { print("\(d.lastPathComponent)  [\(h.source.label)]  \(h.snippet)") }
    }
    print("\(total) 处，\(dirs.count) 篇，\(Int(Date().timeIntervalSince(began) * 1000)) ms")

case "venue":
    let ids = args.dropFirst().filter { !$0.hasPrefix("--") }
    guard !ids.isEmpty else { fail("用法：prtool venue <arXiv 编号…>") }
    let metas = try await ArxivClient.fetchMetadata(bases: ids)
    var queries: [VenueLookup.Query] = []
    for m in metas {
        let local = VenueDetector.local(comment: m.comment, journalRef: m.journalRef, doi: m.doi, published: m.published, firstPage: nil)
        print("\(m.id.base)  \(m.title.prefix(60))")
        print("   备注：\(m.comment ?? "—")  ｜ 期刊引用：\(m.journalRef ?? "—")  ｜ DOI：\(m.doi ?? "—")")
        print("   本地：\(local.map { "\($0.fullLabel)（\($0.source.label)）" }.joined(separator: "；"))")
        queries.append(.init(id: m.id.base, arxivId: m.id.base, doi: m.doi, title: m.title, authors: m.authors))
    }
    let issues = await VenueLookup.run(queries, crossref: { _, _ in true }, openReview: args.contains("--openreview")) { q, f in
        var p = Publication()
        let m = metas.first { $0.id.base == q.id }
        p.merge(VenueDetector.local(comment: m?.comment, journalRef: m?.journalRef, doi: m?.doi, published: m?.published, firstPage: nil))
        p.merge(f.venues)
        print("\(q.id) → \(p.venue.map { "\($0.fullLabel) [\($0.kind.rawValue)\($0.ccf.map { " CCF-" + $0 } ?? "")] \($0.volume ?? "") \($0.pages ?? "") \($0.doi ?? $0.url ?? "")（\($0.source.label)）" } ?? "没有找到")；其他：\(p.others.map(\.label))；被引 \(f.citations ?? -1)；\(f.answered ? "已查" : "没查成")")
    }
    for i in issues { print("注意：\(i)") }

case "graph":
    // prtool graph <文献库文件夹>：论文之间的引用、共同作者、内容相近（只读，不联网）
    guard args.count >= 2 else { fail("用法：prtool graph <文献库文件夹>") }
    let graphStore = LibraryStore(root: URL(fileURLWithPath: args[1]))
    let graphPapers = graphStore.loadLibrary().papers.sorted { $0.id < $1.id }
    let titles = TitleIndex(graphPapers)
    var refs: [String: Set<String>] = [:]
    let graphBegan = Date()
    for p in graphPapers {
        let t = Date()
        let d = ReferenceText.digest(p.id, files: graphStore.files(for: p.id), cache: nil)
        refs[p.id] = d.map { titles.matches($0, excluding: p.id) }
        print("\(p.id)  \(d.map { "参考文献里有 \($0.arxivIds.count) 个 arXiv 编号" } ?? "没有参考文献")，\(Int(Date().timeIntervalSince(t) * 1000)) ms")
    }
    let graph = PaperGraph(graphPapers, references: refs)
    for e in graph.edges.sorted(by: { $0.kind > $1.kind }) {
        print("\(e.kind.label)  \(graphPapers[e.from].title.prefix(44))  →  \(graphPapers[e.to].title.prefix(44))  \(String(format: "%.2f", e.weight)) \(e.names.joined(separator: "、"))")
    }
    var layout = StarLayout(graph, clusters: graphPapers.map { _ in nil }, radii: graph.nodes.map { _ in 6 })
    let layoutBegan = Date()
    layout.settle()
    print("\(graphPapers.count) 篇，\(graph.edges.count) 条联系；提取 \(Int(layoutBegan.timeIntervalSince(graphBegan) * 1000)) ms，布局 \(Int(Date().timeIntervalSince(layoutBegan) * 1000)) ms，范围 \(Int(layout.extent))")

case "topic":
    // 一句话起草一个追踪方向（不保存）：看 Codex 给的草稿整理之后是什么样，来源核对掉了哪些
    guard args.count >= 2 else { fail("用法：prtool topic \"一句话描述\" [--model m] [--effort low] [--no-verify]") }
    await ShellEnvironment.shared.load()
    if let key = option("--revise") {
        // prtool topic "想怎么改" --revise <方向 ID 或名称> [--topics <topics.json>]：在已有方向上修改，列出改了什么
        var pool = ResearchTopic.defaults
        if let path = option("--topics") {
            guard let data = FileManager.default.contents(atPath: path), let list = try? JSONDecoder().decode([ResearchTopic].self, from: data) else { fail("读不了方向配置：\(path)") }
            pool = list
        }
        guard let cur = pool.first(where: { $0.id == key || $0.name == key }) else { fail("没有这个方向：\(key)") }
        var o = CodexThreadOptions(model: option("--model"), baseInstructions: Prompts.topicReviseBase, lean: true, webSearch: false)
        o.reasoningSummary = "none"
        let t0 = Date()
        let r = try await CodexService.shared.complete(Prompts.topicReviseRequest(current: cur, instruction: args[1]), options: o,
                                                       effort: option("--effort") ?? "low", outputSchema: Prompts.topicReviseSchema, timeout: 240)
        print(String(format: "Codex 用了 %.0f 秒，输入 %d / 输出 %d token", Date().timeIntervalSince(t0), r.inputTokens, r.outputTokens))
        guard var t = TopicDraft.parse(r.text, description: args[1], revising: cur) else { print(r.text); fail("整理不出一个方向") }
        let known = Set(cur.sources.map(\.id))
        let checked = await TopicDraft.verify(t.sources.filter { !known.contains($0.id) })
        let bad = Set(checked.dropped.map(\.id))
        t.sources.removeAll { bad.contains($0.id) }
        for d in checked.dropped { print("去掉（打不开）：\(d.kind.rawValue) \(d.value)") }
        let changes = TopicDraft.changes(from: cur, to: t)
        print(changes.isEmpty ? "没有改动" : "改了 \(changes.count) 处：")
        for c in changes { print("  · \(c)") }
        print("名称：\(t.name)（编号 \(t.id == cur.id ? "不变" : "变了！")）")
        print("关注点：\(t.focus)")
        print("关键词 \(cur.keywords.count) → \(t.keywords.count) 个，排除词 \(cur.excludes.count) → \(t.excludes.count) 个，来源 \(cur.sources.count) → \(t.sources.count) 个")
        await CodexService.shared.shutdown()
        exit(0)
    }
    var opts = CodexThreadOptions(model: option("--model"), baseInstructions: Prompts.topicDraftBase, lean: true, webSearch: false)
    opts.reasoningSummary = "none"
    let t0 = Date()
    let r = try await CodexService.shared.complete(Prompts.topicDraftRequest(description: args[1], existing: [], library: []),
                                                   options: opts, effort: option("--effort") ?? "low", outputSchema: Prompts.topicDraftSchema, timeout: 240)
    print(String(format: "Codex 用了 %.0f 秒，输入 %d / 输出 %d token", Date().timeIntervalSince(t0), r.inputTokens, r.outputTokens))
    guard var t = TopicDraft.parse(r.text, description: args[1]) else { print(r.text); fail("整理不出一个方向") }
    let asked = t.sources
    if !args.contains("--no-verify") {
        let checked = await TopicDraft.verify(t.sources)
        t.sources = checked.kept
        for d in checked.dropped { print("去掉（打不开）：\(d.kind.rawValue) \(d.value)") }
    }
    print("名称：\(t.name)   图标：\(t.icon)   最近 \(t.days) 天   联网补充：\(t.webSearch)")
    print("关注点：\(t.focus)")
    print("关键词（\(t.keywords.count)）：\(t.keywords.joined(separator: ", "))")
    print("排除词：\(t.excludes.joined(separator: ", "))")
    print("arXiv：\(t.useArxiv)  分类：\(t.arxivCategories.joined(separator: ", "))   HF 每日论文：\(t.useHFDaily)")
    print("来源（模型给了 \(asked.count) 个，留下 \(t.sources.count) 个）：")
    for s in t.sources { print("  \(s.kind.rawValue)  \(s.value)  \(s.name)") }
    print("查询：\(t.arxivSearchQuery ?? "无")")
    await CodexService.shared.shutdown()

case "radar":
    // prtool radar [方向 ID 或名称] [--days N] [--top N] [--prompt] [--topics <topics.json>]
    // --topics：从方向配置文件读取（例如文献库的 radar/topics.json），默认用内置的三个方向
    let key = args.count >= 2 && !args[1].hasPrefix("--") ? args[1] : nil
    var pool = ResearchTopic.defaults
    if let path = option("--topics") {
        guard let data = FileManager.default.contents(atPath: path), let list = try? JSONDecoder().decode([ResearchTopic].self, from: data) else {
            fail("读不了方向配置：\(path)")
        }
        pool = list
    }
    let topics = pool.filter { t in key.map { t.id.contains($0) || t.name.contains($0) } ?? true }
    guard !topics.isEmpty else { fail("没有这个方向，可选：\(pool.map(\.id).joined(separator: ", "))") }
    let cache = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("prtool-radar-cache")
    let top = option("--top").flatMap(Int.init) ?? 15
    for var t in topics {
        if let d = option("--days").flatMap(Int.init) { t.days = d }
        print("\n=== \(t.name)（最近 \(t.days) 天）")
        if let q = t.arxivSearchQuery { print("arXiv 查询：\(q)") }
        let t0 = Date()
        let h = await RadarEngine.collect(topic: t, state: TopicState(), library: RadarLibraryContext(), cacheDir: cache) { print("  \($0)") }
        print("来源：\(h.stats.joined(separator: " · "))，候选 \(h.candidates.count)，用时 \(String(format: "%.1f", Date().timeIntervalSince(t0))) 秒")
        for w in h.warnings { print("  ⚠️ \(w)") }
        let shown = args.contains("--posts") ? Array(h.candidates.filter { $0.kind != .paper }.prefix(top)) : RadarEngine.ruleBasedPicks(h.candidates, count: top)
        for (i, c) in shown.enumerated() {
            let date = Prompts.dateText(c.date)
            print(String(format: "%2d. [%5.1f] ", i + 1, c.score) + "(\(c.kind.label)) \(c.title.prefix(90))\n      \(date) · \(c.source) · \(c.reason ?? "")\n      \(c.url)")
        }
        if args.contains("--prompt") {
            print("\n--- AI 精选提示词 ---\n" + Prompts.radarCuration(topic: t, candidates: Array(h.candidates.prefix(40)), library: []))
        }
    }

case "relayout":
    // prtool relayout <论文目录>：用已有译文重新排版中文 PDF（会改动这个目录，请用副本）
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let r = try await TextModePipeline(files: files, ctx: ctx(files), config: PipelineConfig(typeset: TypesetOptions(fonts: .detectDefault())), makeTranslator: { _, _ in FakeUnitTranslator() }) { _ in }.renderOnly()
    print("页数", LatexCompiler.pageCount(files.translatedPDF), "段落", r.total, "没有译文", r.total - (SegmentedDocument.load(files.segments)?.doneCount ?? 0))

case "supplement":
    // prtool supplement <文献库> <论文 ID> [--add 文件] [--translate] [--fake] [--remove]（会改动文献库，请用副本）
    let store = LibraryStore(root: URL(fileURLWithPath: args[1])), files = store.files(for: args[2])
    store.migrateSupplements(args[2])
    if let f = option("--add") { print("附加页数", try store.addSupplement(URL(fileURLWithPath: f), to: args[2])) }
    if args.contains("--translate") {
        let c = ctx(files), fake = args.contains("--fake")
        let n = try await SupplementTranslator.run(files: files, ctx: c, config: PipelineConfig(typeset: TypesetOptions(fonts: .detectDefault())), fresh: args.contains("--fresh"), makeTranslator: { kind, g -> UnitTranslator in
            if fake { return FakeUnitTranslator() }
            return CodexUnitTranslator(baseInstructions: Prompts.textTranslationBase(c, glossary: g, kind: kind), model: nil, effort: "low")
        }) { p in if p.total == 0 || p.done == p.total { print("  \(p.stage) \(Int(p.fraction * 100))%") } }
        print("译好", n)
    }
    if args.contains("--remove"), let s = files.supplements.last {
        let undo = try store.removeSupplement(s.id, from: args[2])
        print("删除后", files.supplements.count)
        undo()
        print("撤销后", files.supplements.count, files.supplements.map(\.isTranslated))
    }
    for s in files.supplements { print(s.id, s.title, s.isTranslated, "页数", LatexCompiler.pageCount(s.url), LatexCompiler.pageCount(s.translated)) }
    let text = PaperText.withSupplements(files: files)
    print("全文字数", PaperText.fullText(files: files).count, "加补充材料", text.count, "对照块", (try? JSONDecoder().decode(BilingualExporter.Payload.self, from: Data(contentsOf: files.bilingual)))?.blocks.filter { $0.key?.hasPrefix("s:") == true }.count ?? -1)

case "layout":
    // prtool layout <PDF> [页码]：打印版面分析结果
    guard let d = PDFDocument(url: URL(fileURLWithPath: args[1])) else { print("打不开"); exit(1) }
    let t0 = Date()
    let lay = PDFLayout.analyze(d)
    let only = args.count > 2 ? Int(args[2]) : nil
    print("页数 \(lay.pages.count)，扫描 \(lay.pages.filter(\.scanned).count)，段落 \(lay.blocks.count)，用时 \(Date().timeIntervalSince(t0))")
    for b in lay.blocks where only == nil || b.frames.contains(where: { $0.page + 1 == only }) {
        let f = b.frames.map { "p\($0.page + 1)[\(Int($0.rect.minX)),\(Int($0.rect.minY)) \(Int($0.rect.width))x\(Int($0.rect.height)) \($0.lines.count)行]" }.joined(separator: "+")
        print("\(b.kind.rawValue)\(b.centered ? "*" : "") \(b.size) \(f) | \(b.text.prefix(110)) … \(b.text.suffix(40))")
    }

case "fixtex":
    // prtool fixtex <论文目录>：让 Codex 修复编译（会改动这个目录，请用副本）
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let cfg = PipelineConfig(typeset: TypesetOptions(fonts: .detectDefault()))
    func pipe() -> TranslationPipeline { TranslationPipeline(files: files, ctx: PaperContext(title: "", authors: [], abstract: "", categories: []), config: cfg, makeTranslator: { _ in FakeUnitTranslator() }) { print("· \($0.stage)") } }
    if !args.contains("--again") {
        let r = try await pipe().repairCompile { dir, main, engine, errors in
            print("—— 交给 Codex 的错误 ——\n\(errors)\n————")
            var o = CodexThreadOptions(model: nil, baseInstructions: nil, developerInstructions: nil, lean: false)
            o.cwd = dir
            o.sandbox = "workspace-write"
            return try await CodexService.shared.complete(Prompts.fixCompileRequest(mainPath: main, engine: engine.rawValue, errors: errors), options: o, effort: "medium", timeout: 1800).text
        }
        print("修复：", r.pdf?.path ?? "没有 PDF", r.message ?? "", "\n改动 \(r.fix?.count ?? 0) 处：", r.fix?.note ?? "")
        for h in r.fix?.hunks ?? [] { print("@@ \(h.file):\(h.at + 1)\n" + h.old.map { "- " + $0.prefix(160) }.joined(separator: "\n") + "\n" + h.new.map { "+ " + $0.prefix(160) }.joined(separator: "\n")) }
    }
    let again = try await pipe().rebuildOnly()
    print("重新编译：", again.pdf?.path ?? "没有 PDF", again.message ?? "", "页数", LatexCompiler.pageCount(files.translatedPDF), "回退", again.reverted)

case "scout":
    guard args.count >= 2 else { fail("用法：prtool scout \"要找什么\"") }
    let t0 = Date()
    let r = try await PaperScout.search(args[1], examples: [], days: option("--days").flatMap(Int.init), model: option("--model"), effort: option("--effort") ?? "medium") { print("  " + $0) }
    print("\n\(r.name)：\(r.about)")
    for it in r.items { print("- \(it.title)\n    \(it.url)  \(Prompts.dateText(it.date))  \(it.source)\n    \(it.tldr ?? "")｜\(it.reason ?? "")") }
    print("共 \(r.items.count) 条，去掉核对不上的 \(r.dropped) 条，用时 \(Int(Date().timeIntervalSince(t0))) 秒")
    await CodexService.shared.shutdown()

case "titles":
    guard args.count >= 2 else { fail("用法：prtool titles <文献库目录>") }
    let titleStore = LibraryStore(root: URL(fileURLWithPath: args[1]))
    for p in titleStore.loadLibrary().papers.sorted(by: { $0.id < $1.id }) {
        let old = p.titleZh ?? ""
        guard p.translation.status == .done, p.hasSource else { continue }
        guard let new = LatexTitle.rebuild(from: titleStore.files(for: p.id).segments, original: p.title) else { print("\(p.id)（译文里没有标题）\n   原 \(old)"); continue }
        guard new != old else { continue }
        print("\(p.id)\(old.isEmpty || LatexTitle.looksBroken(old, original: p.title) ? "（会自动修）" : "")\n   原 \(old)\n   新 \(new)")
    }

case "abstracts":
    // 只读：重新取一次中文摘要，和存着的不一样的列出来
    guard args.count >= 2 else { fail("用法：prtool abstracts <文献库目录>") }
    let absStore = LibraryStore(root: URL(fileURLWithPath: args[1]))
    for p in absStore.loadLibrary().papers.sorted(by: { $0.id < $1.id }) where p.translation.status == .done && p.hasSource {
        guard let new = TranslationPipeline.storedAbstract(absStore.files(for: p.id)) else { print("\(p.id)（译文里没有摘要）\(p.abstractZh == nil ? "" : "  存着的保留")"); continue }
        if new != p.abstractZh { print("\(p.id)\n   原 \(p.abstractZh ?? "")\n   新 \(new)") }
    }

case "macros":
    // prtool macros <论文目录>：打开双语对照时会从源码补上哪些自定义命令
    guard args.count >= 2 else { fail("用法：prtool macros <论文目录>") }
    let macroDir = URL(fileURLWithPath: args[1])
    guard let macroData = try? Data(contentsOf: PaperFiles(dir: macroDir).bilingual), let had = try? JSONDecoder().decode(BilingualExporter.Payload.self, from: macroData) else { fail("没有双语对照") }
    let macroBegan = Date()
    let macroNew = BilingualExporter.localized(macroData, paperDir: macroDir)
    print("用时 \(Int(Date().timeIntervalSince(macroBegan) * 1000)) ms")
    if let now = try? JSONDecoder().decode(BilingualExporter.Payload.self, from: macroNew) {
        for (k, v) in now.macros.sorted(by: { $0.key < $1.key }) where had.macros[k] == nil { print("  \(k) = \(v.prefix(80).replacingOccurrences(of: "\n", with: " "))") }
    }

case "cluster":
    guard args.count >= 2 else { fail("用法：prtool cluster <文献库目录>") }
    let lib = LibraryStore(root: URL(fileURLWithPath: args[1])).loadLibrary()
    let sim = PaperSimilarity(lib.papers)
    let titles = Dictionary(lib.papers.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { a, _ in a })
    for (i, g) in sim.clusters(threshold: Double(option("--threshold") ?? "") ?? 0.1).enumerated() {
        print("── 第 \(i + 1) 组，\(g.count) 篇")
        for id in g { print("   \((titles[id] ?? id).prefix(90))") }
    }
    var right = 0, wrong = 0, unsure = 0
    for p in lib.papers {
        guard let own = p.collections.first else { continue }
        guard let g = sim.folder(for: p.id, index: lib.index, papers: lib.papers, floor: Double(option("--floor") ?? "") ?? 0.17, margin: Double(option("--margin") ?? "") ?? 1.4) else { unsure += 1; continue }
        if p.collections.contains(g.id) { right += 1 } else { wrong += 1; print("✘ \(p.displayTitle.prefix(60))：\(lib.index.folderPath(own)) → \(lib.index.folderPath(g.id))  \(String(format: "%.3f", g.score))") }
    }
    print("留一法：对 \(right)，错 \(wrong)，拿不准 \(unsure)")

case "file":
    guard args.count >= 2 else { fail("用法：prtool file <文献库目录> [论文 ID…]") }
    let lib = LibraryStore(root: URL(fileURLWithPath: args[1])).loadLibrary()
    let all = args.contains("--public") ? lib.papers.filter { $0.origin != .local } : lib.papers
    let known = Set(lib.index.collections.map(\.id))
    let wanted = Set(args.dropFirst(2).filter { $0.hasPrefix("arxiv-") || $0.hasPrefix("local-") || $0.hasPrefix("web-") })
    let fresh = args.contains("--discover") ? [] : all.filter { wanted.isEmpty ? known.isDisjoint(with: $0.collections) : wanted.contains($0.id) }
    let started = Date()
    let plan = args.contains("--local") ? Organizer.fileLocally(fresh: fresh, papers: all, index: lib.index)
        : try await Organizer.file(fresh: fresh, papers: all, index: lib.index, interests: [], model: option("--model"), effort: option("--effort") ?? "low")
    let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for a in plan.assignments { print("· \(byId[a.paperId]?.displayTitle.prefix(70) ?? "") → \(a.path.isEmpty ? "拿不准" : a.path.joined(separator: " / "))  \(a.reason)") }
    for d in plan.domains {
        print("\n★ 新领域 \(d.path.joined(separator: " / "))\n  \(d.about)\n  为什么：\(d.reason)")
        for m in d.members { print("  - \(byId[m]?.displayTitle.prefix(80) ?? "")") }
    }
    let r = lib.index.applying(plan, papers: all, palette: [])
    print("\n会改动 \(r.moves.count) 篇，新建 \(r.created.count) 个文件夹；用时 \(Int(Date().timeIntervalSince(started))) 秒")
    await CodexService.shared.shutdown()

case "update":
    let current = option("--current") ?? "0"
    guard let r = try await AppUpdate.latest() else { print("没有正式发布的版本"); exit(0) }
    print("最新版本 \(r.version)，比 \(current) \(AppUpdate.isNewer(r.version, than: current) ? "新" : "不新")；\(r.size) 字节；sha256 \(r.sha256.prefix(12))…")
    print(r.notes.prefix(300))
    if args.contains("--download") {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("prtool-update-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let t0 = Date()
        let app = try await AppUpdate.prepare(r, bundleId: "app.paperreader.mac", in: work)
        print(String(format: "下载、校验、解压、验签都通过，%.1f 秒：%@", Date().timeIntervalSince(t0), app.lastPathComponent))
    }
case "models":
    let models = try await CodexService.shared.listModels()
    for m in models { print("\(m.id)\t\(m.displayName)\t默认=\(m.isDefault)\t强度=\(m.efforts.joined(separator: ","))（默认 \(m.defaultEffort)）") }
    if let rl = await CodexService.shared.rateLimit() { print("额度已用 \(rl.usedPercent)%") }

case "ask":
    guard args.count >= 2 else { fail("用法：prtool ask <问题>") }
    let opts = CodexThreadOptions(model: option("--model"), baseInstructions: nil, developerInstructions: "用中文简洁回答。", lean: true)
    let r = try await CodexService.shared.complete(args[1], options: opts, effort: option("--effort") ?? "low") { ev in
        if case .text(let t) = ev { print("\r\(t.suffix(80))", terminator: "") }
    }
    print("\n\n最终：\(r.text)\ntokens in=\(r.inputTokens) out=\(r.outputTokens)")

case "chat":
    // prtool chat <论文目录> "问题" ["追问" …]：提示词和 app 里的论文对话一样，逐条检查 <src> 引文能不能在原文 PDF 里找到。不保存对话
    let questions = args.dropFirst(2).enumerated().filter { i, a in !a.hasPrefix("--") && !args[i + 1].hasPrefix("--") }.map(\.element)
    guard args.count >= 3, !questions.isEmpty else { fail("用法：prtool chat <论文目录> \"问题\" [\"追问\" …] [--model m] [--effort e]") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    guard let doc = PDFDocument(url: files.originalPDF) else { fail("没有 original.pdf") }
    let index = PDFTextIndex(doc)
    // --with <论文目录,论文目录…>：一起参考的论文
    let extra = (option("--with") ?? "").split(separator: ",").enumerated().map { k, d in
        let f = PaperFiles(dir: URL(fileURLWithPath: String(d)))
        return (number: k + 2, ctx: ctx(f), files: f)
    }
    let both = ChatContext.assemble(main: PaperText.withSupplements(files: files), others: extra)
    for o in both.others { print("[\(o.number)] \(o.ctx.title) \(o.text.count) 字 \(o.note ?? "")") }
    let opts = CodexThreadOptions(model: option("--model"), baseInstructions: Prompts.chatDeveloper(ctx(files), fullText: both.main, others: both.others, history: []), lean: true, webSearch: false)
    let thread = try await CodexService.shared.startThread(opts)
    var total = 0, located = 0
    for q in questions {
        let t0 = Date()
        let r = try await CodexService.shared.runTurn(threadId: thread, text: Prompts.chatUserMessage(q, quote: nil), model: option("--model"), effort: option("--effort") ?? "low")
        print("\n## \(q)\n\n\(r.text)\n")
        for s in SourceQuotes.extract(r.text) {
            // 参考了别的论文时，按编号到那一篇里找
            let t = SourceQuotes.numbered(s), other = t.flatMap { t in extra.first { $0.number == t.number } }
            let place = other.flatMap { PDFDocument(url: $0.files.originalPDF) }.map { PDFTextIndex($0) } ?? index
            let page = place.locate(extra.isEmpty ? s : t?.text ?? s)?.first.map { $0.page + 1 }
            total += 1
            located += page == nil ? 0 : 1
            print("  \(page.map { "第 \($0) 页" } ?? "没有找到")  \(s)")
        }
        print(String(format: "  用时 %.0f 秒，输入 %d，输出 %d", Date().timeIntervalSince(t0), r.inputTokens, r.outputTokens))
    }
    print("\n引文 \(total) 处，在原文 PDF 里找到 \(located) 处")

default:
    fail("未知命令 \(cmd)")
}

await CodexService.shared.shutdown()

/// 测试用：只翻译前 N 个片段，其余返回空（保持英文）
struct LimitedTranslator: UnitTranslator {
    let inner: UnitTranslator
    let limit: Int
    static let counter = Counter()
    func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String] {
        let allowed = await Self.counter.take(items.count, limit: limit)
        if allowed == 0 { return Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.source) }) }
        return try await inner.translate(Array(items.prefix(allowed)), retryNote: retryNote)
    }
}

actor Counter {
    var used = 0
    func take(_ n: Int, limit: Int) -> Int {
        let a = max(0, min(n, limit - used))
        used += a
        return a
    }
}
