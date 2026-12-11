import SwiftUI
import PaperCore

/// 信息面板里的“发表”：会议 / 期刊、等级、被引次数、其他版本
struct VenueSection: View {
    @Environment(AppModel.self) private var model
    let paper: Paper
    @State private var editing = false

    var body: some View {
        let busy = model.venueBusy.contains(paper.id)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionHeader(title: "发表")
                if busy {
                    ProgressView().controlSize(.small)
                } else if paper.origin != .web {
                    Button { model.refreshVenue(paper.id) } label: { Image(systemName: "arrow.clockwise") }
                        .help("重新查询会议、期刊和被引次数")
                }
                Button { editing = true } label: { Image(systemName: "pencil") }
                    .help("手动填写")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            if let v = paper.venue {
                HStack(alignment: .top, spacing: 12) {
                    SealStamp(venue: v, size: 52)
                        .modifier(StampIn(delay: 0.12))
                        .id(v.label)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(v.name).font(.title(13.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        FlowLayout(spacing: 5) {
                            VenueChip(venue: v)
                            if v.ccf != nil { Chip(text: "CCF \(v.ccf ?? "") 类", color: Palette.seal) }
                            if v.kind == .workshop { Chip(text: "Workshop") }
                        }
                        if let d = details(v) { Text(d).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled) }
                        Text("来自\(v.source.label)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
            } else {
                Label(paper.publication?.manual == true ? "已手动标为预印本" : paper.origin == .web ? "网页文章" : "没有查到正式出处，按预印本显示", systemImage: "doc")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if let n = paper.publication?.citations {
                HStack(spacing: 5) {
                    Image(systemName: "quote.closing").font(.system(size: 10))
                    Text("被引 \(n.formatted()) 次").monospacedDigit()
                        .contentTransition(.numericText())
                    if let d = paper.publication?.checkedAt { Text("· \(d.relativeString)查询").foregroundStyle(.tertiary) }
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .help("OpenAlex 或 Crossref 的统计，通常比 Google Scholar 少")
            }
            if let u = link {
                Button { NSWorkspace.shared.open(u) } label: { Label(paper.venue?.doi.map { "doi:" + $0 } ?? "发表页面", systemImage: "link").lineLimit(1).truncationMode(.middle) }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
            }
            let others = paper.publication?.others ?? []
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("其他版本").font(.system(size: 11)).foregroundStyle(.tertiary)
                    ForEach(others, id: \.self) { o in
                        HStack(spacing: 6) {
                            VenueChip(venue: o)
                            Text(o.source.label).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                            Button("设为主要出处") { withAnimation(Motion.glide) { model.promoteVenue(paper.id, o) } }.buttonStyle(.link).font(.system(size: 10.5))
                        }
                    }
                }
            }
            if let d = paper.publication?.searchedAt {
                Label("已检索 · \(d.relativeString)", systemImage: "checkmark.seal")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .help("OpenAlex、Crossref、OpenReview 都查过。一键检索默认跳过检索过的论文")
            } else if paper.isInVenueSearch(.unsearched) {
                Label("还没有检索过", systemImage: "seal")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .help("只自动问过 OpenAlex。点上面的刷新，或者用菜单里的“检索会议和期刊”把所有来源查一遍")
            }
            // 网页论文的备注是站点名，不是 arXiv 备注
            if paper.origin != .web, let c = paper.comment { note("arXiv 备注", c) }
            if let j = paper.journalRef { note("期刊引用", j) }
        }
        .animation(Motion.appear, value: paper.publication)
        .sheet(isPresented: $editing) { VenueEditor(paper: paper).environment(model) }
    }

    private var link: URL? {
        guard let v = paper.venue else { return nil }
        if let d = v.doi { return URL(string: "https://doi.org/" + (d.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? d)) }
        return v.url.flatMap(URL.init)
    }

    private func details(_ v: Venue) -> String? {
        let s = [v.volume.map { "第 \($0) 卷" }, v.issue.map { "第 \($0) 期" }, v.pages.map { "第 \($0) 页" }].compactMap { $0 }
        return s.isEmpty ? nil : s.joined(separator: " · ")
    }

    private func note(_ k: String, _ v: String) -> some View {
        (Text(k + "：").foregroundStyle(.tertiary) + Text(v).foregroundStyle(.secondary))
            .font(.system(size: 11)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// 手动填写会议 / 期刊
struct VenueEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let paper: Paper
    @State private var short: String
    @State private var name: String
    @State private var kind: Venue.Kind
    @State private var year: String
    @State private var note: String
    @FocusState private var focused: Bool

    init(paper: Paper) {
        self.paper = paper
        let v = paper.venue
        _short = State(initialValue: v?.short ?? "")
        _name = State(initialValue: v.flatMap { $0.name == $0.short ? nil : $0.name } ?? "")
        _kind = State(initialValue: v?.kind ?? .conference)
        _year = State(initialValue: (v?.year ?? paper.year).map(String.init) ?? "")
        _note = State(initialValue: v?.note ?? "")
    }

    private var trimmed: String { short.trimmingCharacters(in: .whitespaces) }

    /// 对照表里的候选
    private var hints: [VenueTable.Entry] {
        guard trimmed.count >= 2, VenueTable.entry(short: trimmed)?.name != name else { return [] }
        return VenueTable.suggest(trimmed, limit: 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("会议或期刊").font(.title(17))
            Text(paper.displayTitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("简称").foregroundStyle(.secondary)
                    TextField("例如 CVPR、RA-L", text: $short).focused($focused).onSubmit(save)
                }
                if !hints.isEmpty {
                    GridRow(alignment: .top) {
                        Color.clear.frame(width: 1, height: 1)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(hints, id: \.self) { e in
                                Button { pick(e) } label: {
                                    HStack(spacing: 6) {
                                        if let c = e.ccf { CCFMark(level: c) } else { Color.clear.frame(width: 12, height: 12) }
                                        Text(e.short).fontWeight(.medium)
                                        Text(e.name).foregroundStyle(.secondary).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .font(.system(size: 11.5))
                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(HoverRowStyle())
                            }
                        }
                    }
                }
                GridRow {
                    Text("全称").foregroundStyle(.secondary)
                    TextField("可以不填", text: $name)
                }
                GridRow {
                    Text("类型").foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        Text("会议").tag(Venue.Kind.conference)
                        Text("期刊").tag(Venue.Kind.journal)
                        Text("Workshop").tag(Venue.Kind.workshop)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("年份").foregroundStyle(.secondary)
                    TextField("", text: $year).frame(width: 80)
                }
                GridRow {
                    Text("备注").foregroundStyle(.secondary)
                    TextField("Oral、Spotlight、Best Paper…可以不填", text: $note)
                }
            }
            .font(.system(size: 12.5))
            HStack {
                Button("按预印本显示") { model.setVenue(paper.id, nil); dismiss() }
                if paper.publication?.manual == true { Button("恢复自动识别") { model.restoreVenue(paper.id); dismiss() } }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 470)
        .onAppear { focused = true }
    }

    private func pick(_ e: VenueTable.Entry) {
        withAnimation(Motion.quick) {
            short = e.short
            name = e.name == e.short ? "" : e.name
            kind = e.kind
        }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        // 只填了简称时补上全称和标准写法
        let e = VenueTable.entry(short: trimmed, name: name.isEmpty ? nil : name)
        let full = name.trimmingCharacters(in: .whitespaces)
        let n = note.trimmingCharacters(in: .whitespaces)
        var v = Venue(short: e?.short ?? trimmed, name: full.isEmpty ? (e?.name ?? trimmed) : full, year: Int(year.trimmingCharacters(in: .whitespaces)), kind: kind, note: n.isEmpty ? nil : n, source: .manual)
        // 卷号、DOI 等如果原来就有，同一出处时保留
        if let old = paper.venue, old.isSameVenue(v) { v = v.filled(from: old) }
        if v.note == old?.note, n.isEmpty { v.note = nil }
        model.setVenue(paper.id, v)
        dismiss()
    }

    private var old: Venue? { paper.venue }
}

/// 列表里一行候选：悬停时有底色
struct HoverRowStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hover ? Palette.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .onHover { hover = $0 }
    }
}
