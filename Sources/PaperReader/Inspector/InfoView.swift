import SwiftUI
import PaperCore

/// 论文信息与文献管理
struct InfoView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @State private var newTag = ""
    @State private var showZhAbstract = true

    var body: some View {
        if let p = model.paper(paperId) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 标题
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title: p.displayTitle).font(.title(16.5)).textSelection(.enabled)
                        if let zh = p.titleZh { Text(title: zh).font(.title(13.5, .regular)).foregroundStyle(.secondary).textSelection(.enabled) }
                        Text(p.authors.joined(separator: ", ")).font(.system(size: 11.5)).foregroundStyle(.secondary).textSelection(.enabled)
                        HStack(spacing: 6) {
                            if let a = p.arxiv { Chip(text: "arXiv:\(a.versioned)", color: Palette.accent) }
                            if p.origin == .web, let s = p.sourceURL, let host = URL(string: s)?.host {
                                Chip(text: host.replacingOccurrences(of: "www.", with: ""), color: Palette.accent, symbol: "globe")
                            }
                            if let d = p.published { Chip(text: d.shortString) }
                            ForEach(p.categories.prefix(4), id: \.self) { Chip(text: $0) }
                        }
                    }

                    VenueSection(paper: p)

                    // 阅读状态、收藏、评分
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: "管理")
                        HStack {
                            Picker("状态", selection: Binding(get: { p.status }, set: { s in model.update(paperId) { $0.status = s } })) {
                                ForEach(ReadingStatus.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Button { model.update(paperId) { $0.starred.toggle() } } label: {
                                Image(systemName: p.starred ? "star.fill" : "star").foregroundStyle(p.starred ? .yellow : .secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("收藏")
                        }
                        HStack(spacing: 3) {
                            Text("评分").font(.system(size: 11.5)).foregroundStyle(.secondary)
                            ForEach(1...5, id: \.self) { i in
                                Image(systemName: i <= p.rating ? "star.fill" : "star")
                                    .font(.system(size: 12))
                                    .foregroundStyle(i <= p.rating ? Color.orange : Color.secondary.opacity(0.5))
                                    .onTapGesture { model.update(paperId) { $0.rating = $0.rating == i ? 0 : i } }
                            }
                        }
                        // 文件夹
                        Text("文件夹").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(model.index.folderTree()) { row in
                                let c = row.folder
                                let on = p.collections.contains(c.id)
                                Button { model.toggleCollection(c.id, for: [paperId]) } label: {
                                    Label(model.index.folderPath(c.id), systemImage: c.icon)
                                        .font(.system(size: 11.5))
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .foregroundStyle(on ? .white : Color(hex: c.colorHex))
                                        .background(on ? Color(hex: c.colorHex) : Color(hex: c.colorHex).opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        // 标签
                        Text("标签").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(p.tags, id: \.self) { t in
                                HStack(spacing: 3) {
                                    Text(t).font(.system(size: 11.5))
                                    Button { model.removeTag(t, from: paperId) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                                        .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .foregroundStyle(Palette.tagColor(t, custom: model.index.tagColors))
                                .background(Palette.tagColor(t, custom: model.index.tagColors).opacity(0.12), in: Capsule())
                            }
                            TextField("+ 标签", text: $newTag)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5))
                                .frame(width: 80)
                                .onSubmit { model.addTag(newTag, to: [paperId]); newTag = "" }
                        }
                        let suggestions = model.allTags.filter { !p.tags.contains($0) && (newTag.isEmpty || $0.localizedCaseInsensitiveContains(newTag)) }.prefix(8)
                        if !suggestions.isEmpty {
                            FlowLayout(spacing: 4) {
                                ForEach(Array(suggestions), id: \.self) { t in
                                    Button(t) { model.addTag(t, to: [paperId]); newTag = "" }
                                        .font(.system(size: 10.5))
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // 摘要
                    if !p.abstract.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                SectionHeader(title: "摘要")
                                if p.abstractZh != nil {
                                    Picker("", selection: $showZhAbstract) { Text("中").tag(true); Text("英").tag(false) }
                                        .pickerStyle(.segmented).labelsHidden().frame(width: 70).controlSize(.mini)
                                }
                            }
                            Text(showZhAbstract ? (p.abstractZh ?? p.abstract) : p.abstract)
                                .font(.system(size: 12)).lineSpacing(3).textSelection(.enabled)
                        }
                    }

                    // 翻译信息
                    VStack(alignment: .leading, spacing: 6) {
                        SectionHeader(title: "翻译")
                        infoRow("状态", translationStatus(p))
                        if p.translation.totalUnits > 0 {
                            infoRow("段落", "\(p.translation.totalUnits) 段" + (p.translation.failedUnits > 0 ? "，\(p.translation.failedUnits) 段未翻译" : "") + (p.translation.revertedUnits > 0 ? "，\(p.translation.revertedUnits) 段因编译问题保留原文" : ""))
                        }
                        if let e = p.translation.engine { infoRow("排版引擎", e) }
                        if let m = p.translation.model { infoRow("翻译模型", m) }
                        if let d = p.translation.updatedAt { infoRow("完成时间", d.relativeString) }
                        HStack {
                            Button("打开术语表") { NSWorkspace.shared.open(model.files(paperId).glossary) }
                                .disabled(!FileManager.default.fileExists(atPath: model.files(paperId).glossary.path))
                            Button("翻译日志") { NSWorkspace.shared.open(model.files(paperId).translateLog) }
                                .disabled(!FileManager.default.fileExists(atPath: model.files(paperId).translateLog.path))
                            Button("编译日志") { NSWorkspace.shared.open(model.files(paperId).compileLog) }
                                .disabled(!FileManager.default.fileExists(atPath: model.files(paperId).compileLog.path))
                        }
                        .controlSize(.small)
                    }

                    SupplementSection(paperId: paperId, translated: p.translation.status == .done)

                    // 引用与文件
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: "引用与文件")
                        HStack {
                            Menu { CopyCitationItems(ids: [paperId]) } label: { Label("复制引用", systemImage: "quote.opening") }
                                .fixedSize()
                                .help("GB/T 7714、APA 或 BibTeX")
                            Button { copyToPasteboard(model.bibtex(for: p)); model.toast("已复制 BibTeX") } label: { Label("复制 BibTeX", systemImage: "curlybraces") }
                        }
                        if p.arxiv != nil || p.sourceURL != nil {
                            HStack {
                                if let a = p.arxiv {
                                    Button { NSWorkspace.shared.open(a.absURL) } label: { Label("arXiv 页面", systemImage: "safari") }
                                }
                                if let s = p.sourceURL, let u = URL(string: s) {
                                    Button { NSWorkspace.shared.open(u) } label: { Label("原网页", systemImage: "safari") }
                                        .help(s)
                                }
                            }
                        }
                        HStack {
                            Button { model.revealInFinder(paperId) } label: { Label("在 Finder 中显示", systemImage: "folder") }
                            if p.translation.hasPDF {
                                Button { exportPDF(p) } label: { Label("导出中文 PDF", systemImage: "square.and.arrow.up") }
                            }
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .padding(14)
            }
        }
    }

    func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(v).font(.system(size: 11.5)).textSelection(.enabled)
            Spacer()
        }
    }

    func translationStatus(_ p: Paper) -> String {
        if model.isRunning(paperId, .translate) { return model.job(paperId, .translate)?.stage ?? "进行中" }
        switch p.translation.status {
        case .none: return "未翻译"
        case .running: return "进行中"
        case .done: return p.translation.hasPDF ? "已生成中文 PDF" : "已生成双语对照"
        case .failed: return "失败：" + (p.translation.error ?? "")
        case .cancelled: return "已暂停"
        }
    }

    func exportPDF(_ p: Paper) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let name = (p.titleZh ?? p.title).replacingOccurrences(of: "/", with: "-").prefix(80)
        panel.nameFieldStringValue = "\(name)（中文版）.pdf"
        if panel.runModal() == .OK, let u = panel.url {
            let files = model.files(paperId), supplements = files.supplementPDFs(translated: true)
            guard !supplements.isEmpty else { try? FileManager.default.copyReplacing(files.translatedPDF, to: u); return }
            Task {
                let ok = await Task.detached { (try? PaperPDF.document(at: files.translatedPDF, appending: supplements))?.write(to: u) ?? false }.value
                if !ok { model.toast("导出失败", error: true) }
            }
        }
    }
}

/// 补充材料：附加、翻译、删除
struct SupplementSection: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    let translated: Bool
    @State private var list: [PaperFiles.Supplement] = []
    @State private var pages: [String: Int] = [:]

    var body: some View {
        let busy = model.isRunning(paperId, .translate)
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "补充材料")
            if list.isEmpty {
                Text("附加的 PDF 接在正文后面一起读，会跟着翻译，AI 对话和总结也会读到。").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            ForEach(list) { s in
                HStack(spacing: 8) {
                    Image(systemName: "paperclip").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name ?? s.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        Text((pages[s.id].map { "\($0) 页 · " } ?? "") + (s.isTranslated ? "已翻译" : busy ? "等待翻译" : "未翻译")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([s.url]) }
                        if s.isTranslated { Button("单独打开中文版") { NSWorkspace.shared.open(s.translated) } }
                        Divider()
                        Button("删除", role: .destructive) { model.removeSupplement(s, from: paperId) }.disabled(busy)
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .help(s.name ?? s.title)
            }
            HStack {
                Button { attachSupplementPanel(model, paperId: paperId) } label: { Label("附加 PDF…", systemImage: "plus") }
                if list.contains(where: { !$0.isTranslated }) {
                    Button { model.translateSupplements(paperId) } label: { Label("翻译补充材料", systemImage: "character.book.closed.zh") }.disabled(busy)
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .task(id: paperId) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: .paperSupplementsChanged)) { n in if (n.object as? String) == paperId { Task { await reload() } } }
    }

    func reload() async {
        let files = model.files(paperId)
        let r = await Task.detached { () -> ([PaperFiles.Supplement], [String: Int]) in
            let l = files.supplements
            return (l, Dictionary(uniqueKeysWithValues: l.map { ($0.id, LatexCompiler.pageCount($0.url)) }))
        }.value
        guard !Task.isCancelled else { return }
        (list, pages) = r
    }
}

/// 自动换行布局
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxWidth, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            width = max(width, x)
        }
        return CGSize(width: min(width, maxWidth), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
