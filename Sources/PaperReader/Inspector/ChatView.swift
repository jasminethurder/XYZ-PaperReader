import SwiftUI
import PaperCore

/// 针对当前论文的 Codex 对话
struct ChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let paperId: String
    @Binding var quote: String?
    /// 在 PDF 里找到 AI 引用的那句话
    var onSource: (String) -> Void = { _ in }
    @State private var input = ""
    /// 正在修改的问题（发送后替换它和它之后的内容）
    @State private var editing: String?
    @State private var web = LazyWeb(page: "chat.html")
    /// 上次完整推送给网页的消息数；流式输出时只推送最后一条
    @State private var pushedCount = -1
    @FocusState private var focused: Bool

    var session: ChatSession { model.chatSession(for: paperId) }

    var body: some View {
        @Bindable var model = model
        let s = session
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                WebHost(controller: web.controller)
                    .opacity(s.messages.isEmpty ? 0 : 1)
                if s.messages.isEmpty { emptyState }
            }
            Divider()
            composer(s)
        }
        .onAppear {
            setupBridge()
            push(scroll: true)
            s.resolveSources()
            focused = true
        }
        .onChange(of: s.revision) { pushIncremental() }
        .onChange(of: s.sourceRevision) { pushSources() }
        .onChange(of: s.unsent, initial: true) {
            guard let m = s.unsent else { return }
            s.unsent = nil
            // 等待期间又写了别的就不覆盖
            if input.isEmpty { editing = m.id; input = m.text; quote = m.quote }
        }
        .onChange(of: s.streamingReasoning) { pushIncremental() }
        .onChange(of: s.statusText) { pushIncremental() }
        .onChange(of: quote) { if quote != nil { focused = true } }
    }

    // MARK: 顶部：模型与思考强度

    var currentModel: CodexModel? {
        let id = model.settings.chatModel
        return model.models.first { $0.id == id } ?? model.models.first(where: \.isDefault) ?? model.models.first
    }

    var efforts: [String] {
        let e = currentModel?.efforts ?? []
        return e.isEmpty ? ["low", "medium", "high"] : e
    }

    var header: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Menu {
                if model.models.isEmpty {
                    Text(model.codexState.isReady ? "没有可用模型" : "Codex 未连接")
                }
                ForEach(model.models) { m in
                    Button {
                        model.settings.chatModel = m.id
                        if !m.efforts.contains(model.settings.chatEffort) { model.settings.chatEffort = m.defaultEffort }
                    } label: {
                        if m.id == currentModel?.id { Label(m.displayName, systemImage: "checkmark") } else { Text(m.displayName) }
                    }
                    .help(m.description)
                }
                Divider()
                Button("刷新模型列表") { Task { await model.refreshCodex() } }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                    Text(currentModel?.displayName ?? "选择模型").lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(currentModel?.description ?? "选择 Codex 模型")

            Menu {
                ForEach(efforts, id: \.self) { e in
                    Button {
                        model.settings.chatEffort = e
                    } label: {
                        if e == model.settings.chatEffort { Label(EffortLabel.label(e), systemImage: "checkmark") } else { Text(EffortLabel.label(e)) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain")
                    Text("思考：" + EffortLabel.label(effectiveEffort))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("思考强度：越高越深入，但更慢、更耗额度")

            Spacer()
            Toggle(isOn: $model.settings.chatWebSearch) {
                Image(systemName: "globe")
            }
            .toggleStyle(.button)
            .help("允许 Codex 联网搜索（用于对比最新工作等）")
            conversationMenu
            Button { editing = nil; session.startNew(); focused = true } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless)
                .help("新对话（当前对话会保留在旁边的列表里）")
                .disabled(session.messages.isEmpty || session.isResponding)
        }
        .font(.system(size: 11.5))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    /// 这篇论文的其他对话
    var conversationMenu: some View {
        let s = session
        return Menu {
            if !s.others.isEmpty {
                Section("其他对话") {
                    ForEach(s.others) { c in
                        Button { editing = nil; s.open(c.id) } label: { Text("\(c.title)（\(c.updatedAt.relativeString)）") }
                    }
                }
                Menu("删除其他对话") {
                    ForEach(s.others) { c in
                        Button(c.title, role: .destructive) {
                            if let undo = s.deleteConversation(c.id) { model.toast("已删除对话「\(c.title)」", actionLabel: "撤销", action: undo) }
                        }
                    }
                }
            }
            Button("导出当前对话…") { exportConversation() }.disabled(s.messages.isEmpty)
            Button("删除当前对话", role: .destructive) {
                editing = nil
                if let undo = s.deleteCurrent() { model.toast("已删除这个对话", actionLabel: "撤销", action: undo) }
            }
            .disabled(s.messages.isEmpty)
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "clock.arrow.circlepath")
                if !s.others.isEmpty { Text("\(s.others.count)").monospacedDigit() }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(s.isResponding)
        .help("这篇论文的其他对话")
    }

    /// 正在修改的问题后面还有几个问题
    func followUps(_ s: ChatSession) -> Int {
        guard let i = s.messages.firstIndex(where: { $0.id == editing }) else { return 0 }
        return s.messages[(i + 1)...].filter { $0.role == .user }.count
    }

    func exportConversation() {
        let s = session
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        let title = model.paper(paperId)?.displayTitle ?? "论文"
        panel.nameFieldStringValue = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ").prefix(60) + " 对话.md"
        guard panel.runModal() == .OK, let u = panel.url else { return }
        var out = "# \(title)\n"
        let refs = s.activeRefs.compactMap { r in model.paper(r.id).map { "- [\(r.number)] \($0.displayTitle)" } }
        if !refs.isEmpty { out += "\n一起参考的论文：\n\n" + refs.joined(separator: "\n") + "\n" }
        for m in s.messages {
            if m.role == .user {
                out += "\n## \(m.text)\n"
                if let q = m.quote { out += "\n> " + q.replacingOccurrences(of: "\n", with: "\n> ") + "\n" }
            } else {
                out += "\n" + s.exported(m.text) + "\n"
            }
        }
        do {
            try TextFile.write(out, to: u)
            model.toast("已导出对话", actionLabel: "显示") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        } catch { model.toast("导出失败：\(error.localizedDescription)", error: true) }
    }

    var effectiveEffort: String {
        efforts.contains(model.settings.chatEffort) ? model.settings.chatEffort : (currentModel?.defaultEffort ?? efforts.first ?? "medium")
    }

    // MARK: 空状态

    var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    let n = session.activeRefs.count
                    Text(n > 0 ? "和这 \(n + 1) 篇论文对话" : "和这篇论文对话").font(.system(size: 15, weight: .semibold))
                    Text(n > 0 ? "Codex 会一起读这几篇，回答里标出处和论文编号，[1] 是正在读的这篇。点别的论文的出处，会在新窗口里打开那篇并跳到原句。"
                         : "Codex 已读入论文全文，回答里会标出处，点一下跳到 PDF 里的原句。也可以在 PDF 中选中文字后按 A 提问；在输入框上面加入别的论文，就能放在一起比较。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text("试试这些问题").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 6)
                ForEach(session.activeRefs.isEmpty ? Prompts.quickQuestions : Prompts.compareQuestions, id: \.0) { q in
                    Button {
                        send(q.1)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent)
                            Text(q.1).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.codexState.isReady)
                }
            }
            .padding(14)
        }
    }

    // MARK: 输入区

    func composer(_ s: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ChatRefsBar(session: s)
            if editing != nil {
                HStack(spacing: 6) {
                    Image(systemName: "pencil")
                    Text(followUps(s) > 0 ? "正在修改之前的问题。发送后从这里重新开始，现在的对话会留在「其他对话」里" : "正在修改之前的问题，发送后会替换原来的回答")
                    Spacer()
                    Button("取消") { editing = nil; input = ""; quote = nil }.buttonStyle(.borderless)
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if let q = quote {
                HStack(alignment: .top, spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color(hex: "#8E6CF0")).frame(width: 3)
                    Text(q).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
                    Spacer()
                    Button { quote = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.borderless)
                }
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(quote != nil ? "关于这段内容，你想问什么？" : "向 Codex 提问…（⏎ 发送，⌥⏎ 换行）", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { send(input) }
                    .disabled(!model.codexState.isReady)
                if s.isResponding {
                    Button { s.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 22)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("停止生成")
                } else {
                    Button { send(input) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                            .foregroundStyle(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.4) : Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(10)
            .background(Look.isInk ? AnyShapeStyle(Palette.card) : AnyShapeStyle(.background), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? Palette.accent.opacity(0.6) : Color.secondary.opacity(0.25), lineWidth: 1))
            if !model.codexState.isReady {
                Text("Codex 未连接，请在设置中检查").font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
        .padding(10)
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, model.codexState.isReady else { return }
        guard !session.isResponding else { return }
        if let id = editing, session.messages.contains(where: { $0.id == id }) {
            session.resend(from: id, text: t, quote: quote, model: currentModel?.id, effort: effectiveEffort, webSearch: model.settings.chatWebSearch)
        } else {
            session.send(t, quote: quote, model: currentModel?.id, effort: effectiveEffort, webSearch: model.settings.chatWebSearch)
        }
        editing = nil
        input = ""
        quote = nil
        push(scroll: true)
    }

    // MARK: 网页渲染

    func setupBridge() {
        let pid = paperId
        web.controller.onMessage = { msg in
            let s = model.chatSession(for: pid)
            if msg["action"] as? String == "source", let q = msg["quote"] as? String {
                let t = s.target(of: q)
                guard t.paperId != pid else { onSource(t.text); return }
                guard model.paper(t.paperId) != nil else { model.toast("这篇论文已不在文献库里", error: true); return }
                // 别的论文在新窗口里打开，对话留在原处
                model.windowRequests[t.paperId] = .source(t.text)
                openWindow(id: "paper", value: t.paperId)
                return
            }
            guard let id = msg["id"] as? String, let m = s.messages.first(where: { $0.id == id }) else { return }
            switch msg["action"] as? String {
            case "regenerate":
                guard model.codexState.isReady else { model.toast("Codex 还没有连接，暂时不能重新回答", error: true); return }
                editing = nil
                s.regenerate(model: currentModel?.id, effort: effectiveEffort, webSearch: model.settings.chatWebSearch)
                push(scroll: true)
            case "edit":
                editing = id
                input = m.text
                quote = m.quote
                focused = true
            case "copy": copyToPasteboard(s.exported(m.text)); model.toast("已复制")
            case "note":
                let url = model.files(pid).notes
                var notes = TextFile.read(url) ?? ""
                notes += (notes.isEmpty ? "" : "\n\n") + s.exported(m.text) + "\n"
                try? TextFile.write(notes, to: url)
                NotificationCenter.default.post(name: .notesChanged, object: pid)
                model.toast("已加入笔记")
            case "delete": if let undo = s.delete(id) { model.toast("已删除这轮问答", actionLabel: "撤销", action: undo) }
            default: break
            }
        }
        web.controller.webView.extraMenuItems = { text in
            [ClosureMenuItem(title: "引用并追问", symbol: "quote.bubble") { quote = text }]
        }
    }

    func messageDict(_ m: ChatMessage) -> [String: Any] {
        var d: [String: Any] = ["id": m.id, "role": m.role.rawValue, "text": m.text, "failed": m.failed]
        if let q = m.quote { d["quote"] = q }
        if let mid = m.model { d["model"] = model.models.first { $0.id == mid }?.displayName ?? mid }
        if let e = m.effort { d["effortLabel"] = "思考" + EffortLabel.label(e) }
        if let i = m.inputTokens, let o = m.outputTokens { d["usage"] = "用量 \(Self.short(i)) + \(Self.short(o))" }
        return d
    }

    static func short(_ n: Int) -> String { n < 1000 ? "\(n)" : String(format: n < 10_000 ? "%.1fk" : "%.0fk", Double(n) / 1000) }

    /// 出处在原文里的页码（找到一个更新一个）
    func pushSources() { web.controller.invoke("setSources", session.sources) }

    /// 编号 → 论文的短名字（只在参考了别的论文时有）
    func refNames(_ s: ChatSession) -> [String: String] {
        guard !s.refs.isEmpty else { return [:] }
        var out = ["1": model.paper(paperId).map(ChatSession.shortName) ?? "本篇"]
        for (i, r) in s.refs.enumerated() { out["\(i + 2)"] = model.paper(r.id).map(ChatSession.shortName) ?? "已不在库里" }
        return out
    }

    func push(scroll: Bool) {
        let s = session
        pushedCount = s.messages.count
        let state: [String: Any] = ["messages": s.messages.map(messageDict), "responding": s.isResponding, "status": s.statusText,
                                    "reasoning": s.streamingReasoning, "scrollToBottom": scroll, "sources": s.sources, "refs": refNames(s)]
        web.controller.invoke("render", state)
    }

    /// 流式输出时只把正在生成的最后一条消息发给网页（以前每次都序列化整段对话）
    func pushIncremental() {
        let s = session
        guard s.isResponding, s.messages.count == pushedCount, let last = s.messages.last else {
            push(scroll: false)
            return
        }
        let status: [String: Any] = ["responding": true, "status": s.statusText, "reasoning": s.streamingReasoning]
        web.controller.invoke("updateLast", messageDict(last), status)
    }
}
