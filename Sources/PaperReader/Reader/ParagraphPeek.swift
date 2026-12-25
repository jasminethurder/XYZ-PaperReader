import SwiftUI
import PDFKit
import PaperCore

/// 段落地图缓存：后台生成，按文件版本缓存在内存里
actor ParagraphMaps {
    struct Entry: Sendable {
        var map: ParagraphMap
        /// 译文里有中文，PDF 里却一个汉字都提取不出来：多半是旧版本编译出来的方块或空白页
        var missingCJK = false
    }

    static let shared = ParagraphMaps()
    private var cache: [String: Entry] = [:]
    private var running: [String: Task<Entry?, Never>] = [:]
    /// 全文索引（找 AI 引用的原文用），只留最近几份
    private var indexes: [(key: String, index: PDFTextIndex)] = []

    /// 在 PDF 里找一句话；找不到返回 nil
    func locate(_ quote: String, key: String, pdf: URL, appending supplements: [URL] = []) -> [ParagraphMap.Piece]? {
        if let i = indexes.firstIndex(where: { $0.key == key }) {
            return indexes[i].index.locate(quote)
        }
        guard let doc = supplements.isEmpty ? PDFDocument(url: pdf) : (try? PaperPDF.document(at: pdf, appending: supplements)) ?? PDFDocument(url: pdf) else { return nil }
        let index = PDFTextIndex(doc)
        indexes.append((key, index))
        if indexes.count > 5 { indexes.removeFirst() }
        return index.locate(quote)
    }

    func entry(key: String, pdf: URL, segments: URL, translated: Bool) async -> Entry? {
        if let e = cache[key] { return e }
        if let t = running[key] { return await t.value }
        let task = Task.detached(priority: .utility) { () -> Entry? in
            guard let data = try? Data(contentsOf: segments),
                  let seg = try? JSONDecoder().decode(SegmentedDocument.self, from: data),
                  let doc = PDFDocument(url: pdf) else { return nil }
            let texts = PDFAligner.texts(from: seg, translated: translated)
            guard !texts.isEmpty else { return nil }
            let index = PDFTextIndex(doc)
            let map = ParagraphMap.build(index, texts: texts)
            var missing = false
            if translated, map.isEmpty {
                let expected = texts.reduce(0) { $0 + $1.latex.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count }
                missing = expected > 200 && !index.containsCJK
            }
            return Entry(map: map, missingCJK: missing)
        }
        running[key] = task
        let r = await task.value
        running[key] = nil
        if let r {
            if cache.count > 16 { cache.removeAll() }
            cache[key] = r
        }
        return r
    }
}

/// 在 PDF 段落旁边弹出它的译文 / 原文。内容取自双语对照数据，公式照常排版，不调用模型
@MainActor
enum ParagraphPeek {
    private static var popover: NSPopover?
    /// 网页视图只建一个，反复使用
    private static let web = LazyWeb(page: "bilingual.html")
    private static var delegate: PopoverCloseHandler?
    private static var payloads: [String: [String: Any]] = [:]

    struct Actions {
        var copy: (String) -> Void
        var openBilingual: (String) -> Void
    }

    /// - Parameters:
    ///   - translated: 用户正在看译文（小窗先显示原文），反之显示译文
    /// - Returns: 双语数据里没有这一段时返回 false
    @discardableResult
    static func show(unit: Int, bilingual url: URL, version: String, translated: Bool, fontSize: Double, relativeTo rect: NSRect, of view: NSView, actions: Actions) -> Bool {
        let key = url.path + "|" + version
        guard let all = payload(url, key: key), let blocks = all["blocks"] as? [[String: Any]],
              let block = blocks.first(where: { ($0["id"] as? NSNumber)?.intValue == unit && ($0["t"] as? String) != "raw" }) else { return false }
        close()
        var one = all
        one["blocks"] = [block]
        let state = PeekState(layout: translated ? "en" : "zh")
        let size = NSSize(width: 480, height: 150)
        let controller = web.controller
        controller.onMessage = { msg in
            guard msg["action"] as? String == "rendered", let h = msg["height"] as? Double, h > 0, let pop = popover else { return }
            pop.contentSize = NSSize(width: pop.contentSize.width, height: min(440, max(60, CGFloat(h) + 37)))
        }
        controller.webView.removeFromSuperview()
        let plain = { (k: String) in (block[k] as? String) ?? "" }
        let root = ParagraphPeekView(state: state, controller: controller, onCopy: {
            controller.webView.evaluateJavaScript("(function(){const e=document.querySelector('.blk .\(state.layout == "en" ? "en" : "zh")');return e?e.innerText:''})()") { r, _ in
                let t = (r as? String).flatMap { $0.isEmpty ? nil : $0 } ?? plain(state.layout == "en" ? "en" : "zh")
                MainActor.assumeIsolated { actions.copy(t) }
            }
        }, onOpen: {
            close()
            actions.openBilingual((block["key"] as? String) ?? "u\(unit)")
        })
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = false
        pop.contentViewController = host
        pop.contentSize = size
        let d = PopoverCloseHandler { if popover === pop { popover = nil } }
        delegate = d
        pop.delegate = d
        pop.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        popover = pop
        if let data = try? JSONSerialization.data(withJSONObject: one) {
            controller.invokeRaw("render", json: String(decoding: data, as: UTF8.self), "{\"layout\":\"\(state.layout)\",\"fontSize\":\(Int(fontSize)),\"peek\":true}")
        }
        return true
    }

    static func close() {
        popover?.close()
        popover = nil
    }

    private static func payload(_ url: URL, key: String) -> [String: Any]? {
        if let p = payloads[key] { return p }
        guard let data = try? Data(contentsOf: url), var p = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        BilingualExporter.localize(&p, paperDir: url.deletingLastPathComponent())
        if payloads.count > 3 { payloads.removeAll() }
        payloads[key] = p
        return p
    }
}

@Observable
@MainActor
final class PeekState {
    var layout: String
    init(layout: String) { self.layout = layout }
}

struct ParagraphPeekView: View {
    @Bindable var state: PeekState
    let controller: WebController
    var onCopy: () -> Void
    var onOpen: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $state.layout) {
                    Text("译文").tag("zh")
                    Text("原文").tag("en")
                    Text("对照").tag("interleave")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 150)
                Spacer()
                Button("复制", action: onCopy)
                Button("在双语视图中打开", action: onOpen)
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
            .padding(.horizontal, 12).frame(height: 36)
            Divider()
            WebHost(controller: controller)
        }
        .onChange(of: state.layout) { _, l in controller.invoke("setOptions", ["layout": l]) }
    }
}
