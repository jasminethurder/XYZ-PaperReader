import Foundation
import PDFKit

/// 按版面翻译一份 PDF：找出正文、标题和图注，逐段翻译，再放回原来的位置生成中文 PDF
struct PDFTranslator {
    /// 译文和日志放在哪里（补充材料有自己的工作目录）
    let work: PaperFiles
    let source: URL
    let output: URL
    let ctx: PaperContext
    let config: PipelineConfig
    let makeTranslator: @Sendable (Prompts.TextKind, [GlossaryEntry]) -> UnitTranslator
    let progress: @Sendable (PipelineProgress) -> Void

    struct Result {
        var doc: SegmentedDocument
        var layout: PDFLayout
        var pdf: URL?
        /// 译文已经有了，但中文 PDF 没有生成
        var problem: String?
    }

    /// 挑出来的文字至少占全文（不含参考文献）的几成，才值得按版面来做
    static let minCoverage = 0.25

    /// - Parameter renderOnly: 用已有的译文重新排版，不翻译
    /// - Returns: 这份 PDF 的版面不适合（例如不是英文）时为空
    func run(renderOnly: Bool = false) async throws -> Result? {
        guard let pdf = PDFDocument(url: source), !pdf.isLocked, pdf.pageCount > 0 else { throw PipelineError.aborted("无法读取 PDF，请检查文件是否损坏或需要密码") }
        let progress = self.progress
        progress(PipelineProgress(stage: "分析版面", fraction: 0.01))
        let boxed = Unchecked(pdf)
        let layout = await Task.detached(priority: .userInitiated) {
            PDFLayout.analyze(boxed.value) { p, n in progress(PipelineProgress(stage: "分析版面（第 \(p + 1) / \(n) 页）", fraction: 0.01 + 0.04 * Double(p) / Double(max(1, n)))) }
        }.value
        try Task.checkCancellation()
        guard layout.blocks.contains(where: { $0.kind == .body }), layout.coverage >= Self.minCoverage else { return nil }

        var units: [TransUnit] = [], template = ""
        for (k, b) in layout.blocks.enumerated() {
            var u = TransUnit(id: k + 1, kind: b.kind == .title ? .title : b.kind == .caption ? .caption : .paragraph, source: b.text, translation: nil, state: .pending, hash: StableHash.hex(b.text))
            if b.kind == .heading { u.role = TransUnit.heading }
            units.append(u)
            template += Marker.unit(k + 1) + "\n\n"
        }
        var doc = SegmentedDocument(mainName: "", template: template, placeholders: [:], units: units)
        // 断点续翻：原文相同的段落直接用
        if !config.retranslateAll || renderOnly, let old = SegmentedDocument.load(work.segments), old.mainName.isEmpty {
            let done = Dictionary(old.units.filter { $0.state == .done }.map { ($0.source, $0.translation) }, uniquingKeysWith: { a, _ in a })
            for k in doc.units.indices { if let t = done[doc.units[k].source] { doc.units[k].translation = t; doc.units[k].state = .done } }
        }
        if renderOnly {
            guard doc.doneCount > 0 else { throw PipelineError.aborted("已有的译文和这份 PDF 对不上，需要重新翻译") }
        } else {
            var cfg = config
            cfg.plainText = true
            let ocr = layout.hasScans, make = makeTranslator
            let pipeline = TranslationPipeline(files: work, ctx: ctx, config: cfg, makeTranslator: { make(.layout(ocr: ocr), $0) }, progress: progress)
            progress(PipelineProgress(stage: "提取术语表", fraction: 0.05))
            let glossary = await pipeline.loadOrBuildGlossary(doc: doc)
            try Task.checkCancellation()
            try await pipeline.translate(&doc, glossary: glossary, fractionRange: 0.07...0.9)
            try pipeline.save(doc)
        }

        var result = Result(doc: doc, layout: layout)
        progress(PipelineProgress(stage: "排版中文 PDF", fraction: 0.91))
        let translations = Dictionary(uniqueKeysWithValues: doc.units.enumerated().compactMap { k, u in u.state == .done ? u.translation.map { (k, $0) } : nil })
        let title = doc.units.first { $0.kind == .title }?.translation, fonts = config.typeset.fonts, output = output
        do {
            try await Task.detached(priority: .userInitiated) {
                _ = try PDFLayoutRenderer.render(boxed.value, layout: layout, translations: translations, fonts: fonts, title: title, to: output) { p, n in
                    progress(PipelineProgress(stage: "排版中文 PDF（第 \(p + 1) / \(n) 页）", fraction: 0.91 + 0.08 * Double(p) / Double(max(1, n))))
                }
            }.value
            result.pdf = output
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            result.problem = error.localizedDescription
        }
        return result
    }
}

/// 只在一处使用、但类型没有标成 Sendable 的对象
struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ v: T) { value = v }
}

/// 补充材料的翻译。译文 PDF 和原文页数相同，看中文时接在正文译文后面
public enum SupplementTranslator {
    /// 还没翻译的（fresh = 全部重来）
    public static func pending(_ files: PaperFiles, fresh: Bool = false) -> [PaperFiles.Supplement] { files.supplements.filter { fresh || !$0.isTranslated } }

    /// 逐份翻译。别的 Mac 同步来译文的，只在本机排版，不用再翻译
    /// - Returns: 译好了几份
    public static func run(files: PaperFiles, ctx: PaperContext, config: PipelineConfig, fresh: Bool = false,
                           makeTranslator: @escaping @Sendable (Prompts.TextKind, [GlossaryEntry]) -> UnitTranslator,
                           progress: @escaping @Sendable (PipelineProgress) -> Void) async throws -> Int {
        let fm = FileManager.default
        var done = 0
        for s in pending(files, fresh: fresh) {
            try Task.checkCancellation()
            let work = PaperFiles(dir: s.work)
            try fm.ensureDirectory(s.work)
            if !fm.fileExists(atPath: work.segments.path), fm.fileExists(atPath: s.segments.path) { try? fm.copyItem(at: s.segments, to: work.segments) }
            // 和正文用同一份术语表，译名才一致
            if fm.fileExists(atPath: files.glossary.path) { try? fm.copyReplacing(files.glossary, to: work.glossary) }
            let translator = PDFTranslator(work: work, source: s.url, output: s.translated, ctx: ctx, config: config, makeTranslator: makeTranslator) { p in
                var p = p
                p.stage = s.title + " · " + p.stage
                progress(p)
            }
            // 每段都有译文：只差排版
            let ready = !fresh && SegmentedDocument.load(work.segments).map { d in !d.units.isEmpty && d.units.allSatisfy { $0.state == .done } } ?? false
            var r = ready ? try? await translator.run(renderOnly: true) : nil
            try Task.checkCancellation()
            if r?.pdf == nil { r = try await translator.run() }
            guard let r else { continue }    // 不是英文，或者没有成段的文字
            if let d = try? JSONEncoder().encode(r.doc) { try JSONFile.writeIfChanged(d, to: s.segments) }
            if r.pdf != nil { done += 1 }
        }
        BilingualExporter.refreshSupplements(files)
        return done
    }
}
