import Foundation

/// 一份计划落到文献库上的结果：哪些论文变了、多了、要删
public struct SyncResolution: Sendable {
    /// 内容有变化的论文（写完之后的样子）
    public var changed: [Paper] = []
    /// 别的设备加进来的论文
    public var added: [Paper] = []
    /// 别的设备删掉、本机也要移到废纸篓的论文。移走之后由调用方记进 `applied.deleted`
    public var deletes: [String] = []
    /// 文件夹、标签颜色、智能分类有变化时，写完之后的样子
    public var index: LibraryIndex?
    /// 回给同步引擎的结果
    public var applied = SyncApplied()
}

public extension SyncPlan {
    /// 把计划对到文献库现在的样子上。只算结果，不写任何东西。
    ///
    /// 计划是在后台算的，算完到真正写入之间用户可能又改了什么：每一项都先核对本机的值还是不是做计划时的样子，
    /// 不是的就不覆盖，留给下一轮按“两边都改了”处理。
    /// - Parameter docsChanged: 这一轮有文档换上去了的论文（译文、总结在不在本机的状态跟着更新）。文档要先换好再调用
    func resolve(papers: [String: Paper], index current: LibraryIndex, files: (String) -> PaperFiles, docsChanged: Set<String> = []) -> SyncResolution {
        var out = SyncResolution()
        var touched: Set<String> = []
        for change in self.papers {
            let id = change.id
            touched.insert(id)
            if change.isNew {
                if let mine = papers[id] {
                    // 这期间本机也加了同一篇：这一轮不动，下一轮按“两边都有”合并
                    out.applied.papers[id] = mine
                    out.applied.skipped[id] = Set(change.changes.flatMap { map, keys in keys.keys.map { map + "/" + $0 } })
                    continue
                }
                var values: SyncProjection.Values = [:]
                for (map, keys) in change.changes { for (key, value) in keys { if let value { values[map, default: [:]][key] = value } } }
                guard var p = SyncProjection.makePaper(id: id, values: values) else { continue }
                SyncProjection.localize(&p, files: files(id))
                out.added.append(p)
                out.applied.papers[id] = p
                continue
            }
            guard let mine = papers[id] else { continue }
            let now = SyncProjection.values(of: mine)
            var accepted: SyncProjection.Changes = [:]
            var skipped: Set<String> = []
            for (map, keys) in change.changes {
                for (key, value) in keys {
                    let path = map + "/" + key
                    if let base = change.base[path], base != JSONValue.digest(now[map]?[key]) {
                        skipped.insert(path)
                        continue
                    }
                    // 本机这篇没翻完，手里是自己的半成品：等别的 Mac 的译文文字到了，再跟着记成已翻译
                    if map == SyncMap.fields, key == SyncProjection.translationKey, mine.translation.status != .done,
                       !change.translationTextArrived(in: files(id)) {
                        skipped.insert(path)
                        continue
                    }
                    accepted[map, default: [:]][key] = value
                }
            }
            var p = accepted.isEmpty ? mine : (SyncProjection.apply(accepted, to: mine) ?? mine)
            SyncProjection.localize(&p, files: files(id))
            if p != mine { out.changed.append(p) }
            out.applied.papers[id] = p
            if !skipped.isEmpty { out.applied.skipped[id] = skipped }
        }
        // 只有文档到了的论文：译文、总结在不在本机的状态跟着更新
        for id in docsChanged where !touched.contains(id) {
            guard let mine = papers[id] else { continue }
            var p = mine
            SyncProjection.localize(&p, files: files(id))
            if p != mine { out.changed.append(p) }
        }
        for id in deletes {
            if papers[id] == nil { out.applied.deleted.insert(id) } else { out.deletes.append(id) }
        }
        if let change = self.index {
            let now = SyncProjection.values(of: current)
            var accepted: SyncProjection.Changes = [:]
            for (map, keys) in change.changes {
                for (key, value) in keys {
                    let path = map + "/" + key
                    if let base = change.base[path], base != JSONValue.digest(now[map]?[key]) {
                        out.applied.indexSkipped.insert(path)
                        continue
                    }
                    accepted[map, default: [:]][key] = value
                }
            }
            let final = accepted.isEmpty ? current : SyncProjection.apply(accepted, to: current)
            if !accepted.isEmpty { out.index = final }
            out.applied.index = final
        }
        return out
    }
}

public extension SyncDocWrite {
    /// 把这份文档换到论文文件夹里。应用里在主线程上调用，调用前先让这份文档自己的保存落盘。
    ///
    /// - Returns: `done` 为假 = 本机这份在做计划之后又变了（或者没能写入），这一轮不换，下一轮按“两边都改了”重新比较；
    ///   `copy` 是换之前另存的那一份
    func commit(in files: PaperFiles, now: Date = Date()) -> (done: Bool, copy: URL?) {
        let fm = FileManager.default
        func discard() { if let staged { try? fm.removeItem(at: staged) } }
        guard SyncDocs.isDoc(name) else { discard(); return (false, nil) }
        let target = files.dir.appendingPathComponent(name)
        guard SyncFileStat.of(target) == expected else { discard(); return (false, nil) }
        var copy: URL?
        if keepCopy, expected != nil {
            // 留不下副本就不换：宁可这一轮不同步，也不丢内容
            guard let c = Self.keepCopy(of: target, in: files.dir, now: now) else { discard(); return (false, nil) }
            copy = c
        }
        if let staged {
            guard rename(staged.path, target.path) == 0 else { discard(); return (false, copy) }
        } else if expected != nil {
            do { try fm.removeItem(at: target) } catch { return (false, copy) }
        }
        return (true, copy)
    }

    /// 两边都改过、本机这份要被换掉：另存到论文文件夹的「冲突副本」里
    static func keepCopy(of file: URL, in dir: URL, now: Date = Date()) -> URL? {
        do {
            let target = try SyncDocs.conflictURL(for: file.lastPathComponent, in: dir, now: now)
            try FileManager.default.copyItem(at: file, to: target)
            return target
        } catch {
            return nil
        }
    }
}

public extension SyncDocs {
    /// 在论文文件夹的「冲突副本」里给一份文档起个不重名的位置，比如「notes 2026-12-07 15.04.05.md」
    static func conflictURL(for name: String, in dir: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let folder = dir.appendingPathComponent(conflictFolder, isDirectory: true)
        try fm.ensureDirectory(folder)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let stamp = f.string(from: now)
        var target = folder.appendingPathComponent("\(stem) \(stamp).\(ext)")
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(stem) \(stamp) (\(n)).\(ext)")
            n += 1
        }
        return target
    }
}
