import AppKit
import Foundation
import PaperCore

// 把同步引擎算出的改动写进文献库。引擎在后台比较和合并，真正动文献库的这一步在主线程上做：
// 和用户的操作、笔记与标注的保存不会交错。
extension AppModel {
    /// 任务正在改写、这一轮同步先不碰的内容：论文 → 文档名或 "fields/键"
    func syncBusy() -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for job in jobs.values {
            switch job.kind {
            case .translate: out[job.paperId, default: []].formUnion(SyncDocs.whileTranslating)
            case .summary: out[job.paperId, default: []].formUnion(SyncDocs.whileSummarizing)
            case .brief: out[job.paperId, default: []].formUnion(SyncDocs.whileBriefing)
            case .download: break
            }
        }
        // 排队等翻译的也算：马上就要开始改写了
        for q in translationQueue { out[q.paperId, default: []].formUnion(SyncDocs.whileTranslating) }
        for (id, chat) in chatSessions where chat.isResponding { out[id, default: []].formUnion(SyncDocs.whileChatting) }
        return out
    }

    /// - Parameter store: 做计划时的文献库；这期间换了文献库就什么都不写
    func applySync(_ plan: SyncPlan, store: LibraryStore) -> SyncApplied {
        let fm = FileManager.default
        guard store === self.store, libraryLoaded else {
            for w in plan.docWrites { if let s = w.staged { try? fm.removeItem(at: s) } }
            return SyncApplied()
        }
        sync.applying = true
        defer { sync.applying = false }
        let busy = syncBusy()

        // 1. 文档（笔记、对话、标注、译文文字…）：先让标注的保存落盘，再一步换上去
        AnnotationStore.flushWrites()
        var docs: Set<String> = []
        var conflicts: [SyncConflict] = []
        var touched: [String: [String]] = [:]
        for w in plan.docWrites {
            if busy[w.paper]?.contains(w.name) == true {
                if let s = w.staged { try? fm.removeItem(at: s) }
                continue
            }
            let r = w.commit(in: store.files(for: w.paper))
            if let c = r.copy { conflicts.append(SyncConflict(paper: w.paper, doc: w.name, copy: c)) }
            if r.done {
                docs.insert(w.paper + "/" + w.name)
                touched[w.paper, default: []].append(w.name)
            }
        }

        // 2. 论文的各项
        let current = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var r = plan.resolve(papers: current, index: index, files: { store.files(for: $0) }, docsChanged: Set(touched.keys))
        r.applied.docs = docs
        r.applied.conflicts = conflicts
        var list = papers
        var changed = false
        for p in r.changed {
            guard let i = list.firstIndex(where: { $0.id == p.id }) else { continue }
            list[i] = p
            store.save(p)
            changed = true
        }
        for p in r.added {
            do { try store.saveSync(p) } catch {
                r.applied.papers[p.id] = nil     // 没存下来：下一轮再试
                continue
            }
            list.append(p)
            changed = true
        }
        if changed { papers = list }

        // 3. 别的设备删掉的论文：移到废纸篓（可撤销）。不记成“本机删除”，免得再传回去一遍
        if !r.deletes.isEmpty {
            let (trashed, removed) = removePapers(Set(r.deletes))
            r.applied.deleted.formUnion(removed)
            if !removed.isEmpty {
                toast(removed.count == 1 ? "另一台 Mac 上删除了 1 篇论文，这里也移到了废纸篓" : "另一台 Mac 上删除了 \(removed.count) 篇论文，这里也移到了废纸篓",
                      symbol: "trash", actionLabel: trashed.isEmpty ? nil : "撤销") { [weak self] in self?.restorePapers(trashed) }
            }
        }

        // 4. 文件夹、标签颜色、智能分类
        if let i = r.index {
            index = i
            radar.syncFolders()
            store.saveIndex(i)
            switch sidebar {
            case .collection(let c) where !i.collections.contains { $0.id == c }: sidebar = .all
            case .smart(let s) where !i.smartCollections.contains { $0.id == s }: sidebar = .all
            default: break
            }
        }

        // 5. 界面上开着的笔记、对话、标注换成新内容
        for (id, names) in touched {
            for name in names {
                if name == "notes.md" { NotificationCenter.default.post(name: .notesChanged, object: id, userInfo: ["sync": true]) }
                if SyncDocs.whileChatting.contains(name) { chatSessions[id]?.reloadFromDisk() }
                if name.hasPrefix("annotations."), name.hasSuffix(".json") {
                    let doc = String(name.dropFirst("annotations.".count).dropLast(".json".count))
                    annotationStores["\(id)/\(doc)"]?.reloadFromDisk()
                }
            }
            // 总结、译文文字变了：阅读区和总结页重新读（笔记、对话、标注各自刷新，不用惊动阅读区）
            if names.contains(where: { $0.hasPrefix("supplement") }) { NotificationCenter.default.post(name: .paperSupplementsChanged, object: id); chatSessions[id]?.forgetText() }
            if !Set(names).isDisjoint(with: ["summary.md", "summary_brief.json", "bilingual.json", "segments.json"]) {
                NotificationCenter.default.post(name: .paperFilesChanged, object: id, userInfo: ["sync": true])
            }
        }
        return r.applied
    }
}
