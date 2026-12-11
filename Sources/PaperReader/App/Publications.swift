import AppKit
import PaperCore

/// 一键检索的进度
struct VenueSweep: Equatable {
    var scope: VenueSearchScope
    var total: Int
    var done = 0
    /// 这一轮新查到出处的篇数
    var found = 0
}

/// 会议 / 期刊信息。先在本机从 arXiv 备注和论文首页识别，再按设置联网补全。
/// - 新加的 arXiv 论文：把所有来源查一遍（OpenAlex、Crossref、OpenReview），记成“已检索”
/// - 之后定期只问 OpenAlex（更新被引次数，顺便看有没有正式发表）
/// - 一键检索：把还没检索过的（或者全部）公开论文完整查一遍
/// 本地导入的论文可能还没公开，没有 arXiv 编号或 DOI 时，只有用户确认后才会把标题发出去
extension AppModel {
    // MARK: 自动

    /// 载入文献库后：识别还没识别过的，再查该复查的
    func updateVenues() {
        let store = self.store
        venueTask?.cancel()
        venueTask = Task { [weak self] in
            guard let self else { return }
            await self.detectVenues(self.papers.filter { $0.origin != .web && ($0.publication?.rules ?? 0) < VenueDetector.version }.map(\.id))
            guard store === self.store, !Task.isCancelled, self.settings.lookupVenues else { return }
            await self.lookUpVenues(self.papers.filter { $0.wantsVenueLookup() }.map(\.id), refreshNotes: true)
        }
    }

    /// 一篇新论文准备好之后：所有来源都查一遍，之后不用再手动查
    func findVenue(_ pid: String) {
        Task { [weak self] in
            guard let self else { return }
            await self.detectVenues([pid])
            guard self.settings.lookupVenues, self.paper(pid)?.wantsVenueLookup() == true, !self.venueBusy.contains(pid) else { return }
            self.venueBusy.insert(pid)
            await self.searchThoroughly([pid], refreshNotes: false) { _ in }
            self.venueBusy.remove(pid)
        }
    }

    /// 本机识别，不联网
    func detectVenues(_ ids: [String]) async {
        let store = self.store
        for id in ids {
            guard !Task.isCancelled, store === self.store else { return }
            guard let p = paper(id), p.origin != .web else { continue }
            let pdf = store.files(for: id).originalPDF
            let (found, read) = await Task.detached(priority: .utility) { () -> ([Venue], Bool) in
                let text = VenueDetector.firstPageText(of: pdf)
                return (VenueDetector.local(comment: p.comment, journalRef: p.journalRef, doi: p.doi, published: p.published, firstPage: text), text != nil)
            }.value
            guard store === self.store else { return }
            update(id) { p in
                var pub = p.publication ?? Publication()
                pub.applyLocal(found, complete: read)
                if p.publication != nil || pub != Publication() { p.publication = pub }
            }
        }
    }

    /// 联网查询。refreshNotes：先更新 arXiv 备注，作者常在录用后才补上“Accepted at …”
    @discardableResult
    private func lookUpVenues(_ ids: [String], refreshNotes: Bool) async -> [String] {
        let store = self.store
        guard !ids.isEmpty else { return [] }
        if refreshNotes {
            let bases = ids.compactMap { paper($0)?.arxivId }
            for start in stride(from: 0, to: bases.count, by: 50) {
                guard let list = try? await ArxivClient.fetchMetadata(bases: Array(bases[start..<min(start + 50, bases.count)])) else { break }
                guard store === self.store, !Task.isCancelled else { return [] }
                await applyNotes(list)
            }
        }
        let list = ids.compactMap { paper($0) }
        let old = Set(list.filter { $0.isOldEnoughForTitleLookup() }.map(\.id)), named = Set(list.filter { $0.venue != nil }.map(\.id))
        return await VenueLookup.run(list.map { VenueLookup.Query($0) }, crossref: { q, f in
            guard f.venues.isEmpty else { return false }
            return q.doi != nil || (!named.contains(q.id) && old.contains(q.id))
        }) { [weak self] q, f in
            await self?.apply(f, to: q.id, store: store)
        }
    }

    /// 只更新备注、期刊引用和 DOI，标题、摘要等保持和本地 PDF 一致
    private func applyNotes(_ list: [ArxivMetadata]) async {
        var changed: [String] = []
        for m in list {
            for p in papers where p.arxivId?.lowercased() == m.id.base.lowercased() && p.origin == .arxiv {
                guard (p.comment, p.journalRef, p.doi) != (m.comment ?? p.comment, m.journalRef ?? p.journalRef, m.doi ?? p.doi) else { continue }
                update(p.id) {
                    $0.comment = m.comment ?? $0.comment
                    $0.journalRef = m.journalRef ?? $0.journalRef
                    $0.doi = m.doi ?? $0.doi
                }
                changed.append(p.id)
            }
        }
        await detectVenues(changed)
    }

    /// - thorough: 这一轮是完整检索；该查的来源都答复了才记“已检索”
    private func apply(_ f: VenueLookup.Found, to pid: String, store: LibraryStore, thorough: Bool = false) {
        guard store === self.store else { return }
        update(pid) { p in
            var pub = p.publication ?? Publication()
            pub.merge(f.venues)
            if let c = f.citations { pub.citations = c }
            if f.answered { pub.checkedAt = Date() }
            if thorough, f.complete { pub.searchedAt = Date() }
            if p.publication != nil || pub != Publication() { p.publication = pub }
        }
    }

    // MARK: 完整检索

    /// 把所有来源查一遍：OpenAlex 成批；OpenAlex 没有结果的再问 Crossref；还是没有的问 OpenReview。
    /// 每查完一篇调用一次 `done`。返回没能查询的来源和原因
    @discardableResult
    private func searchThoroughly(_ ids: [String], refreshNotes: Bool, done: @escaping @MainActor (String) -> Void) async -> [String] {
        let store = self.store
        if refreshNotes {
            let bases = ids.compactMap { paper($0)?.arxivId }
            for start in stride(from: 0, to: bases.count, by: 50) {
                guard let list = try? await ArxivClient.fetchMetadata(bases: Array(bases[start..<min(start + 50, bases.count)])) else { break }
                guard store === self.store, !Task.isCancelled else { return [] }
                await applyNotes(list)
            }
        }
        let list = ids.compactMap { paper($0) }
        return await VenueLookup.run(list.map { VenueLookup.Query($0) }, crossref: { _, f in f.venues.isEmpty }, thorough: false,
                                     openReviewIf: { _, f in f.venues.isEmpty }) { [weak self] q, f in
            await self?.apply(f, to: q.id, store: store, thorough: true)
            await done(q.id)
        }
    }

    /// 一键检索会检索哪些论文
    func venueSearchTargets(_ scope: VenueSearchScope) -> [String] {
        papers.filter { $0.isInVenueSearch(scope) }.map(\.id)
    }

    /// 一键检索：未检索的、还没有出处的，或者全部
    func searchVenues(_ scope: VenueSearchScope) {
        guard venueSweep == nil else {
            toast("正在检索会议和期刊，等这一轮结束再开始")
            return
        }
        let ids = venueSearchTargets(scope).filter { !venueBusy.contains($0) }
        guard !ids.isEmpty else {
            toast(scope == .unsearched ? "没有还没检索过的论文" : "没有可以检索的论文", symbol: "checkmark.seal")
            return
        }
        let had = Set(ids.filter { paper($0)?.venue != nil })
        let started = Date()
        venueSweep = VenueSweep(scope: scope, total: ids.count)
        venueBusy.formUnion(ids)
        let store = self.store
        venueSweepTask = Task { [weak self] in
            guard let self else { return }
            let problems = await self.searchThoroughly(ids, refreshNotes: true) { [weak self] id in
                guard let self, store === self.store else { return }
                self.venueBusy.remove(id)
                self.venueSweep?.done += 1
                if !had.contains(id), self.paper(id)?.venue != nil { self.venueSweep?.found += 1 }
            }
            guard store === self.store, let sweep = self.venueSweep else { return }
            let stopped = Task.isCancelled
            self.venueBusy.subtract(ids)
            self.venueSweep = nil
            self.venueSweepTask = nil
            // 有来源没答复的那些没有记成“已检索”，下次还会查
            let marked = ids.filter { (self.paper($0)?.publication?.searchedAt ?? .distantPast) >= started }.count
            let named = ids.filter { self.paper($0)?.venue != nil }.count
            var lines: [String] = []
            if sweep.done > marked { lines.append("\(sweep.done - marked) 篇有来源没有答复，没有记成已检索，下次还会查。") }
            lines += problems
            let skipped = self.papers.filter { $0.origin == .local && !$0.isPublicForVenueSearch }.count
            if skipped > 0 { lines.append("另有 \(skipped) 篇本地论文没有 arXiv 编号或 DOI，没有检索（可能还没公开）；需要时请逐篇右键查询。") }
            let head = stopped ? "已停止：检索了 \(sweep.done) / \(sweep.total) 篇" : "检索了 \(sweep.done) 篇"
            // 一篇都没查成：按出错显示
            let failed = !problems.isEmpty && marked == 0 && !stopped
            self.toast(failed ? "没能检索会议和期刊：来源暂时都连不上" : "\(head)，新查到 \(sweep.found) 篇的会议或期刊，共 \(named) 篇有出处",
                       error: failed, symbol: failed ? nil : "checkmark.seal.fill", detail: lines.isEmpty ? nil : lines.joined(separator: "\n"))
        }
    }

    /// 用户点“停止”：正在查的这一篇查完就停，已有的结果留着
    func stopVenueSearch() {
        venueSweepTask?.cancel()
    }

    /// 换了文献库：这一轮不再收尾，直接清掉
    func resetVenueSearch() {
        venueSweepTask?.cancel()
        venueSweepTask = nil
        venueSweep = nil
        venueBusy = []
    }

    // MARK: 手动

    /// 用户点“查询”：所有来源都查一遍，包括 OpenReview
    func refreshVenue(_ pid: String, confirmed: Bool = false) {
        guard let p = paper(pid), !venueBusy.contains(pid) else { return }
        guard p.origin != .web else {
            toast("网页没有会议或期刊信息，可以手动填写")
            return
        }
        if p.origin == .local, p.arxivId == nil, p.doi == nil, !confirmed {
            let a = NSAlert()
            a.messageText = "要联网查询这篇本地论文吗？"
            a.informativeText = "会把标题和第一作者发给 Crossref 和 OpenReview。如果论文还没有公开，请不要查询，可以点铅笔手动填写。"
            a.addButton(withTitle: "查询")
            a.addButton(withTitle: "取消")
            let run: (NSApplication.ModalResponse) -> Void = { [weak self] r in if r == .alertFirstButtonReturn { self?.refreshVenue(pid, confirmed: true) } }
            if let w = NSApp.keyWindow { a.beginSheetModal(for: w, completionHandler: run) } else { run(a.runModal()) }
            return
        }
        venueBusy.insert(pid)
        let store = self.store
        Task { [weak self] in
            guard let self else { return }
            defer { self.venueBusy.remove(pid) }
            var problems: [String] = []
            if let base = p.arxivId {
                do { await self.applyNotes(try await ArxivClient.fetchMetadata(bases: [base])) } catch { problems.append(error.localizedDescription) }
            }
            await self.detectVenues([pid])
            guard store === self.store, let q = self.paper(pid).map({ VenueLookup.Query($0) }) else { return }
            problems += await VenueLookup.run([q], crossref: { _, _ in true }, openReview: true) { [weak self] q, f in await self?.apply(f, to: q.id, store: store, thorough: true) }
            guard store === self.store, let now = self.paper(pid) else { return }
            let blocked = problems.contains { $0.contains("OpenReview") }
            let page = VenueLookup.openReviewSearchPage(now.displayTitle)
            if let v = now.venue {
                self.toast(v == p.venue ? "发表信息没有变化：\(v.fullLabel)" : "发表信息：\(v.fullLabel)", symbol: "checkmark.seal.fill", detail: problems.isEmpty ? nil : problems.joined(separator: "\n"))
            } else {
                self.toast("没有查到正式发表的记录", symbol: "seal", detail: problems.isEmpty ? "查过 arXiv 备注、论文首页、OpenAlex、Crossref 和 OpenReview" : problems.joined(separator: "\n"),
                           actionLabel: blocked ? "去 OpenReview 搜" : nil, action: blocked ? { NSWorkspace.shared.open(page) } : nil)
            }
        }
    }

    /// 选中多篇一起查（只查 arXiv 论文；OpenReview 只在单篇查询时用）
    func refreshVenues(_ ids: Set<String>) {
        if ids.count == 1, let id = ids.first { return refreshVenue(id) }
        let list = papers.filter { ids.contains($0.id) && $0.origin == .arxiv && !venueBusy.contains($0.id) }.map(\.id)
        guard !list.isEmpty else {
            toast("所选论文都不是 arXiv 论文，请逐篇查询")
            return
        }
        venueBusy.formUnion(list)
        let store = self.store
        Task { [weak self] in
            guard let self else { return }
            let problems = await self.lookUpVenues(list, refreshNotes: true)
            self.venueBusy.subtract(list)
            guard store === self.store else { return }
            let n = list.filter { self.paper($0)?.venue != nil }.count
            self.toast("查询了 \(list.count) 篇，\(n) 篇有会议或期刊", symbol: "checkmark.seal.fill", detail: problems.isEmpty ? nil : problems.joined(separator: "\n"))
        }
    }

    /// 手动填写；nil = 按预印本显示
    func setVenue(_ pid: String, _ v: Venue?) {
        update(pid) { p in
            var pub = p.publication ?? Publication()
            pub.setManually(v)
            p.publication = pub
        }
    }

    /// 把“其他版本”里的一条设为主要出处
    func promoteVenue(_ pid: String, _ v: Venue) { setVenue(pid, v) }

    func restoreVenue(_ pid: String) {
        update(pid) { p in
            guard var pub = p.publication else { return }
            pub.restoreAutomatic()
            pub.rules = 0
            p.publication = pub
        }
        Task { await detectVenues([pid]) }
    }
}
