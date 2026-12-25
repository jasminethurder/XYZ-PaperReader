import SwiftUI
import PaperCore

struct InspectorView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @Binding var tab: InspectorTab
    @Binding var chatQuote: String?
    var onJump: (String, PaperAnnotation) -> Void
    /// 跳到某个 PDF 的某一页（页码从 0 开始）
    var onJumpToPage: (String, Int) -> Void = { _, _ in }
    /// 在 PDF 里找到 AI 引用的那句话
    var onSource: (String) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(InspectorTab.allCases) { t in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { tab = t }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: t.symbol).font(.system(size: 13, weight: .medium))
                            Text(t.label).font(.system(size: 10.5, weight: tab == t ? .semibold : .regular))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundStyle(tab == t ? Palette.accent : .secondary)
                        .background(tab == t ? Palette.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topTrailing) { badge(for: t) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            Divider()
            Group {
                switch tab {
                case .summary: SummaryView(paperId: paperId)
                case .chat: ChatView(paperId: paperId, quote: $chatQuote, onSource: onSource)
                case .notes: NotesView(paperId: paperId, onJumpToPage: onJumpToPage)
                case .annotations: AnnotationsView(paperId: paperId, onJump: onJump)
                case .info: InfoView(paperId: paperId)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.paper.ignoresSafeArea())
    }

    @ViewBuilder
    func badge(for t: InspectorTab) -> some View {
        if t == .summary && (model.isRunning(paperId, .summary) || model.isRunning(paperId, .brief)) {
            Circle().fill(Palette.accent).frame(width: 6, height: 6).padding(6)
        }
    }
}

// MARK: - 笔记

struct NotesView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    var onJumpToPage: (String, Int) -> Void = { _, _ in }
    @State private var text = ""
    @AppStorage("notes.layout") private var layout = "edit"   // edit / split / preview
    @State private var saveTask: Task<Void, Never>?
    @State private var loaded = false
    /// 磁盘上的内容（上次读到或存下的）。和它不一样，说明文件被别处改了（比如同步写进了另一台 Mac 上的笔记）
    @State private var onDisk = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $layout) {
                    Text("编辑").tag("edit")
                    Text("分屏").tag("split")
                    Text("预览").tag("preview")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
                Spacer()
                Menu {
                    Button("复制全部") { copyToPasteboard(text) }
                    Button("导出 Markdown…") { export() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            switch layout {
            case "preview":
                previewPane
            case "split":
                // 面板宽时左右分屏，窄时上下分屏
                GeometryReader { geo in
                    if geo.size.width >= 620 {
                        HSplitView { editor.frame(minWidth: 220); previewPane.frame(minWidth: 220) }
                    } else {
                        VSplitView { editor.frame(minHeight: 120); previewPane.frame(minHeight: 120) }
                    }
                }
            default:
                editor
            }
        }
        .onAppear { load() }
        .onDisappear { saveNow() }
        .onReceive(NotificationCenter.default.publisher(for: .notesChanged)) { n in
            guard (n.object as? String) == paperId else { return }
            if (n.userInfo?["sync"] as? Bool) == true { adoptSynced() } else { loaded = false; load() }
        }
        // 退出应用前：把刚输入、还没到自动保存时间的内容存下来
        .onReceive(NotificationCenter.default.publisher(for: .saveReaderState)) { _ in saveNow() }
    }

    var editor: some View {
        TextEditor(text: $text)
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .padding(8)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("在这里记录你的想法…\n支持 Markdown 和 $公式$。\n在 PDF 中右键选中文字 →「加入笔记」可快速摘录。")
                        .font(.system(size: 12.5)).foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                }
            }
            .onChange(of: text) { scheduleSave() }
    }

    /// 预览中的“第 N 页”可以点击跳回 PDF
    var previewPane: some View {
        MarkdownWebView(markdown: text.isEmpty ? "*还没有笔记*" : NoteLinks.linkify(text)) { msg in
            guard msg["action"] as? String == "page", let href = msg["href"] as? String, let link = NoteLinks.parse(href) else { return }
            onJumpToPage(link.doc, link.page - 1)
        }
    }

    func load() {
        guard !loaded else { return }
        text = TextFile.read(model.files(paperId).notes) ?? ""
        onDisk = text
        loaded = true
    }

    /// 同步把另一台 Mac 上的笔记写进来了：换成新内容。这边刚输入还没存下的，另存一份
    func adoptSynced() {
        guard loaded else { return }
        saveTask?.cancel()
        let new = TextFile.read(model.files(paperId).notes) ?? ""
        if text != onDisk, text != new { keepUnsaved() }
        text = new
        onDisk = new
    }

    /// 还没存下的内容放进这篇论文的「冲突副本」文件夹
    func keepUnsaved() {
        guard let url = try? SyncDocs.conflictURL(for: "notes.md", in: model.files(paperId).dir), (try? TextFile.write(text, to: url)) != nil else { return }
        model.toast("这篇笔记刚换成了另一台 Mac 上较新的内容，你还没保存的那部分另存了一份副本", symbol: "doc.on.doc", actionLabel: "在访达中显示") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { saveNow() }
        }
    }

    func saveNow() {
        guard loaded else { return }
        let url = model.files(paperId).notes
        let existing = TextFile.read(url) ?? ""
        if existing == text {
            onDisk = text
            return
        }
        if existing != onDisk {
            // 文件在这期间被换成了别处的内容：不去覆盖它
            keepUnsaved()
            text = existing
            onDisk = existing
            return
        }
        guard (try? TextFile.write(text, to: url)) != nil else { return }
        onDisk = text
        NotificationCenter.default.post(name: .paperDocSaved, object: paperId)
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.nameFieldStringValue = (model.paper(paperId)?.displayTitle.prefix(60).description ?? "notes") + " 笔记.md"
        if panel.runModal() == .OK, let u = panel.url { try? TextFile.write(text, to: u) }
    }
}

// MARK: - 标注列表

struct AnnotationsView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    var onJump: (String, PaperAnnotation) -> Void
    @AppStorage("annotations.doc") private var doc = "original"
    /// 只看某种颜色（空 = 全部）
    @State private var color = ""
    @State private var notedOnly = false
    @State private var query = ""

    static let docs: [(String, String)] = [("original", "原文 PDF"), ("translated", "中文 PDF"), ("bilingual", "双语")]

    func visible(_ store: AnnotationStore) -> [PaperAnnotation] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return store.sorted.filter { a in
            (color.isEmpty || a.colorHex.caseInsensitiveCompare(color) == .orderedSame)
                && (!notedOnly || !a.note.isEmpty)
                && (q.isEmpty || a.text.localizedCaseInsensitiveContains(q) || a.note.localizedCaseInsensitiveContains(q))
        }
    }

    var body: some View {
        let store = model.annotationStore(for: paperId, doc: doc)
        VStack(spacing: 0) {
            Picker("", selection: $doc) {
                ForEach(Self.docs, id: \.0) { d in
                    let n = model.annotationStore(for: paperId, doc: d.0).items.count
                    Text(n > 0 ? "\(d.1) \(n)" : d.1).tag(d.0)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, store.items.isEmpty ? 10 : 7)
            if !store.items.isEmpty { filterRow(store).padding(.horizontal, 10).padding(.bottom, 8) }
            Divider()
            if store.items.isEmpty {
                ContentUnavailableView("还没有标注", systemImage: "highlighter",
                                       description: Text(doc == "bilingual" ? "在双语视图中选中文字（中文或英文），点浮动工具条上的颜色即可高亮" : "在 PDF 中选中文字，点旁边工具条上的颜色，或直接按 1–5"))
            } else {
                let list = visible(store)
                List {
                    ForEach(list) { a in
                        AnnotationRow(annotation: a, store: store)
                            .contentShape(Rectangle())
                            .onTapGesture { onJump(doc, a) }
                    }
                }
                .listStyle(.inset)
                .overlay { if list.isEmpty { ContentUnavailableView("没有符合条件的标注", systemImage: "line.3.horizontal.decrease.circle") } }
                HStack {
                    Text(list.count == store.items.count ? "\(store.items.count) 条 · 点击跳转 · ⌘Z 撤销" : "\(list.count) / \(store.items.count) 条")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Menu("导出") {
                        Button("加到笔记") { exportToNotes(list) }
                        Button("存为 Markdown…") { saveMarkdown(list) }
                        if doc != "bilingual" { Button("存为带标注的 PDF…") { saveAnnotatedPDF(list) } }
                    }
                    .fixedSize()
                    .controlSize(.small)
                    .help(list.count == store.items.count ? "导出全部标注" : "只导出当前筛选出的标注")
                }
                .padding(10)
            }
        }
        .onChange(of: doc) { color = ""; notedOnly = false; query = "" }
    }

    func filterRow(_ store: AnnotationStore) -> some View {
        HStack(spacing: 6) {
            // 正在筛选的颜色一直显示，否则把这种颜色的标注删光后就没法取消筛选了
            let used = HighlightColor.all.filter { c in c.hex == color || store.items.contains { $0.colorHex.caseInsensitiveCompare(c.hex) == .orderedSame } }
            ForEach(used, id: \.hex) { c in
                Button { color = color == c.hex ? "" : c.hex } label: {
                    Circle().fill(Color(hex: c.hex)).frame(width: 13, height: 13)
                        .overlay(Circle().strokeBorder(color == c.hex ? Color.primary.opacity(0.7) : .black.opacity(0.1), lineWidth: color == c.hex ? 1.5 : 1))
                        .opacity(color.isEmpty || color == c.hex ? 1 : 0.35)
                }
                .buttonStyle(.plain)
                .help("只看这种颜色")
            }
            Toggle(isOn: $notedOnly) { Image(systemName: "text.bubble") }
                .toggleStyle(.button).controlSize(.mini).help("只看有批注的")
            TextField("筛选文字", text: $query)
                .textFieldStyle(.roundedBorder).controlSize(.small)
        }
    }

    var docName: String { Self.docs.first { $0.0 == doc }?.1 ?? doc }

    func markdown(_ list: [PaperAnnotation], title: String) -> String {
        var out = "## \(title)\n\n"
        for a in list {
            out += "> " + a.text.replacingOccurrences(of: "\n", with: " ") + (doc == "bilingual" ? "\n" : "（\(NoteLinks.pageLabel(page: a.page + 1, doc: doc))）\n")
            if !a.note.isEmpty { out += "\n" + a.note + "\n" }
            out += "\n"
        }
        return out
    }

    func exportToNotes(_ list: [PaperAnnotation]) {
        let url = model.files(paperId).notes
        var notes = TextFile.read(url) ?? ""
        notes += (notes.isEmpty ? "" : "\n\n") + markdown(list, title: "标注摘录（\(docName)）")
        try? TextFile.write(notes, to: url)
        NotificationCenter.default.post(name: .notesChanged, object: paperId)
        model.toast("已导出到笔记")
    }

    func baseName(_ suffix: String) -> String {
        let t = (model.paper(paperId)?.displayTitle ?? "论文").components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ")
        return t.prefix(60).trimmingCharacters(in: .whitespaces) + " " + suffix
    }

    func saveMarkdown(_ list: [PaperAnnotation]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.nameFieldStringValue = baseName("标注.md")
        guard panel.runModal() == .OK, let u = panel.url else { return }
        do {
            try TextFile.write(markdown(list, title: model.paper(paperId)?.displayTitle ?? "标注"), to: u)
            model.toast("已导出 \(list.count) 条标注", actionLabel: "显示") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        } catch { model.toast("导出失败：\(error.localizedDescription)", error: true) }
    }

    func saveAnnotatedPDF(_ list: [PaperAnnotation]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = baseName(doc == "translated" ? "中文 标注版.pdf" : "标注版.pdf")
        panel.message = "导出一份带标注的副本，可以用预览、Acrobat 等打开。原文件不变。"
        guard panel.runModal() == .OK, let u = panel.url else { return }
        let files = model.files(paperId)
        let source = doc == "translated" ? files.translatedPDF : files.originalPDF
        let supplements = files.supplementPDFs(translated: doc == "translated")
        Task {
            do {
                let n = try await Task.detached { try AnnotatedPDF.export(source, appending: supplements, items: list, to: u) }.value
                model.toast("已导出 \(n) 条标注", actionLabel: "显示") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            } catch { model.toast("导出失败：\(error.localizedDescription)", error: true) }
        }
    }
}

struct AnnotationRow: View {
    let annotation: PaperAnnotation
    let store: AnnotationStore
    @State private var editing = false
    @State private var note = ""
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Color(hex: annotation.colorHex)).frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(annotation.text).font(.system(size: 12)).lineLimit(4)
                if editing {
                    TextField("批注", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit { save() }
                    HStack {
                        Button("保存") { save() }
                        Button("取消") { editing = false }
                    }
                    .controlSize(.mini)
                } else if !annotation.note.isEmpty {
                    Text(annotation.note).font(.system(size: 11.5)).foregroundStyle(Palette.accent)
                }
                HStack(spacing: 6) {
                    if let lang = annotation.lang {
                        Text(lang == "zh" ? "中文" : "英文").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    } else {
                        Text("第 \(annotation.page + 1) 页").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if hovering && !editing {
                        ForEach(HighlightColor.all, id: \.hex) { c in
                            Circle().fill(Color(hex: c.hex)).frame(width: 10, height: 10)
                                .onTapGesture { var a = annotation; a.colorHex = c.hex; store.update(a) }
                        }
                        Button { note = annotation.note; editing = true } label: { Image(systemName: "square.and.pencil") }
                            .buttonStyle(.borderless).help("批注")
                        Button { withAnimation { store.remove(annotation.id) } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).foregroundStyle(.red).help("删除标注")
                    }
                }
                .font(.system(size: 11))
            }
        }
        .padding(.vertical, 3)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("编辑批注") { note = annotation.note; editing = true }
            Button("复制文字") { copyToPasteboard(annotation.text) }
            Divider()
            Button("删除标注", role: .destructive) { store.remove(annotation.id) }
        }
    }

    func save() {
        var a = annotation
        a.note = note
        store.update(a)
        editing = false
    }
}
