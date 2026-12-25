import Foundation
import PDFKit
import Vision

/// PDF 的版面：哪里是正文、标题、图注，各占页面的哪几行。没有 LaTeX 源码的论文靠它把译文放回原来的位置。
///
/// 只挑出有把握的文字来翻译。公式、表格、图里的字、参考文献、作者信息都不算，生成中文 PDF 时原样保留。
/// 坐标是 PDF 坐标（原点在左下角），以页面显示区域的左下角为零点。
public struct PDFLayout: Sendable {
    public enum Kind: String, Sendable { case title, heading, body, caption }

    /// 一段文字在一页上占的地方
    public struct Frame: Sendable, Equatable {
        public var page: Int
        public var rect: CGRect
        /// 每一行的位置（自上而下）
        public var lines: [CGRect]
    }

    public struct Block: Sendable {
        public var kind: Kind
        /// 跨栏、跨页的段落有好几处
        public var frames: [Frame]
        public var text: String
        public var size: CGFloat
        public var centered = false
        /// 首行缩进了多少
        public var indent: CGFloat = 0
    }

    public struct Page: Sendable {
        public var size: CGSize
        /// 没有文字层，文字是识别出来的
        public var scanned: Bool
        /// 没有挑出来翻译的文字的位置：译文不能盖到它们
        public var kept: [CGRect]
    }

    public var pages: [Page]
    public var blocks: [Block]
    /// 一栏的宽度
    public var column: CGFloat = 0
    /// 挑出来翻译的文字占全文（不含参考文献）的几成
    public var coverage: Double = 1

    public var hasScans: Bool { pages.contains(where: \.scanned) }

    // MARK: 行

    struct Line {
        var page: Int
        var rect: CGRect
        var text: String
        var size: CGFloat
        var order: Int
        /// 识别出来的文字，字号按行高估计，不太准
        var guessed = false
        var words: Int { text.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 2 }.count }
    }

    /// - Parameter progress: 已处理的页数、总页数
    public static func analyze(_ doc: PDFDocument, maxPages: Int = 150, progress: (@Sendable (Int, Int) -> Void)? = nil) -> PDFLayout {
        let n = min(doc.pageCount, maxPages)
        var pages: [Page] = [], lines: [[Line]] = []
        for i in 0..<n {
            if Task.isCancelled { break }
            progress?(i, n)
            autoreleasepool {
                guard let page = doc.page(at: i) else { pages.append(Page(size: .zero, scanned: false, kept: [])); lines.append([]); return }
                let size = displaySize(page)
                var got = page.rotation % 360 == 0 ? textLines(page, index: i) : []
                var scanned = false
                if got.reduce(0, { $0 + $1.text.count }) < 40, hasInk(page) {
                    got = recognize(page, index: i)
                    scanned = !got.isEmpty
                }
                pages.append(Page(size: size, scanned: scanned, kept: []))
                lines.append(got)
            }
        }
        return build(pages: pages, lines: lines)
    }

    static func displaySize(_ page: PDFPage) -> CGSize {
        let b = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
    }

    /// 文字层里的行
    static func textLines(_ page: PDFPage, index: Int) -> [Line] {
        let box = page.bounds(for: .cropBox)
        guard let all = page.selection(for: box), let attr = page.attributedString else { return [] }
        var out: [Line] = []
        for (k, s) in all.selectionsByLine().enumerated() {
            guard let text = s.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, s.numberOfTextRanges(on: page) > 0 else { continue }
            let r = s.range(at: 0, on: page)
            var sizes: [CGFloat: Int] = [:]
            if r.location != NSNotFound, r.location + r.length <= attr.length {
                attr.enumerateAttribute(.font, in: r) { v, range, _ in if let f = v as? NSFont { sizes[(f.pointSize * 2).rounded() / 2, default: 0] += range.length } }
            }
            let rect = s.bounds(for: page).offsetBy(dx: -box.minX, dy: -box.minY)
            var size = sizes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? rect.height
            // 有的字体把字号写在变换矩阵里，读出来是 1：用行高代替
            if size < rect.height * 0.45 || size > rect.height * 2.5 { size = rect.height * 0.95 }
            // 竖排的文字（arXiv 页边的编号）
            if rect.height > rect.width * 1.5, text.count > 3 { continue }
            guard rect.width > 1, rect.height > 1, size > 3 else { continue }
            out.append(Line(page: index, rect: rect, text: text, size: size, order: k))
        }
        return out
    }

    /// 页面上有没有内容（空白页不用识别）
    static func hasInk(_ page: PDFPage) -> Bool {
        guard let img = PageRaster.render(page, scale: 0.4), let px = PageRaster.Pixels(img) else { return false }
        var dark = 0
        for y in stride(from: 0, to: px.height, by: 2) { for x in stride(from: 0, to: px.width, by: 2) where px.luma(x, y) < 160 { dark += 1; if dark > 60 { return true } } }
        return false
    }

    /// 扫描页：用系统自带的文字识别（在本机进行）
    static func recognize(_ page: PDFPage, index: Int) -> [Line] {
        guard let img = PageRaster.render(page, scale: 3) else { return [] }
        let size = displaySize(page)
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = ["en-US"]
        guard (try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])) != nil else { return [] }
        return (req.results ?? []).enumerated().compactMap { k, o in
            guard let c = o.topCandidates(1).first, c.confidence > 0.3 else { return nil }
            let b = o.boundingBox
            let r = CGRect(x: b.minX * size.width, y: b.minY * size.height, width: b.width * size.width, height: b.height * size.height)
            guard r.height < 60, !(r.height > r.width * 1.5 && c.string.count > 3) else { return nil }
            // 页面扫歪了，外框会比字高：按四个角算
            let tall = hypot((o.topLeft.x - o.bottomLeft.x) * size.width, (o.topLeft.y - o.bottomLeft.y) * size.height)
            return Line(page: index, rect: r, text: c.string, size: (min(tall, r.height) * 0.82 * 2).rounded() / 2, order: k, guessed: true)
        }
    }

    // MARK: 行 → 段落

    /// 识别出来的行高跟着这一行有没有高低字母变，忽大忽小。成行的正文统一成一个字号，不然一段会被拆成好几截
    static func steady(_ pages: [[Line]]) -> [[Line]] {
        let long = pages.flatMap { $0 }.filter { $0.guessed && $0.words >= 5 }.map(\.size).sorted()
        guard long.count >= 3 else { return pages }
        let body = long[long.count / 2]
        func near(_ s: CGFloat) -> Bool { s > body * 0.6 && s < body * 1.32 }
        let widths = pages.flatMap { $0 }.filter { $0.guessed && $0.words >= 5 && near($0.size) }.map(\.rect.width).sorted()
        let full = widths.isEmpty ? 0 : widths[widths.count * 3 / 4]
        let steady = pages.map { list in
            var out = list
            for i in out.indices where out[i].guessed && out[i].words >= 5 && near(out[i].size) { out[i].size = body }
            // 段末的短行、带上下标而显得更高的行：紧跟在一行正文下面
            for i in out.indices.sorted(by: { out[$0].rect.midY > out[$1].rect.midY }) where out[i].guessed && out[i].size != body && !matches(numbered, out[i].text) {
                guard out[i].words < 5 && near(out[i].size) || out[i].size < body * 2.2 && out[i].size > body * 0.74 && abs(out[i].rect.width - full) < full * 0.06 else { continue }
                let r = out[i].rect
                if out.contains(where: { $0.size == body && $0.guessed && $0.rect.midY - r.midY > body * 0.5 && $0.rect.midY - r.midY < body * 1.8 && $0.rect.minX - body * 3 < r.minX && $0.rect.maxX > r.minX }) { out[i].size = body }
            }
            return out
        }
        // 识别框比字号小：按正文的行距推算实际的字号（行距通常是字号的 1.2 倍）
        var pitch: [CGFloat] = []
        for list in steady {
            for (a, b) in zip(list, list.dropFirst()) where a.size == body && b.size == body && abs(a.rect.minX - b.rect.minX) < body {
                let d = a.rect.midY - b.rect.midY
                if d > body, d < body * 1.9 { pitch.append(d) }
            }
        }
        let k = pitch.count < 5 ? 1 : max(1, min(1.25, pitch.sorted()[pitch.count / 2] / 1.2 / body))
        return steady.map { $0.map { l in
            var l = l
            if l.guessed { l.size = (l.size * k * 10).rounded() / 10 }
            return l
        } }
    }

    /// 同一段里的几行
    struct Chunk {
        var lines: [Line]
        var kind: Kind?
        var rect: CGRect { lines.dropFirst().reduce(lines[0].rect) { $0.union($1.rect) } }
        var page: Int { lines[0].page }
        var size: CGFloat {
            var n: [CGFloat: Int] = [:]
            for l in lines { n[l.size, default: 0] += l.text.count }
            return n.max { ($0.value, $0.key) < ($1.value, $1.key) }!.key
        }
        var raw: String { lines.map(\.text).joined(separator: " ") }
        var centered = false
    }

    static func build(pages input: [Page], lines raw: [[Line]]) -> PDFLayout {
        var pages = input
        let lines = steady(raw.map(mergeFragments))
        let all = lines.flatMap { $0 }
        guard !all.isEmpty else { return PDFLayout(pages: pages, blocks: []) }

        // 正文字号：字数最多的那个
        var bySize: [CGFloat: Int] = [:]
        for l in all where l.words >= 4 { bySize[l.size, default: 0] += l.text.count }
        let body = bySize.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 10
        // 一栏有多宽：长行宽度里最常见的
        var widths: [Int: Int] = [:]
        for l in all where l.words >= 5 && abs(l.size - body) <= body * 0.12 { widths[Int((l.rect.width / 6).rounded()), default: 0] += 1 }
        let column = widths.max { ($0.value * $0.key, $0.key) < ($1.value * $1.key, $1.key) }.map { CGFloat($0.key) * 6 } ?? (pages.first?.size.width ?? 600) * 0.7

        // 各栏从哪里开始：长行左边缘最常见的几个位置
        var starts: [Int: Int] = [:]
        for l in all where l.words >= 5 && abs(l.rect.width - column) < column * 0.15 { starts[Int((l.rect.minX / 4).rounded()), default: 0] += 1 }
        let lefts = starts.filter { $0.value >= max(3, starts.values.max()! / 12) }.map { CGFloat($0.key) * 4 }

        let running = runningHeads(lines, pages: pages)
        var ordered: [Chunk] = []
        for p in pages.indices {
            let mine = lines[p].filter { l in !running.contains(headKey(l.text)) || !inMargin(l, pages[p]) }.filter { !isPageNumber($0, pages[p]) }
            var chunks = chain(mine)
            for k in chunks.indices { chunks[k].kind = classify(chunks[k], body: body, column: column, lefts: lefts) }
            ordered += readingOrder(chunks, pageWidth: pages[p].size.width, column: column)
        }
        markTitle(&ordered, body: body, pages: pages)
        let letters = { (l: [Chunk]) in l.reduce(0) { $0 + $1.lines.reduce(0) { $0 + $1.text.filter(\.isLetter).count } } }
        let before = letters(ordered.filter { $0.kind != nil })
        dropReferences(&ordered, body: body)
        let picked = letters(ordered.filter { $0.kind != nil }), total = letters(ordered) - (before - picked)

        // 没挑出来的文字：译文要绕开
        for p in pages.indices {
            var kept = ordered.filter { $0.page == p && $0.kind == nil }.flatMap { $0.lines.map(\.rect) }
            let used = Set(ordered.filter { $0.page == p }.flatMap { $0.lines.map(\.order) })
            kept += lines[p].filter { !used.contains($0.order) }.map(\.rect)
            pages[p].kept = kept
        }
        return PDFLayout(pages: pages, blocks: join(ordered.filter { $0.kind != nil }, lexicon: Lexicon(all)), column: column, coverage: total > 0 ? Double(picked) / Double(total) : 0)
    }

    /// 同一行被拆成几截（换了字体、两端对齐拉开了空格）的接起来
    static func mergeFragments(_ lines: [Line]) -> [Line] {
        var out: [Line] = []
        for l in lines.sorted(by: { ($0.order) < ($1.order) }) {
            if let i = out.indices.suffix(4).last(where: { k in
                let a = out[k]
                guard abs(a.rect.midY - l.rect.midY) < min(a.size, l.size) * 0.4 else { return false }
                let gap = l.rect.minX - a.rect.maxX
                return gap > -a.size && gap < max(a.size, l.size) * 1.4 && max(a.size, l.size) / min(a.size, l.size) < 1.8
            }) {
                let a = out[i]
                let space = l.rect.minX - a.rect.maxX > a.size * 0.12 && !a.text.hasSuffix(" ")
                out[i].text = a.text + (space ? " " : "") + l.text
                if l.text.count > a.text.count { out[i].size = l.size }
                out[i].rect = a.rect.union(l.rect)
            } else {
                out.append(l)
            }
        }
        return out
    }

    /// 把上下相邻、左右对齐的行串成段落
    static func chain(_ lines: [Line]) -> [Chunk] {
        var open: [Chunk] = []
        for l in lines.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            // 正上方最近的一段
            var best: (Int, CGFloat)?
            for (k, c) in open.enumerated() {
                let last = c.lines.last!.rect
                let d = last.midY - l.rect.midY
                guard d > l.size * 0.5, d < max(l.size, c.lines.last!.size) * 2.2 else { continue }
                let overlap = min(last.maxX, l.rect.maxX) - max(last.minX, l.rect.minX)
                guard overlap > min(last.width, l.rect.width) * 0.5 else { continue }
                if best == nil || d < best!.1 { best = (k, d) }
            }
            if let (k, d) = best, continues(open[k], l, distance: d) { open[k].lines.append(l) } else { open.append(Chunk(lines: [l])) }
        }
        return open.map { c in
            var c = c
            let r = c.rect
            // 每行长短不一而中心对齐
            c.centered = c.lines.count > 1 && c.lines.allSatisfy { abs($0.rect.midX - r.midX) < 4 } && c.lines.contains { $0.rect.width < r.width - 12 }
            return c
        }
    }

    static let bullet = try! NSRegularExpression(pattern: #"^\s*(?:[•◦▪●■–\-\*]\s+\S|\(?(?:\d{1,2}|[a-z]|[ivx]{1,4})[\).]\s+\S)"#)
    static let numbered = try! NSRegularExpression(pattern: #"^\s*(?:\d{1,2}(?:\.\d{1,2}){0,3}\.?|[A-Z](?:\.\d{1,2}){0,3}\.?|[IVX]{1,5}\.)\s+(?:[A-Z][A-Za-z]|[a-z]{1,3}[A-Z])"#)
    static let captionStart = try! NSRegularExpression(pattern: #"^\s*(?:Figure|Fig\.?|Table|Tab\.|Algorithm|FIGURE|TABLE|Supplementary Figure|Supplementary Table|Extended Data Fig\.?)\s*[A-Z]?\.?[\dIVX]+(?:\.\d+)?[a-z]?\s*[:.|–—\-]?\s"#)
    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    static func endsSentence(_ s: String) -> Bool {
        guard let c = s.trimmingCharacters(in: CharacterSet(charactersIn: " \"”’')]")).last else { return true }
        return ".!?:;。！？：；".contains(c)
    }

    static func continues(_ c: Chunk, _ l: Line, distance d: CGFloat) -> Bool {
        let last = c.lines.last!, size = c.size, r = c.rect
        guard abs(l.size - size) <= (l.guessed ? size * 0.25 : max(0.4, size * 0.05)) else { return false }
        // 小节标题独占一行
        if c.lines.count == 1, matches(numbered, last.text), !endsSentence(last.text), last.words <= 12, l.text.first?.isUppercase == true || !l.text.contains(where: \.isLetter),
           last.rect.maxX < l.rect.maxX - size * 2 { return false }
        // 行距：第一次按字号，之后按这一段自己的行距
        if c.lines.count >= 2 {
            let leading = (c.lines[0].rect.midY - last.rect.midY) / CGFloat(c.lines.count - 1)
            guard d < leading * 1.28 + 1 else { return false }
        } else {
            guard d < size * 1.75 else { return false }
        }
        if matches(captionStart, l.text), last.rect.maxX < max(r.maxX, l.rect.maxX) - size || endsSentence(last.text) { return false }
        // 居中排的几行：中线对齐而左边不齐
        if abs(l.rect.minX - last.rect.minX) > 6, abs(l.rect.minX - last.rect.minX + l.rect.maxX - last.rect.maxX) < 5, c.lines.allSatisfy({ abs($0.rect.midX - l.rect.midX) < 3 }), !matches(bullet, last.text) { return true }
        let left = c.lines.count > 1 ? c.lines.dropFirst().map(\.rect.minX).min()! : r.minX
        let indent = l.rect.minX - left
        let short = last.rect.maxX < max(r.maxX, l.rect.maxX) - size * 1.2
        if matches(bullet, l.text), endsSentence(last.text) || short { return false }
        // 上一行没到头又有句号：这一段已经结束
        if short, endsSentence(last.text), last.rect.maxX < max(r.maxX, l.rect.maxX) - size * 3 || indent > size * 0.7 { return false }
        // 首行缩进：新的一段
        if indent > size * 0.7, indent < size * 4, c.lines.count > 1 || endsSentence(last.text) { return false }
        // 往左缩回：上一行是首行缩进，或者悬挂缩进的条目结束了
        if c.lines.count == 1 { return indent > -size * 4.5 }
        return indent > -size * 0.7
    }

    static let functionWords: Set<String> = ["the", "of", "and", "to", "in", "is", "a", "for", "we", "with", "that", "on", "as", "are", "by", "this", "from", "be", "an", "which", "our", "it", "or",
                                             "can", "at", "not", "their", "its", "these", "each", "have", "has", "was", "were", "they", "than", "but", "when", "while", "into", "between", "all", "both", "i", "you", "your",
                                             "more", "most", "such", "through", "other", "using", "however", "also", "during", "after", "before", "where", "then", "so", "if", "no", "may", "will", "do", "does", "one", "two",
                                             "some", "same", "over", "under", "via", "there", "here", "only", "based", "given", "without", "whether", "because", "since", "thus", "about", "how", "what", "who", "any", "been", "would", "could", "should", "like", "up", "out"]

    /// 像不像成句的英文：虚词够多，数字不多
    static func isProse(_ s: String) -> Bool {
        let tokens = s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") })
        let words = tokens.filter { $0.contains(where: \.isLetter) }
        guard words.count >= 5, !tokens.isEmpty else { return false }
        let glue = Double(words.filter { functionWords.contains(String($0)) }.count) / Double(words.count)
        let single = Double(tokens.filter { $0.count == 1 && $0 != "a" && $0 != "i" }.count) / Double(tokens.count)
        let letters = s.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count, visible = s.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) }.count
        return glue >= (words.count >= 12 ? 0.14 : 0.1) && single < 0.34 && Double(letters) / Double(max(1, visible)) > 0.6
    }

    static let sectionNames: Set<String> = ["abstract", "introduction", "related work", "related works", "background", "preliminaries", "method", "methods", "methodology", "approach", "experiments", "experiment", "experimental results",
                                            "results", "evaluation", "discussion", "conclusion", "conclusions", "limitations", "acknowledgments", "acknowledgements", "acknowledgment", "acknowledgement", "references", "bibliography",
                                            "appendix", "supplementary material", "supplementary materials", "contents", "ablation study", "problem formulation", "overview", "summary", "keywords",
                                            "limitations and future work", "limitation and future work", "discussion and limitations", "limitations and discussion", "conclusion and future work", "conclusions and future work",
                                            "future work", "broader impact", "broader impacts", "impact statement", "ethics statement", "reproducibility statement", "contributions", "author contributions"]

    static func classify(_ c: Chunk, body: CGFloat, column: CGFloat, lefts: [CGFloat]) -> Kind? {
        let text = c.raw, r = c.rect, size = c.size
        let words = c.lines.reduce(0) { $0 + $1.words }
        // 正文里几乎不会有这么大或这么小的字
        guard size > body * 0.6 else { return nil }
        // 目录：一串点连到页码
        if text.range(of: #"(?:\.\s?){6,}"#, options: .regularExpression) != nil { return nil }
        if c.lines.count == 1, r.width > column * 0.9, matches(numbered, text), text.range(of: #"[A-Za-z?]\s+\d{1,3}$"#, options: .regularExpression) != nil { return nil }
        if matches(captionStart, text), words >= 2, r.width > column * 0.3 { return .caption }
        let name = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .:0123456789abcdefghijklmnopqrstuvwxyz").inverted).trimmingCharacters(in: CharacterSet(charactersIn: " .:0123456789"))
        // 标题要么和正文左边对齐，要么在一栏（或整页）中间；图表里的字不在这些位置
        let aligned = lefts.isEmpty || lefts.contains { abs($0 - r.minX) < 7 || abs($0 + column / 2 - r.midX) < 9 }
            || lefts.count > 1 && abs((lefts.min()! + lefts.max()! + column) / 2 - r.midX) < 9
        if c.lines.count == 1, aligned, sectionNames.contains(name), size >= body * (c.lines[0].guessed ? 0.8 : 0.95) { return .heading }
        let letters = text.filter(\.isLetter).count, visible = text.filter { !$0.isWhitespace }.count
        let wordy = Double(letters) / Double(max(1, visible)) > 0.62
        if c.lines.count <= 2, aligned, words <= 16, words >= 1, wordy, text.count >= 4 {
            let big = size >= body * 1.08
            if matches(numbered, text), big || size >= body * 0.97, !endsSentence(text) || text.hasSuffix("?") { return .heading }
            // 公式和图里的字也可能显得大
            let doubtful = text.contains { "=∈|∑∏∫≤≥→".contains($0) } || text.range(of: c.lines[0].guessed ? "[A-Za-z]{4}" : "[A-Za-z]{3}", options: .regularExpression) == nil
            if big, !doubtful, size <= body * 2.6, words >= 2, r.width > column * 0.12, !isProse(text) || c.lines.count == 1 { return .heading }
        }
        let perLine = Double(words) / Double(c.lines.count)
        // 撑满一栏的几行、字号和正文一样：就算虚词少也是正文
        let filled = c.lines.count >= 2 && aligned && wordy && perLine >= 4.5 && abs(size - body) < body * 0.06 && c.lines.dropLast().allSatisfy { $0.rect.width > column * 0.9 && $0.rect.width < column * 1.1 }
        guard size < body * 1.5, r.width > column * 0.5, words >= 5, filled || isProse(text) else { return nil }
        if c.lines.count >= 2 { return perLine >= 3.2 ? .body : nil }
        return endsSentence(text) || r.width > column * 0.75 ? .body : nil
    }

    // MARK: 页眉页脚

    static func headKey(_ s: String) -> String { s.lowercased().filter { $0.isLetter } }

    static func inMargin(_ l: Line, _ p: Page) -> Bool { l.rect.midY > p.size.height * 0.9 || l.rect.midY < p.size.height * 0.1 }

    static func isPageNumber(_ l: Line, _ p: Page) -> Bool {
        inMargin(l, p) && l.text.count <= 9 && l.text.contains(where: \.isNumber) && l.text.filter(\.isLetter).count <= 4
    }

    /// 在好几页的页边重复出现的文字
    static func runningHeads(_ lines: [[Line]], pages: [Page]) -> Set<String> {
        var n: [String: Set<Int>] = [:]
        for (p, list) in lines.enumerated() { for l in list where inMargin(l, pages[p]) { let k = headKey(l.text); if k.count > 3 { n[k, default: []].insert(p) } } }
        return Set(n.filter { $0.value.count >= max(2, min(4, pages.count / 4)) }.keys)
    }

    // MARK: 阅读顺序

    /// 跨栏的内容把页面分成上下几截，每一截里先左栏后右栏
    static func readingOrder(_ chunks: [Chunk], pageWidth: CGFloat, column: CGFloat) -> [Chunk] {
        guard column < pageWidth * 0.55 else { return chunks.sorted { ($0.rect.maxY, -$0.rect.minX) > ($1.rect.maxY, -$1.rect.minX) } }
        let mid = pageWidth / 2
        func isWide(_ c: Chunk) -> Bool { c.rect.minX < mid - 18 && c.rect.maxX > mid + 18 }
        let wide = chunks.filter(isWide).sorted { $0.rect.maxY > $1.rect.maxY }
        var rest = chunks.filter { !isWide($0) }, out: [Chunk] = []
        func flush(_ list: [Chunk]) {
            out += list.filter { $0.rect.midX < mid }.sorted { $0.rect.maxY > $1.rect.maxY }
            out += list.filter { $0.rect.midX >= mid }.sorted { $0.rect.maxY > $1.rect.maxY }
        }
        for w in wide {
            let above = rest.filter { $0.rect.midY > w.rect.midY }
            rest.removeAll { $0.rect.midY > w.rect.midY }
            flush(above)
            out.append(w)
        }
        flush(rest)
        return out
    }

    /// 首页上部最大的字是标题；标题和摘要之间是作者信息，不翻译
    static func markTitle(_ list: inout [Chunk], body: CGFloat, pages: [Page]) {
        guard let h = pages.first?.size.height else { return }
        let top = list.indices.filter { list[$0].page == 0 && list[$0].rect.midY > h * 0.5 }
        guard let t = top.filter({ i in list[i].size >= body * 1.15 && list[i].lines.reduce(0) { $0 + $1.words } >= 2 && list[i].lines.count <= 5 })
            .max(by: { (list[$0].size, list[$0].rect.maxY) < (list[$1].size, list[$1].rect.maxY) }) else { return }
        list[t].kind = .title
        let y = list[t].rect.minY
        for i in top where i != t && list[i].rect.minY >= y { list[i].kind = nil }
        // 摘要（或者第一个小标题、第一段成形的正文）从哪里开始
        let abstract = list.indices.filter { list[$0].page == 0 && list[$0].rect.maxY <= y && list[$0].raw.lowercased().hasPrefix("abstract") }.map { list[$0].rect.maxY }.max()
        let start = abstract ?? list.indices.filter { i in
            guard list[i].page == 0, list[i].rect.maxY <= y else { return false }
            if list[i].kind == .heading { return matches(numbered, list[i].raw) || sectionNames.contains(list[i].raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .:—-"))) }
            return list[i].kind == .body && list[i].lines.count >= 4 && !list[i].centered && !list[i].raw.contains("@")
        }.map { list[$0].rect.maxY }.max() ?? y
        for i in list.indices where list[i].page == 0 && i != t && list[i].kind != .caption && list[i].rect.minY > start - 1 && list[i].rect.maxY <= y + 1 { list[i].kind = nil }
    }

    static let referenceHead = try! NSRegularExpression(pattern: #"^\s*(?:\d{1,2}\.?\s+|[IVX]+\.\s+)?(?:references|bibliography|literature cited|references and notes)\s*:?\s*$"#, options: .caseInsensitive)
    static let entry = try! NSRegularExpression(pattern: #"^\s*(?:\[\d+\]|\d{1,3}\.\s+[A-Z])|\b(?:19|20)\d\d[a-z]?\b.*(?:arXiv|Proc|Conference|Journal|pages|pp\.|IEEE|ACM|In )|(?:arXiv|Proc|Conference|Journal|IEEE|ACM|In ).*\b(?:19|20)\d\d\b"#)

    /// 参考文献从标题起到附录为止都不翻译
    static func dropReferences(_ list: inout [Chunk], body: CGFloat) {
        var inside = false
        for i in list.indices {
            let t = list[i].raw
            if matches(referenceHead, t) { inside = true; list[i].kind = .heading; continue }
            guard inside else { continue }
            let c = list[i]
            let appendix = c.kind == .heading && c.lines.count <= 2 && !matches(entry, t)
                && (c.size >= body * 1.08 || t.range(of: #"^\s*(?:Appendix|Supplementary|[A-H]\.?\d?\s+[A-Z])"#, options: .regularExpression) != nil && c.size >= body * 0.97)
            if appendix { inside = false; continue }
            // 参考文献之间穿插的图表说明照样翻译
            if c.kind != .caption { list[i].kind = nil }
        }
    }

    // MARK: 合并成段

    /// 文中出现过的词，用来判断行尾的连字符是断词还是本来就有
    struct Lexicon {
        var whole = Set<String>(), hyphenated = Set<String>()
        init(_ lines: [Line]) {
            for l in lines {
                for w in l.text.lowercased().split(whereSeparator: { !($0.isLetter || $0 == "-") }) {
                    guard w.contains("-") else { whole.insert(String(w)); continue }
                    let parts = w.split(separator: "-")
                    for n in 2...max(2, parts.count) where parts.count >= n { hyphenated.insert(parts.prefix(n).joined(separator: "-")) }
                }
            }
        }
        func join(_ a: String, _ b: String) -> String {
            guard a.hasSuffix("-"), !a.hasSuffix(" -"), let f = b.first, f.isLowercase else { return a + (a.isEmpty ? "" : " ") + b }
            let left = String(a.dropLast()).lowercased().split(whereSeparator: { !($0.isLetter || $0 == "-") }).last.map(String.init) ?? ""
            let right = String(b.lowercased().prefix(while: { $0.isLetter }))
            let keep = !whole.contains(left + right) && (hyphenated.contains(left + "-" + right) || (whole.contains(left) && whole.contains(right) && left.count > 3 && right.count > 3))
            return keep ? a + b : String(a.dropLast()) + b
        }
    }

    static func join(_ list: [Chunk], lexicon: Lexicon) -> [Block] {
        var out: [Block] = []
        for (i, c) in list.enumerated() {
            let text = c.lines.reduce("") { lexicon.join($0, $1.text) }
            let frame = Frame(page: c.page, rect: c.rect, lines: c.lines.map(\.rect))
            // 上一段正文在栏尾、这一段在下一栏的开头，句子又没完：是同一段
            if c.kind == .body, let k = out.lastIndex(where: { $0.kind == .body }), out[(k + 1)...].allSatisfy({ $0.kind == .caption }),
               let last = out[k].frames.last, last.page != c.page || last.rect.minX > c.rect.maxX || last.rect.maxX < c.rect.minX,
               c.page - last.page <= 1, abs(out[k].size - c.size) < 0.8, !endsSentence(out[k].text) || c.lines[0].text.first?.isLowercase == true,
               !matches(bullet, c.lines[0].text), i > 0 {
                out[k].text = lexicon.join(out[k].text, text)
                out[k].frames.append(frame)
                continue
            }
            var indent: CGFloat = 0
            if c.kind == .body, c.lines.count > 1 {
                let d = c.lines[0].rect.minX - c.lines[1].rect.minX
                if d > c.size * 0.6, d < c.size * 4 { indent = d }
            }
            out.append(Block(kind: c.kind!, frames: [frame], text: text, size: c.size, centered: c.centered, indent: indent))
        }
        return out
    }
}

/// 把 PDF 页面画成图片，读像素
enum PageRaster {
    static func render(_ page: PDFPage, scale: CGFloat) -> CGImage? {
        let size = PDFLayout.displaySize(page)
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w * h < 120_000_000,
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        c.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: c)
        return c.makeImage()
    }

    /// 图片的 RGB 像素（原点在左上角）
    final class Pixels {
        let width: Int, height: Int, stride: Int
        private(set) var data: [UInt8]
        init?(_ image: CGImage) {
            width = image.width; height = image.height; stride = image.width * 4
            data = [UInt8](repeating: 255, count: stride * image.height)
            let ok = data.withUnsafeMutableBytes { buf -> Bool in
                guard let c = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            if !ok { return nil }
        }
        @inline(__always) func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = y * stride + x * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        /// 扫描的纸不是纯白：把最常见的底色提到白，字和图跟着变亮一点
        func whiten() {
            var bins = [Int](repeating: 0, count: 256)
            for y in Swift.stride(from: 0, to: height, by: 4) { for x in Swift.stride(from: 0, to: width, by: 4) { bins[luma(x, y)] += 1 } }
            guard let paper = bins.indices.filter({ $0 > 150 }).max(by: { bins[$0] < bins[$1] }), bins[paper] > 0 else { return }
            let top = max(150, paper - 5)
            guard top < 254 else { return }
            let map = (0..<256).map { UInt8(min(255, $0 * 255 / top)) }
            for i in data.indices where i % 4 != 3 { data[i] = map[Int(data[i])] }
        }
        @inline(__always) func luma(_ x: Int, _ y: Int) -> Int {
            let (r, g, b) = rgb(x, y)
            return (r * 299 + g * 587 + b * 114) / 1000
        }
        func fill(x0: Int, y0: Int, x1: Int, y1: Int, _ c: (Int, Int, Int)) {
            for y in max(0, y0)..<max(max(0, y0), min(height, y1)) {
                for x in max(0, x0)..<max(max(0, x0), min(width, x1)) {
                    let i = y * stride + x * 4
                    data[i] = UInt8(c.0); data[i + 1] = UInt8(c.1); data[i + 2] = UInt8(c.2)
                }
            }
        }
        func image(x: Int, y: Int, w: Int, h: Int, gray: Bool) -> CGImage? {
            var out = [UInt8](repeating: 0, count: w * h * (gray ? 1 : 3))
            var k = 0
            for r in y..<(y + h) {
                for c in x..<(x + w) {
                    let i = r * stride + c * 4
                    out[k] = data[i]; k += 1
                    if !gray { out[k] = data[i + 1]; out[k + 1] = data[i + 2]; k += 2 }
                }
            }
            guard let p = CGDataProvider(data: Data(out) as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: gray ? 8 : 24, bytesPerRow: gray ? w : w * 3,
                           space: gray ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)! : CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGBitmapInfo(rawValue: 0), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
