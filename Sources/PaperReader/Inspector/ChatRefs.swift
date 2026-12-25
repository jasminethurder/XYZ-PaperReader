import SwiftUI
import PaperCore

/// 对话框上方：一起参考的论文
struct ChatRefsBar: View {
    @Environment(AppModel.self) private var model
    let session: ChatSession
    @State private var picking = false

    var body: some View {
        let refs = session.activeRefs
        FlowLayout(spacing: 5) {
            Button { picking = true } label: {
                Label(refs.isEmpty ? "加入别的论文一起问" : "加论文", systemImage: "plus").font(.system(size: 11))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .foregroundStyle(Palette.accent)
                    .background(Palette.accent.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("把别的论文或整个文件夹加进来，跨论文比较")
            .popover(isPresented: $picking, arrowEdge: .top) { ChatRefPicker(session: session) { picking = false }.environment(model) }
            ForEach(refs, id: \.id) { r in
                let p = model.paper(r.id)
                HStack(spacing: 4) {
                    Text("[\(r.number)]").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
                    Text(p.map(ChatSession.shortName) ?? "已不在库里").font(.system(size: 11)).lineLimit(1)
                    Button { session.removeRef(r.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("不再参考这篇")
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.quaternary.opacity(0.5), in: Capsule())
                .help(p?.displayTitle ?? "")
            }
            if refs.count > 2 {
                Button("全部移除") { session.clearRefs() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary).padding(.vertical, 3)
            }
        }
        .disabled(session.isResponding)
    }
}

/// 选论文：按标题、作者找，或者整个文件夹
struct ChatRefPicker: View {
    @Environment(AppModel.self) private var model
    let session: ChatSession
    let close: () -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let used = Set(session.activeRefs.map(\.id) + [session.paperId])
        let q = query.trimmingCharacters(in: .whitespaces)
        let folders = model.index.folderTree().filter { q.isEmpty || model.index.folderPath($0.id).localizedCaseInsensitiveContains(q) }
        VStack(spacing: 0) {
            TextField("找论文或文件夹", text: $query).textFieldStyle(.roundedBorder).focused($focused).padding(10)
            Divider()
            List {
                if !folders.isEmpty {
                    Section("文件夹") {
                        ForEach(q.isEmpty ? mine(folders) : folders) { r in
                            let ids = members(r.id).filter { !used.contains($0) }
                            row(symbol: r.folder.icon, color: Color(hex: r.folder.colorHex), title: model.index.folderPath(r.id), detail: ids.isEmpty ? "已全部加入" : "\(ids.count) 篇", on: ids.isEmpty) {
                                session.addRefs(ids)
                                close()
                            }
                        }
                    }
                }
                Section("论文") {
                    ForEach(papers(q)) { p in
                        row(symbol: "doc.text", color: .secondary, title: p.displayTitle, detail: p.authors.first ?? "", on: used.contains(p.id)) { session.addRefs([p.id]) }
                    }
                }
            }
            .listStyle(.plain)
        }
        .frame(width: 380, height: 420)
        .onAppear { focused = true }
    }

    func row(symbol: String, color: Color, title: String, detail: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark" : symbol).foregroundStyle(on ? Palette.accent : color).frame(width: 16)
                Text(title).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 110, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(on)
    }

    /// 没输入时先列这篇所在的文件夹
    func mine(_ all: [FolderRow]) -> [FolderRow] {
        let own = Set(model.paper(session.paperId)?.collections ?? [])
        return all.filter { own.contains($0.id) } + all.filter { !own.contains($0.id) }
    }

    func members(_ folder: String) -> [String] { model.chatMembers(folder) }

    /// 没输入时：同一个文件夹里的排前面，其余按最近加入
    func papers(_ q: String) -> [Paper] {
        let own = Set(model.paper(session.paperId)?.collections ?? [])
        let list = model.papers.filter { p in
            p.id != session.paperId && (q.isEmpty || ([p.title, p.titleZh ?? "", p.arxivId ?? ""] + p.authors).contains { $0.localizedCaseInsensitiveContains(q) })
        }
        func near(_ p: Paper) -> Int { own.isDisjoint(with: p.collections) ? 1 : 0 }
        return Array(list.sorted { (near($0), $1.addedAt) < (near($1), $0.addedAt) }.prefix(q.isEmpty ? 60 : 200))
    }
}

extension AppModel {
    /// 文件夹（含子文件夹）里的论文，最近加入的在前
    func chatMembers(_ folder: String) -> [String] {
        let scope = index.folderScope(folder)
        return papers.filter { !scope.isDisjoint(with: $0.collections) }.sorted { $0.addedAt > $1.addedAt }.map(\.id)
    }

    /// 和一个文件夹里的论文对话：正在读的那篇在里面就以它为主
    func chatWithFolder(_ folder: String) {
        var ids = chatMembers(folder)
        if let cur = selectedPaper?.id, let i = ids.firstIndex(of: cur) { ids.remove(at: i); ids.insert(cur, at: 0) }
        chatAcross(Array(ids.prefix(ChatContext.maxReferences + 1)))
        if ids.count > ChatContext.maxReferences + 1 { toast("这个文件夹有 \(ids.count) 篇，先加入了最近的 \(ChatContext.maxReferences + 1) 篇") }
    }

    /// 几篇论文一起问：在第一篇的对话里参考其余的。已有的对话收进“其他对话”，不会混在一起
    func chatAcross(_ ids: [String]) {
        guard let first = ids.first, paper(first) != nil else { return }
        let session = chatSession(for: first), rest = Array(ids.dropFirst())
        if !session.isResponding, Set(session.activeRefs.map(\.id)) != Set(rest) {
            session.startNew()
            session.clearRefs()
            session.addRefs(rest)
        }
        activateTab(first)
        readerSession(for: first).ask(.tab(.chat))
    }
}
