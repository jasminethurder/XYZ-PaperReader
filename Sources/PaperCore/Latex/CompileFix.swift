import Foundation

/// Codex 修好编译问题时改了哪些地方。存在论文文件夹里，之后每次重新编译都照着再改一遍。
///
/// 编译用的目录每次都从源码重新生成，直接改在里面的内容下一次就没了，所以记成“这几行换成那几行”，
/// 靠前后文定位：译文或源码后来变了、对不上的那几处自动跳过。
public struct CompileFix: Codable, Sendable, Equatable {
    public struct Hunk: Codable, Sendable, Equatable {
        /// 相对于工程目录的路径
        public var file: String
        /// 原来在第几行（从 0 数）：前后文出现多次时取最近的
        public var at: Int
        public var before: [String]
        public var old: [String]
        public var new: [String]
        public var after: [String]
    }

    public var hunks: [Hunk] = []
    /// 新增的文件，以及改过的图片和字体（路径 → 内容）
    public var files: [String: Data] = [:]
    /// 修好时用的引擎，和当时用户选的引擎
    public var engine: TeXEngine
    public var preferred: TeXEngine?
    /// 修好之后还剩下的、不影响结果的错误
    public var errors: [String] = []
    /// Codex 说明改了什么
    public var note = ""
    public var date = Date()

    public init(hunks: [Hunk] = [], files: [String: Data] = [:], engine: TeXEngine, preferred: TeXEngine? = nil, note: String = "") {
        self.hunks = hunks
        self.files = files
        self.engine = engine
        self.preferred = preferred
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decode(TeXEngine.self, forKey: .engine)
        hunks = (try? c.decode([Hunk].self, forKey: .hunks)) ?? []
        files = (try? c.decode([String: Data].self, forKey: .files)) ?? [:]
        preferred = try? c.decodeIfPresent(TeXEngine.self, forKey: .preferred)
        errors = (try? c.decode([String].self, forKey: .errors)) ?? []
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        date = (try? c.decode(Date.self, forKey: .date)) ?? Date(timeIntervalSince1970: 0)
    }

    public var isEmpty: Bool { hunks.isEmpty && files.isEmpty }
    public var count: Int { hunks.count + files.count }

    public static func load(_ url: URL) -> CompileFix? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CompileFix.self, from: d)
    }

    func save(to url: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try e.encode(self).write(to: url, options: .atomic)
    }

    // MARK: 记录

    static let textTypes: Set<String> = ["tex", "ltx", "sty", "cls", "clo", "def", "cfg", "bst", "bib", "bbx", "cbx", "tikz"]
    static let assetTypes: Set<String> = ["png", "jpg", "jpeg", "pdf", "eps", "ttf", "otf"]
    static let maxAssetBytes = 3_000_000

    /// 工程目录在某一刻的样子
    struct Snapshot {
        var text: [String: String] = [:]
        var assets: [String: SyncFileStat] = [:]
    }

    static func snapshot(_ dir: URL, mainName: String) -> Snapshot {
        var s = Snapshot()
        let own = (mainName as NSString).deletingPathExtension + ".pdf"
        // 按路径枚举，直接得到相对路径（临时目录这类带符号链接的位置，用绝对路径去减会对不上）
        guard let e = FileManager.default.enumerator(atPath: dir.path) else { return s }
        for case let rel as String in e {
            guard e.fileAttributes?[.type] as? FileAttributeType == .typeRegular, !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { continue }
            let u = dir.appendingPathComponent(rel), ext = u.pathExtension.lowercased()
            if textTypes.contains(ext) {
                s.text[rel] = TextFile.read(u)
            } else if assetTypes.contains(ext), u.lastPathComponent != own, !rel.hasSuffix("-converted-to.pdf") {
                s.assets[rel] = SyncFileStat.of(u)
            }
        }
        return s
    }

    /// 比较修复前后，记下改动。over：改动的图片太大，没有全部记下
    static func record(from a: Snapshot, to b: Snapshot, dir: URL, engine: TeXEngine, preferred: TeXEngine?, note: String) -> (fix: CompileFix, over: Bool) {
        var fix = CompileFix(engine: engine, preferred: preferred, note: note)
        for (rel, text) in b.text.sorted(by: { $0.key < $1.key }) {
            if let old = a.text[rel] {
                if old != text { fix.hunks += diff(old, text, file: rel) }
            } else {
                fix.files[rel] = Data(text.utf8)
            }
        }
        var room = maxAssetBytes, over = false
        for (rel, stat) in b.assets.sorted(by: { $0.key < $1.key }) where a.assets[rel] != stat {
            guard Int(stat.n) <= room, let d = try? Data(contentsOf: dir.appendingPathComponent(rel)) else { over = true; continue }
            room -= d.count
            fix.files[rel] = d
        }
        return (fix, over)
    }

    static func diff(_ old: String, _ new: String, file: String) -> [Hunk] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        var gone = Set<Int>(), added = Set<Int>()
        for c in b.difference(from: a) {
            switch c {
            case .remove(let o, _, _): gone.insert(o)
            case .insert(let o, _, _): added.insert(o)
            }
        }
        var out: [Hunk] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            guard gone.contains(i) || added.contains(j) else { i += 1; j += 1; continue }
            let i0 = i, j0 = j
            while gone.contains(i) || added.contains(j) {
                if gone.contains(i) { i += 1 }
                if added.contains(j) { j += 1 }
            }
            out.append(Hunk(file: file, at: i0, before: Array(a[max(0, i0 - 2)..<i0]), old: Array(a[i0..<i]), new: Array(b[j0..<j]), after: Array(a[i..<min(a.count, i + 2)])))
        }
        return out
    }

    /// 去掉对中文字体设置的改动：Codex 在受限的环境里可能读不到系统字体，会顺手换掉用户选的字体
    var keepingFonts: CompileFix {
        var f = self
        f.hunks.removeAll { h in h.old.contains { $0.contains("\\setCJK") || $0.contains("{ctex}") } }
        return f
    }

    // MARK: 重新套用

    struct Applied {
        var text: String
        /// 套用后的行号（从 1 数）→ 套用前的行号
        var originalLine: @Sendable (Int) -> Int = { $0 }
        var missed = 0
    }

    func apply(to text: String, file: String) -> Applied {
        let mine = hunks.filter { $0.file == file }
        guard !mine.isEmpty else { return Applied(text: text) }
        let lines = text.components(separatedBy: "\n")
        var found: [(start: Int, hunk: Hunk)] = [], missed = 0
        for h in mine {
            if let s = Self.locate(h, in: lines) { found.append((s, h)) } else { missed += 1 }
        }
        found.sort { $0.start < $1.start }
        var out: [String] = [], at = 0
        var edits: [(start: Int, old: Int, new: Int)] = []    // start 是套用后的位置
        for (s, h) in found {
            guard s >= at else { missed += 1; continue }
            out += lines[at..<s]
            edits.append((out.count, h.old.count, h.new.count))
            out += h.new
            at = s + h.old.count
        }
        out += lines[at...]
        return Applied(text: out.joined(separator: "\n"), originalLine: { [edits] line in
            var n = line - 1, shift = 0
            for e in edits {
                if n < e.start { break }
                if n < e.start + e.new { n = e.start + min(n - e.start, max(0, e.old - 1)); break }
                shift += e.old - e.new
            }
            return n + shift + 1
        }, missed: missed)
    }

    /// 这处改动在现在的文本里从第几行开始。先要求前后文都对上，再逐步放宽；放宽后必须只有一处符合，而且要有足够的内容可认
    static func locate(_ h: Hunk, in lines: [String]) -> Int? {
        for (b, a) in [(2, 2), (2, 0), (0, 2), (1, 1), (1, 0), (0, 1), (0, 0)] {
            let lead = Array(h.before.suffix(b))
            let pattern = lead + h.old + h.after.prefix(a)
            guard !pattern.isEmpty, pattern.count <= lines.count else { continue }
            let strict = b == 2 && a == 2
            if !strict, pattern.joined().filter({ !$0.isWhitespace }).count < 8 { continue }
            var hits: [Int] = []
            for s in 0...(lines.count - pattern.count) where lines[s] == pattern[0] && Array(lines[s..<(s + pattern.count)]) == pattern { hits.append(s + lead.count) }
            if hits.count == 1 { return hits[0] }
            if strict, let near = hits.min(by: { abs($0 - h.at) < abs($1 - h.at) }) { return near }
        }
        return nil
    }

    /// 同步来的记录里可能有不该写的路径：只认工程目录里面的普通文件
    static func isSafe(_ rel: String) -> Bool {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && !parts.contains { $0.isEmpty || $0.hasPrefix(".") }
            && (textTypes.contains((rel as NSString).pathExtension.lowercased()) || assetTypes.contains((rel as NSString).pathExtension.lowercased()))
    }

    /// 把主文件以外的改动写进工程目录
    func applyFiles(in dir: URL, except main: String) -> Int {
        var missed = 0
        for (rel, data) in files where rel != main && Self.isSafe(rel) {
            let u = dir.appendingPathComponent(rel)
            try? FileManager.default.ensureDirectory(u.deletingLastPathComponent())
            if (try? data.write(to: u, options: .atomic)) == nil { missed += 1 }
        }
        for rel in Set(hunks.map(\.file)) where rel != main {
            let u = dir.appendingPathComponent(rel)
            guard Self.isSafe(rel), let t = TextFile.read(u) else { missed += hunks.filter { $0.file == rel }.count; continue }
            let r = apply(to: t, file: rel)
            missed += r.missed
            if r.text != t { try? TextFile.write(r.text, to: u) }
        }
        return missed
    }
}
