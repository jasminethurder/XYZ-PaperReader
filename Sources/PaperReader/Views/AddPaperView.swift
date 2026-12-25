import SwiftUI
import PaperCore

struct AddPaperView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var prefill: String
    @State private var input = ""
    @State private var preview: ArxivMetadata?
    @State private var loadingPreview = false
    @State private var previewError: String?
    @State private var collection: String? = nil
    @State private var tab = 0
    // 搜索
    @State private var query = ""
    @State private var category = ""
    @State private var results: [ArxivMetadata] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var localTargeted = false

    static let categories: [(String, String)] = [
        ("", "全部领域"), ("cs.AI", "人工智能"), ("cs.CL", "计算语言学 / NLP"), ("cs.CV", "计算机视觉"), ("cs.LG", "机器学习"),
        ("cs.RO", "机器人"), ("cs.IR", "信息检索"), ("cs.CR", "安全"), ("cs.SE", "软件工程"), ("stat.ML", "统计机器学习"),
        ("eess.AS", "语音"), ("q-bio.NC", "神经科学"), ("physics", "物理"), ("math.OC", "优化与控制"),
    ]

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("粘贴链接").tag(0)
                Text("搜索 arXiv").tag(1)
                Text("本地文件").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 330)
            .padding(.top, 16)

            if tab == 0 { linkTab } else if tab == 1 { searchTab } else { localTab }

            Divider()
            HStack(spacing: 14) {
                Toggle("自动翻译", isOn: $model.settings.autoTranslate)
                Toggle("自动 AI 精读", isOn: $model.settings.autoSummarize)
                Picker("文件夹", selection: $collection) {
                    Text("未归类").tag(String?.none)
                    ForEach(model.index.folderTree()) { r in Text(model.index.folderPath(r.id)).tag(Optional(r.id)) }
                }
                .frame(width: 190)
                .onAppear {
                    // 正在看某个文件夹时，默认加到这个文件夹
                    if case .collection(let c) = model.sidebar { collection = c }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if tab == 0 {
                    Button("添加") { add(input) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!AppModel.canAddLink(input))
                }
            }
            .controlSize(.small)
            .padding(14)
        }
        .frame(width: 640, height: tab == 1 ? 560 : 440)
        .animation(.snappy, value: tab)
        .onAppear {
            // 从引用卡片、⌘K 带过来的是标题：直接搜索
            if !prefill.isEmpty, !AppModel.canAddLink(prefill) {
                tab = 1
                query = prefill
                search(byDate: false)
                return
            }
            input = prefill.isEmpty ? (clipboardArxiv() ?? "") : prefill
            loadPreview()
        }
    }

    var linkTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("粘贴 arXiv 链接、论文网页或 PDF 链接").font(.headline)
            HStack {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("例如 https://arxiv.org/abs/2610.39302 或 2610.39302", text: $input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .onSubmit { add(input) }
                    .onChange(of: input) { loadPreview() }
            }
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5))
            Text("支持 arxiv.org 的 abs / pdf / html 链接、alphaxiv、Hugging Face Papers 链接、arXiv:xxxx 形式；其它网页（技术报告、博客）会提取正文，排成 PDF 后翻译；PDF 链接直接导入。")
                .font(.system(size: 11)).foregroundStyle(.secondary)

            Group {
                if loadingPreview {
                    HStack { ProgressView().controlSize(.small); Text("正在获取论文信息…").foregroundStyle(.secondary) }
                } else if let p = preview {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title: p.title).font(.title(15)).lineLimit(3)
                        Text(p.authors.prefix(8).joined(separator: ", ") + (p.authors.count > 8 ? " 等" : ""))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                        HStack(spacing: 6) {
                            if let v = VenueDetector.stated(p) { VenueChip(venue: v) }
                            if let d = p.published { Chip(text: d.shortString) }
                            ForEach(p.categories.prefix(4), id: \.self) { Chip(text: $0, color: Palette.accent) }
                        }
                        ScrollView { Text(p.abstract).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(maxHeight: 110)
                    }
                    .card()
                } else if let e = previewError {
                    Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.system(size: 12))
                } else if !isArxivInput, let url = WebURL.normalize(input) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("将作为网页导入", systemImage: "globe").font(.system(size: 13, weight: .semibold))
                        Text(url.absoluteString).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        Text("会提取网页正文（标题、作者、章节、图片、视频链接），排成原文 PDF；翻译后生成同样版式的中文 PDF 与逐段双语对照。如果链接是 PDF，或网页提供了论文 PDF / arXiv 版本，会直接用论文本身。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .card()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    var localTab: some View {
        VStack(spacing: 14) {
            VStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.down").font(.system(size: 34, weight: .light)).foregroundStyle(Palette.accent)
                Text("把文件拖到这里，或").foregroundStyle(.secondary)
                Button("选择文件…") {
                    dismiss()
                    DispatchQueue.main.async { importPDFPanel(model) }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, minHeight: 170)
            .background(localTargeted ? Palette.accent.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(localTargeted ? Palette.accent : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
            .onDrop(of: [.fileURL], isTargeted: $localTargeted) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        Task { @MainActor in
                            model.importFiles([url])
                            dismiss()
                        }
                    }
                }
                return true
            }
            VStack(alignment: .leading, spacing: 8) {
                Label("**LaTeX 工程**（推荐）：文件夹、Overleaf 下载的 .zip、.tar.gz 或单个 .tex。会编译出原文 PDF，并翻译成保留版式和公式的中文 PDF。", systemImage: "chevron.left.forwardslash.chevron.right")
                Label("**PDF**：未发表的论文、草稿或会议投稿。AI 会自动识别标题、作者和摘要，翻译为逐段双语对照。", systemImage: "doc.richtext")
                Label("文件名里带 arXiv 编号的 PDF 会自动从 arXiv 获取源码。也可以直接把文件拖进主窗口。", systemImage: "lightbulb")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    var searchTab: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("关键词、标题或作者（支持 ti: au: cat: 语法）", text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit { search(byDate: false) }
                Picker("", selection: $category) {
                    ForEach(Self.categories, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden()
                .frame(width: 150)
                Button("搜索") { search(byDate: false) }.disabled(query.trimmingCharacters(in: .whitespaces).isEmpty && category.isEmpty)
                Button("最新") { search(byDate: true) }.help("按提交时间列出最新论文").disabled(category.isEmpty && query.isEmpty)
            }
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5))

            if searching {
                Spacer(); ProgressView(); Spacer()
            } else if let e = searchError {
                Spacer(); Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange); Spacer()
            } else if results.isEmpty {
                Spacer()
                Text("输入关键词搜索，或选择领域后点「最新」浏览新论文").foregroundStyle(.secondary).font(.system(size: 12))
                Button("说不清关键词？让 Codex 按意思去找…") {
                    let q = query, f = collection
                    dismiss()
                    DispatchQueue.main.async { model.openScout(folder: f, query: q) }
                }
                .buttonStyle(.link).font(.system(size: 12))
                Spacer()
            } else {
                List(results, id: \.id.base) { r in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title: r.title).font(.title(13)).lineLimit(2)
                            Text(r.authors.prefix(5).joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            Text(r.abstract).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(2)
                            HStack(spacing: 5) {
                                if let v = VenueDetector.stated(r) { VenueChip(venue: v) }
                                Chip(text: r.id.versioned)
                                if let d = r.published { Chip(text: d.shortString) }
                                if let c = r.primaryCategory { Chip(text: c, color: Palette.accent) }
                            }
                        }
                        Spacer()
                        let exists = model.paper(LibraryStore.paperId(forArxiv: r.id)) != nil
                        Button(exists ? "已添加" : "添加") { add(r.id.versioned) }
                            .disabled(exists)
                            .controlSize(.small)
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
        .padding(16)
    }

    func clipboardArxiv() -> String? {
        guard let s = NSPasteboard.general.string(forType: .string), ArxivID.looksLikeArxiv(s) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 输入的是 arXiv 链接或编号（其它网址按网页导入）
    var isArxivInput: Bool {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHTTP = s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://")
        return ArxivID.looksLikeArxiv(s) || (!isHTTP && ArxivID.parse(s) != nil)
    }

    func loadPreview() {
        preview = nil
        previewError = nil
        guard isArxivInput, let id = ArxivID.parse(input) else { return }
        loadingPreview = true
        let current = input
        Task {
            do {
                let m = try await ArxivClient.fetchMetadata(id)
                if current == input { preview = m }
            } catch {
                if current == input { previewError = error.localizedDescription }
            }
            loadingPreview = false
        }
    }

    func search(byDate: Bool) {
        var q = query.trimmingCharacters(in: .whitespaces)
        if !category.isEmpty {
            let cat = category == "physics" ? "cat:physics*" : "cat:\(category)"
            q = q.isEmpty ? cat : "(\(ArxivClient.searchQuery(q))) AND \(cat)"
        }
        guard !q.isEmpty else { return }
        searching = true
        searchError = nil
        Task {
            do { results = try await ArxivClient.search(q, max: 40, sortByDate: byDate) }
            catch { searchError = error.localizedDescription }
            searching = false
        }
    }

    func add(_ s: String) {
        guard AppModel.canAddLink(s) else { return }
        model.addLink(s, collection: collection)
        if tab == 0 { dismiss() } else { model.toast("已添加，正在后台下载") }
    }
}
