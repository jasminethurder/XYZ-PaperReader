import SwiftUI
import PaperCore

// MARK: - 中间栏：一个方向的精选列表

struct TopicFeedView: View {
    @Environment(AppModel.self) private var model
    let topicId: String
    @State private var showWarnings = false

    var body: some View {
        @Bindable var radar = model.radar
        if let topic = radar.topic(topicId) {
            let st = radar.state(topicId)
            VStack(spacing: 0) {
                header(topic, st)
                Divider()
                Picker("", selection: $radar.tab) {
                    ForEach(RadarTab.allCases) { t in Text("\(t.label) \(count(st, t))").tag(t) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                list(topic, st)
            }
            .background(Palette.paper.ignoresSafeArea())
            .navigationTitle(topic.name)
            .onChange(of: radar.selectedItem) { _, id in
                if let id { radar.markSeen(id, in: topicId) }
            }
        } else {
            ContentUnavailableView("这个方向已删除", systemImage: "scope")
        }
    }

    func count(_ st: TopicState, _ tab: RadarTab) -> Int { items(st, tab).count }

    /// “刚刚” / “3 小时前”（刚写入的时间可能比现在晚一点点，不显示成“0 秒后”）
    static func ago(_ d: Date) -> String {
        Date().timeIntervalSince(d) < 60 ? "刚刚" : d.relativeString
    }

    func items(_ st: TopicState, _ tab: RadarTab) -> [RadarItem] {
        switch tab {
        case .picks: return st.items.filter { $0.status == .new }
        case .later: return st.items.filter { $0.status == .later }
        case .done: return st.items.filter { $0.status == .added || $0.status == .dismissed }
        }
    }

    @ViewBuilder
    func header(_ topic: ResearchTopic, _ st: TopicState) -> some View {
        let radar = model.radar
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: topic.icon).font(.system(size: 15)).foregroundStyle(Palette.accent)
                Text(topic.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer()
                Menu {
                    Button("编辑方向…") { radar.edit(topicId) }
                    if radar.followed(topic) != nil {
                        Button("不再和文件夹同步") { radar.unfollow(topicId) }
                    } else {
                        Menu("和文件夹同步") {
                            ForEach(model.index.folderTree()) { r in Button(model.index.folderPath(r.id)) { radar.follow(topicId, folder: r.id) } }
                        }
                        .disabled(model.index.collections.isEmpty)
                    }
                    Button("只按规则搜索（不用 AI）") { radar.refresh(topicId, useAI: false) }
                        .disabled(radar.running[topicId] != nil)
                    Divider()
                    Button("删除这个方向", role: .destructive) { radar.delete(topicId) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")
            }
            if let c = radar.followed(topic) {
                Button { model.sidebar = .collection(c.id) } label: {
                    Label("和文件夹同步 · \(radar.libraryPapers(topic).count) 篇", systemImage: "folder")
                        .font(.system(size: 11)).foregroundStyle(Palette.accent).lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("\(model.index.folderPath(c.id))\n按这个文件夹里的论文来找新论文。文件夹里加了新论文，关键词会跟着补充；从这里加入的论文直接放进去。点击打开文件夹")
            }
            if !topic.focus.isEmpty {
                Text(topic.focus).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    .help(topic.focus)
            }
            HStack(spacing: 8) {
                if let stage = radar.running[topicId] {
                    ProgressView().controlSize(.small)
                    Text(stage).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("取消") { radar.cancel(topicId) }.controlSize(.small)
                } else {
                    Button {
                        radar.refresh(topicId)
                    } label: {
                        Label("搜索近期精选", systemImage: "sparkle.magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .fixedSize()
                    .help(model.codexState.isReady
                          ? "从 arXiv、Hugging Face 和官方博客找最近 \(topic.days) 天的内容，由 Codex 挑出最值得读的 \(topic.picks) 条"
                          : "从 arXiv、Hugging Face 和官方博客找最近 \(topic.days) 天的内容并按规则排序（装好 Codex 后由 AI 挑选）")
                    Spacer(minLength: 0)
                }
            }
            if let last = st.lastRun, radar.running[topicId] == nil {
                Text(([Self.ago(last) + "更新", st.lastRunAI ? "AI 精选" : "规则排序"] + (st.stats.map { [$0] } ?? [])).joined(separator: " · "))
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(3)
            }
            if !st.warnings.isEmpty, radar.running[topicId] == nil {
                Button {
                    showWarnings.toggle()
                } label: {
                    Label(st.warnings.count == 1 ? st.warnings[0] : "\(st.warnings.count) 个提示", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .lineLimit(showWarnings ? nil : 1)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showWarnings, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(st.warnings, id: \.self) { Text($0).font(.system(size: 12)).textSelection(.enabled) }
                        if st.warnings.contains(where: { $0.contains("代理") || $0.contains("超时") }) {
                            Text("在 设置 → 网络 里可以配置代理。").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .frame(width: 380, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    func list(_ topic: ResearchTopic, _ st: TopicState) -> some View {
        @Bindable var radar = model.radar
        let shown = items(st, radar.tab)
        let first = st.lastRun == nil && radar.running[topic.id] != nil
        if shown.isEmpty {
            Spacer()
            switch radar.tab {
            case .picks:
                ContentUnavailableView {
                    Label(first ? "正在找新论文" : st.lastRun == nil ? "还没有搜索过" : "推荐都处理完了", systemImage: "sparkle.magnifyingglass")
                } description: {
                    Text(first ? "第一次要几分钟，可以先去看别的，找完会提示。" : st.lastRun == nil ? "点上面的「搜索近期精选」，找最近 \(topic.days) 天值得读的论文、官方博客和新模型。" : "可以再搜索一次，或者看看「稍后读」。")
                }
            case .later:
                ContentUnavailableView("没有稍后读的内容", systemImage: "clock", description: Text("在推荐上右键或左滑，选「稍后读」。"))
            case .done:
                ContentUnavailableView("还没有处理过", systemImage: "tray", description: Text("加入文献库或标记为不感兴趣的内容会出现在这里。"))
            }
            Spacer()
        } else {
            List(selection: $radar.selectedItem) {
                if radar.tab == .picks, let overview = st.overview {
                    Section {
                        Text(overview).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                            .padding(.vertical, 2)
                    } header: {
                        Label("近期动态", systemImage: "text.quote")
                    }
                }
                let others = shown.filter { $0.kind != .paper }
                let papers = shown.filter { $0.kind == .paper }
                if radar.tab == .picks && !others.isEmpty && !papers.isEmpty {
                    Section("官方动态与新模型") { rows(others) }
                    Section("论文") { rows(papers) }
                } else {
                    rows(shown)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    func rows(_ list: [RadarItem]) -> some View {
        ForEach(list) { it in
            RadarItemRow(item: it)
                .tag(it.id)
                .contextMenu { RadarItemMenu(item: it, topicId: topicId) }
                .swipeActions(edge: .trailing) {
                    if it.status != .dismissed {
                        Button("不感兴趣") { model.radar.setStatus(.dismissed, it.id, in: topicId) }.tint(.gray)
                    }
                    if it.status == .new {
                        Button("稍后读") { model.radar.setStatus(.later, it.id, in: topicId) }.tint(.orange)
                    }
                }
        }
    }
}

struct RadarItemRow: View {
    let item: RadarItem

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Circle().fill(Palette.accent).frame(width: 6, height: 6)
                    .opacity(item.seen || item.status != .new ? 0 : 1)
                Text(title: item.titleZh ?? item.title)
                    .font(.title(13.5))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let s = item.aiScore { ScoreDots(score: s) }
            }
            if item.titleZh != nil {
                Text(item.title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 11)
            }
            if let t = item.tldr {
                Text(t).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.8)).lineLimit(3).padding(.leading, 11)
            } else if !item.summary.isEmpty {
                Text(item.summary).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(2).padding(.leading, 11)
            }
            ViewThatFits(in: .horizontal) {
                meta(full: true)
                meta(full: false)
            }
            .padding(.leading, 11)
        }
        .padding(.vertical, 3)
    }

    func meta(full: Bool) -> some View {
        HStack(spacing: 5) {
            Chip(text: item.kind.label, color: item.kind == .paper ? Palette.accent : (item.kind == .model ? .purple : .teal), symbol: item.kind.symbol)
            if let v = item.venue { VenueChip(venue: v, showNote: full) }
            if item.status == .added { Chip(text: "已加入", color: .green, symbol: "checkmark") }
            if item.status == .later { Chip(text: "稍后读", color: .orange, symbol: "clock") }
            if item.status == .dismissed { Chip(text: "不感兴趣", color: .secondary) }
            if let up = item.upvotes, up > 0 {
                Label("\(up)", systemImage: "hand.thumbsup").font(.system(size: 10.5)).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            }
            if let d = item.date { Text(d.shortString).font(.system(size: 10.5)).foregroundStyle(.secondary) }
            if full { Text(item.source).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1) }
        }
    }
}

/// AI 打分：五个小圆点
struct ScoreDots: View {
    let score: Int
    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(1...5, id: \.self) { i in
                Circle().fill(i <= score ? Color.orange : Color.secondary.opacity(0.2)).frame(width: 4.5, height: 4.5)
            }
        }
        .help("AI 推荐度 \(score)/5")
    }
}

struct RadarItemMenu: View {
    @Environment(AppModel.self) private var model
    let item: RadarItem
    let topicId: String

    var body: some View {
        let radar = model.radar
        if let pid = item.paperId, model.paper(pid) != nil {
            Button("在文献库中打开") { radar.openPaper(pid) }
        } else {
            Button("加入文献库") { radar.addToLibrary(item.id, in: topicId) }
            Button("加入并翻译") { radar.addToLibrary(item.id, in: topicId, translate: true) }
        }
        Divider()
        if item.status != .later { Button("稍后读") { radar.setStatus(.later, item.id, in: topicId) } }
        if item.status != .new { Button("放回推荐") { radar.setStatus(.new, item.id, in: topicId) } }
        if item.status != .dismissed { Button("不感兴趣") { radar.setStatus(.dismissed, item.id, in: topicId) } }
        Divider()
        Button("在浏览器中打开") { if let u = URL(string: item.url) { NSWorkspace.shared.open(u) } }
        Button("复制链接") { copyToPasteboard(item.url) }
    }
}

// MARK: - 右栏：条目详情或领域综述

struct TopicDetailView: View {
    @Environment(AppModel.self) private var model
    let topicId: String

    var body: some View {
        let radar = model.radar
        Group {
            if let id = radar.selectedItem, let it = radar.item(id, in: topicId) {
                RadarItemDetail(item: it, topicId: topicId)
                    .id(it.id)
            } else if let t = radar.topic(topicId) {
                TopicOverview(topic: t)
            } else {
                HomeView()
            }
        }
        .background(Palette.paper.ignoresSafeArea())
    }
}

struct RadarItemDetail: View {
    @Environment(AppModel.self) private var model
    let item: RadarItem
    let topicId: String

    var body: some View {
        let radar = model.radar
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Chip(text: item.kind.label, color: item.kind == .paper ? Palette.accent : (item.kind == .model ? .purple : .teal), symbol: item.kind.symbol)
                    if let v = item.venue { VenueChip(venue: v) }
                    Text(item.source).font(.system(size: 12)).foregroundStyle(.secondary)
                    if let d = item.date { Text("· \(d.shortString)").font(.system(size: 12)).foregroundStyle(.secondary) }
                    if let up = item.upvotes, up > 0 {
                        Label("\(up)", systemImage: "hand.thumbsup").font(.system(size: 12)).foregroundStyle(.secondary)
                            .help(item.kind == .model ? "Hugging Face 上的点赞数" : "Hugging Face 每日论文的点赞数")
                    }
                    if let org = item.org, item.kind == .paper { Text("· \(org)").font(.system(size: 12)).foregroundStyle(.secondary) }
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(title: item.titleZh ?? item.title).font(.title(21)).textSelection(.enabled)
                    if item.titleZh != nil {
                        Text(item.title).font(.system(size: 14)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if !item.authors.isEmpty {
                        Text(item.authors.prefix(14).joined(separator: ", ") + (item.authors.count > 14 ? " 等 \(item.authors.count) 人" : ""))
                            .font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                actions
                if item.tldr != nil || item.reason != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        if let t = item.tldr {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "bolt.fill").foregroundStyle(.orange).font(.system(size: 11))
                                Text(t).font(.system(size: 13)).textSelection(.enabled)
                            }
                        }
                        if let r = item.reason {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: item.aiScore == nil ? "line.3.horizontal.decrease" : "hand.point.right.fill")
                                    .foregroundStyle(Palette.accent).font(.system(size: 11))
                                Text(item.aiScore == nil ? r : "推荐理由：\(r)").font(.system(size: 12.5)).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        if let s = item.aiScore {
                            HStack(spacing: 6) {
                                ScoreDots(score: s)
                                Text("AI 推荐度 \(s)/5").font(.system(size: 11)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                }
                if !item.summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SectionHeader(title: item.kind == .paper ? "摘要" : "简介")
                            if radar.translating.contains(item.id) {
                                ProgressView().controlSize(.small)
                            } else if item.summaryZh == nil && item.kind != .model {
                                Button("翻译") { radar.translateSummary(item.id, in: topicId) }
                                    .controlSize(.small)
                                    .disabled(!model.codexState.isReady)
                                    .help(model.codexState.isReady ? "用 Codex 翻译成中文" : "需要 Codex")
                            }
                        }
                        if let zh = item.summaryZh {
                            Text(zh).font(.system(size: 13.5)).lineSpacing(3).textSelection(.enabled)
                        }
                        Text(item.summary).font(.system(size: item.summaryZh == nil ? 13.5 : 12)).lineSpacing(3)
                            .foregroundStyle(item.summaryZh == nil ? .primary : .secondary)
                            .textSelection(.enabled)
                    }
                }
                if !item.matched.isEmpty {
                    HStack(spacing: 5) {
                        Text("怎么找到的").font(.system(size: 11)).foregroundStyle(.tertiary)
                        ForEach(item.matched.prefix(8), id: \.self) { Chip(text: $0) }
                    }
                }
                Text(item.url).font(.system(size: 11)).foregroundStyle(.tertiary).textSelection(.enabled)
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    var actions: some View {
        let radar = model.radar
        HStack(spacing: 8) {
            if let pid = item.paperId, model.paper(pid) != nil {
                Button {
                    radar.openPaper(pid)
                } label: {
                    Label("在文献库中打开", systemImage: "arrow.right.circle")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    radar.addToLibrary(item.id, in: topicId)
                } label: {
                    Label("加入文献库", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .help(item.arxivId != nil ? "下载 arXiv 论文（PDF 与 LaTeX 源码）" : "按网页导入")
                Button {
                    radar.addToLibrary(item.id, in: topicId, translate: true)
                } label: {
                    Label("加入并翻译", systemImage: "character.bubble")
                }
                .disabled(!model.codexState.isReady)
            }
            if item.status == .new {
                Button { radar.setStatus(.later, item.id, in: topicId) } label: { Label("稍后读", systemImage: "clock") }
            } else if item.status != .added {
                Button { radar.setStatus(.new, item.id, in: topicId) } label: { Label("放回推荐", systemImage: "arrow.uturn.backward") }
            }
            if item.status != .dismissed && item.status != .added {
                Button { radar.setStatus(.dismissed, item.id, in: topicId) } label: { Label("不感兴趣", systemImage: "hand.thumbsdown") }
            }
            Button {
                if let u = URL(string: item.url) { NSWorkspace.shared.open(u) }
            } label: {
                Image(systemName: "safari")
            }
            .help("在浏览器中打开")
        }
        .controlSize(.regular)
    }
}

/// 没有选中条目时：这个方向的综述和文献库概况
struct TopicOverview: View {
    @Environment(AppModel.self) private var model
    let topic: ResearchTopic
    @State private var showPapers = false

    var body: some View {
        let radar = model.radar
        let st = radar.state(topic.id)
        let papers = radar.libraryPapers(topic)
        let live = radar.liveSummary[topic.id]
        let markdown = (live?.isEmpty == false ? live : nil) ?? st.summary
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("领域综述").font(.system(size: 18, weight: .semibold))
                    if let d = st.summaryAt, live == nil { Text("\(TopicFeedView.ago(d))生成").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    Spacer()
                    if radar.summarizing.contains(topic.id) {
                        ProgressView().controlSize(.small)
                        Text("Codex 正在写…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Button("停止") { radar.cancelSummary(topic.id) }.controlSize(.small)
                    } else {
                        Button {
                            radar.summarize(topic.id)
                        } label: {
                            Label(st.summary == nil ? "生成综述" : "重新生成", systemImage: "text.badge.star")
                        }
                        .disabled(!model.codexState.isReady)
                        .help(model.codexState.isReady ? "根据文献库里这个方向的论文和最近的精选，让 Codex 梳理技术路线、最新进展和你的阅读空白" : "需要 Codex")
                    }
                }
                HStack(spacing: 10) {
                    stat("\(papers.count)", "库内论文")
                    stat("\(papers.filter { $0.status == .finished }.count)", "已读")
                    stat("\(papers.filter { $0.status == .unread }.count)", "待读")
                    stat("\(st.items.filter { $0.status == .new }.count)", "推荐")
                    stat("\(st.items.filter { $0.status == .later }.count)", "稍后读")
                    Spacer()
                    if !papers.isEmpty {
                        Button(showPapers ? "收起" : "库内论文") { showPapers.toggle() }.controlSize(.small)
                    }
                }
                if showPapers {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(papers.sorted { $0.addedAt > $1.addedAt }.prefix(60)) { p in
                                Button {
                                    radar.openPaper(p.id)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: p.status.symbol).font(.system(size: 9)).foregroundStyle(.secondary)
                                        Text(p.displayTitle).font(.system(size: 12)).lineLimit(1)
                                        Spacer()
                                        if let y = p.year { Text(String(y)).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            Divider()
            if let markdown, !markdown.isEmpty {
                MarkdownWebView(markdown: markdown, streaming: live != nil, fontSize: 14)
            } else {
                ContentUnavailableView {
                    Label("还没有综述", systemImage: "text.badge.star")
                } description: {
                    Text(model.codexState.isReady
                         ? "点「生成综述」，Codex 会结合你文献库里这个方向的 \(papers.count) 篇论文和最近的精选，梳理主要技术路线、最新进展、你的阅读覆盖情况和接下来值得读的工作。建议先搜索一次近期精选。"
                         : "生成综述需要 Codex。没有 Codex 时也可以搜索近期精选（按规则排序）。")
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit())
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .frame(minWidth: 44)
    }
}

// MARK: - 编辑方向

struct TopicEditor: View {
    @State var topic: ResearchTopic
    let isNew: Bool
    var onSave: (ResearchTopic) -> Void
    @Environment(\.dismiss) private var dismiss
    enum FolderChoice: Hashable { case none, new, existing(String) }
    @State private var folderChoice = FolderChoice.none
    @State private var follow = false
    @State private var similar = true
    @State private var keywordsText = ""
    @State private var excludesText = ""
    @State private var categoriesText = ""
    @Environment(AppModel.self) private var model
    static let icons = TopicDraft.icons

    /// 新建方向时最上面的一栏：写一句话，由 Codex 把下面各项填好
    @ViewBuilder
    private var describeSection: some View {
        @Bindable var radar = model.radar
        Section {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $radar.draftText)
                    .font(.system(size: 13))
                    .frame(height: 50)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                    .disabled(radar.draftRunning)
                if radar.draftText.isEmpty {
                    Text(isNew ? "例如：我做蛋白质结构预测，关心扩散模型和 AlphaFold 之后的新方法，不关心小分子药物"
                               : "例如：这个方向现在统一叫 RUA（robot-use agent），把名称和关键词更新一下")
                        .font(.system(size: 13)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .allowsHitTesting(false)
                }
            }
            HStack(spacing: 8) {
                if radar.draftRunning {
                    Button("停止") { radar.cancelDraft() }
                    ProgressView().controlSize(.small)
                    Text("Codex 正在整理，一般不到半分钟…").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Button(isNew ? (radar.draftResult == nil ? "生成" : "重新生成") : "修改") {
                        if isNew {
                            radar.startDraft()
                        } else {
                            // 以窗口里现在的内容为准（可能已经手动改过还没保存）
                            commit()
                            radar.startDraft(revising: topic)
                        }
                    }
                    .disabled(radar.draftText.trimmingCharacters(in: .whitespacesAndNewlines).count < 4 || !model.codexState.isReady)
                    if !model.codexState.isReady {
                        Text(model.codexNeedsLogin ? "Codex 还没有登录，先手动填写，或到 设置 → Codex 登录" : "Codex 还没有连接，先手动填写，或到 设置 → Codex 检查")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if let note = radar.draftNote {
                        Label(note, systemImage: radar.draftFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(radar.draftFailed ? .orange : .green)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(isNew ? "写清楚关心什么、不关心什么，下面各项会自动填好，之后还可以改。"
                                   : "说说想怎么改：换名称、加新术语、不再关心什么。没提到的内容不会动，改完点保存才生效。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            if !isNew, !radar.draftRunning, !radar.draftChanges.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(radar.draftChanges, id: \.self) { line in
                        Text("· " + line).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
        } header: {
            Text(isNew ? "用一句话描述" : "用一句话修改")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                describeSection
                Section {
                    TextField("名称", text: $topic.name, prompt: Text("例如：VLA / 世界动作模型"))
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28)), count: 9), alignment: .leading, spacing: 6) {
                        ForEach(Self.icons, id: \.self) { icon in
                            Image(systemName: icon)
                                .frame(width: 26, height: 26)
                                .background(topic.icon == icon ? Palette.accent.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(Palette.accent)
                                .onTapGesture { topic.icon = icon }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("关注点").font(.system(size: 12))
                        TextEditor(text: $topic.focus)
                            .font(.system(size: 12))
                            .frame(height: 60)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                        Text("用一两句话写清楚你关心什么，AI 精选和综述都按它来判断。").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Picker("文献库文件夹", selection: $folderChoice) {
                        Text("不对应").tag(FolderChoice.none)
                        let name = topic.name.trimmingCharacters(in: .whitespaces)
                        // 已经有同名文件夹时，保存时直接用它
                        Text(name.isEmpty ? "新建同名文件夹" : model.index.findFolder([name]) == nil ? "新建「\(name)」" : "已有的「\(name)」").tag(FolderChoice.new)
                        ForEach(model.index.folderTree()) { r in Text(model.index.folderPath(r.id)).tag(FolderChoice.existing(r.id)) }
                    }
                    Text("从这个方向加入的论文直接放进这个文件夹，文件夹里的论文也都算这个方向的。新建时会从库里收入相关的论文。").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if folderChoice != .none {
                    Section("和文件夹同步") {
                        Toggle("按文件夹里的论文来追踪", isOn: $follow)
                        Text("方向和文件夹算同一个领域：名称用文件夹的，在哪边改另一边都跟着改；文件夹里的论文变多了，关键词会自动补充（你删掉的不会加回来），挑选时按文件夹的说明判断收不收。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        if follow {
                            Toggle("找和文件夹里的论文相似的新论文", isOn: $similar)
                            Text("不看关键词，按内容和引用关系找。只把公开论文的 arXiv 编号发给 Semantic Scholar，不发标题和内容；本地导入的论文不会用到。")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("关键词") {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: $keywordsText)
                            .font(.system(size: 12))
                            .frame(height: 64)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                        Text("用逗号或换行分隔。标题或摘要里出现就算相关；连字符和空格等价，复数也能匹配。").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    TextField("排除词", text: $excludesText, prompt: Text("出现就不推荐，例如 autonomous driving"))
                }
                Section("来源") {
                    Toggle("arXiv", isOn: $topic.useArxiv)
                    if topic.useArxiv {
                        TextField("分类", text: $categoriesText, prompt: Text("cs.RO, cs.AI（留空表示不限）"))
                        TextField("自定义查询", text: $topic.arxivQuery, prompt: Text("留空则由关键词生成"), axis: .vertical)
                            .lineLimit(1...3)
                            .font(.system(size: 12))
                        if let q = previewQuery, topic.arxivQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                            Text(q).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(3).textSelection(.enabled)
                        }
                    }
                    Toggle("Hugging Face 每日论文（社区精选，带点赞数）", isOn: $topic.useHFDaily)
                    ForEach($topic.sources) { $s in
                        HStack(spacing: 6) {
                            Toggle("", isOn: $s.enabled).labelsHidden().toggleStyle(.checkbox)
                            Picker("", selection: $s.kind) {
                                ForEach(TopicSource.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 112)
                            TextField("", text: $s.value, prompt: Text(s.kind.placeholder))
                                .font(.system(size: 12))
                            TextField("", text: $s.name, prompt: Text("名称"))
                                .font(.system(size: 12))
                                .frame(width: 110)
                            Button {
                                topic.sources.removeAll { $0.id == s.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Menu("添加来源") {
                        ForEach(TopicSource.Kind.allCases, id: \.self) { k in
                            Button(k.label) { topic.sources.append(TopicSource(kind: k, value: "", name: "")) }
                        }
                    }
                    .fixedSize()
                    Text("RSS：官方博客的订阅地址。HF 新模型：Hugging Face 上的机构名（如 deepseek-ai、moonshotai）。新闻列表网页：没有 RSS 的新闻页（如 anthropic.com/news），只推荐新出现的文章。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Section("精选") {
                    Toggle("让 Codex 也联网搜一遍论文", isOn: $topic.codexSearch)
                    Text("关键词只能找到用词一样的论文；Codex 按关注点的意思去找，还能找到换了说法的。每次多用一两分钟和一些额度。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Stepper("只看最近 \(topic.days) 天", value: $topic.days, in: 1...90)
                    Stepper("每次精选 \(topic.picks) 条", value: $topic.picks, in: 3...40)
                    Toggle("AI 精选和综述时联网搜索补充", isOn: $topic.webSearch)
                    Text("适合大模型这类常在官网发布、没有论文的方向（例如新模型发布）。会多花一些 Codex 额度和时间。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let d = ResearchTopic.defaults.first(where: { $0.id == topic.id }) {
                    Button("恢复默认设置") { load(d) }
                }
                Spacer()
                Button("取消") { model.radar.cancelDraft(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "添加" : "保存") {
                    commit()
                    switch folderChoice {
                    case .none: topic.folderId = nil
                    case .existing(let f): topic.folderId = f
                    case .new: topic.folderId = model.folderForTopic(topic)
                    }
                    if topic.folderId != nil, follow {
                        // 新建的方向刚按描述填好，等文件夹里的论文多起来再重新归纳
                        var link = topic.link ?? (isNew ? FolderLink(about: model.radar.folder(of: topic)?.about ?? "", focus: topic.focus) : FolderLink())
                        link.similar = similar
                        topic.link = link
                    } else {
                        topic.link = nil
                    }
                    onSave(topic)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(topic.name.trimmingCharacters(in: .whitespaces).isEmpty || model.radar.draftRunning)
            }
            .padding(14)
        }
        .frame(width: 620, height: 680)
        .onAppear {
            load(topic)
            if let f = topic.folderId, model.index.collections.contains(where: { $0.id == f }) { folderChoice = .existing(f) } else if isNew { folderChoice = .new }
            follow = topic.link != nil || isNew
            similar = topic.link?.similar ?? true
        }
        .onChange(of: model.radar.draftSerial) { _, _ in
            if let t = model.radar.draftResult { load(t) }
        }
    }

    var previewQuery: String? {
        var t = topic
        t.keywords = Self.split(keywordsText)
        t.arxivCategories = Self.split(categoriesText)
        return t.arxivSearchQuery
    }

    func load(_ t: ResearchTopic) {
        let id = topic.id, folder = topic.folderId, link = topic.link
        topic = t
        topic.id = id
        topic.folderId = folder
        topic.link = link
        keywordsText = t.keywords.joined(separator: ", ")
        excludesText = t.excludes.joined(separator: ", ")
        categoriesText = t.arxivCategories.joined(separator: ", ")
    }

    func commit() {
        topic.name = topic.name.trimmingCharacters(in: .whitespacesAndNewlines)
        topic.focus = topic.focus.trimmingCharacters(in: .whitespacesAndNewlines)
        topic.keywords = Self.split(keywordsText)
        topic.excludes = Self.split(excludesText)
        topic.arxivCategories = Self.split(categoriesText)
        topic.arxivQuery = topic.arxivQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        topic.sources = topic.sources.map { s in
            var s = s
            s.value = s.value.trimmingCharacters(in: .whitespacesAndNewlines)
            s.name = s.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return s
        }.filter { !$0.value.isEmpty }
    }

    static func split(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" || $0 == "、" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - 侧边栏的一行

struct TopicSidebarRow: View {
    @Environment(AppModel.self) private var model
    let topic: ResearchTopic

    var body: some View {
        let radar = model.radar
        let running = radar.running[topic.id] != nil
        let unseen = radar.unseen(topic.id)
        HStack(spacing: 4) {
            Label(topic.name, systemImage: topic.icon)
            Spacer(minLength: 2)
            if running {
                ProgressView().controlSize(.mini)
            }
        }
        .badge(running ? 0 : unseen)
        .help(topic.focus.isEmpty ? topic.name : topic.focus)
        .contextMenu {
            Button("搜索近期精选") { radar.refresh(topic.id) }.disabled(running)
            Button("编辑…") { radar.edit(topic.id) }
            Divider()
            Button("删除", role: .destructive) { radar.delete(topic.id) }
        }
    }
}
