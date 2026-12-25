import SwiftUI
import PaperCore

/// 针对单篇论文的 Codex 对话
@Observable
@MainActor
final class ChatSession {
    let paperId: String
    @ObservationIgnored weak var app: AppModel?
    /// 当前对话
    var messages: [ChatMessage] = []
    /// 其他对话，最近的在前
    private(set) var others: [ChatConversation] = []
    var isResponding = false
    var streamingReasoning = ""
    var statusText = ""
    /// 递增以通知界面刷新（流式更新时）
    var revision = 0
    /// 改过的问题没得到回答：交还给输入框
    var unsent: ChatMessage?
    /// 一起参考的别的论文（包括移除了的，编号靠它）
    private(set) var refs: [ChatReference] = []
    /// AI 引用的原文 → 所在页码（从 1 开始；0 = 在原文里没找到）
    private(set) var sources: [String: Int] = [:]
    private(set) var sourceRevision = 0

    @ObservationIgnored private var threadId: String?
    @ObservationIgnored private var threadKey: String = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var fullText: String?
    @ObservationIgnored private var sourceTask: Task<Void, Never>?

    init(paperId: String, model: AppModel) {
        self.paperId = paperId
        self.app = model
        load()
    }

    private var files: PaperFiles? { app?.files(paperId) }

    func load() {
        guard let files else { return }
        // 读不懂的文件改名留着，免得被下一次保存覆盖
        if let data = try? Data(contentsOf: files.chat) {
            if let h = try? JSONDecoder.iso.decode(ChatHistory.self, from: data) { messages = h.messages; refs = h.refs ?? [] } else { LibraryStore.quarantine(files.chat) }
        }
        if let data = try? Data(contentsOf: files.chatArchive) {
            if let a = try? JSONDecoder.iso.decode(ChatArchive.self, from: data) { others = a.conversations } else { LibraryStore.quarantine(files.chatArchive) }
        }
    }

    func save() {
        guard let files else { return }
        var h = ChatHistory()
        h.messages = messages
        h.refs = refs.isEmpty ? nil : refs
        try? JSONEncoder.pretty.encode(h).write(to: files.chat, options: .atomic)
        NotificationCenter.default.post(name: .paperDocSaved, object: paperId)
    }

    /// 同步把别的 Mac 上的对话写进来之后：换成磁盘上的内容
    func reloadFromDisk() {
        guard !isResponding else { return }
        let before = messages
        messages = []
        refs = []
        others = []
        load()
        if messages != before {
            // Codex 那边的会话还停在原来的对话上，下次提问时重新开始
            threadId = nil
            unsent = nil
            sources = [:]
            resolveSources()
        }
        revision += 1
    }

    /// 返回是否写成功
    @discardableResult
    private func saveOthers() -> Bool {
        guard let files else { return false }
        defer { NotificationCenter.default.post(name: .paperDocSaved, object: paperId) }
        if others.isEmpty { try? FileManager.default.removeItem(at: files.chatArchive); return true }
        var a = ChatArchive()
        a.conversations = others
        return (try? JSONEncoder.pretty.encode(a).write(to: files.chatArchive, options: .atomic)) != nil
    }

    // MARK: 多个对话

    private var asConversation: ChatConversation { ChatConversation(messages: messages, updatedAt: messages.last?.createdAt ?? Date(), refs: refs.isEmpty ? nil : refs) }

    /// 换一个对话：当前的收进“其他对话”。先存档、后替换，中途退出或磁盘写满都不会丢
    private func replaceCurrent(with new: ChatConversation?) {
        if !messages.isEmpty {
            others.insert(asConversation, at: 0)
            guard saveOthers() else {
                others.removeFirst()
                app?.toast("当前对话没能存下来，先不切换（磁盘可能满了）", error: true)
                return
            }
        }
        messages = new?.messages ?? []
        // 新对话接着参考同样的论文，编号重新排
        refs = new.map { $0.refs ?? [] } ?? refs.filter { !$0.off }
        sources = [:]
        threadId = nil
        save()
        if let new {
            others.removeAll { $0.id == new.id }
            saveOthers()
        }
        revision += 1
        resolveSources()
    }

    func startNew() {
        guard !isResponding, !messages.isEmpty else { return }
        replaceCurrent(with: nil)
    }

    func open(_ id: String) {
        guard !isResponding, let c = others.first(where: { $0.id == id }) else { return }
        replaceCurrent(with: c)
    }

    /// 删除“其他对话”中的一个，返回撤销用的闭包
    func deleteConversation(_ id: String) -> (() -> Void)? {
        guard let i = others.firstIndex(where: { $0.id == id }) else { return nil }
        let c = others.remove(at: i)
        saveOthers()
        return { [weak self] in
            guard let self, !self.others.contains(where: { $0.id == c.id }) else { return }
            self.others.insert(c, at: min(i, self.others.count))
            self.saveOthers()
        }
    }

    /// 删除当前对话，返回撤销用的闭包
    func deleteCurrent() -> (() -> Void)? {
        guard !isResponding, !messages.isEmpty else { return nil }
        let old = messages, oldRefs = refs
        messages = []
        refs = refs.filter { !$0.off }
        sources = [:]
        threadId = nil
        save()
        revision += 1
        return { [weak self] in
            guard let self else { return }
            if self.messages.isEmpty, !self.isResponding { self.messages = old; self.refs = oldRefs; self.sources = [:]; self.save(); self.revision += 1; self.resolveSources() } else {
                self.others.insert(ChatConversation(messages: old, updatedAt: old.last?.createdAt ?? Date(), refs: oldRefs.isEmpty ? nil : oldRefs), at: 0)
                self.saveOthers()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    // MARK: 一起参考的论文

    /// 正在参考的论文和它们的编号
    var activeRefs: [(number: Int, id: String)] { refs.enumerated().filter { !$0.element.off }.map { ($0.offset + 2, $0.element.id) } }

    /// 加入几篇一起参考。返回真正加进来的篇数
    @discardableResult
    func addRefs(_ ids: [String]) -> Int {
        guard !isResponding else { return 0 }
        var added = 0
        for id in ids where id != paperId && app?.paper(id) != nil {
            guard activeRefs.count < ChatContext.maxReferences else { app?.toast("一次最多参考 \(ChatContext.maxReferences) 篇"); break }
            if let i = refs.firstIndex(where: { $0.id == id }) {
                guard refs[i].off else { continue }
                refs[i].off = false
            } else { refs.append(ChatReference(id: id)) }
            added += 1
        }
        if added > 0 { refsChanged() }
        return added
    }

    func removeRef(_ id: String) {
        guard !isResponding, let i = refs.firstIndex(where: { $0.id == id }) else { return }
        // 还没问过问题就不用保留编号
        if messages.isEmpty { refs.remove(at: i) } else { refs[i].off = true }
        refsChanged()
    }

    func clearRefs() {
        guard !isResponding, !activeRefs.isEmpty else { return }
        if messages.isEmpty { refs = [] } else { for i in refs.indices { refs[i].off = true } }
        refsChanged()
    }

    private func refsChanged() {
        // 换了参考的论文，要带着对话记录重新开始一个线程
        threadId = nil
        if !messages.isEmpty || FileManager.default.fileExists(atPath: files?.chat.path ?? "") || !refs.isEmpty { save() }
        revision += 1
    }

    /// 一处引文出自哪篇论文，以及去掉编号的原文
    func target(of quote: String) -> (paperId: String, text: String) {
        guard !refs.isEmpty, let (n, text) = SourceQuotes.numbered(quote) else { return (paperId, quote) }
        if n == 1 { return (paperId, text) }
        return refs.indices.contains(n - 2) ? (refs[n - 2].id, text) : (paperId, quote)
    }

    /// 短名字：标题里冒号前的方法名，没有就截一段
    static func shortName(_ p: Paper) -> String {
        let t = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = t.firstIndex(where: { ":：".contains($0) }), t.distance(from: t.startIndex, to: i) <= 28 { return String(t[..<i]) }
        return t.count > 28 ? t.prefix(26) + "…" : t
    }

    /// 补充材料加了或删了：下次提问重新读全文，之前没找到的出处也重新找
    func forgetText() {
        fullText = nil
        if !isResponding { threadId = nil }
        sources = sources.filter { $0.value > 0 }
        resolveSources()
    }

    // MARK: 提问

    /// 重新回答最后一个问题（可以先换模型或思考强度）
    func regenerate(model: String?, effort: String?, webSearch: Bool) {
        guard !isResponding, let i = messages.lastIndex(where: { $0.role == .user }) else { return }
        let q = messages[i]
        resend(from: q.id, text: q.text, quote: q.quote, model: model, effort: effort, webSearch: webSearch)
    }

    /// 修改某个问题后重新发送：它和它之后的内容都换掉。
    /// 后面还有别的问答时，整个对话先收进“其他对话”；新的回答一个字都没出来（断网、马上点了停止）就恢复原样
    func resend(from id: String, text: String, quote: String?, model: String?, effort: String?, webSearch: Bool) {
        guard !isResponding, let i = messages.firstIndex(where: { $0.id == id }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let old = messages
        var kept: String?
        if old[i...].filter({ $0.role == .user }).count > 1 {
            let c = asConversation
            others.insert(c, at: 0)
            saveOthers()
            kept = c.id
        }
        let restore = { [weak self] in
            guard let self else { return }
            self.messages = old
            self.threadId = nil
            if let kept { self.others.removeAll { $0.id == kept }; self.saveOthers() }
            if old[i].text != text { self.unsent = ChatMessage(id: id, role: .user, text: text, quote: quote) }
        }
        messages.removeSubrange(i...)
        // Codex 线程里还留着旧的问答，换一个新的
        threadId = nil
        send(text, quote: quote, model: model, effort: effort, webSearch: webSearch, onEmpty: restore)
        if !isResponding { restore(); revision += 1 }
    }

    /// - Parameter onEmpty: 没有得到任何回答时调用，代替在对话里留下出错信息
    func send(_ text: String, quote: String? = nil, model: String?, effort: String?, webSearch: Bool, onEmpty: (() -> Void)? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isResponding, let app, let paper = app.paper(paperId) else { return }
        let history = messages
        messages.append(ChatMessage(role: .user, text: trimmed, quote: quote))
        let reply = ChatMessage(role: .assistant, text: "", model: model, effort: effort)
        let replyId = reply.id
        messages.append(reply)
        isResponding = true
        streamingReasoning = ""
        statusText = "正在思考…"
        revision += 1

        let files = app.files(paperId)
        let ctx = app.paperContext(paper)
        let settingsKey = "\(model ?? "")|\(webSearch)"
        let references = activeRefs.compactMap { r in app.paper(r.id).map { (number: r.number, ctx: app.paperContext($0), files: app.files(r.id)) } }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                // Codex 的进程重启过（比如更新之后）：原来的线程不在了，带着对话记录重建
                let key = settingsKey + "|\(await CodexService.shared.generation)"
                if self.fullText == nil {
                    self.fullText = await Task.detached { PaperText.withSupplements(files: files) }.value
                }
                let main = self.fullText ?? ""
                @MainActor func instructions() async -> String {
                    if !references.isEmpty { self.statusText = "正在读 \(references.count + 1) 篇论文…" }
                    return await Task.detached {
                        let all = ChatContext.assemble(main: main, others: references)
                        return Prompts.chatDeveloper(ctx, fullText: all.main, others: all.others, history: history)
                    }.value
                }
                if self.threadId == nil || self.threadKey != key {
                    var opts = CodexThreadOptions(model: model, baseInstructions: await instructions(), lean: true, webSearch: webSearch)
                    opts.reasoningSummary = "auto"
                    self.threadId = try await CodexService.shared.startThread(opts)
                    // 建线程时进程可能才刚启动，编号以建好之后的为准
                    self.threadKey = settingsKey + "|\(await CodexService.shared.generation)"
                }
                let prompt = Prompts.chatUserMessage(trimmed, quote: quote)
                let throttle = Throttle(interval: 0.06)
                let r: CodexTurnResult
                do {
                    r = try await self.runTurn(prompt, model: model, effort: effort, replyId: replyId, throttle: throttle)
                } catch CodexError.rpc(let msg) where msg.lowercased().contains("thread") {
                    // 线程失效（例如 Codex 进程重启），重建后重试一次
                    var opts = CodexThreadOptions(model: model, baseInstructions: await instructions(), lean: true, webSearch: webSearch)
                    opts.reasoningSummary = "auto"
                    self.threadId = try await CodexService.shared.startThread(opts)
                    self.threadKey = settingsKey + "|\(await CodexService.shared.generation)"
                    r = try await self.runTurn(prompt, model: model, effort: effort, replyId: replyId, throttle: throttle)
                }
                if let i = self.messages.firstIndex(where: { $0.id == replyId }), r.inputTokens + r.outputTokens > 0 {
                    self.messages[i].inputTokens = r.inputTokens
                    self.messages[i].outputTokens = r.outputTokens
                }
                self.setReply(replyId, text: r.text)
            } catch {
                let stopped = error is CancellationError || { if case CodexError.cancelled = error { return true } else { return false } }()
                if let onEmpty, self.messages.first(where: { $0.id == replyId })?.text.isEmpty == true {
                    onEmpty()
                    self.app?.toast(stopped ? "已停止，恢复了原来的对话" : "没有得到新的回答，已恢复原来的对话", error: !stopped, detail: stopped ? nil : error.localizedDescription)
                } else if stopped {
                    self.appendNote(replyId, "（已停止）")
                } else if let i = self.messages.firstIndex(where: { $0.id == replyId }) {
                    self.messages[i].failed = true
                    if self.messages[i].text.isEmpty { self.messages[i].text = "⚠️ " + error.localizedDescription }
                }
                // 下次重新建线程
                if !stopped { self.threadId = nil }
            }
            self.isResponding = false
            self.statusText = ""
            self.streamingReasoning = ""
            self.revision += 1
            self.save()
            self.resolveSources()
            await self.app?.refreshRateLimit()
        }
    }

    private func runTurn(_ prompt: String, model: String?, effort: String?, replyId: String, throttle: Throttle) async throws -> CodexTurnResult {
        guard let tid = threadId else { throw CodexError.rpc("thread missing") }
        return try await CodexService.shared.runTurn(threadId: tid, text: prompt, model: model, effort: effort, reasoningSummary: "auto", timeout: 1800) { [weak self] ev in
            switch ev {
            case .text(let t):
                if throttle.ready() { Task { @MainActor in self?.setReply(replyId, text: t) } }
            case .reasoning(let r):
                Task { @MainActor in self?.streamingReasoning = r }
            case .status(let s):
                Task { @MainActor in self?.statusText = s }
            }
        }
    }

    private func setReply(_ id: String, text: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[i].text != text {
            // 每多写完一个出处就去原文里找一次，回答还没写完也能点
            let closed = text.components(separatedBy: "</src>").count
            let more = closed != messages[i].text.components(separatedBy: "</src>").count
            messages[i].text = text
            if !text.isEmpty { statusText = "" }
            revision += 1
            if more { resolveSources() }
        }
    }

    private func appendNote(_ id: String, _ note: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let text = SourceQuotes.dropUnfinished(messages[i].text)
        messages[i].text = text.isEmpty ? note : text + "\n\n" + note
    }

    /// 删除一条回答，连同它对应的问题；返回撤销用的闭包
    func delete(_ id: String) -> (() -> Void)? {
        guard !isResponding, let i = messages.firstIndex(where: { $0.id == id }) else { return nil }
        let from = messages[i].role == .assistant && i > 0 && messages[i - 1].role == .user ? i - 1 : i
        let removed = Array(messages[from...i])
        messages.removeSubrange(from...i)
        threadId = nil
        revision += 1
        save()
        return { [weak self] in
            guard let self else { return }
            self.messages.insert(contentsOf: removed, at: min(from, self.messages.count))
            self.threadId = nil
            self.revision += 1
            self.save()
        }
    }

    // MARK: 出处

    /// 在原文 PDF 里找到回答中引用的句子（后台进行，找到一个更新一个）
    func resolveSources() {
        guard let app else { return }
        let pending = messages.filter { $0.role == .assistant }.flatMap { SourceQuotes.extract($0.text) }.filter { sources[$0] == nil }
        guard !pending.isEmpty else { return }
        // 引文可能出自几篇不同的论文；原文不在本地的先不找
        var places: [String: (files: PaperFiles, key: String, supplements: [URL])] = [:]
        for id in Set(pending.map { target(of: $0).paperId }) {
            let f = app.files(id)
            if FileManager.default.fileExists(atPath: f.originalPDF.path) { places[id] = (f, id + "|" + PaperFileStamps.read(f).originalToken, f.supplementaryPDFs) }
        }
        guard !places.isEmpty else { return }
        let previous = sourceTask
        sourceTask = Task { [weak self] in
            await previous?.value
            for q in pending {
                guard let self, !Task.isCancelled else { return }
                let t = self.target(of: q)
                guard self.sources[q] == nil, let place = places[t.paperId] else { continue }
                let pieces = await ParagraphMaps.shared.locate(t.text, key: place.key, pdf: place.files.originalPDF, appending: place.supplements)
                self.sources[q] = pieces?.first.map { $0.page + 1 } ?? 0
                self.sourceRevision += 1
            }
        }
    }

    /// 复制、加入笔记时：出处换成“第 N 页”（笔记里可以点）；查过但原文里没有的留个提醒，还没查的去掉标记
    func exported(_ text: String) -> String {
        SourceQuotes.replace(text) { q in
            guard let p = sources[q] else { return "" }
            // 别的论文的出处：写上是哪一篇（笔记里的页码链接只能跳到本篇）
            let t = target(of: q)
            if t.paperId != paperId { return "（" + (app?.paper(t.paperId).map(Self.shortName) ?? "另一篇论文") + (p > 0 ? "，第 \(p) 页）" : "，未找到原句）") }
            return p > 0 ? "（\(NoteLinks.pageLabel(page: p, doc: "original"))）" : "（未找到原句）"
        }
    }
}

/// 一个 PDF 的标注集合（存为 JSON 旁注文件）
@Observable
@MainActor
final class AnnotationStore {
    let url: URL
    var items: [PaperAnnotation] = []
    var revision = 0
    /// 所有标注文件共用一个串行写队列，保证写入顺序
    private static let writeQueue = DispatchQueue(label: "annotations.write", qos: .utility)
    /// 撤销管理器不持有目标对象；删除论文、换文献库时标注集合会释放，所以用一个一直存在的对象登记
    private static let undoTarget = NSObject()
    /// 撤销 / 重做之后通知上层（改动的论文可能不在眼前）
    @ObservationIgnored var onUndo: ((String) -> Void)?

    init(url: URL) {
        self.url = url
        guard let data = try? Data(contentsOf: url) else { return }
        if let list = PaperAnnotation.decodeList(data) {
            items = list
        } else {
            // 文件无法解析：改名保留，避免下次保存时用空列表覆盖掉用户的标注
            LibraryStore.quarantine(url)
        }
    }

    func add(_ a: PaperAnnotation) { add([a]) }

    func add(_ list: [PaperAnnotation]) {
        perform(list.map { ($0.id, $0) }, name: list.first?.kind == .underline ? "下划线" : "高亮")
    }

    func update(_ a: PaperAnnotation) {
        guard let old = items.first(where: { $0.id == a.id }), old != a else { return }
        perform([(a.id, a)], name: old.note != a.note ? "编辑批注" : "修改标注")
    }

    func remove(_ id: String) { remove([id]) }

    func remove(_ ids: [String]) {
        perform(ids.filter { id in items.contains { $0.id == id } }.map { ($0, nil) }, name: ids.count > 1 ? "删除 \(ids.count) 条标注" : "删除标注")
    }

    /// 应用一组改动（nil = 删除）并登记撤销。按条记录而不是整份快照，多个窗口同时标注也不会互相覆盖
    /// - Parameter manager: 正在撤销 / 重做时沿用同一个撤销管理器
    private func perform(_ changes: [(String, PaperAnnotation?)], name: String, manager: UndoManager? = nil) {
        guard !changes.isEmpty else { return }
        var inverse: [(String, PaperAnnotation?)] = []
        for (id, new) in changes {
            let i = items.firstIndex { $0.id == id }
            inverse.append((id, i.map { items[$0] }))
            switch (i, new) {
            case let (i?, new?): items[i] = new
            case let (i?, nil): items.remove(at: i)
            case let (nil, new?): items.append(new)
            case (nil, nil): break
            }
        }
        // 弹窗也会成为 key window，它有自己的撤销栈；撤销要登记在主窗口上
        if let undo = manager ?? (NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain })?.undoManager {
            undo.registerUndo(withTarget: Self.undoTarget) { [weak self, weak undo] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let redoing = undo?.isRedoing == true
                    self.perform(inverse.reversed(), name: name, manager: undo)
                    self.onUndo?((redoing ? "已重做：" : "已撤销：") + name)
                }
            }
            undo.setActionName(name)
        }
        changed()
    }

    private func changed() {
        revision += 1
        guard let data = try? JSONEncoder.pretty.encode(items) else { return }
        let url = self.url
        Self.writeQueue.async {
            do { try data.write(to: url, options: .atomic) } catch {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .libraryWriteFailed, object: "保存标注失败：\(error.localizedDescription)")
                }
            }
        }
        NotificationCenter.default.post(name: .paperDocSaved, object: nil)
    }

    /// 等排着队的标注保存都落盘（同步换文件之前调用）
    static func flushWrites() { writeQueue.sync {} }

    /// 同步把别的 Mac 上的标注写进来之后：换成磁盘上的内容。读不懂就保持原样
    func reloadFromDisk() {
        if let data = try? Data(contentsOf: url) {
            guard let list = PaperAnnotation.decodeList(data) else { return }
            if list != items { items = list }
        } else if !items.isEmpty {
            items = []
        }
        revision += 1
    }

    var sorted: [PaperAnnotation] {
        items.sorted { ($0.page, -($0.rects.first?.y ?? 0)) < ($1.page, -($1.rects.first?.y ?? 0)) }
    }
}
