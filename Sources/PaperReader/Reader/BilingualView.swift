import SwiftUI
import PaperCore

enum BilingualLayout: String, CaseIterable, Identifiable {
    case side, interleave, zh, en
    var id: String { rawValue }
    var label: String {
        switch self {
        case .side: return "左右对照"
        case .interleave: return "上下对照"
        case .zh: return "仅中文"
        case .en: return "仅英文"
        }
    }
}

/// 跳转到双语视图中的某个高亮
struct BilingualJump: Equatable {
    var key: String
    var hid: String?
    var nonce = UUID()
}

/// 逐段双语对照（网页渲染，支持公式、图片、交叉引用、高亮）
struct BilingualView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    let token: String
    var jump: BilingualJump?
    var onAsk: (String) -> Void
    var onTranslate: (String) -> Void
    @State private var web = LazyWeb(page: "bilingual.html")
    @AppStorage("bilingual.layout") private var layout: BilingualLayout = .side
    @State private var loadedToken = ""
    @State private var rendered = false
    @State private var pendingJump: BilingualJump?
    /// 最近一次报告的阅读位置（离开时写入论文信息）
    @State private var position = BilingualPosition()
    @State private var restored = false

    var store: AnnotationStore { model.annotationStore(for: paperId, doc: "bilingual") }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $layout) {
                    ForEach(BilingualLayout.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                Text("选中文字可高亮（中英文均可），点击高亮可改色或删除")
                    .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer()
                Button { setFont(-1) } label: { Image(systemName: "textformat.size.smaller") }.help("缩小字号")
                Text("\(Int(model.settings.bilingualFontSize))").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                Button { setFont(1) } label: { Image(systemName: "textformat.size.larger") }.help("放大字号")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Palette.bar)
            Divider()
            // 网页还没排好时也是纸色，不闪一下灰底
            WebHost(controller: web.controller)
                .background(Palette.desk)
        }
        .onAppear { setup(); load() }
        .onDisappear { savePosition() }
        .onReceive(NotificationCenter.default.publisher(for: .saveReaderState)) { _ in savePosition() }
        .task(id: paperId) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { break }
                savePosition()
            }
        }
        .onChange(of: token) { load() }
        .onChange(of: layout) { web.controller.invoke("setOptions", ["layout": layout.rawValue]) }
        .onChange(of: store.revision) { pushHighlights() }
        .onChange(of: jump) { if let jump { perform(jump) } }
    }

    func setup() {
        let pid = paperId
        web.controller.onMessage = { msg in
            let store = model.annotationStore(for: pid, doc: "bilingual")
            switch msg["action"] as? String {
            case "rendered":
                rendered = true
                pushHighlights()
                if let j = pendingJump ?? jump {
                    perform(j)
                } else if !restored, let saved = model.paper(pid)?.bilingualAnchor {
                    // 回到上次读到的位置
                    let parts = saved.split(separator: "|", maxSplits: 1)
                    if let key = parts.first {
                        web.controller.invoke("restorePosition", String(key), parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
                    }
                }
                restored = true
            case "position":
                if let key = msg["key"] as? String {
                    position.anchor = "\(key)|\(msg["ratio"] as? Double ?? 0)"
                    position.progress = msg["progress"] as? Double
                }
            case "copy":
                if let t = msg["text"] as? String { copyToPasteboard(t); model.toast("已复制") }
            case "ask":
                if let t = msg["text"] as? String { onAsk(t) }
            case "translate":
                if let t = msg["text"] as? String { onTranslate(t) }
            case "highlight":
                guard let h = msg["h"] as? [String: Any], let id = h["id"] as? String else { return }
                store.add(PaperAnnotation(id: id, kind: .highlight, page: h["idx"] as? Int ?? 0, rects: [],
                                          colorHex: h["color"] as? String ?? HighlightColor.yellow.hex,
                                          text: h["text"] as? String ?? "", note: "",
                                          anchor: h["key"] as? String, lang: h["lang"] as? String,
                                          start: h["start"] as? Int, end: h["end"] as? Int))
            case "unhighlight":
                if let id = msg["id"] as? String { store.remove(id) }
            case "recolor":
                if let id = msg["id"] as? String, let c = msg["color"] as? String, var a = store.items.first(where: { $0.id == id }) {
                    a.colorHex = c
                    store.update(a)
                }
            case "note":
                guard let id = msg["id"] as? String, let a = store.items.first(where: { $0.id == id }) else { return }
                let webView = web.controller.webView
                var rect = NSRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
                if let r = msg["rect"] as? [String: Any], let x = r["x"] as? Double, let y = r["y"] as? Double,
                   let w = r["w"] as? Double, let h = r["h"] as? Double {
                    let z = webView.pageZoom * webView.magnification
                    let top = CGFloat(y) * z
                    rect = NSRect(x: CGFloat(x) * z, y: webView.isFlipped ? top : webView.bounds.height - top - CGFloat(h) * z,
                                  width: max(1, CGFloat(w) * z), height: max(1, CGFloat(h) * z))
                }
                NotePopover.show(initial: a.note, context: a.text, relativeTo: rect, of: webView) { note in
                    guard var cur = store.items.first(where: { $0.id == id }) else { return }
                    cur.note = note
                    store.update(cur)
                }
            default: break
            }
        }
        web.controller.webView.extraMenuItems = { text in
            [ClosureMenuItem(title: "翻译", symbol: "character.bubble") { onTranslate(text) },
             ClosureMenuItem(title: "问 Codex…", symbol: "bubble.left.and.text.bubble.right") { onAsk(text) },
             ClosureMenuItem(title: "复制", symbol: "doc.on.doc") { copyToPasteboard(text) }]
        }
    }

    func load() {
        guard loadedToken != token else { return }
        loadedToken = token
        rendered = false
        let url = model.files(paperId).bilingual
        let dir = model.files(paperId).dir
        let layoutValue = layout.rawValue
        let size = Int(model.settings.bilingualFontSize)
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return }
            // 插图地址按本机的位置换算（这份文件可能是另一台 Mac 生成的）
            let json = String(decoding: BilingualExporter.localized(data, paperDir: dir), as: UTF8.self)
            await MainActor.run {
                web.controller.invokeRaw("render", json: json, "{\"layout\":\"\(layoutValue)\",\"fontSize\":\(size)}")
            }
        }
    }

    func savePosition() {
        guard let anchor = position.anchor else { return }
        let progress = position.progress
        model.update(paperId) { p in
            p.bilingualAnchor = anchor
            if let progress { p.readProgress = (progress * 1000).rounded() / 1000 }
        }
    }

    func pushHighlights() {
        guard rendered else { return }
        let list: [[String: Any]] = store.items.compactMap { a in
            guard let key = a.anchor, let lang = a.lang, let s = a.start, let e = a.end else { return nil }
            return ["id": a.id, "key": key, "lang": lang, "start": s, "end": e, "color": a.colorHex, "note": a.note, "text": a.text]
        }
        web.controller.invoke("setHighlights", list)
    }

    func perform(_ j: BilingualJump) {
        guard rendered else { pendingJump = j; return }
        pendingJump = nil
        if let hid = j.hid { web.controller.invoke("scrollToKey", j.key, hid) } else { web.controller.invoke("scrollToKey", j.key) }
    }

    func setFont(_ delta: Double) {
        model.settings.bilingualFontSize = min(26, max(12, model.settings.bilingualFontSize + delta))
        web.controller.invoke("setOptions", ["fontSize": Int(model.settings.bilingualFontSize)])
    }
}

/// 双语视图的阅读位置（引用类型：网页消息回调里修改，不触发界面刷新）
final class BilingualPosition {
    var anchor: String?
    var progress: Double?
}
