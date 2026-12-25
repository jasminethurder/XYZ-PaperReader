import Foundation

/// 单篇论文在磁盘上的文件布局
public struct PaperFiles: Sendable {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }

    public var metadata: URL { dir.appendingPathComponent("paper.json") }
    public var originalPDF: URL { dir.appendingPathComponent("original.pdf") }
    public var translatedPDF: URL { dir.appendingPathComponent("translated.pdf") }
    /// 1.3 及更早的版本把补充材料放在这个子文件夹里；现在直接放在论文文件夹，才能跟着同步
    var oldSupplementsDir: URL { dir.appendingPathComponent("supplements", isDirectory: true) }
    /// 补充材料的原文件名（文件本身按添加顺序编号）
    var supplementNames: URL { dir.appendingPathComponent("supplements.json") }

    /// 一份补充材料。`id` 形如 00000001-XXXXXXXX，编号决定接在正文后面的顺序
    public struct Supplement: Identifiable, Hashable, Sendable {
        public let id: String
        public let url: URL
        public var name: String?
        public var number = 1
        public var title: String { name.map { "补充材料：\($0)" } ?? "补充材料 \(number)" }
        private var dir: URL { url.deletingLastPathComponent() }
        public var translated: URL { dir.appendingPathComponent("supplement.\(id).zh.pdf") }
        /// 译文
        public var segments: URL { dir.appendingPathComponent("supplement.\(id).json") }
        /// 翻译时的工作目录（断点、日志、识别出来的文字）
        var work: URL { dir.appendingPathComponent("logs/supplement.\(id)", isDirectory: true) }
        public var isTranslated: Bool { FileManager.default.fileExists(atPath: translated.path) }
    }

    public var supplements: [Supplement] {
        let fm = FileManager.default
        var found: [(String, URL)] = []
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let parts = n.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 3, parts[0] == "supplement", parts[2] == "pdf" { found.append((String(parts[1]), dir.appendingPathComponent(n))) }
        }
        for u in (try? fm.contentsOfDirectory(at: oldSupplementsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] where u.pathExtension.lowercased() == "pdf" {
            found.append((u.deletingPathExtension().lastPathComponent, u))
        }
        guard !found.isEmpty else { return [] }
        let names = (try? Data(contentsOf: supplementNames)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        return found.sorted { $0.0 < $1.0 }.enumerated().map { Supplement(id: $1.0, url: $1.1, name: names[$1.0], number: $0 + 1) }
    }

    public var supplementaryPDFs: [URL] { supplements.map(\.url) }

    /// 接在正文后面的补充材料：看中文时有译好的就用译好的（页数和原文一样）
    public func supplementPDFs(translated: Bool) -> [URL] { supplements.map { translated && $0.isTranslated ? $0.translated : $0.url } }
    public var sourceDir: URL { dir.appendingPathComponent("source", isDirectory: true) }
    public var buildDir: URL { dir.appendingPathComponent("build_zh", isDirectory: true) }
    public var segments: URL { dir.appendingPathComponent("segments.json") }
    public var bilingual: URL { dir.appendingPathComponent("bilingual.json") }
    public var glossary: URL { dir.appendingPathComponent("glossary.json") }
    /// Codex 修好编译问题时改了哪些地方
    public var compileFix: URL { dir.appendingPathComponent("compile_fix.json") }
    public var summary: URL { dir.appendingPathComponent("summary.md") }
    public var summaryBrief: URL { dir.appendingPathComponent("summary_brief.json") }
    public var notes: URL { dir.appendingPathComponent("notes.md") }
    public var chat: URL { dir.appendingPathComponent("chat.json") }
    /// 当前对话以外的其他对话
    public var chatArchive: URL { dir.appendingPathComponent("chats.json") }
    public var fulltext: URL { dir.appendingPathComponent("fulltext.txt") }
    public var bibtex: URL { dir.appendingPathComponent("citation.bib") }
    public var logsDir: URL { dir.appendingPathComponent("logs", isDirectory: true) }
    public var compileLog: URL { logsDir.appendingPathComponent("compile.log") }
    public var translateLog: URL { logsDir.appendingPathComponent("translate.log") }
    public func annotations(for doc: String) -> URL { dir.appendingPathComponent("annotations.\(doc).json") }
    /// 网页导入：提取出的文章、网页快照、下载的图片
    public var webDir: URL { dir.appendingPathComponent("web", isDirectory: true) }
    public var webDocument: URL { webDir.appendingPathComponent("page.json") }
    public var webHTML: URL { webDir.appendingPathComponent("page.html") }
    public var webImagesDir: URL { webDir.appendingPathComponent("images", isDirectory: true) }
}

public enum LibraryError: LocalizedError {
    case alreadyExists(String)
    public var errorDescription: String? {
        switch self {
        case .alreadyExists(let t): return "文献库中已存在：\(t)"
        }
    }
}

/// 加载文献库的结果（含无法读取 / 已从备份恢复的论文，供界面提示）
public struct LibraryLoadResult: Sendable {
    public var papers: [Paper] = []
    /// paper.json 损坏且没有可用备份的论文文件夹名
    public var unreadable: [String] = []
    /// 已从 paper.json.bak 恢复的论文
    public var recovered: [String] = []
    /// 仍在从 iCloud 下载、本次未能加载的论文数
    public var pendingDownload: Int = 0
    /// 分类与标签颜色（library.json）
    public var index = LibraryIndex()
    /// library.json 损坏（已移到一旁）
    public var indexCorrupted = false
}

/// 文献库存储：每篇论文一个文件夹（paper.json + PDF + 源码 + 译文 ...），
/// 另有 library.json 保存分类和标签颜色。多台 Mac 之间的同步见 Sync/：每台 Mac 各有一份完整的文献库，
/// 只通过一个交换文件夹互相传改动（不要把整个文献库放进网盘，两台 Mac 同时改同一个文件会丢改动）。
///
/// 所有写入都经过同一个串行队列，保证先后顺序（旧数据不会覆盖新数据）；
/// 写入前把上一版保存为 .bak，读取失败时自动从备份恢复。
public final class LibraryStore: @unchecked Sendable {
    public let root: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let ioQueue = DispatchQueue(label: "library.io", qos: .utility)

    /// 写入失败时的回调（任意线程调用），由界面设置用于提示
    private static let errorHandler = LockedBox<(@Sendable (String) -> Void)?>(nil)
    public static func setWriteErrorHandler(_ handler: (@Sendable (String) -> Void)?) {
        errorHandler.with { $0 = handler }
    }
    static func reportWriteError(_ message: String) {
        let h = errorHandler.with { $0 }
        h?(message)
    }

    public init(root: URL) {
        self.root = root
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    /// 创建目录（可能触发 macOS 的文件夹授权请求，应在后台线程调用）
    public func prepare() {
        try? FileManager.default.ensureDirectory(papersDir)
    }

    public var papersDir: URL { root.appendingPathComponent("papers", isDirectory: true) }
    public var indexURL: URL { root.appendingPathComponent("library.json") }

    public func files(for id: String) -> PaperFiles {
        PaperFiles(dir: papersDir.appendingPathComponent(id, isDirectory: true))
    }

    public func exists(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: files(for: id).metadata.path)
    }

    // MARK: 读取

    public func loadIndex() -> LibraryIndex {
        loadIndexReportingCorruption().index
    }

    /// 读取 library.json；损坏时尝试 .bak，仍失败则把损坏文件移到一旁（避免之后的保存覆盖掉它）
    func loadIndexReportingCorruption() -> (index: LibraryIndex, corrupted: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexURL.path) else { return (LibraryIndex(), false) }
        if let data = try? Data(contentsOf: indexURL), let idx = try? decoder.decode(LibraryIndex.self, from: data) {
            return (idx, false)
        }
        let bak = Self.backupURL(indexURL)
        if let data = try? Data(contentsOf: bak), let idx = try? decoder.decode(LibraryIndex.self, from: data) {
            Self.quarantine(indexURL)
            try? fm.copyItem(at: bak, to: indexURL)
            return (idx, false)
        }
        Self.quarantine(indexURL)
        return (LibraryIndex(), true)
    }

    public func loadAllPapers() -> [Paper] { loadLibrary().papers }

    /// 加载全部论文与分类信息。paper.json 损坏时从 .bak 恢复；iCloud 中尚未下载的文件会触发下载。
    public func loadLibrary() -> LibraryLoadResult {
        var out = LibraryLoadResult()
        let fm = FileManager.default
        let (index, indexCorrupted) = loadIndexReportingCorruption()
        out.index = index
        out.indexCorrupted = indexCorrupted
        guard let dirs = try? fm.contentsOfDirectory(at: papersDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return out }
        out.papers.reserveCapacity(dirs.count)
        for d in dirs {
            guard (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let meta = d.appendingPathComponent("paper.json")
            guard fm.fileExists(atPath: meta.path) else {
                // iCloud 中被“优化存储”移走的文件：占位文件名为 .paper.json.icloud
                if fm.fileExists(atPath: d.appendingPathComponent(".paper.json.icloud").path) {
                    try? fm.startDownloadingUbiquitousItem(at: meta)
                    out.pendingDownload += 1
                }
                continue
            }
            var paper = (try? Data(contentsOf: meta)).flatMap { try? decoder.decode(Paper.self, from: $0) }
            if paper == nil {
                let bak = Self.backupURL(meta)
                if let data = try? Data(contentsOf: bak), let p = try? decoder.decode(Paper.self, from: data) {
                    Self.quarantine(meta)
                    try? fm.copyItem(at: bak, to: meta)
                    paper = p
                    out.recovered.append(d.lastPathComponent)
                } else {
                    out.unreadable.append(d.lastPathComponent)
                    continue
                }
            }
            guard var p = paper else { continue }
            // 文件夹名为准（防止手动改名导致不一致）
            p.id = d.lastPathComponent
            // 若上次运行中途退出，修正“进行中”状态
            if p.translation.status == .running { p.translation.status = .cancelled; p.translation.stage = "已中断" }
            if p.summaryStatus == .running { p.summaryStatus = .cancelled }
            migrateSupplements(p.id)
            out.papers.append(p)
        }
        return out
    }

    // MARK: 写入

    static func backupURL(_ url: URL) -> URL { url.appendingPathExtension("bak") }

    /// 把无法解析的文件改名保留（xxx.json.corrupt-时间戳），不删除，方便手动找回
    public static func quarantine(_ url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let target = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".corrupt-\(stamp)")
        try? fm.moveItem(at: url, to: target)
    }

    /// 原子写入；backup 为 true 时先把当前文件复制为 .bak
    static func write(_ data: Data, to url: URL, backup: Bool) throws {
        let fm = FileManager.default
        try fm.ensureDirectory(url.deletingLastPathComponent())
        if backup, let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue > 0 {
            let bak = backupURL(url)
            try? fm.removeItem(at: bak)
            try? fm.copyItem(at: url, to: bak)
        }
        try data.write(to: url, options: .atomic)
    }

    public func save(_ paper: Paper) {
        let url = files(for: paper.id).metadata
        let title = paper.displayTitle
        let data: Data
        do { data = try encoder.encode(paper) } catch {
            Self.reportWriteError("无法保存「\(title)」：\(error.localizedDescription)")
            return
        }
        ioQueue.async {
            do { try Self.write(data, to: url, backup: true) } catch {
                Self.reportWriteError("无法保存「\(title)」：\(error.localizedDescription)")
            }
        }
    }

    /// 同步保存（排在之前所有异步写入之后执行，保证顺序）
    public func saveSync(_ paper: Paper) throws {
        let url = files(for: paper.id).metadata
        let data = try encoder.encode(paper)
        try ioQueue.sync { try Self.write(data, to: url, backup: true) }
    }

    public func saveIndex(_ index: LibraryIndex) {
        let url = indexURL
        let data: Data
        do { data = try encoder.encode(index) } catch {
            Self.reportWriteError("无法保存分类信息：\(error.localizedDescription)")
            return
        }
        ioQueue.async {
            do { try Self.write(data, to: url, backup: true) } catch {
                Self.reportWriteError("无法保存分类信息：\(error.localizedDescription)")
            }
        }
    }

    /// 附件单独保存，阅读时接在正文之后，已有的页码保持不变。
    /// 复制与解析 PDF 在调用方线程完成，只有最后的改名在写入队列中执行，不会阻塞其它保存。
    public func addSupplement(_ source: URL, to id: String) throws -> Int {
        let files = files(for: id)
        let fm = FileManager.default
        guard fm.fileExists(atPath: files.originalPDF.path) else { throw PaperPDFError.missingOriginal }
        guard !([files.originalPDF] + files.supplementaryPDFs).contains(where: { fm.contentsEqual(atPath: source.path, andPath: $0.path) }) else {
            throw PaperPDFError.alreadyAttached
        }

        // 在同一目录准备文件，验证后再发布，避免阅读器加载到只复制了一部分的附件。
        migrateSupplements(id)
        let token = UUID().uuidString
        let incoming = files.dir.appendingPathComponent(".\(token).pdf")
        defer { try? fm.removeItem(at: incoming) }
        try fm.copyItem(at: source, to: incoming)
        let pageCount = try PaperPDF.read(incoming, name: source.lastPathComponent).pageCount
        try ioQueue.sync {
            let lastSequence = files.supplements.last.flatMap { Int($0.id.prefix(8)) } ?? 0
            let stem = String(format: "%08d", lastSequence + 1) + "-\(token)"
            try fm.moveItem(at: incoming, to: files.dir.appendingPathComponent("supplement.\(stem).pdf"))
            setSupplementName(source.deletingPathExtension().lastPathComponent, stem, files)
        }
        return pageCount
    }

    private func setSupplementName(_ name: String?, _ stem: String, _ files: PaperFiles) {
        var names = (try? Data(contentsOf: files.supplementNames)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        names[stem] = name
        if let d = try? JSONEncoder().encode(names) { try? d.write(to: files.supplementNames, options: .atomic) }
    }

    /// 以前放在 supplements 子文件夹里的补充材料挪到论文文件夹，这样才会同步
    public func migrateSupplements(_ id: String) {
        let files = files(for: id), fm = FileManager.default
        guard let old = try? fm.contentsOfDirectory(at: files.oldSupplementsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles), !old.isEmpty else { return }
        for u in old where u.pathExtension.lowercased() == "pdf" {
            let stem = u.deletingPathExtension().lastPathComponent
            guard SyncDocs.isDoc("supplement.\(stem).pdf") else { continue }
            try? fm.moveItem(at: u, to: files.dir.appendingPathComponent("supplement.\(stem).pdf"))
        }
        if ((try? fm.contentsOfDirectory(atPath: files.oldSupplementsDir.path)) ?? ["x"]).filter({ $0 != ".DS_Store" }).isEmpty { try? fm.removeItem(at: files.oldSupplementsDir) }
    }

    /// 删除一份补充材料（移到废纸篓），返回撤销用的闭包
    public func removeSupplement(_ stem: String, from id: String) throws -> @Sendable () -> Void {
        let files = files(for: id), fm = FileManager.default
        guard let s = files.supplements.first(where: { $0.id == stem }) else { return {} }
        var moved: [(from: URL, trash: URL)] = []
        for u in [s.url, s.translated, s.segments] where fm.fileExists(atPath: u.path) {
            var r: NSURL?
            try fm.trashItem(at: u, resultingItemURL: &r)
            if let r { moved.append((u, r as URL)) }
        }
        try? fm.removeItem(at: s.work)
        ioQueue.sync { setSupplementName(nil, stem, files) }
        BilingualExporter.refreshSupplements(files)
        return { [self, moved] in
            for m in moved { try? FileManager.default.moveItem(at: m.trash, to: m.from) }
            ioQueue.sync { setSupplementName(s.name, stem, files) }
            BilingualExporter.refreshSupplements(files)
        }
    }

    /// 移到废纸篓（可恢复）
    /// 移到废纸篓，返回废纸篓中的位置（用于撤销）
    @discardableResult
    public func trash(_ id: String) throws -> URL? {
        let dir = files(for: id).dir
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        var result: NSURL?
        try FileManager.default.trashItem(at: dir, resultingItemURL: &result)
        return result as URL?
    }

    /// 从废纸篓恢复
    public func restore(_ id: String, from trashed: URL) throws -> Paper? {
        let dir = files(for: id).dir
        try FileManager.default.ensureDirectory(papersDir)
        try FileManager.default.moveItem(at: trashed, to: dir)
        guard let data = try? Data(contentsOf: files(for: id).metadata) else { return nil }
        return try? decoder.decode(Paper.self, from: data)
    }

    // MARK: 通用 JSON 读写

    public func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    public func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? encoder.encode(value) else { return }
        ioQueue.async {
            do { try Self.write(data, to: url, backup: false) } catch {
                Self.reportWriteError("写入 \(url.lastPathComponent) 失败：\(error.localizedDescription)")
            }
        }
    }

    public func writeJSONSync<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encoder.encode(value)
        try ioQueue.sync { try Self.write(data, to: url, backup: false) }
    }

    /// 等待所有异步写入完成
    public func flush() { ioQueue.sync {} }

    public static func paperId(forArxiv id: ArxivID) -> String { "arxiv-" + id.fileSafe }
}

public extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

public extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
