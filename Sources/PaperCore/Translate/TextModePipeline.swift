import Foundation
import PDFKit

/// 论文全文（供 AI 总结/问答使用）
public enum PaperText {
    public static let maxChars = 200_000

    /// 优先使用 LaTeX 源码正文，否则从 PDF 提取文本。结果缓存在 fulltext.txt
    public static func fullText(files: PaperFiles) -> String {
        if let s = TextFile.read(files.fulltext), s.count > 200 { return String(s.prefix(maxChars)) }
        var text = ""
        if let project = try? LatexProject.detect(root: files.sourceDir), let flat = try? project.flatten() {
            let sc = LatexScanner(flat)
            if let bd = sc.findBeginDocument() {
                // 去掉参考文献环境，节省上下文
                var body = sc.string(bd..<sc.n)
                if let a = body.range(of: "\\begin{thebibliography}"), let b = body.range(of: "\\end{thebibliography}") , a.lowerBound < b.upperBound {
                    body.replaceSubrange(a.lowerBound..<b.upperBound, with: "[参考文献已省略]")
                }
                text = body
            } else {
                text = flat
            }
        }
        if text.count < 500 { text = pdfText(files.originalPDF) }
        if !text.isEmpty { try? TextFile.write(text, to: files.fulltext) }
        return String(text.prefix(maxChars))
    }

    /// 每页的文字。扫描页没有文字层，用系统的文字识别
    public static func pdfText(_ url: URL, maxPages: Int = 80) -> String {
        guard let doc = PDFDocument(url: url) else { return "" }
        var parts: [String] = []
        for i in 0..<min(doc.pageCount, maxPages) {
            autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                var s = page.string ?? ""
                if s.filter({ !$0.isWhitespace }).count < 40, PDFLayout.hasInk(page) { s = PDFLayout.recognize(page, index: i).map(\.text).joined(separator: "\n") }
                if !s.isEmpty { parts.append("[第 \(i + 1) 页]\n" + s) }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 正文加上补充材料的文字，给 AI 用
    public static func withSupplements(files: PaperFiles) -> String {
        var out = fullText(files: files), room = maxChars
        for s in files.supplements {
            let cache = s.work.appendingPathComponent("fulltext.txt")
            var t = TextFile.read(cache) ?? ""
            if t.isEmpty {
                t = pdfText(s.url)
                try? FileManager.default.ensureDirectory(s.work)
                try? TextFile.write(t, to: cache)
            }
            guard !t.isEmpty, room > 2000 else { continue }
            out += "\n\n===== \(s.title) =====\n" + t.prefix(room)
            room -= t.count
        }
        return out
    }

    /// 把 PDF 文本切成段落（启发式）
    public static func pdfParagraphs(_ url: URL, maxPages: Int = 120) -> [String] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var paragraphs: [String] = []
        for i in 0..<min(doc.pageCount, maxPages) {
            guard let s = doc.page(at: i)?.string else { continue }
            var cur = ""
            let lines = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            for line in lines {
                if line.isEmpty {
                    if cur.count > 40 { paragraphs.append(cur); cur = "" }
                    continue
                }
                if cur.isEmpty { cur = line }
                else if cur.hasSuffix("-") { cur = String(cur.dropLast()) + line }
                else { cur += " " + line }
                let endsSentence = line.hasSuffix(".") || line.hasSuffix(":") || line.hasSuffix("?")
                if (endsSentence && cur.count > 500) || cur.count > 1400 {
                    paragraphs.append(cur); cur = ""
                }
            }
            if !cur.isEmpty {
                if cur.count < 20, let last = paragraphs.popLast() { paragraphs.append(last + " " + cur) } else { paragraphs.append(cur) }
            }
        }
        return paragraphs.filter { $0.trimmingCharacters(in: .whitespaces).count > 3 }
    }
}

/// 无 LaTeX 源码时的翻译：按 PDF 的版面（或网页的结构）逐段翻译，生成双语对照和同样版面的中文 PDF
public final class TextModePipeline: @unchecked Sendable {
    let files: PaperFiles
    let ctx: PaperContext
    var config: PipelineConfig
    let makeTranslator: @Sendable (Prompts.TextKind, [GlossaryEntry]) -> UnitTranslator
    let progress: @Sendable (PipelineProgress) -> Void

    public init(files: PaperFiles, ctx: PaperContext, config: PipelineConfig,
                makeTranslator: @escaping @Sendable (Prompts.TextKind, [GlossaryEntry]) -> UnitTranslator,
                progress: @escaping @Sendable (PipelineProgress) -> Void) {
        self.files = files
        self.ctx = ctx
        self.config = config
        self.makeTranslator = makeTranslator
        self.progress = progress
    }

    public func run() async throws -> PipelineOutcome {
        if let web = WebDocument.load(files.webDocument) { return try await runWeb(web) }
        if let r = try await translator.run() { return finish(r) }
        return try await runPlain()
    }

    /// 用已有的译文重新排版中文 PDF，不翻译（改了字体，或者译文是从别的 Mac 同步来的）
    public func renderOnly() async throws -> PipelineOutcome {
        if let web = WebDocument.load(files.webDocument) {
            guard let doc = SegmentedDocument.load(files.segments) else { throw PipelineError.aborted("还没有翻译结果") }
            let done = Dictionary(doc.units.filter { $0.state == .done }.map { ($0.source, $0.translation ?? "") }, uniquingKeysWith: { a, _ in a })
            let translations = Dictionary(web.translatableItems.compactMap { it in done[it.text].map { (it.key, $0) } }, uniquingKeysWith: { a, _ in a })
            guard !translations.isEmpty else { throw PipelineError.aborted("已有的译文和这份网页对不上，需要重新翻译") }
            progress(PipelineProgress(stage: "排版中文 PDF", fraction: 0.5))
            try WebPDFRenderer.render(web, imagesDir: files.webImagesDir, translations: translations, to: files.translatedPDF)
            var outcome = PipelineOutcome()
            outcome.pdf = files.translatedPDF
            outcome.total = doc.units.count
            outcome.failed = doc.units.filter { $0.state == .failed }.count
            return outcome
        }
        guard let r = try await translator.run(renderOnly: true) else { throw PipelineError.aborted("这份 PDF 的版面没法重新排版") }
        if r.pdf == nil { throw PipelineError.aborted("排版中文 PDF 失败：\(r.problem ?? "")") }
        return finish(r)
    }

    private var translator: PDFTranslator {
        PDFTranslator(work: files, source: files.originalPDF, output: files.translatedPDF, ctx: ctx, config: config, makeTranslator: makeTranslator, progress: progress)
    }

    private func finish(_ r: PDFTranslator.Result) -> PipelineOutcome {
        var payload = BilingualExporter.Payload(blocks: BilingualExporter.layoutBlocks(r.doc), macros: [:], images: [:], baseURL: files.dir.absoluteString)
        payload.plain = true
        payload.math = true
        BilingualExporter.write(payload, to: files.bilingual)
        var outcome = PipelineOutcome()
        outcome.pdf = r.pdf
        outcome.total = r.doc.units.count
        outcome.failed = r.doc.units.filter { $0.state == .failed }.count
        outcome.titleZh = r.doc.units.first { $0.kind == .title && $0.state == .done }?.translation.map(InlineMath.plain)
        // “摘要”标题后面的那一段
        if let k = r.layout.blocks.firstIndex(where: { $0.kind == .heading && $0.text.lowercased().hasPrefix("abstract") }), k + 1 < r.doc.units.count, r.layout.blocks[k + 1].kind == .body {
            outcome.abstractZh = r.doc.units[k + 1].translation.map(InlineMath.plain)
        }
        if let p = r.problem { outcome.message = "已生成双语对照，但中文 PDF 排版失败：\(p)" }
        progress(PipelineProgress(stage: "完成", fraction: 1, done: r.doc.doneCount, total: r.doc.units.count, failed: outcome.failed))
        return outcome
    }

    /// 版面认不出来（或者不是英文）：退回逐段双语对照
    func runPlain() async throws -> PipelineOutcome {
        progress(PipelineProgress(stage: "提取 PDF 文本", fraction: 0.03))
        let paragraphs = PaperText.pdfParagraphs(files.originalPDF)
        guard !paragraphs.isEmpty else { throw PipelineError.aborted("这份 PDF 里没有认出可以翻译的文字") }
        var units: [TransUnit] = []
        var template = ""
        for (k, p) in paragraphs.enumerated() {
            let id = k + 1
            units.append(TransUnit(id: id, kind: .paragraph, source: p, translation: nil, state: .pending, hash: StableHash.hex(p)))
            template += Marker.unit(id) + "\n\n"
        }
        var doc = SegmentedDocument(mainName: "", template: template, placeholders: [:], units: units)
        // 断点续翻
        if !config.retranslateAll, let old = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)), old.mainName.isEmpty {
            var bySource: [String: TransUnit] = [:]
            for u in old.units where u.state == .done { bySource[u.source] = u }
            for k in doc.units.indices { if let o = bySource[doc.units[k].source] { doc.units[k].translation = o.translation; doc.units[k].state = .done } }
        }
        var cfg = config
        cfg.plainText = true
        let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { [makeTranslator] in makeTranslator(.plain, $0) }, progress: progress)
        // 与 LaTeX 模式一样先提取术语表，保证全文译名统一
        progress(PipelineProgress(stage: "提取术语表", fraction: 0.04))
        let glossary = await pipeline.loadOrBuildGlossary(doc: doc)
        try Task.checkCancellation()
        try await pipeline.translate(&doc, glossary: glossary, fractionRange: 0.06...0.97)
        try pipeline.save(doc)
        // 导出双语 JSON（纯文本模式）
        let blocks = doc.units.map { BilingualExporter.Block(t: "u", id: $0.id, kind: "plain", en: $0.source, zh: $0.state == .done ? $0.translation : nil, state: $0.state.rawValue, key: "u\($0.id)") }
        var payload = BilingualExporter.Payload(blocks: blocks, macros: [:], images: [:], baseURL: files.dir.absoluteString)
        payload.plain = true
        BilingualExporter.write(payload, to: files.bilingual)
        var outcome = PipelineOutcome()
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.message = "这份 PDF 的版面没有认清楚，只生成了逐段双语对照，没有中文 PDF。"
        progress(PipelineProgress(stage: "完成", fraction: 1, done: doc.doneCount, total: doc.units.count, failed: outcome.failed))
        return outcome
    }

    // MARK: 网页报告

    /// 网页导入的文章：按网页结构（标题、段落、列表、图注）切分翻译，生成双语对照和同样版式的中文 PDF
    func runWeb(_ web: WebDocument) async throws -> PipelineOutcome {
        progress(PipelineProgress(stage: "整理网页内容", fraction: 0.03))
        let items = web.translatableItems
        guard !items.isEmpty else { throw PipelineError.aborted("网页里没有可翻译的正文") }
        var units: [TransUnit] = []
        var template = ""
        var keyOf: [Int: String] = [:]
        for (k, it) in items.enumerated() {
            let id = k + 1
            keyOf[id] = it.key
            units.append(TransUnit(id: id, kind: it.isTitle ? .title : (it.isCaption ? .caption : .paragraph), source: it.text,
                                   translation: nil, state: .pending, hash: StableHash.hex(it.text)))
            template += Marker.unit(id) + "\n\n"
        }
        var doc = SegmentedDocument(mainName: "", template: template, placeholders: [:], units: units)
        // 断点续翻：按原文匹配（网页更新后没变的段落也能复用）
        if !config.retranslateAll, let old = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)), old.mainName.isEmpty {
            var bySource: [String: TransUnit] = [:]
            for u in old.units where u.state == .done { bySource[u.source] = u }
            for k in doc.units.indices { if let o = bySource[doc.units[k].source] { doc.units[k].translation = o.translation; doc.units[k].state = .done } }
        }
        var cfg = config
        cfg.plainText = true
        let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { [makeTranslator] in makeTranslator(.plain, $0) }, progress: progress)
        progress(PipelineProgress(stage: "提取术语表", fraction: 0.04))
        let glossary = await pipeline.loadOrBuildGlossary(doc: doc)
        try Task.checkCancellation()
        try await pipeline.translate(&doc, glossary: glossary, fractionRange: 0.06...0.9)
        try pipeline.save(doc)

        var translations: [String: String] = [:]
        for u in doc.units where u.state == .done {
            if let key = keyOf[u.id], let t = u.translation { translations[key] = t }
        }
        Self.exportWebBilingual(web, translations: translations, units: doc.units, keyOf: keyOf, files: files)

        progress(PipelineProgress(stage: "排版中文 PDF", fraction: 0.94))
        var outcome = PipelineOutcome()
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.titleZh = translations["title"]
        do {
            try WebPDFRenderer.render(web, imagesDir: files.webImagesDir, translations: translations, to: files.translatedPDF)
            outcome.pdf = files.translatedPDF
        } catch {
            outcome.message = "已生成双语对照，但中文 PDF 排版失败：\(error.localizedDescription)"
        }
        progress(PipelineProgress(stage: "完成", fraction: 1, done: doc.doneCount, total: doc.units.count, failed: outcome.failed))
        return outcome
    }

    /// 双语视图的数据：按网页顺序输出标题、段落、图片、视频、代码等
    static func exportWebBilingual(_ web: WebDocument, translations: [String: String], units: [TransUnit], keyOf: [Int: String], files: PaperFiles) {
        var unitByKey: [String: TransUnit] = [:]
        for u in units { if let k = keyOf[u.id] { unitByKey[k] = u } }
        var blocks: [BilingualExporter.Block] = []
        func unit(_ key: String, _ en: String, kind: String) {
            let u = unitByKey[key]
            blocks.append(BilingualExporter.Block(t: "u", id: u?.id, kind: kind, en: en, zh: u?.state == .done ? u?.translation : nil,
                                                  state: u?.state.rawValue ?? "pending", key: key))
        }
        func raw(_ kind: String, _ en: String, key: String) {
            blocks.append(BilingualExporter.Block(t: "raw", id: nil, kind: kind, en: en, zh: nil, state: nil, key: key))
        }
        blocks.append(BilingualExporter.Block(t: "title", id: unitByKey["title"]?.id, kind: "plain", en: web.title,
                                              zh: translations["title"], state: nil, key: "title"))
        if let s = web.subtitle { unit("subtitle", s, kind: "subtitle") }
        for (i, b) in web.blocks.enumerated() {
            let text = b.text ?? ""
            if b.isReference {
                if b.k == "h" { unit("t\(i)", text, kind: "h\(min(4, max(2, b.level ?? 2)))") } else { raw("ref", b.k == "li" ? "• " + text : text, key: "r\(i)") }
                continue
            }
            switch b.k {
            case "h": unit("t\(i)", text, kind: "h\(min(4, max(2, b.level ?? 2)))")
            case "p": unit("t\(i)", text, kind: "plain")
            case "li": unit("t\(i)", text, kind: "li")
            case "quote": unit("t\(i)", text, kind: "quote")
            case "code": raw("code", text, key: "r\(i)")
            case "table":
                if let c = b.caption, !c.isEmpty { unit("c\(i)", c, kind: "caption") }
                raw("code", text, key: "r\(i)")
            case "fig":
                if let name = b.image { raw("img", files.webImagesDir.appendingPathComponent(name).path, key: "f\(i)") }
                if let v = b.video { raw("video", v, key: "v\(i)") } else if let l = b.link { raw("link", l, key: "l\(i)") }
                if let c = b.caption, !c.isEmpty { unit("c\(i)", c, kind: "caption") }
            default:
                if !text.isEmpty { raw("plain", text, key: "r\(i)") }
            }
        }
        var payload = BilingualExporter.Payload(blocks: blocks, macros: [:], images: [:], baseURL: files.dir.absoluteString)
        payload.plain = true
        BilingualExporter.write(payload, to: files.bilingual)
    }
}
