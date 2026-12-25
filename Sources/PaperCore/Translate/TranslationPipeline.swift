import Foundation

/// 翻译器抽象：输入若干片段，返回模型的原始输出（按片段 id）
public protocol UnitTranslator: Sendable {
    func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String]
    /// 流式版本：onPartial 会在输出过程中多次调用，每次给出“目前已完整输出的全部片段”。
    /// 用于实时进度，以及请求中途失败时保留已完成的部分。
    func translate(_ items: [(id: Int, source: String)], retryNote: String?,
                   onPartial: (@Sendable ([Int: String]) -> Void)?) async throws -> [Int: String]
}

public extension UnitTranslator {
    func translate(_ items: [(id: Int, source: String)], retryNote: String?,
                   onPartial: (@Sendable ([Int: String]) -> Void)?) async throws -> [Int: String] {
        try await translate(items, retryNote: retryNote)
    }
}

/// 从流式文本中找出已经完整输出的 <seg> 片段（只在出现新的 </seg> 时才解析）
final class SegmentStreamWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var reported = 0
    private let onPartial: @Sendable ([Int: String]) -> Void
    init(onPartial: @escaping @Sendable ([Int: String]) -> Void) { self.onPartial = onPartial }

    func update(_ text: String) {
        var closes = 0
        var range = text.startIndex..<text.endIndex
        while let r = text.range(of: "</seg>", range: range) {
            closes += 1
            range = r.upperBound..<text.endIndex
        }
        lock.lock()
        guard closes > reported else { lock.unlock(); return }
        reported = closes
        lock.unlock()
        onPartial(Prompts.parseSegments(text))
    }
}

/// 通过 Codex 翻译
public struct CodexUnitTranslator: UnitTranslator {
    public var baseInstructions: String
    public var model: String?
    public var effort: String?
    /// 超过这么久没有任何输出就判定为卡住（翻译用低思考强度，正常情况下几秒内就会开始输出）
    public var idleTimeout: TimeInterval = 240
    public init(baseInstructions: String, model: String?, effort: String?) {
        self.baseInstructions = baseInstructions
        self.model = model
        self.effort = effort
    }
    public func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String] {
        try await translate(items, retryNote: retryNote, onPartial: nil)
    }
    public func translate(_ items: [(id: Int, source: String)], retryNote: String?,
                          onPartial: (@Sendable ([Int: String]) -> Void)?) async throws -> [Int: String] {
        var opts = CodexThreadOptions(model: model, baseInstructions: baseInstructions, lean: true)
        opts.reasoningSummary = "none"
        let prompt = Prompts.translationBatch(items, retryNote: retryNote)
        var onEvent: (@Sendable (CodexStreamEvent) -> Void)? = nil
        if let onPartial {
            let watcher = SegmentStreamWatcher(onPartial: onPartial)
            onEvent = { ev in if case .text(let t) = ev { watcher.update(t) } }
        }
        let r = try await CodexService.shared.complete(prompt, options: opts, effort: effort, timeout: 1200,
                                                       idleTimeout: idleTimeout, onEvent: onEvent)
        return Prompts.parseSegments(r.text)
    }
}

/// 测试用：不调用模型，给每段加上中文前缀
public struct FakeUnitTranslator: UnitTranslator {
    public init() {}
    public func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String] {
        var out: [Int: String] = [:]
        for it in items { out[it.id] = "【译文】" + it.source }
        return out
    }
}

public struct PipelineConfig: Sendable {
    public var preferredEngine: TeXEngine?
    public var typeset: TypesetOptions
    public var batchChars: Int = 5000
    public var maxBatchItems: Int = 40
    public var concurrency: Int = 4
    public var maxRepairRounds: Int = 6
    public var useGlossary: Bool = true
    public var model: String?
    public var effort: String?
    public var style: String = ""
    public var retranslateAll: Bool = false
    /// 纯文本模式（无 LaTeX 源码）：不做 LaTeX 转义校验
    public var plainText: Bool = false
    public init(typeset: TypesetOptions) { self.typeset = typeset }
}

public struct PipelineProgress: Sendable {
    public var stage: String
    public var fraction: Double
    public var done: Int = 0
    public var total: Int = 0
    public var failed: Int = 0
}

public struct PipelineOutcome: Sendable {
    public var pdf: URL?
    public var engine: TeXEngine?
    public var total: Int = 0
    public var failed: Int = 0
    public var reverted: Int = 0
    public var compileErrors: [String] = []
    public var titleZh: String?
    /// 译文标题的 LaTeX；名字画在图里时，要结合原标题才能还原（见 `LatexTitle.translated`）
    public var titleTex: String?
    /// 对应的原文标题
    public var titleSource: String?
    public var abstractZh: String?
    public var message: String?
    /// Codex 这次修了哪些地方
    public var fix: CompileFix?
}

public enum PipelineError: LocalizedError {
    case noSource
    case aborted(String)
    public var errorDescription: String? {
        switch self {
        case .noSource: return "这篇论文没有 LaTeX 源码"
        case .aborted(let s): return s
        }
    }
}

/// LaTeX 翻译流水线：解析 → 术语表 → 分批翻译（并行）→ 校验/重试 → 编译（自动回退出错段落）
public final class TranslationPipeline: @unchecked Sendable {
    public let files: PaperFiles
    public let ctx: PaperContext
    public var config: PipelineConfig
    let makeTranslator: @Sendable ([GlossaryEntry]) -> UnitTranslator
    let progress: @Sendable (PipelineProgress) -> Void
    /// 日志可能被并行的原文编译检查与翻译同时写入
    private let logLock = NSLock()
    private var logStarted = false
    private static let logDateFormatter = ISO8601DateFormatter()
    private let store: LibraryStore?
    /// 实际使用的排版设置（中文字体可能因检查结果被自动替换）
    private var typeset: TypesetOptions
    private var cjkProblems: [String] = []
    /// 原文编译不过时，第一个引擎报的第一处错误（给用户看的，一行）
    private var baselineFailure: String?
    private let missedBox = LockedBox(0)
    /// 上次让 Codex 修好的地方，每次编译都照着再改一遍
    private var fix: CompileFix?

    public init(files: PaperFiles, ctx: PaperContext, config: PipelineConfig, store: LibraryStore? = nil,
                makeTranslator: @escaping @Sendable ([GlossaryEntry]) -> UnitTranslator,
                progress: @escaping @Sendable (PipelineProgress) -> Void) {
        self.files = files
        self.ctx = ctx
        self.config = config
        self.store = store
        self.makeTranslator = makeTranslator
        self.progress = progress
        self.typeset = config.typeset
        self.fix = CompileFix.load(files.compileFix)
    }

    /// 追加一行日志（每次运行的第一行会清空旧日志）
    func log(_ s: String) {
        let line = "[\(Self.logDateFormatter.string(from: Date()))] \(s)\n"
        let data = Data(line.utf8)
        logLock.lock(); defer { logLock.unlock() }
        try? FileManager.default.ensureDirectory(files.logsDir)
        if !logStarted || !FileManager.default.fileExists(atPath: files.translateLog.path) {
            logStarted = true
            try? data.write(to: files.translateLog, options: .atomic)
            return
        }
        if let h = try? FileHandle(forWritingTo: files.translateLog) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        }
    }

    // MARK: 1. 解析

    public func prepare() throws -> (LatexProject, SegmentedDocument) {
        let project = try LatexProject.detect(root: files.sourceDir)
        var doc = try project.segmented()
        log("主文件：\(project.mainName)，翻译单元 \(doc.units.count) 个，占位符 \(doc.placeholders.count) 个")
        // 合并已有译文（断点续翻）
        if !config.retranslateAll, let old = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)) {
            let reused = Self.reuseTranslations(from: old, into: &doc, plain: config.plainText)
            if reused > 0 { log("复用已有译文 \(reused) 段") }
            Self.keepIDs(of: old, in: &doc)
        }
        try save(doc)
        // 供 AI 使用的全文
        let body = doc.bodyText(translated: false)
        try? TextFile.write(body, to: files.fulltext)
        return (project, doc)
    }

    /// 旧版本翻译时漏掉、现在认得出来的段落数（例如写在导言区的摘要）。
    /// 只在其余译文几乎都对得上时才算，免得顺手把整篇重翻一遍
    public static func missedUnits(_ files: PaperFiles) -> Int {
        guard let old = SegmentedDocument.load(files.segments), let project = try? LatexProject.detect(root: files.sourceDir),
              var fresh = try? project.segmented() else { return 0 }
        _ = reuseTranslations(from: old, into: &fresh, plain: false)
        let pending = fresh.units.filter { $0.state != .done }
        guard !pending.isEmpty, pending.count <= 12, pending.count < fresh.units.count else { return 0 }
        let known = Set(old.units.map { reuseKey($0.source, table: old.placeholders) })
        return pending.filter { !known.contains(reuseKey($0.source, table: fresh.placeholders)) }.count
    }

    func save(_ doc: SegmentedDocument) throws {
        let data = try JSONEncoder().encode(doc)
        // 只是重新编译时译文没有变：文件不动，别的 Mac 不用再收一遍
        try JSONFile.writeIfChanged(data, to: files.segments)
    }

    // MARK: 译文复用

    static let placeholderRegex = try! NSRegularExpression(pattern: #"\[\[M(\d+)\]\]"#)

    /// 按出现顺序取出占位符编号
    static func placeholderNumbers(_ s: String) -> [Int] {
        let ns = s as NSString
        return placeholderRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { Int(ns.substring(with: $0.range(at: 1))) }
    }

    /// 占位符的内容里还可能套着别的占位符和段落（例如图里的图注）：编号都换掉，只比内容
    private static func expanded(_ content: String, table: [String: String], depth: Int = 0) -> String {
        guard depth < 8, content.contains("[[M") || content.contains("\u{E000}") else { return content }
        let ns = content as NSString
        var out = "", last = 0
        for m in placeholderRegex.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += expanded(table[ns.substring(with: m.range(at: 1))] ?? "", table: table, depth: depth + 1)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return unitMarker.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "\u{E000}")
    }

    /// 与占位符编号无关的匹配键：文本中的编号统一抹去，再加上各占位符的实际内容
    static func reuseKey(_ source: String, table: [String: String]) -> String {
        let ns = source as NSString
        let normalized = placeholderRegex.stringByReplacingMatches(in: source, range: NSRange(location: 0, length: ns.length), withTemplate: "[[M]]")
        let contents = placeholderNumbers(source).map { expanded(table[String($0)] ?? "", table: table) }
        return StableHash.hex(normalized + "\u{1}" + contents.joined(separator: "\u{1}"))
    }

    /// 把旧译文中的占位符编号换成新编号；遇到映射之外的编号返回 nil（不复用，宁可重译）
    static func renumber(_ translation: String, map: [Int: Int]) -> String? {
        let ns = translation as NSString
        let matches = placeholderRegex.matches(in: translation, range: NSRange(location: 0, length: ns.length))
        var out = ""
        var last = 0
        for m in matches {
            guard let old = Int(ns.substring(with: m.range(at: 1))), let new = map[old] else { return nil }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += "[[M\(new)]]"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// 合并旧译文：原文完全相同直接复用；只是占位符编号变了（例如前文增删了公式、arXiv 新版本）也能复用。
    static func reuseTranslations(from old: SegmentedDocument, into doc: inout SegmentedDocument, plain: Bool) -> Int {
        var bySource: [String: TransUnit] = [:]
        var byKey: [String: TransUnit] = [:]
        for u in old.units where u.state == .done && u.translation != nil {
            bySource[u.source] = u
            byKey[reuseKey(u.source, table: old.placeholders)] = u
        }
        var reused = 0
        for k in doc.units.indices where doc.units[k].state != .done {
            let unit = doc.units[k]
            // 原文（含占位符编号）完全相同：占位符内容在渲染时才代入，可直接复用
            if let o = bySource[unit.source] {
                doc.units[k].translation = o.translation
                doc.units[k].state = .done
                reused += 1
                continue
            }
            guard let o = byKey[reuseKey(unit.source, table: doc.placeholders)], let t = o.translation else { continue }
            let oldNums = placeholderNumbers(o.source)
            let newNums = placeholderNumbers(unit.source)
            guard oldNums.count == newNums.count else { continue }
            var map: [Int: Int] = [:]
            for (a, b) in zip(oldNums, newNums) { map[a] = b }
            guard let remapped = renumber(t, map: map) else { continue }
            let v = plain ? TranslationValidator.validatePlain(source: unit.source, translation: remapped)
                          : TranslationValidator.validate(source: unit.source, translation: remapped)
            guard let ok = v.text else { continue }
            doc.units[k].translation = ok
            doc.units[k].state = .done
            reused += 1
        }
        return reused
    }

    static let unitMarker = try! NSRegularExpression(pattern: "\u{E000}(\\d+)\u{E001}")

    /// 重新整理以后，同一段沿用原来的编号，新出现的接在最大编号后面。
    /// 对照视图里的高亮和批注是按段落编号记的，编号一变就会错位
    static func keepIDs(of old: SegmentedDocument, in doc: inout SegmentedDocument) {
        var known: [String: [Int]] = [:]
        for u in old.units.reversed() { known[reuseKey(u.source, table: old.placeholders), default: []].append(u.id) }
        var next = (old.units.map(\.id).max() ?? 0) + 1
        var map: [Int: Int] = [:]
        var fresh: [Int] = []
        for u in doc.units {
            if let id = known[reuseKey(u.source, table: doc.placeholders)]?.popLast() { map[u.id] = id } else { fresh.append(u.id) }
        }
        for id in fresh { map[id] = next; next += 1 }
        guard map.contains(where: { $0.key != $0.value }) else { return }
        func renamed(_ s: String) -> String {
            guard s.contains("\u{E000}") else { return s }
            let ns = s as NSString
            var out = "", last = 0
            for m in unitMarker.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let id = Int(ns.substring(with: m.range(at: 1))) ?? 0
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + Marker.unit(map[id] ?? id)
                last = m.range.location + m.range.length
            }
            return out + ns.substring(from: last)
        }
        doc.template = renamed(doc.template)
        doc.placeholders = doc.placeholders.mapValues(renamed)
        for k in doc.units.indices {
            doc.units[k].id = map[doc.units[k].id] ?? doc.units[k].id
            doc.units[k].source = renamed(doc.units[k].source)
            doc.units[k].translation = doc.units[k].translation.map(renamed)
        }
    }

    /// 新的分段只比旧的多包了一对花括号（见 LatexProject.expandIncludes）：译文照样能用，把这对花括号补到同样的位置。
    /// 左花括号后面必须紧挨着占位符，才知道在译文里该放哪儿；右花括号要么也紧挨着占位符，
    /// 要么在原来那一段的末尾（后面只多出间距命令这类不用翻译的内容）。对不上的不动
    static func reuseWrapped(from old: SegmentedDocument, into doc: inout SegmentedDocument) -> Int {
        let candidates = old.units.filter { $0.state == .done && $0.translation != nil }
        let first = try! NSRegularExpression(pattern: #"^\s*(\[\[M\d+\]\])"#)
        let last = try! NSRegularExpression(pattern: #"(\[\[M\d+\]\])\s*$"#)
        let layoutOnly = try! NSRegularExpression(pattern: #"^\s*\}(?:\s|\\[A-Za-z@]+\*?|[-+]?[\d.]+\s*(?:pt|in|cm|mm|em|ex|bp|sp|pc)?|[\[\]{}])*$"#)
        var reused = 0
        for k in doc.units.indices where doc.units[k].state != .done {
            let f = Array(doc.units[k].source.utf8)
            for o in candidates where o.source.utf8.count + 2 <= f.count {
                let s = Array(o.source.utf8)
                var i = 0
                while i < s.count, s[i] == f[i] { i += 1 }
                guard i < s.count, f[i] == LatexScanner.lbrace else { continue }
                var j = i
                while j < s.count, j + 1 < f.count, s[j] == f[j + 1] { j += 1 }
                guard j + 1 < f.count, var t = o.translation else { continue }
                let inner = String(decoding: f[(i + 1)..<(j + 1)], as: UTF8.self)
                let ns = inner as NSString
                guard let a = first.firstMatch(in: inner, range: NSRange(location: 0, length: ns.length)),
                      let ra = t.range(of: ns.substring(with: a.range(at: 1))) else { continue }
                if j == s.count {
                    // 右花括号在原来那一段的末尾之后
                    let rest = String(decoding: f[(j + 1)...], as: UTF8.self)
                    guard layoutOnly.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) != nil else { continue }
                    t.insert("{", at: ra.lowerBound)
                    t += rest
                } else {
                    guard f[j + 1] == LatexScanner.rbrace, Array(f[(j + 2)...]) == Array(s[j...]),
                          let b = last.firstMatch(in: inner, range: NSRange(location: 0, length: ns.length)),
                          let rb = t.range(of: ns.substring(with: b.range(at: 1)), options: .backwards), ra.lowerBound <= rb.lowerBound else { continue }
                    t.insert("}", at: rb.upperBound)
                    t.insert("{", at: ra.lowerBound)
                }
                guard let ok = TranslationValidator.validate(source: doc.units[k].source, translation: t).text else { continue }
                doc.units[k].translation = ok
                doc.units[k].state = .done
                reused += 1
                break
            }
        }
        return reused
    }

    // MARK: 2. 术语表

    public func loadOrBuildGlossary(doc: SegmentedDocument) async -> [GlossaryEntry] {
        // 关闭术语表时不使用旧的缓存；“全部重新翻译”时重新提取
        guard config.useGlossary else { return [] }
        if !config.retranslateAll, let data = try? Data(contentsOf: files.glossary),
           let g = try? JSONDecoder().decode([GlossaryEntry].self, from: data), !g.isEmpty {
            return g
        }
        // 取正文开头约 6000 字符（引言部分）
        let order = doc.unitOrder()
        var excerpt = ""
        let byId = Dictionary(uniqueKeysWithValues: doc.units.map { ($0.id, $0) })
        for id in order {
            guard let u = byId[id] else { continue }
            excerpt += u.source + "\n\n"
            if excerpt.count > 6000 { break }
        }
        do {
            var opts = CodexThreadOptions(model: config.model, baseInstructions: Prompts.glossaryBase, lean: true)
            opts.reasoningSummary = "none"
            let r = try await CodexService.shared.complete(Prompts.glossaryRequest(ctx, excerpt: excerpt), options: opts, effort: config.effort, outputSchema: Prompts.glossarySchema, timeout: 600)
            let terms = Self.parseGlossary(r.text)
            if !terms.isEmpty {
                try? JSONEncoder.pretty.encode(terms).write(to: files.glossary, options: .atomic)
                log("术语表：\(terms.count) 条")
            }
            return terms
        } catch {
            log("术语表生成失败：\(error.localizedDescription)")
            return []
        }
    }

    static func parseGlossary(_ text: String) -> [GlossaryEntry] {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") { t = String(t[a...b]) }
        guard let data = t.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["terms"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return arr.compactMap { d in
            guard let en = d["en"] as? String, let zh = d["zh"] as? String, !en.isEmpty, !zh.isEmpty else { return nil }
            guard seen.insert(en.lowercased()).inserted else { return nil }
            return GlossaryEntry(en: en, zh: zh)
        }
    }

    // MARK: 3. 翻译

    struct Batch: Sendable {
        var items: [(id: Int, source: String)]
        var retryNote: String?
    }

    func makeBatches(_ units: [TransUnit]) -> [Batch] {
        var batches: [Batch] = []
        var cur: [(id: Int, source: String)] = []
        var size = 0
        for u in units {
            let len = u.source.count
            if !cur.isEmpty && (size + len > config.batchChars || cur.count >= config.maxBatchItems) {
                batches.append(Batch(items: cur))
                cur = []
                size = 0
            }
            cur.append((u.id, u.source))
            size += len
        }
        if !cur.isEmpty { batches.append(Batch(items: cur)) }
        return batches
    }

    /// 额度用尽、未登录、取消：不再重试
    static func isFatal(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let c = error as? CodexError {
            if case .cancelled = c { return true }
            return c.isQuotaOrAuth
        }
        let msg = error.localizedDescription.lowercased()
        return msg.contains("usage limit") || msg.contains("unauthorized") || msg.contains("quota")
    }

    /// 速率限制：等更久再重试，而不是中止整篇翻译
    static func isRateLimited(_ error: Error) -> Bool {
        if let c = error as? CodexError { return c.isRateLimited }
        let msg = error.localizedDescription.lowercased()
        return msg.contains("rate limit") || msg.contains("too many requests")
    }

    public func translate(_ doc: inout SegmentedDocument, glossary: [GlossaryEntry], fractionRange: ClosedRange<Double>) async throws {
        let translator = makeTranslator(glossary)
        let order = doc.unitOrder()
        var index: [Int: Int] = [:]
        for (k, u) in doc.units.enumerated() { index[u.id] = k }
        let total = doc.units.count

        // 进度：已落盘的计数 + 正在输出中的批次里已完整收到的片段数（流式回调在其它线程，故用锁）
        let counts = LockedBox((done: 0, failed: 0))
        let inflight = LockedBox<[Int: Int]>([:])
        let stageBox = LockedBox("翻译中")
        let progress = self.progress
        let lo = fractionRange.lowerBound, hi = fractionRange.upperBound
        let emit: @Sendable () -> Void = {
            let c = counts.with { $0 }
            let extra = inflight.with { $0.values.reduce(0, +) }
            let done = min(total, c.done + extra)
            let f = total == 0 ? 1 : Double(min(total, done + c.failed)) / Double(total)
            progress(PipelineProgress(stage: stageBox.with { $0 }, fraction: lo + (hi - lo) * f, done: done, total: total, failed: c.failed))
        }
        func report(_ stage: String) {
            let done = doc.units.filter { $0.state == .done }.count
            let failed = doc.units.filter { $0.state == .failed }.count
            counts.with { $0 = (done, failed) }
            stageBox.with { $0 = stage }
            emit()
        }

        // 第一轮：批量翻译
        let pending = order.compactMap { index[$0] }.map { doc.units[$0] }.filter { $0.state == .pending || $0.state == .failed }
        var batches = makeBatches(pending)
        log("待翻译 \(pending.count) 段，分 \(batches.count) 批，并发 \(config.concurrency)")
        report("翻译中")

        func apply(_ result: [Int: String], batch: Batch, missingReason: String?, doc: inout SegmentedDocument) {
            for it in batch.items {
                guard let k = index[it.id] else { continue }
                if let raw = result[it.id] {
                    let v = config.plainText ? TranslationValidator.validatePlain(source: it.source, translation: raw)
                                             : TranslationValidator.validate(source: it.source, translation: raw)
                    if let t = v.text {
                        doc.units[k].translation = t
                        doc.units[k].state = .done
                        doc.units[k].error = nil
                    } else {
                        doc.units[k].state = .failed
                        doc.units[k].error = v.problem
                    }
                } else {
                    doc.units[k].state = .failed
                    doc.units[k].error = missingReason ?? "模型输出中缺少该片段"
                }
            }
        }

        for pass in 0..<2 {
            if batches.isEmpty { break }
            var fatal: Error? = nil
            try await withThrowingTaskGroup(of: (Int, [Int: String]?, String?).self) { group in
                var next = 0
                func addTask() {
                    guard next < batches.count else { return }
                    let bi = next
                    let batch = batches[bi]
                    next += 1
                    group.addTask {
                        var lastErr: Error?
                        var remaining = batch.items
                        var collected: [Int: String] = [:]
                        for attempt in 0..<3 {
                            try Task.checkCancellation()
                            let partial = LockedBox<[Int: String]>([:])
                            let already = collected.count
                            do {
                                let r = try await translator.translate(remaining, retryNote: batch.retryNote) { got in
                                    partial.with { $0 = got }
                                    inflight.with { $0[bi] = already + got.count }
                                    emit()
                                }
                                collected.merge(r) { _, new in new }
                                return (bi, collected, nil)
                            } catch {
                                lastErr = error
                                if Self.isFatal(error) { throw error }
                                // 保留这次已经完整输出的片段，下一次只翻译剩下的
                                collected.merge(partial.with { $0 }) { _, new in new }
                                remaining = remaining.filter { collected[$0.id] == nil }
                                if remaining.isEmpty { return (bi, collected, nil) }
                                let seconds = Self.isRateLimited(error) ? 20 * (attempt + 1) : 2 * (attempt + 1)
                                try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                            }
                        }
                        let message = lastErr?.localizedDescription ?? "未知错误"
                        return (bi, collected.isEmpty ? nil : collected, message)
                    }
                }
                for _ in 0..<max(1, config.concurrency) { addTask() }
                while true {
                    let item: (Int, [Int: String]?, String?)?
                    do {
                        item = try await group.next()
                    } catch {
                        fatal = error
                        group.cancelAll()
                        break
                    }
                    guard let (bi, result, err) = item else { break }
                    inflight.with { $0[bi] = nil }
                    if let result {
                        apply(result, batch: batches[bi], missingReason: err, doc: &doc)
                        if let err { log("第 \(bi + 1) 批只完成了 \(result.count)/\(batches[bi].items.count) 段：\(err)") }
                    } else {
                        log("第 \(bi + 1) 批失败：\(err ?? "")")
                        for it in batches[bi].items {
                            if let k = index[it.id] { doc.units[k].state = .failed; doc.units[k].error = err }
                        }
                    }
                    try? save(doc)
                    report(pass == 0 ? "翻译中" : "重试未通过校验的段落")
                    addTask()
                }
            }
            if let fatal { throw fatal }
            try Task.checkCancellation()

            // 第二轮：逐段重试未通过校验的片段，附上错误原因
            let failed = doc.units.filter { $0.state == .failed }
            if failed.isEmpty || pass == 1 { break }
            log("\(failed.count) 段未通过校验，逐段重试")
            batches = failed.map { u in
                Batch(items: [(u.id, u.source)], retryNote: "上一次的译文有问题：\(u.error ?? "格式错误")。请严格保留每个 [[Mn]] 占位符和 LaTeX 命令，花括号要配对。")
            }
        }
        let failedCount = doc.units.filter { $0.state == .failed }.count
        if failedCount > 0 { log("最终有 \(failedCount) 段未能翻译，将保留英文原文") }
    }

    // MARK: 4. 编译

    struct BaselineInfo {
        var engine: TeXEngine?
        var errorSet: Set<String>
    }

    static func normalizeError(_ e: CompileError) -> String {
        var first = e.message.components(separatedBy: "\n").first ?? e.message
        if let r = first.range(of: #"^[^:]+:\d+:\s*"#, options: .regularExpression) { first.removeSubrange(r) }
        return first.trimmingCharacters(in: .whitespaces)
    }

    func engineOrder(_ tc: TeXToolchain) -> [TeXEngine] {
        var order: [TeXEngine] = []
        if let p = config.preferredEngine, tc.available.contains(p) { order.append(p) }
        for e in [TeXEngine.xelatex, .tectonic, .pdflatex] where tc.available.contains(e) && !order.contains(e) { order.append(e) }
        return order
    }

    func prepareBuildDir(_ engine: TeXEngine) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: files.buildDir.path) { try fm.removeItem(at: files.buildDir) }
        try fm.copyItem(at: files.sourceDir, to: files.buildDir)
        if engine != .pdflatex {
            let main = (try? LatexProject.detect(root: files.sourceDir)).map(buildMainDir) ?? files.buildDir
            LatexInjector.adaptFiles(in: files.buildDir, main: main)
        }
        if let fix, let main = try? LatexProject.detect(root: files.sourceDir).mainFile.relativePath(from: files.sourceDir) {
            let missed = fix.applyFiles(in: files.buildDir, except: main)
            if missed > 0 { log("上次的编译修复有 \(missed) 处对不上现在的源码，已跳过") }
        }
    }

    /// 写入主文件，返回“写入后的行号 → 译文里的行号”
    @discardableResult
    func writeMain(_ text: String, project: LatexProject, engine: TeXEngine) throws -> @Sendable (Int) -> Int {
        let injected = LatexInjector.inject(text, engine: engine, options: typeset)
        let rel = project.mainFile.relativePath(from: files.sourceDir)
        let fixed = fix?.apply(to: injected, file: rel) ?? .init(text: injected)
        if fixed.missed > 0, fixed.missed != lastMissed { log("上次的编译修复有 \(fixed.missed) 处对不上现在的译文，已跳过") }
        lastMissed = fixed.missed
        try TextFile.write(fixed.text, to: files.buildDir.appendingPathComponent(rel))
        let offset = injected.components(separatedBy: "\n").count - text.components(separatedBy: "\n").count
        let original = fixed.originalLine
        return { original($0) - offset }
    }
    private var lastMissed: Int {
        get { missedBox.with { $0 } }
        set { missedBox.with { $0 = newValue } }
    }

    var buildMainDir: (LatexProject) -> URL {
        { p in self.files.buildDir.appendingPathComponent(p.mainFile.relativePath(from: self.files.sourceDir)).deletingLastPathComponent() }
    }

    /// 原文编译检查的结果缓存（源码、排版设置、TeX 环境都没变时可跳过，“仅重新编译”因此快很多）
    struct BaselineCache: Codable {
        var key: String
        var engine: TeXEngine
        var errors: [String]
        var fonts: CJKFontSet
    }

    var baselineCacheURL: URL { files.logsDir.appendingPathComponent("baseline-cache.json") }

    func baselineKey(original: String, toolchain tc: TeXToolchain) -> String {
        // 必须排序键名：JSONEncoder 默认的键顺序每次启动可能不同，会让缓存永远命中不了
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let typesetJSON = (try? encoder.encode(config.typeset)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let parts = [original, config.preferredEngine?.rawValue ?? "", typesetJSON, tc.xelatex ?? "", tc.pdflatex ?? "", tc.tectonic ?? "", "inject-\(LatexInjector.version)"]
            + (fix.map { ["fix-\($0.date.timeIntervalSince1970)"] } ?? [])
        return StableHash.hex(parts.joined(separator: "\u{1}"), bytes: 16)
    }

    /// 编译原文（注入中文支持但不翻译），选出能用的引擎并记录原文自身的错误
    /// - quiet: 与翻译并行执行时不汇报阶段，避免进度文字来回跳动
    public func baseline(_ doc: SegmentedDocument, project: LatexProject, quiet: Bool = false) async throws -> (TeXEngine?, Set<String>) {
        let tc = TeXToolchain.detect()
        guard tc.hasAny else { return (nil, []) }
        let original = doc.render(translated: false).text
        let key = baselineKey(original: original, toolchain: tc)
        if let data = try? Data(contentsOf: baselineCacheURL), let cache = try? JSONDecoder().decode(BaselineCache.self, from: data),
           cache.key == key, tc.available.contains(cache.engine) {
            if !FileManager.default.fileExists(atPath: files.buildDir.path) { try prepareBuildDir(cache.engine) }
            typeset.fonts = cache.fonts
            log("原文编译检查：使用缓存结果（\(cache.engine.rawValue)）")
            return (cache.engine, Set(cache.errors))
        }
        // Codex 修过这篇：修好的正是原文也编译不过的地方，不用再检查原文，直接用当时的引擎
        if let fix, tc.available.contains(fix.engine), fix.preferred == config.preferredEngine,
           let fonts = await CJKDoctor.resolveFonts(preferred: config.typeset.fonts, engine: fix.engine, toolchain: tc).0 {
            typeset.fonts = fonts
            try prepareBuildDir(fix.engine)
            log("沿用 Codex 的编译修复（\(fix.count) 处，\(fix.engine.rawValue)）")
            return (fix.engine, Set(fix.errors))
        }
        for engine in engineOrder(tc) {
            try Task.checkCancellation()
            // 先用中文样张确认这个引擎能正常显示中文（避免生成满是方块的 PDF）
            if !quiet { progress(PipelineProgress(stage: "检查中文排版环境（\(engine.rawValue)）", fraction: 0.05)) }
            let (fonts, probe) = await CJKDoctor.resolveFonts(preferred: config.typeset.fonts, engine: engine, toolchain: tc)
            guard let fonts else {
                let msg = "\(engine.rawValue) 无法正常排版中文：\(probe.summary)"
                log(msg)
                cjkProblems.append(msg)
                continue
            }
            if engine != .pdflatex && fonts != config.typeset.fonts {
                log("部分中文字体不可用，已自动改用：\(fonts.summary)")
            }
            typeset.fonts = fonts
            if !quiet { progress(PipelineProgress(stage: "检查原文能否编译（\(engine.rawValue)）", fraction: 0.06)) }
            // 每个引擎都从干净的目录开始：上一个引擎崩溃时留下的半截 .aux 会让下一个也出错
            try prepareBuildDir(engine)
            _ = try writeMain(original, project: project, engine: engine)
            let r = await LatexCompiler.compile(dir: buildMainDir(project), mainName: project.mainName, engine: engine, toolchain: tc, hadBbl: project.hasBbl)
            try Task.checkCancellation()
            let truncated = r.succeeded ? truncation(r) : nil
            log("原文编译（\(engine.rawValue)）：\(r.succeeded ? (truncated == nil ? "成功" : "不完整") : "失败")，\(r.pageCount) 页，\(r.errors.count) 个错误，\(String(format: "%.1f", r.duration))s")
            if let truncated { log("  \(truncated)，改试其他引擎") }
            if r.succeeded && truncated == nil {
                let errors = Set(r.errors.map(Self.normalizeError))
                let cache = BaselineCache(key: key, engine: engine, errors: Array(errors), fonts: fonts)
                try? FileManager.default.ensureDirectory(files.logsDir)
                try? JSONEncoder().encode(cache).write(to: baselineCacheURL, options: .atomic)
                return (engine, errors)
            }
            try? r.log.write(to: files.logsDir.appendingPathComponent("baseline-\(engine.rawValue).log"), atomically: true, encoding: .utf8)
            if baselineFailure == nil, let first = r.errors.first?.message.components(separatedBy: "\n").first {
                baselineFailure = "\(engine.rawValue)：\(first.prefix(160))"
            }
        }
        return (nil, [])
    }

    /// “无法编译”的说明：带上第一处错误，方便判断是缺宏包还是源码本身的问题
    func cannotCompileMessage(_ head: String) -> String {
        guard let f = baselineFailure else { return head }
        return head + "（\(f)）。完整记录在编译日志里"
    }

    /// 编译出了 PDF，但明显不完整（TeX 因错误太多中途停止，或页数远少于原文）时返回说明
    func truncation(_ r: CompileResult) -> String? {
        if r.log.contains("That makes 100 errors") || r.log.contains("Emergency stop") {
            return "编译中途因错误过多停止，只生成了 \(r.pageCount) 页"
        }
        let original = LatexCompiler.pageCount(files.originalPDF)
        if original >= 4 && r.pageCount * 2 < original {
            return "只生成了 \(r.pageCount) 页（原文 \(original) 页），编译中途出错"
        }
        return nil
    }

    public func build(_ doc: inout SegmentedDocument, project: LatexProject, engine: TeXEngine, baselineErrors: Set<String>, fractionRange: ClosedRange<Double>) async throws -> CompileResult? {
        let tc = TeXToolchain.detect()
        try? FileManager.default.ensureDirectory(files.logsDir)
        var last: CompileResult?
        var lastWasFull = false
        var index: [Int: Int] = [:]
        for (k, u) in doc.units.enumerated() { index[u.id] = k }
        let mainDir = buildMainDir(project)
        func fullCompile(_ frac: Double) async -> CompileResult {
            await LatexCompiler.compile(dir: mainDir, mainName: project.mainName, engine: engine, toolchain: tc, hadBbl: project.hasBbl) { stage in
                self.progress(PipelineProgress(stage: stage, fraction: frac))
            }
        }
        var fontProblemReported = false
        for round in 0..<config.maxRepairRounds {
            try Task.checkCancellation()
            let frac = fractionRange.lowerBound + (fractionRange.upperBound - fractionRange.lowerBound) * Double(round) / Double(config.maxRepairRounds)
            progress(PipelineProgress(stage: round == 0 ? "编译中文 PDF" : "修复编译错误（第 \(round) 轮）", fraction: frac))
            let rendered = doc.render(translated: true)
            let sourceLine = try writeMain(LatexInjector.looseWraps(rendered.text), project: project, engine: engine)
            // 第一次完整编译（多遍 + 参考文献）；之后的修复轮次只编译一遍来定位错误，修好后再完整编译一次
            let full = round == 0
            let r = full ? await fullCompile(frac)
                         : await LatexCompiler.compileOnce(dir: mainDir, mainName: project.mainName, engine: engine, toolchain: tc, timeout: 240)
            try Task.checkCancellation()
            last = r
            lastWasFull = full
            try? r.log.write(to: files.compileLog, atomically: true, encoding: .utf8)
            // 中文字体加载失败是排版环境的问题，不是某一段译文引起的：不要据此回退译文，改用 Fandol 字体重新编译
            let badFonts = engine == .pdflatex ? [] : CJKDoctor.failedCJKFonts(in: r.log, fonts: typeset.fonts)
            let newErrors = r.errors.filter {
                !baselineErrors.contains(Self.normalizeError($0)) && !CJKDoctor.isFontLoadError($0.message, fonts: typeset.fonts)
            }
            log("译文编译第 \(round + 1) 次：\(r.succeeded ? "生成 PDF \(r.pageCount) 页" : "失败")，新增错误 \(newErrors.count) 个")
            if !badFonts.isEmpty {
                if !typeset.fonts.isFandol && round < config.maxRepairRounds - 1 {
                    log("中文字体无法加载（\(badFonts.joined(separator: "、"))），改用 Fandol 字体重新编译")
                    typeset.fonts = .fandol
                    continue
                }
                if !fontProblemReported {
                    fontProblemReported = true
                    let msg = "中文字体无法加载（\(badFonts.joined(separator: "、"))），PDF 中的中文可能显示为方块。请在 设置 → 排版 中运行“中文排版检查”。"
                    log(msg)
                    cjkProblems.append(msg)
                }
            }
            var culprits = Set<Int>()
            for e in newErrors {
                guard let line = e.line else { continue }
                if let u = rendered.unit(atLine: sourceLine(line)), let k = index[u], doc.units[k].state == .done {
                    culprits.insert(u)
                    log("  第 \(line) 行错误归因于单元 #\(u)：\(e.message.prefix(160))")
                }
            }
            if culprits.isEmpty {
                // 检查最终 PDF 是否有中文缺字（会显示为方块）
                let missing = CJKDoctor.missingCJKCount(in: r.log)
                if missing > 0 && engine != .pdflatex && !typeset.fonts.isFandol && round < config.maxRepairRounds - 1 {
                    log("中文 PDF 有 \(missing) 处缺字（字体：\(typeset.fonts.summary)），改用 Fandol 字体重新编译")
                    typeset.fonts = .fandol
                    continue
                }
                if missing > 0 && !fontProblemReported {
                    let msg = "中文 PDF 中有 \(missing) 处字符缺字，可能显示为方块。请在 设置 → 排版 中运行“中文排版检查”。"
                    log(msg)
                    cjkProblems.append(msg)
                }
                break
            }
            for u in culprits {
                if let k = index[u] { doc.units[k].state = .reverted; doc.units[k].error = "导致编译错误，已回退为原文" }
            }
            try? save(doc)
        }
        // 最后一次是单遍诊断编译：再完整编译一次，生成带目录、交叉引用和参考文献的最终 PDF
        if last != nil && !lastWasFull {
            try Task.checkCancellation()
            let frac = fractionRange.upperBound
            progress(PipelineProgress(stage: "生成最终中文 PDF", fraction: frac))
            let rendered = doc.render(translated: true)
            _ = try writeMain(LatexInjector.looseWraps(rendered.text), project: project, engine: engine)
            let r = await fullCompile(frac)
            try Task.checkCancellation()
            last = r
            try? r.log.write(to: files.compileLog, atomically: true, encoding: .utf8)
            log("最终完整编译：\(r.succeeded ? "生成 PDF \(r.pageCount) 页" : "失败")")
        }
        // 中文比英文短，分页变了：作者写死位置的图表（[H]）可能正好落在已经放了大图的一页上，整块掉出页面。
        // 放开它们的位置再排一次，确实变好才用
        if let before = last, let pdf = before.pdf, LatexCompiler.spill(before.log) > 30 {
            let rendered = doc.render(translated: true)
            let free = LatexInjector.freeFloats(LatexInjector.looseWraps(rendered.text))
            let keep = files.logsDir.appendingPathComponent("before-floats.pdf")
            if free != LatexInjector.looseWraps(rendered.text), (try? FileManager.default.copyReplacing(pdf, to: keep)) != nil {
                defer { try? FileManager.default.removeItem(at: keep) }
                try Task.checkCancellation()
                progress(PipelineProgress(stage: "调整图表位置", fraction: fractionRange.upperBound))
                _ = try writeMain(free, project: project, engine: engine)
                let r = await fullCompile(fractionRange.upperBound)
                try Task.checkCancellation()
                let better = r.succeeded && LatexCompiler.spill(r.log) < LatexCompiler.spill(before.log) && r.errors.count <= before.errors.count
                    && truncation(r) == nil && !r.log.contains("Float(s) lost")
                log("有内容超出页面底部 \(Int(LatexCompiler.spill(before.log)))pt，放开图表位置重排：\(better ? "已改善，剩 \(Int(LatexCompiler.spill(r.log)))pt" : "没有改善，用原来的")")
                if better {
                    last = r
                    try? r.log.write(to: files.compileLog, atomically: true, encoding: .utf8)
                } else {
                    _ = try writeMain(LatexInjector.looseWraps(rendered.text), project: project, engine: engine)
                    try? FileManager.default.copyReplacing(keep, to: pdf)
                }
            }
        }
        return last
    }

    // MARK: 完整流程

    public func run() async throws -> PipelineOutcome {
        progress(PipelineProgress(stage: "解析 LaTeX 源码", fraction: 0.02))
        let prepared = try prepare()
        let project = prepared.0
        var doc = prepared.1
        var outcome = PipelineOutcome()

        // 原文编译检查（可能要几分钟）与术语表、翻译互不依赖，放在后台并行
        let originalDoc = doc
        async let baseResult = baseline(originalDoc, project: project, quiet: true)

        progress(PipelineProgress(stage: "提取术语表", fraction: 0.05))
        let glossary = await loadOrBuildGlossary(doc: doc)
        try Task.checkCancellation()

        try await translate(&doc, glossary: glossary, fractionRange: 0.08...0.86)
        try Task.checkCancellation()

        progress(PipelineProgress(stage: "等待原文编译检查完成", fraction: 0.86, done: doc.doneCount, total: doc.units.count))
        let (engine, baseErrors) = try await baseResult
        if engine == nil { log("原文无法用现有 TeX 引擎编译，将只生成双语对照视图") }

        if let engine {
            let r = try await build(&doc, project: project, engine: engine, baselineErrors: baseErrors, fractionRange: 0.86...0.98)
            if let r, let pdf = r.pdf, truncation(r) == nil {
                try? FileManager.default.copyReplacing(pdf, to: files.translatedPDF)
                outcome.pdf = files.translatedPDF
                outcome.engine = engine
            } else if let r, let t = truncation(r) {
                log("中文 PDF \(t)，不使用")
                outcome.message = "中文 PDF \(t)。可查看编译日志，或使用“让 Codex 修复编译”。"
            } else {
                outcome.message = "中文 PDF 编译失败，可查看编译日志，或使用“AI 修复编译”。"
            }
            outcome.compileErrors = (r?.errors ?? []).filter { !baseErrors.contains(Self.normalizeError($0)) }.map(\.message)
        } else if !cjkProblems.isEmpty {
            outcome.message = "中文排版环境有问题，已先生成双语对照视图：" + cjkProblems.joined(separator: "；") + "。请在 设置 → 排版 中运行“中文排版检查”查看修复方法，修好后用“仅重新编译中文 PDF”即可。"
        } else {
            outcome.message = TeXToolchain.detect().hasAny ? cannotCompileMessage("原文无法编译，已生成双语对照视图") + "。" : "未检测到 TeX 环境，已生成双语对照视图。可在设置中安装 TeX 后重新编译。"
        }
        if outcome.pdf != nil, let warn = cjkProblems.last(where: { $0.contains("缺字") }) { outcome.message = warn }

        try save(doc)
        BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: buildMainDir(project))
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.reverted = doc.units.filter { $0.state == .reverted }.count
        outcome.titleTex = doc.translatedTitleTex
        outcome.titleSource = doc.sourceTitleTex
        outcome.titleZh = outcome.titleTex.map(LatexTitle.plain)
        outcome.abstractZh = Self.abstractText(doc, sourceDir: files.sourceDir)
        progress(PipelineProgress(stage: "完成", fraction: 1, done: doc.doneCount, total: doc.units.count, failed: outcome.failed))
        log("完成：共 \(outcome.total) 段，失败 \(outcome.failed)，回退 \(outcome.reverted)")
        return outcome
    }

    /// 按现在的规则重新整理源码，译文照旧复用。和保存的一样，或者会丢掉译文时返回 nil
    func regrouped(_ old: SegmentedDocument, project: LatexProject) -> SegmentedDocument? {
        guard var fresh = try? project.segmented(),
              fresh.render(translated: false).text != old.render(translated: false).text || fresh.units.count != old.units.count else { return nil }
        func open(_ d: SegmentedDocument) -> Int { d.units.filter { $0.state != .done || $0.translation == nil }.count }
        let had = old.units.count - open(old)
        var reused = Self.reuseTranslations(from: old, into: &fresh, plain: config.plainText)
        if !config.plainText { reused += Self.reuseWrapped(from: old, into: &fresh) }
        log("按现在的规则重新整理源码：译文 \(had) 段，对得上 \(reused) 段")
        Self.keepIDs(of: old, in: &fresh)
        // 有的段落现在不用翻译了（例如代码），对得上的会变少，但没翻译的不会变多
        return reused >= had || open(fresh) <= open(old) ? fresh : nil
    }

    /// 只重新编译（不重新翻译），例如修改了字体设置后
    public func rebuildOnly() async throws -> PipelineOutcome {
        let project = try LatexProject.detect(root: files.sourceDir)
        guard var doc = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)) else {
            throw PipelineError.aborted("还没有翻译结果")
        }
        // 回退过的单元重新尝试
        for k in doc.units.indices where doc.units[k].state == .reverted && doc.units[k].translation != nil { doc.units[k].state = .done }
        var outcome = PipelineOutcome()
        // 保存的分段是翻译当时整理出来的。整理源码的规则后来改进过的话，按现在的规则重新整理一遍，译文照旧复用；
        // 有译文对不上，或者这样反而编译不过，就还用原来的
        let saved = doc
        if let fresh = regrouped(doc, project: project) { doc = fresh }
        var (found, baseErrors) = try await baseline(doc, project: project)
        if found == nil, cjkProblems.isEmpty, doc.template != saved.template || doc.placeholders != saved.placeholders {
            log("按现在的规则整理后编译不过，换回原来的分段再试")
            doc = saved
            let reason = baselineFailure
            baselineFailure = nil
            (found, baseErrors) = try await baseline(doc, project: project)
            baselineFailure = baselineFailure ?? reason
        }
        guard let engine = found else {
            throw PipelineError.aborted(cjkProblems.isEmpty ? cannotCompileMessage("当前 TeX 环境无法编译这篇论文") : "中文排版环境有问题：" + cjkProblems.joined(separator: "；"))
        }
        let r = try await build(&doc, project: project, engine: engine, baselineErrors: baseErrors, fractionRange: 0.1...0.98)
        outcome.message = cjkProblems.last
        if let r, let pdf = r.pdf, truncation(r) == nil {
            try? FileManager.default.copyReplacing(pdf, to: files.translatedPDF)
            outcome.pdf = files.translatedPDF
            outcome.engine = engine
        } else if let r, let t = truncation(r) {
            log("中文 PDF \(t)，不使用")
            outcome.message = "中文 PDF \(t)。可查看编译日志，或使用“让 Codex 修复编译”。"
        }
        try save(doc)
        BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: buildMainDir(project))
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.reverted = doc.units.filter { $0.state == .reverted }.count
        return outcome
    }

    // MARK: 让 Codex 修复编译

    /// 请 Codex 在工程目录里修复，返回它的说明
    public typealias CompileRepairer = @Sendable (_ dir: URL, _ mainPath: String, _ engine: TeXEngine, _ errors: String) async throws -> String

    /// 让 Codex 修复编译问题。它改完以后，由应用在全新的工程目录里套用同样的改动、自己编译一遍并检查 PDF 是否完整，
    /// 都通过才换掉中文 PDF，并把改动存下来供以后重新编译时使用
    public func repairCompile(ask: CompileRepairer) async throws -> PipelineOutcome {
        let fm = FileManager.default
        let project = try LatexProject.detect(root: files.sourceDir)
        guard var doc = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)) else { throw PipelineError.aborted("还没有翻译结果") }
        // 因为编译错误退回英文的段落也放回去，让 Codex 一起修
        for k in doc.units.indices where doc.units[k].state == .reverted && doc.units[k].translation != nil { doc.units[k].state = .done }
        let tc = TeXToolchain.detect()
        guard tc.hasAny else { throw PipelineError.aborted("未检测到 TeX 环境，请先在设置中安装") }
        progress(PipelineProgress(stage: "检查中文排版环境", fraction: 0.05))
        var known = Set<String>(), order = engineOrder(tc)
        if let d = try? Data(contentsOf: baselineCacheURL), let c = try? JSONDecoder().decode(BaselineCache.self, from: d) {
            known = Set(c.errors)
            if config.preferredEngine == nil || config.preferredEngine == c.engine { order = [c.engine] + order.filter { $0 != c.engine } }
        }
        var picked: TeXEngine?
        for e in order where tc.available.contains(e) {
            if let f = await CJKDoctor.resolveFonts(preferred: config.typeset.fonts, engine: e, toolchain: tc).0 { typeset.fonts = f; picked = e; break }
        }
        guard let engine = picked else { throw PipelineError.aborted("中文排版环境有问题，请在 设置 → 排版 中运行“中文排版检查”") }

        let rel = project.mainFile.relativePath(from: files.sourceDir), mainDir = buildMainDir(project)
        let text = LatexInjector.looseWraps(doc.render(translated: true).text)
        // 没修过的样子：之后和修好的比较，才知道一共改了哪些
        let previous = fix
        fix = nil
        try prepareBuildDir(engine)
        try writeMain(text, project: project, engine: engine)
        let before = CompileFix.snapshot(files.buildDir, mainName: project.mainName)
        fix = previous
        if previous != nil {
            try prepareBuildDir(engine)
            try writeMain(text, project: project, engine: engine)
        }
        func compile(_ stage: String, _ fraction: Double, in dir: URL? = nil) async -> CompileResult {
            await LatexCompiler.compile(dir: dir ?? mainDir, mainName: project.mainName, engine: engine, toolchain: tc, hadBbl: project.hasBbl) { s in
                self.progress(PipelineProgress(stage: "\(stage)：\(s)", fraction: fraction))
            }
        }
        var outcome = PipelineOutcome()
        outcome.engine = engine
        func finish(_ pdf: URL) throws {
            try fm.copyReplacing(pdf, to: files.translatedPDF)
            outcome.pdf = files.translatedPDF
            try save(doc)
            BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: mainDir)
            outcome.total = doc.units.count
            outcome.failed = doc.units.filter { $0.state == .failed }.count
        }

        let first = await compile("找出编译问题", 0.1)
        try Task.checkCancellation()
        try? fm.ensureDirectory(files.logsDir)
        try? first.log.write(to: files.compileLog, atomically: true, encoding: .utf8)
        let problems = first.errors.filter { !known.contains(Self.normalizeError($0)) }
        if first.succeeded, truncation(first) == nil, problems.isEmpty, let pdf = first.pdf {
            log("让 Codex 修复编译：现在已经能正常编译，不需要修复")
            try finish(pdf)
            outcome.message = "现在已经能正常编译，不需要修复"
            return outcome
        }
        var summary = (problems.isEmpty ? first.errors : problems).prefix(12).map(\.message).joined(separator: "\n")
        if summary.isEmpty { summary = String(first.log.suffix(3000)) }
        if let t = truncation(first) { summary = t + "\n" + summary }
        progress(PipelineProgress(stage: "Codex 正在修复编译错误…", fraction: -1))
        let note = try await ask(files.buildDir, rel, engine, summary).trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()

        let after = CompileFix.snapshot(files.buildDir, mainName: project.mainName)
        var (candidate, over) = CompileFix.record(from: before, to: after, dir: files.buildDir, engine: engine, preferred: config.preferredEngine, note: String(note.prefix(1500)))
        guard !candidate.isEmpty, candidate.hunks != previous?.hunks || candidate.files != previous?.files else {
            throw PipelineError.aborted("Codex 没有改动任何内容。\(note.prefix(200))")
        }
        // 编译能过，但译文被删掉一大块，不算修好
        let han = Self.hanCount(before.text[rel] ?? ""), left = Self.hanCount(after.text[rel] ?? "")
        guard left * 100 >= han * 92 else {
            throw PipelineError.aborted("Codex 的改法删掉了约 \((han - left) * 100 / max(1, han))% 的译文，没有采用")
        }

        // 在全新的目录里只靠记下的改动再编译一遍：以后重新编译走的是同样的步骤
        let kept = files.dir.appendingPathComponent("build_fix", isDirectory: true)
        try? fm.removeItem(at: kept)
        try fm.moveItem(at: files.buildDir, to: kept)
        defer { try? fm.removeItem(at: kept) }
        func replay(_ f: CompileFix) async throws -> CompileResult {
            fix = f
            try prepareBuildDir(engine)
            try writeMain(text, project: project, engine: engine)
            let r = await compile("检查修好的结果", 0.8)
            try Task.checkCancellation()
            return r
        }
        let light = candidate.keepingFonts
        var r = try await replay(light.isEmpty ? candidate : light)
        if light != candidate, !light.isEmpty {
            if r.succeeded, truncation(r) == nil, CJKDoctor.failedCJKFonts(in: r.log, fonts: typeset.fonts).isEmpty {
                candidate = light
            } else {
                r = try await replay(candidate)
            }
        }
        var durable = !over
        if !r.succeeded || truncation(r) != nil {
            // 记下的改动还不够（例如改动了特别大的图片）：直接用 Codex 改好的目录
            durable = false
            r = await compile("检查修好的结果", 0.9, in: kept.appendingPathComponent(rel).deletingLastPathComponent())
            try Task.checkCancellation()
        }
        try? r.log.write(to: files.compileLog, atomically: true, encoding: .utf8)
        guard let pdf = r.pdf, truncation(r) == nil else {
            fix = previous
            log("Codex 修改后仍然编译不出完整的 PDF：\(truncation(r) ?? "没有生成 PDF")")
            throw PipelineError.aborted("Codex 修改后仍然编译不出完整的 PDF（\(truncation(r) ?? "没有生成 PDF")），中文 PDF 保持原样。\(note.prefix(160))")
        }
        if durable {
            candidate.errors = r.errors.map(Self.normalizeError)
            try candidate.save(to: files.compileFix)
            fix = candidate
            log("Codex 修复了编译问题：\(candidate.count) 处改动已保存，共 \(r.pageCount) 页")
        } else {
            fix = previous
            log("Codex 修复了编译问题，但改动没法完整保存，下次重新编译需要再修一次")
            outcome.message = "这次已经修好，但改动太大、没法完整保存，下次重新编译需要再修一次"
        }
        try finish(pdf)
        outcome.fix = durable ? candidate : nil
        return outcome
    }

    static func hanCount(_ s: String) -> Int { s.unicodeScalars.reduce(0) { $0 + ((0x4E00...0x9FFF).contains($1.value) ? 1 : 0) } }

    /// 从存下来的译文重新取一次中文摘要。没有译文、摘要还没翻译时返回 nil
    public static func storedAbstract(_ files: PaperFiles) -> String? {
        guard let data = try? Data(contentsOf: files.segments), let doc = try? JSONDecoder().decode(SegmentedDocument.self, from: data) else { return nil }
        return abstractText(doc, sourceDir: files.sourceDir)
    }

    /// 译好的摘要，纯文字。方法名这类自定义命令换成它代表的文字；还是英文的不算
    static func abstractText(_ doc: SegmentedDocument, sourceDir: URL) -> String? {
        let tex = doc.render(translated: true).text
        let names = BilingualExporter.sourceMacros(doc.render(translated: false).text, sourceDir: sourceDir)
        return extractAbstract(tex, names: names).flatMap { TopicMatcher.containsCJK($0) ? $0 : nil }
    }

    static func extractAbstract(_ tex: String, names: [String: String] = [:]) -> String? {
        var inner: String?
        if let a = tex.range(of: "\\begin{abstract}"), let b = tex.range(of: "\\end{abstract}", range: a.upperBound..<tex.endIndex) {
            inner = String(tex[a.upperBound..<b.lowerBound])
        } else {
            inner = LatexSegmenter.abstractCommand(in: tex)
        }
        guard let plain = inner.map({ LatexNames.plainText($0, names) }), !plain.isEmpty else { return nil }
        return plain
    }
}
