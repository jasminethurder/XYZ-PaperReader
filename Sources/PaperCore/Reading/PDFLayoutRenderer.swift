import AppKit
import CoreText
import PDFKit

/// 按原来的版面生成中文 PDF：每一页和原文一一对应，译文放在原段落的位置，公式、图表、参考文献原样保留。
///
/// 有译文的页面，把原页面画成图片、擦掉已经翻译的文字，再把中文作为真正的文字排上去。
/// 不能直接在原页面上盖白块：盖住的英文仍然搜得到、选得到，译文和原文会混在一起。没有译文的页面原样放进去。
public enum PDFLayoutRenderer {
    public enum Failure: LocalizedError {
        case cannotWrite
        public var errorDescription: String? { "无法写入中文 PDF" }
    }

    /// - Parameters:
    ///   - translations: 段落在 `layout.blocks` 里的序号 → 译文
    /// - Returns: 页数
    @discardableResult
    public static func render(_ doc: PDFDocument, layout: PDFLayout, translations: [Int: String], fonts: CJKFontSet, title: String? = nil, to url: URL,
                              progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> Int {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(6)).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var info: [CFString: Any] = [kCGPDFContextCreator: "XYZ PaperReader"]
        if let title { info[kCGPDFContextTitle] = title }
        guard let ctx = CGContext(tmp as CFURL, mediaBox: nil, info as CFDictionary) else { throw Failure.cannotWrite }

        let faces = Faces(fonts)
        var items = plan(layout, translations: translations, faces: faces)
        let count = doc.pageCount
        for p in 0..<count {
            try Task.checkCancellation()
            progress?(p, count)
            try autoreleasepool {
                guard let page = doc.page(at: p) else { return }
                page.displaysAnnotations = false
                var box = CGRect(origin: .zero, size: PDFLayout.displaySize(page))
                ctx.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                defer { ctx.endPDFPage() }
                let mine = items.indices.filter { i in items[i].frames.contains { $0.page == p } }
                guard !mine.isEmpty, p < layout.pages.count, let image = PageRaster.render(page, scale: scale(box.size)), let px = PageRaster.Pixels(image) else {
                    ctx.saveGState()
                    page.draw(with: .cropBox, to: ctx)
                    ctx.restoreGState()
                    return
                }
                if layout.pages[p].scanned { px.whiten() }
                let s = CGFloat(px.width) / box.width
                for i in mine {
                    for f in items[i].frames where f.page == p {
                        let look = Look(px, f, scale: s, height: box.height)
                        // 底色不是一整块（字压在照片上）：擦不干净，这一段保留原文
                        if !look.flat, items[i].frames.count == 1 { items[i].hidden = true; continue }
                        items[i].color = items[i].color ?? look.ink
                        erase(px, f, look: look, kept: layout.pages[p].kept, size: items[i].size, scale: s, height: box.height)
                    }
                }
                for t in Tiles.find(px, scanned: layout.pages[p].scanned) {
                    guard let img = t.image else { continue }
                    ctx.draw(img, in: CGRect(x: CGFloat(t.x) / s, y: box.height - CGFloat(t.y + t.h) / s, width: CGFloat(t.w) / s, height: CGFloat(t.h) / s))
                }
                for i in mine where !items[i].hidden { items[i].draw(page: p, in: ctx) }
            }
        }
        if let outline = outline(layout, translations: translations) { CGPDFContextSetOutline(ctx, outline) }
        ctx.closePDF()
        guard LatexCompiler.pageCount(tmp) == count else { throw Failure.cannotWrite }
        try FileManager.default.copyReplacing(tmp, to: url)
        return count
    }

    /// 页面图片的精细程度：普通论文 3.5 倍（约 250 dpi），特别大的页面少一些
    static func scale(_ size: CGSize) -> CGFloat { min(3.5, 3600 / max(size.width, size.height, 1)) }

    // MARK: 字体

    struct Faces {
        let body: String, bold: String
        init(_ f: CJKFontSet) {
            func face(_ family: String, _ known: [String: String], traits: NSFontDescriptor.SymbolicTraits) -> String {
                if let k = known[family], CTFontCopyPostScriptName(CTFontCreateWithName(k as CFString, 10, nil)) as String == k { return k }
                var d = NSFontDescriptor(fontAttributes: [.family: family])
                if !traits.isEmpty { d = d.withSymbolicTraits(traits) }
                return NSFont(descriptor: d, size: 10)?.fontName ?? (traits.isEmpty ? "STSongti-SC-Regular" : "PingFangSC-Semibold")
            }
            body = face(f.isFandol ? "Songti SC" : f.main, ["Songti SC": "STSongti-SC-Regular"], traits: [])
            bold = face(f.isFandol ? "PingFang SC" : f.sans, ["PingFang SC": "PingFangSC-Semibold", "Heiti SC": "STHeitiSC-Medium"], traits: .bold)
        }

        static func wide(_ u: Unicode.Scalar) -> Bool {
            switch u.value {
            case 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
            // 中文里的引号、省略号、破折号、间隔号
            case 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x2014, 0x00B7: return true
            default: return false
            }
        }

        /// 汉字和西文分别用各自的字体
        func attributed(_ text: String, size: CGFloat, heading: Bool, color: CGColor) -> NSAttributedString {
            let out = NSMutableAttributedString()
            let cjk = CTFontCreateWithName((heading ? bold : body) as CFString, size, nil)
            for run in InlineMath.runs(text) {
                let s = run.level == 0 ? size : size * 0.68
                let latin = CTFontCreateWithName((heading ? "TimesNewRomanPS-BoldMT" : run.italic ? "TimesNewRomanPS-ItalicMT" : "TimesNewRomanPSMT") as CFString, s * 1.02, nil)
                let han = run.level == 0 ? cjk : CTFontCreateWithName((heading ? bold : body) as CFString, s, nil)
                var part = "", isWide: Bool?
                func flush() {
                    guard !part.isEmpty, let w = isWide else { return }
                    var a: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): w ? han : latin, .init(kCTForegroundColorAttributeName as String): color]
                    if run.level != 0 { a[.init(kCTBaselineOffsetAttributeName as String)] = run.level > 0 ? size * 0.36 : -size * 0.16 }
                    out.append(NSAttributedString(string: part, attributes: a))
                    part = ""
                }
                for ch in run.text {
                    let w = ch.unicodeScalars.first.map(Self.wide) ?? false
                    if w != isWide { flush(); isWide = w }
                    part.append(ch)
                }
                flush()
            }
            space(out, size: size)
            return out
        }

        /// 汉字和西文之间留四分之一字宽，不用空格：两端对齐时空格会被拉得很开
        private func space(_ s: NSMutableAttributedString, size: CGFloat) {
            let kern = NSAttributedString.Key(kCTKernAttributeName as String), punctuation = "，。；：、！？）》」』”’（《「『“‘…—·"
            var text = Array((s.string as NSString).substring(from: 0).utf16), i = 0
            func scalar(_ k: Int) -> Unicode.Scalar? { text.indices.contains(k) ? Unicode.Scalar(text[k]) : nil }
            func han(_ k: Int) -> Bool { scalar(k).map { Self.wide($0) && !punctuation.unicodeScalars.contains($0) } ?? false }
            func mark(_ k: Int) -> Bool { scalar(k).map { punctuation.unicodeScalars.contains($0) } ?? false }
            func western(_ k: Int) -> Bool { scalar(k).map { !Self.wide($0) && $0 != " " } ?? false }
            while i < text.count {
                if text[i] == 32, i > 0, i + 1 < text.count, han(i - 1) && western(i + 1) || western(i - 1) && han(i + 1) || mark(i - 1) || mark(i + 1) {
                    let gap = !mark(i - 1) && !mark(i + 1)
                    s.deleteCharacters(in: NSRange(location: i, length: 1))
                    text.remove(at: i)
                    if gap { s.addAttribute(kern, value: size * 0.22, range: NSRange(location: i - 1, length: 1)) }
                    continue
                }
                if i > 0, han(i - 1) && western(i) || western(i - 1) && han(i), let a = scalar(i - 1), let b = scalar(i),
                   CharacterSet.alphanumerics.contains(han(i) ? a : b), s.attribute(kern, at: i - 1, effectiveRange: nil) == nil {
                    s.addAttribute(kern, value: size * 0.22, range: NSRange(location: i - 1, length: 1))
                }
                i += 1
            }
        }
    }

    // MARK: 排版

    /// 一段译文，以及排好以后每一行的位置
    struct Item {
        var text: String
        var kind: PDFLayout.Kind
        var frames: [PDFLayout.Frame]
        var size: CGFloat
        var centered: Bool
        var indent: CGFloat
        /// 第二行起往里缩进多少（列表项）
        var hang: CGFloat = 0
        /// 各处可以排字的范围（比原文字占的地方略宽松）
        var areas: [CGRect]
        /// 下面空着的地方也算上：原来的地方实在放不下时才用
        var roomy: [CGRect] = []
        let faces: Faces
        var fontSize: CGFloat = 10
        var leading: CGFloat = 1.4
        var color: CGColor?
        /// 擦不干净，保留原文
        var hidden = false

        var heading: Bool { kind == .title || kind == .heading }

        struct Placed { var area: Int; var line: CTLine; var origin: CGPoint }

        /// 按给定的字号和行距排。放不下时返回空
        func place(size s: CGFloat, leading k: CGFloat, color: CGColor = CGColor(gray: 0, alpha: 1)) -> [Placed]? {
            let str = faces.attributed(text, size: s, heading: heading, color: color)
            guard str.length > 0 else { return [] }
            let setter = CTTypesetterCreateWithAttributedString(str)
            var out: [Placed] = [], start = 0, a = 0
            var y = areas[0].maxY - s * 0.88
            // 留出下伸部分。行距大时段末也多留一点，不然和下一段挤在一起
            let bottomGap = s * (0.2 + max(0, k - 1.3) * 0.7)
            while start < str.length {
                while y < areas[a].minY + bottomGap {
                    a += 1
                    guard a < areas.count else { return nil }
                    y = areas[a].maxY - s * 0.88
                }
                let first = out.isEmpty
                let inset = centered ? 0 : first ? indent : hang
                let width = max(s * 2, areas[a].width - inset)
                var n = CTTypesetterSuggestLineBreak(setter, start, Double(width))
                if n <= 0 { n = 1 }
                var line = CTTypesetterCreateLine(setter, CFRange(location: start, length: n))
                let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
                let last = start + n >= str.length
                if w > width * 1.03 { return nil }    // 有一个长词放不下
                if !centered, !heading, !last, w > width * 0.8, let j = Self.justified(str, CFRange(location: start, length: n), by: width - w, size: s) { line = j }
                out.append(Placed(area: a, line: line, origin: CGPoint(x: centered ? areas[a].midX - w / 2 : areas[a].minX + inset, y: y)))
                start += n
                y -= s * k
            }
            return out
        }

        /// 两端对齐：多出来的宽度主要匀给汉字，西文词之间的空格只多分一点
        static func justified(_ str: NSAttributedString, _ range: CFRange, by extra: CGFloat, size: CGFloat) -> CTLine? {
            let part = NSMutableAttributedString(attributedString: str.attributedSubstring(from: NSRange(location: range.location, length: range.length)))
            var units = Array(part.string.utf16)
            while units.last == 32 { units.removeLast(); part.deleteCharacters(in: NSRange(location: units.count, length: 1)) }
            guard extra > 0.05, units.count > 1 else { return extra >= -size * 0.5 ? CTLineCreateWithAttributedString(part) : nil }
            var weights: [(Int, CGFloat)] = []
            for i in 0..<(units.count - 1) {
                guard let u = Unicode.Scalar(units[i]) else { continue }
                if u == " " { weights.append((i, 2.2)) } else if Faces.wide(u) { weights.append((i, 1)) }
            }
            let total = weights.reduce(0) { $0 + $1.1 }
            // 能匀的地方太少：宁可右边不齐
            guard total > 0, extra / total < size * 0.3 else { return nil }
            let kern = NSAttributedString.Key(kCTKernAttributeName as String)
            for (i, w) in weights {
                let old = (part.attribute(kern, at: i, effectiveRange: nil) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
                part.addAttribute(kern, value: old + extra * w / total, range: NSRange(location: i, length: 1))
            }
            return CTLineCreateWithAttributedString(part)
        }

        func fits(_ s: CGFloat, _ k: CGFloat) -> Bool { place(size: s, leading: k) != nil }

        /// 放得下的最大字号
        func bestSize(max top: CGFloat, leading k: CGFloat) -> CGFloat {
            if fits(top, k) { return top }
            var lo = top * 0.45, hi = top
            for _ in 0..<9 { let m = (lo + hi) / 2; if fits(m, k) { lo = m } else { hi = m } }
            return lo
        }

        func bestLeading(size s: CGFloat, max top: CGFloat) -> CGFloat {
            if fits(s, top) { return top }
            var lo: CGFloat = 1.1, hi = top
            for _ in 0..<7 { let m = (lo + hi) / 2; if fits(s, m) { lo = m } else { hi = m } }
            return lo
        }

        func draw(page: Int, in ctx: CGContext) {
            guard let placed = place(size: fontSize, leading: leading, color: color ?? CGColor(gray: 0, alpha: 1)) else { return }
            ctx.saveGState()
            ctx.textMatrix = .identity
            for p in placed where frames[p.area].page == page {
                ctx.textPosition = p.origin
                CTLineDraw(p.line, ctx)
            }
            ctx.restoreGState()
        }
    }

    /// 换行、不间断的空格和连字符换成普通的（中文字体里没有后者，会用别的字体代替）
    static func clean(_ s: String) -> String {
        var s = s
        for (a, b) in [("\n", " "), ("\u{00A0}", " "), ("\u{202F}", " "), ("\u{2010}", "-"), ("\u{2011}", "-"), ("\u{FF0D}", "-")] { s = s.replacingOccurrences(of: a, with: b) }
        return s
    }

    /// 决定每段的字号和行距。正文统一字号，只有实在放不下的才单独缩小
    static func plan(_ layout: PDFLayout, translations: [Int: String], faces: Faces) -> [Item] {
        var items: [Item] = []
        // 别的段落和保留的内容占的地方：扩大范围时不能碰到
        var taken: [Int: [CGRect]] = [:]
        for (p, page) in layout.pages.enumerated() { taken[p] = page.kept }
        for b in layout.blocks { for f in b.frames { taken[f.page, default: []].append(f.rect) } }

        for (i, b) in layout.blocks.enumerated() {
            guard let t = translations[i]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { continue }
            let bullet = PDFLayout.matches(PDFLayout.bullet, b.text)
            var it = Item(text: clean(t), kind: b.kind, frames: b.frames, size: b.size, centered: b.centered || b.kind == .title, indent: bullet ? 0 : b.indent, areas: [], faces: faces)
            if bullet, let f = b.frames.first, f.lines.count > 1 {
                let d = f.lines.dropFirst().map(\.minX).min()! - f.lines[0].minX
                if d > 2, d < b.size * 4 { it.hang = d }
            }
            it.areas = b.frames.map { f in
                let others = (taken[f.page] ?? []).filter { $0 != f.rect && !f.rect.insetBy(dx: 2, dy: 2).contains(CGPoint(x: $0.midX, y: $0.midY)) }
                let width = layout.pages[f.page].size.width
                var r = f.rect
                func free(_ c: CGRect) -> Bool { !others.contains { $0.intersects(c.insetBy(dx: 0.5, dy: 0.5)) } }
                // 标题只有一两行：可以向空白处加宽
                if b.kind == .title || b.centered {
                    let half = min(r.midX, width - r.midX) - width * 0.08
                    let wide = CGRect(x: r.midX - half, y: r.minY, width: half * 2, height: r.height)
                    if half * 2 > r.width, free(wide) { r = wide }
                } else if f.lines.count == 1 || b.kind == .heading {
                    let wide = CGRect(x: r.minX, y: r.minY, width: min(max(r.width, layout.column), width * 0.94 - r.minX), height: r.height)
                    if wide.width > r.width, free(wide) { r = wide }
                }
                // 汉字比西文略高，上面多留一点
                r.size.height += b.size * 0.1
                // 和下一段的范围叠在一起时（识别出来的行框偏高）让出来
                let below = others.filter { $0.midY < f.rect.minY + b.size * 0.3 && $0.maxY > r.minY && min($0.maxX, r.maxX) - max($0.minX, r.minX) > b.size }.map(\.maxY).max()
                if let below, below < r.midY { r = CGRect(x: r.minX, y: below, width: r.width, height: r.maxY - below) }
                return r
            }
            it.roomy = zip(it.areas, b.frames).map { area, f in
                var r = area
                let others = (taken[f.page] ?? []).filter { $0 != f.rect && !f.rect.insetBy(dx: 2, dy: 2).contains(CGPoint(x: $0.midX, y: $0.midY)) }
                func free(_ c: CGRect) -> Bool { !others.contains { $0.intersects(c.insetBy(dx: 0.5, dy: 0.5)) } }
                for more in [b.size, b.size * 0.6, b.size * 0.3, b.size * 0.12] {
                    let c = CGRect(x: r.minX, y: r.minY - more, width: r.width, height: more)
                    if free(c), c.minY > layout.pages[f.page].size.height * 0.04 { r = r.union(c); break }
                }
                return r
            }
            items.append(it)
        }

        let tight: CGFloat = 1.3
        func normalize(_ group: [Int], loose: CGFloat) {
            guard !group.isEmpty else { return }
            // 按原字号的几成能放下
            let ratio = group.map { i -> CGFloat in
                let r = items[i].bestSize(max: items[i].size, leading: tight) / items[i].size
                guard r < 0.9 else { return r }
                items[i].areas = items[i].roomy
                return items[i].bestSize(max: items[i].size, leading: tight) / items[i].size
            }
            let common = max(0.84, ratio.sorted()[ratio.count / 10])
            for (n, i) in group.enumerated() { items[i].fontSize = items[i].size * min(common, ratio[n]) }
            let ks = group.map { items[$0].bestLeading(size: items[$0].fontSize, max: loose) }
            let usual = ks.sorted()[ks.count / 2]
            for (n, i) in group.enumerated() { items[i].leading = min(ks[n], usual * 1.05) }
        }
        normalize(items.indices.filter { items[$0].kind == .body }, loose: 1.7)
        normalize(items.indices.filter { items[$0].kind == .caption }, loose: 1.5)
        for i in items.indices where items[i].heading {
            items[i].fontSize = items[i].bestSize(max: items[i].size * 0.98, leading: 1.15)
            items[i].leading = items[i].bestLeading(size: items[i].fontSize, max: 1.35)
        }
        return items
    }

    // MARK: 擦掉原文

    /// 一段文字的底色和字的颜色
    struct Look {
        var back: (Int, Int, Int)
        var ink: CGColor
        var flat: Bool

        init(_ px: PageRaster.Pixels, _ f: PDFLayout.Frame, scale s: CGFloat, height: CGFloat) {
            let x0 = max(0, Int(f.rect.minX * s)), x1 = min(px.width, Int(f.rect.maxX * s)), y0 = max(0, Int((height - f.rect.maxY) * s)), y1 = min(px.height, Int((height - f.rect.minY) * s))
            var bins: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:], total = 0
            for y in stride(from: y0, to: y1, by: 3) {
                for x in stride(from: x0, to: x1, by: 3) {
                    let c = px.rgb(x, y), k = (c.0 >> 4) << 8 | (c.1 >> 4) << 4 | c.2 >> 4
                    var b = bins[k] ?? (0, 0, 0, 0)
                    b.n += 1; b.r += c.0; b.g += c.1; b.b += c.2
                    bins[k] = b
                    total += 1
                }
            }
            guard let top = bins.values.max(by: { $0.n < $1.n }), total > 0 else { back = (255, 255, 255); ink = CGColor(gray: 0, alpha: 1); flat = true; return }
            let bg = (top.r / top.n, top.g / top.n, top.b / top.n)
            back = bg
            func distance(_ b: (n: Int, r: Int, g: Int, b: Int)) -> Int { abs(b.r / b.n - bg.0) + abs(b.g / b.n - bg.1) + abs(b.b / b.n - bg.2) }
            flat = bins.values.filter { distance($0) < 60 }.reduce(0) { $0 + $1.n } * 100 > total * 45
            // 字的颜色：和底色差得最远的那些像素
            let far = bins.values.map(distance).max() ?? 0
            let strong = bins.values.filter { distance($0) * 10 >= far * 8 }
            let n = max(1, strong.reduce(0) { $0 + $1.n })
            let c = (strong.reduce(0) { $0 + $1.r } / n, strong.reduce(0) { $0 + $1.g } / n, strong.reduce(0) { $0 + $1.b } / n)
            ink = far < 120 || max(c.0, c.1, c.2) < 80 ? CGColor(gray: bg.0 + bg.1 + bg.2 < 300 ? 1 : 0, alpha: 1)
                : CGColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
        }
    }

    static func erase(_ px: PageRaster.Pixels, _ f: PDFLayout.Frame, look: Look, kept: [CGRect], size: CGFloat, scale s: CGFloat, height: CGFloat) {
        func fill(_ r: CGRect) {
            px.fill(x0: Int((r.minX * s).rounded(.down)), y0: Int(((height - r.maxY) * s).rounded(.down)), x1: Int((r.maxX * s).rounded(.up)), y1: Int(((height - r.minY) * s).rounded(.up)), look.back)
        }
        let whole = f.rect.insetBy(dx: -2, dy: -size * 0.26)
        if !kept.contains(where: { $0.insetBy(dx: 1, dy: 1).intersects(whole) }) { fill(whole); return }
        // 旁边有要保留的内容：只擦每一行自己的位置，中间的空隙归上下两行
        for (i, l) in f.lines.enumerated() {
            var r = l.insetBy(dx: -1.5, dy: -size * 0.2)
            if i + 1 < f.lines.count, l.minY - f.lines[i + 1].maxY < size { r = r.union(CGRect(x: l.minX, y: f.lines[i + 1].maxY, width: l.width, height: max(0, l.minY - f.lines[i + 1].maxY))) }
            for k in kept where k.intersects(r) && !k.insetBy(dx: 1, dy: 1).intersects(l) {
                if k.midY > l.midY { r.size.height = max(l.height, k.minY - r.minY) } else { let top = r.maxY; r.origin.y = min(l.minY, k.maxY); r.size.height = top - r.minY }
            }
            fill(r)
        }
    }

    // MARK: 剩下的内容

    /// 页面上还有内容的几块区域。空白的地方不存，照片用 JPEG，其余无损，文件才不会太大
    struct Tiles {
        var x: Int, y: Int, w: Int, h: Int
        var image: CGImage?

        static func find(_ px: PageRaster.Pixels, scanned: Bool) -> [Tiles] {
            let cell = 12, gw = (px.width + cell - 1) / cell, gh = (px.height + cell - 1) / cell
            var ink = [Bool](repeating: false, count: gw * gh)
            for gy in 0..<gh {
                for gx in 0..<gw {
                    scan: for y in (gy * cell)..<min(px.height, (gy + 1) * cell) {
                        for x in (gx * cell)..<min(px.width, (gx + 1) * cell) {
                            let c = px.rgb(x, y)
                            if c.0 < 246 || c.1 < 246 || c.2 < 246 { ink[gy * gw + gx] = true; break scan }
                        }
                    }
                }
            }
            // 相距不远的连成一块
            var boxes: [(x0: Int, y0: Int, x1: Int, y1: Int)] = [], seen = [Bool](repeating: false, count: gw * gh)
            for start in ink.indices where ink[start] && !seen[start] {
                var box = (x0: gw, y0: gh, x1: 0, y1: 0), stack = [start]
                seen[start] = true
                while let i = stack.popLast() {
                    let gx = i % gw, gy = i / gw
                    box = (min(box.x0, gx), min(box.y0, gy), max(box.x1, gx + 1), max(box.y1, gy + 1))
                    for ny in max(0, gy - 2)...min(gh - 1, gy + 2) {
                        for nx in max(0, gx - 2)...min(gw - 1, gx + 2) where ink[ny * gw + nx] && !seen[ny * gw + nx] { seen[ny * gw + nx] = true; stack.append(ny * gw + nx) }
                    }
                }
                boxes.append(box)
            }
            var merged = true
            while merged {
                merged = false
                outer: for i in boxes.indices {
                    for j in boxes.indices where j > i && boxes[i].x0 <= boxes[j].x1 && boxes[j].x0 <= boxes[i].x1 && boxes[i].y0 <= boxes[j].y1 && boxes[j].y0 <= boxes[i].y1 {
                        let a = boxes[i], b = boxes[j]
                        boxes[i] = (min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1))
                        boxes.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
            // 扫描页的底色不会完全干净：整页一张图，才看不出拼接的边
            if scanned { boxes = [(0, 0, gw, gh)] }
            if boxes.count > 80, let f = boxes.first {
                boxes = [boxes.reduce(f) { (min($0.x0, $1.x0), min($0.y0, $1.y0), max($0.x1, $1.x1), max($0.y1, $1.y1)) }]
            }
            return boxes.map { b in
                let x = b.x0 * cell, y = b.y0 * cell, w = min(px.width, b.x1 * cell) - x, h = min(px.height, b.y1 * cell) - y
                var colors = Set<Int>(), gray = true
                for yy in stride(from: y, to: y + h, by: max(1, h / 160)) {
                    for xx in stride(from: x, to: x + w, by: max(1, w / 160)) {
                        let c = px.rgb(xx, yy)
                        if gray, abs(c.0 - c.1) > 8 || abs(c.1 - c.2) > 8 { gray = false }
                        colors.insert((c.0 >> 3) << 10 | (c.1 >> 3) << 5 | c.2 >> 3)
                    }
                }
                var img = px.image(x: x, y: y, w: w, h: h, gray: gray)
                if scanned || colors.count > 700, let i = img, let d = NSBitmapImageRep(cgImage: i).representation(using: .jpeg, properties: [.compressionFactor: 0.84]), let p = CGDataProvider(data: d as CFData),
                   let j = CGImage(jpegDataProviderSource: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent) { img = j }
                return Tiles(x: x, y: y, w: w, h: h, image: img)
            }
        }
    }

    // MARK: 目录

    /// 用译出的标题做 PDF 目录
    static func outline(_ layout: PDFLayout, translations: [Int: String]) -> CFDictionary? {
        final class Node { var title: String; var page: Int; var depth: Int; var children: [Node] = []; init(_ t: String, _ p: Int, _ d: Int) { title = t; page = p; depth = d } }
        let root = Node("", 0, 0)
        var stack = [root]
        for (i, b) in layout.blocks.enumerated() where b.kind == .heading {
            let t = InlineMath.plain(translations[i] ?? b.text)
            let number = b.text.split(separator: " ").first.map(String.init) ?? ""
            let depth = number.range(of: #"^(?:\d{1,2}|[A-Z])(?:\.\d{1,2})+\.?$"#, options: .regularExpression) != nil ? number.split(separator: ".").count : 1
            let n = Node(t, b.frames[0].page + 1, depth)
            while stack.count > 1, stack.last!.depth >= depth { stack.removeLast() }
            stack.last!.children.append(n)
            stack.append(n)
        }
        guard root.children.count >= 2 else { return nil }
        func dict(_ n: Node) -> [CFString: Any] {
            var d: [CFString: Any] = [kCGPDFOutlineTitle: n.title, kCGPDFOutlineDestination: n.page]
            if !n.children.isEmpty { d[kCGPDFOutlineChildren] = n.children.map(dict) }
            return d
        }
        return [kCGPDFOutlineChildren: root.children.map(dict)] as CFDictionary
    }
}
