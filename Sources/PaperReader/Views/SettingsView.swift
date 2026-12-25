import SwiftUI
import PDFKit
import PaperCore

enum SettingsTab: String {
    case general, appearance, sync, codex, translate, typeset, network
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            GeneralSettings().tabItem { Label("通用", systemImage: "gearshape") }.tag(SettingsTab.general)
            AppearanceSettings().tabItem { Label("外观", systemImage: "paintbrush.pointed") }.tag(SettingsTab.appearance)
            SyncSettings().tabItem { Label("同步", systemImage: "arrow.triangle.2.circlepath") }.tag(SettingsTab.sync)
            CodexSettings().tabItem { Label("Codex", systemImage: "cpu") }.tag(SettingsTab.codex)
            TranslateSettings().tabItem { Label("翻译", systemImage: "character.bubble") }.tag(SettingsTab.translate)
            TypesetSettings().tabItem { Label("排版", systemImage: "textformat") }.tag(SettingsTab.typeset)
            NetworkSettings().tabItem { Label("网络", systemImage: "network") }.tag(SettingsTab.network)
        }
        .frame(width: 620, height: 520)
        .environment(model)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("文献库") {
                LabeledContent("位置") {
                    HStack {
                        Text(model.settings.libraryPath).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("更改…") { chooseLibrary() }
                        Button("打开") { NSWorkspace.shared.open(model.settings.libraryURL) }
                    }
                }
                Text("每篇论文一个文件夹（PDF、源码、译文、笔记、标注、对话）。要在多台 Mac 上用同一个文献库，请在「同步」里打开同步，不要把整个文献库放进 iCloud 云盘或网盘：两台 Mac 同时改同一个文件容易丢改动。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if AppPaths.isPrivacyProtected(model.settings.libraryURL) {
                    Label("这个位置受 macOS 隐私保护（文稿/桌面/下载/iCloud/外置磁盘）：首次访问会弹窗请求授权，且本应用未经 Apple 签名，更新后可能需要重新授权。", systemImage: "lock.shield")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                if model.settings.libraryURL.standardizedFileURL != AppPaths.defaultLibraryDirectory.standardizedFileURL {
                    Button("恢复默认位置（~/PaperReader Library）") { model.settings.libraryPath = AppPaths.defaultLibraryDirectory.path }
                        .controlSize(.small)
                }
            }
            Section("添加论文时") {
                Toggle("自动翻译为中文", isOn: $model.settings.autoTranslate)
                Toggle("自动生成 AI 总结", isOn: $model.settings.autoSummarize)
                if model.settings.autoSummarize {
                    Picker("总结类型", selection: $model.settings.autoSummaryKind) {
                        Text("精炼总结（30 秒读懂）").tag("brief")
                        Text("详细精读").tag("detailed")
                        Text("两者都生成").tag("both")
                    }
                }
                Toggle("检测剪贴板中的 arXiv 链接", isOn: $model.settings.watchClipboard)
            }
            Section("自动归类") {
                Toggle("把新论文放进合适的文件夹", isOn: $model.settings.autoFile)
                Toggle("几篇论文自成一派时，新建一个领域", isOn: $model.settings.autoDomains).disabled(!model.settings.autoFile)
                Text("Codex 按标题、摘要和各个文件夹里已有的论文来判断，每次都可以撤销。你自己放好的论文不会动；新领域建在原来的文件夹下面，只会把直接放在那个文件夹里的论文移进去。没有连接 Codex 时按用词相近来归类，拿不准的留在「未归类」。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                LabeledContent("现有的论文") {
                    HStack(spacing: 8) {
                        Button("归类未归类的（\(model.unfiledIds.count) 篇）…") { model.organize = OrganizeRequest(paperIds: model.unfiledIds) }.disabled(model.unfiledIds.isEmpty)
                        Button("通看全库，找新领域…") { model.organize = .discover }.disabled(model.papers.count < 6)
                    }
                }
            }
            Section("会议与期刊") {
                Toggle("自动查询 arXiv 论文的发表信息和被引次数", isOn: $model.settings.lookupVenues)
                Text("先在本机从 arXiv 备注和论文首页识别。新加的 arXiv 论文会把所有来源查一遍：arXiv 编号发给 OpenAlex，没有结果时把标题和第一作者发给 Crossref 和 OpenReview；之后定期只问 OpenAlex，更新被引次数。没有 arXiv 编号或 DOI 的本地论文不会自动查询。CCF 等级按第七版目录（2026）标注，正会长文以外的 Findings、Workshop、短文不标。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                LabeledContent("一键检索") {
                    if let s = model.venueSweep {
                        HStack(spacing: 8) {
                            ProgressView(value: Double(s.done), total: Double(max(s.total, 1))).frame(width: 90)
                            Text("\(s.done) / \(s.total)").monospacedDigit().foregroundStyle(.secondary)
                            Button("停止") { model.stopVenueSearch() }
                        }
                    } else {
                        let fresh = model.venueSearchTargets(.unsearched).count, all = model.venueSearchTargets(.all).count
                        HStack(spacing: 8) {
                            Text(fresh > 0 ? "\(fresh) 篇还没检索过" : all > 0 ? "都检索过了" : "没有可以检索的论文").foregroundStyle(.secondary)
                            Button("检索还没检索过的") { model.searchVenues(.unsearched) }.disabled(fresh == 0)
                            Menu("更多") {
                                Button("重新检索还没有出处的（\(model.venueSearchTargets(.unpublished).count) 篇）") { model.searchVenues(.unpublished) }
                                Button("重新检索全部（\(all) 篇）") { model.searchVenues(.all) }
                            }
                            .fixedSize()
                            .disabled(all == 0)
                        }
                    }
                }
                Text("所有来源都查一遍，查过的论文会记成“已检索”，下次默认跳过。一篇大约 3 秒，可以随时停下。论文被录用常在挂出 arXiv 之后，隔一阵可以对还没有出处的再检索一次。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("阅读") {
                Picker("默认阅读模式", selection: $model.settings.defaultReadingMode) {
                    ForEach(ReadingMode.standard) { Text($0.label).tag($0) }
                }
                Toggle("对照模式同步滚动", isOn: $model.settings.syncScroll)
                Toggle("对照模式点击段落时定位另一侧", isOn: $model.settings.clickToLocate)
                Toggle("对照模式悬停时标出两侧对应段落", isOn: $model.settings.hoverParagraph)
                Toggle("记住每篇论文上次的阅读模式", isOn: $model.settings.rememberMode)
                Toggle("在 PDF 中选中文字后显示工具条", isOn: $model.settings.selectionBar)
                Toggle("在 PDF 中选中文字后自动翻译", isOn: $model.settings.translateOnSelect)
                Picker("PDF 页面颜色", selection: Binding(get: { model.settings.pdfTheme }, set: { model.settings.pdfTheme = $0; model.settings.pdfDarkMode = $0 == .dark })) {
                    ForEach(PDFTheme.allCases) { Text($0.label).tag($0) }
                }
            }
            UpdateSettingsSection()
        }
        .formStyle(.grouped)
    }

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择文献库文件夹（会在其中创建 papers 子目录）"
        if panel.runModal() == .OK, let u = panel.url {
            model.settings.libraryPath = u.path
        }
    }
}

struct SyncSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let sync = model.sync
        let folder = SyncCoordinator.folderURL(model.settings)
        let isDefault = model.settings.syncFolder.trimmingCharacters(in: .whitespaces).isEmpty
        Form {
            Section("在多台 Mac 之间同步") {
                #if DEMO
                Text("演示版不能同步。").foregroundStyle(.secondary)
                #else
                Toggle("同步这个文献库", isOn: $model.settings.syncEnabled)
                #endif
                Text("每台 Mac 都留着一份完整的文献库，同步文件夹里只放用来交换的小文件：论文条目、文件夹、标签、阅读状态和位置、笔记、标注、对话、总结、译文文字。原文 PDF 不同步：在另一台 Mac 上打开一篇 arXiv 论文时，会自动从 arXiv 下载同一个版本。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if !model.settings.syncEnabled {
                    Text("打开之后，这台 Mac 的文献库会和同步文件夹里已有的内容合并，两边的论文都保留。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if AppPaths.isCloudSynced(model.settings.libraryURL) {
                    Label("这个文献库本身放在云盘里。云盘会把整个文献库也传到别的 Mac，和这里的同步叠在一起容易丢改动：建议先在「通用」里把文献库移回本机，再打开同步。", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            Section("同步文件夹") {
                LabeledContent("位置") {
                    HStack {
                        Text(isDefault ? "iCloud 云盘 › Paper Reader" : (folder.path as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("更改…") { chooseFolder() }
                        if sync.isOn { Button("打开") { NSWorkspace.shared.open(folder) } }
                    }
                }
                Text("默认放在 iCloud 云盘里，也可以换成别的会自动同步的文件夹（比如其他网盘）。每台 Mac 都要选同一个文件夹。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if AppPaths.isPrivacyProtected(folder) {
                    Label("第一次访问这个位置时，macOS 会询问是否允许 XYZ PaperReader 访问（iCloud 云盘、文稿、桌面等都是这样）。本应用未经 Apple 签名，更新后可能要再允许一次。", systemImage: "lock.shield")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                if !isDefault {
                    Button("恢复默认位置（iCloud 云盘 › Paper Reader）") { model.settings.syncFolder = "" }
                        .controlSize(.small)
                }
            }
            if model.settings.syncEnabled {
                Section("状态") {
                    // 每半分钟重画一次，“3 分钟前”这样的字不会停在旧的时刻
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        LabeledContent("状态") {
                            HStack(alignment: .firstTextBaseline) {
                                statusLabel(sync)
                                Spacer()
                                Button("立即同步") { sync.syncNow() }.disabled(sync.status == .syncing)
                            }
                        }
                        ForEach(sync.devices) { d in
                            LabeledContent {
                                Text("\(SyncCoordinator.ago(d.updatedAt))\(d.app.isEmpty ? "" : " · 版本 \(d.app)")").foregroundStyle(.secondary)
                            } label: {
                                Label(d.name + (d.id == sync.deviceID ? "（这台 Mac）" : ""), systemImage: d.id == sync.deviceID ? "laptopcomputer" : "laptopcomputer.and.arrow.down")
                            }
                        }
                    }
                }
            }
            Section("需要知道的") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• 同步不是备份。在一台 Mac 上删除论文，其他 Mac 上的那一篇也会移到废纸篓（一次删得多时会先问你）。重要的文献库请另外备份。")
                    Text("• 两台 Mac 都没联网时各自改了同一篇笔记，联网后较新的生效，另一份会存到那篇论文文件夹的「冲突副本」里，不会丢。")
                    Text("• 导入的本地 PDF 和翻译出的中文 PDF 现在还不同步，在另一台 Mac 上能看到条目、笔记和双语对照。")
                    Text("• 设置、Codex 登录和网络代理不同步，每台 Mac 各自设置。")
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    func statusLabel(_ sync: SyncCoordinator) -> some View {
        switch sync.status {
        case .off: Text("未开启").foregroundStyle(.secondary)
        case .idle: Label(sync.statusText, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .syncing: HStack(spacing: 6) { ProgressView().controlSize(.small); Text("正在同步…") }
        case .waiting: Label(sync.statusText, systemImage: "icloud.and.arrow.down").foregroundStyle(.secondary)
        case .failed: Label(sync.statusText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(4)
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择同步文件夹（每台 Mac 都要选同一个，不能放在文献库里面）"
        if panel.runModal() == .OK, let u = panel.url {
            model.settings.syncFolder = AppPaths.lexicalPath(u) == AppPaths.lexicalPath(SyncFolder.defaultRoot) ? "" : u.path
        }
    }
}

struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("界面") {
                Picker("风格", selection: $model.settings.look) { ForEach(Look.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                Text("纸墨：暖白纸面、衬线标题、黛蓝和朱砂。系统原色：系统底色和无衬线标题。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("动效") {
                Picker("强度", selection: $model.settings.motion) { ForEach(MotionLevel.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                Text(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "系统打开了“减弱动态效果”，最多使用“简洁”。" : "简洁：只保留很短的淡入淡出，没有环境动画。窗口看不见或切到别的应用时，环境动画会自动暂停。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("案头与书架") {
                Picker("案头的远山", selection: $model.settings.landscape) { ForEach(LandscapeChoice.allCases) { Text($0.label).tag($0) } }
                Picker("书架封面", selection: $model.settings.pageCovers) {
                    Text("自动生成的书衣").tag(false)
                    Text("论文首页").tag(true)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// 一键检查的结果：结论、每个 codex 一行、该怎么办
struct CodexCheckResult: View {
    @Environment(AppModel.self) private var model
    let check: AppModel.CodexCheck

    private var loggedOut: Bool { model.codexNeedsLogin || (check.report.login == .notLoggedIn && !model.codexState.isReady) }

    /// 一句话结论
    private var verdict: (text: String, ok: Bool) {
        let r = check.report
        if r.candidates.isEmpty { return ("这台 Mac 上没有找到 codex", false) }
        guard let best = r.best else { return ("找到了 codex，但都运行不了", false) }
        if loggedOut { return ("找到了 codex \(best.version ?? "")，但还没有登录", false) }
        if case .ready = model.codexState {
            let n = model.models.count
            return ((check.switched != nil ? "原来的位置用不了，已改用能用的那个。" : "") + "一切正常：已登录，可用模型 \(n) 个", true)
        }
        if case .error(let e) = model.codexState { return ("找到了 codex \(best.version ?? "")，但连接失败：\(e)", false) }
        if case .checking = model.codexState { return ("正在连接 codex \(best.version ?? "")…", false) }
        return ("找到了 codex \(best.version ?? "")，但还没有连上", false)
    }

    private func command(_ c: String) -> some View {
        HStack(spacing: 6) {
            Text(c).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            Button("拷贝") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(c, forType: .string)
            }
            .controlSize(.small)
        }
    }

    var body: some View {
        let r = check.report
        VStack(alignment: .leading, spacing: 8) {
            Label(verdict.text, systemImage: verdict.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(verdict.ok ? .green : .orange)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(r.candidates) { c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: c.works ? "checkmark.circle" : "xmark.circle").foregroundStyle(c.works ? Color.secondary : Color.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(c.version.map { "codex \($0)" } ?? (c.problem ?? "运行不了")).font(.system(size: 12))
                            Text(c.origin).font(.system(size: 11)).foregroundStyle(.secondary)
                            if c.realPath == check.inUse { Text("正在用").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green) }
                            if c.works, c.id == r.best?.id, r.mixedVersions { Text("最新").font(.system(size: 10, weight: .semibold)).foregroundStyle(.blue) }
                        }
                        Text(c.path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(c.path)
                    }
                    Spacer(minLength: 4)
                    if c.works, c.realPath != check.inUse {
                        Button("改用这个") { Task { await model.useCodex(c.path) } }
                            .controlSize(.small)
                            .disabled(!model.jobs.isEmpty)
                            .help(model.jobs.isEmpty ? "把这个位置填进设置，重新连接" : "有任务在进行，等它们结束再换")
                    }
                }
            }
            if r.candidates.isEmpty || r.best == nil {
                Text("先安装 Codex CLI（需要 Node.js），或者安装 ChatGPT 桌面版；装好后再点一次“一键检查”。").font(.system(size: 11)).foregroundStyle(.secondary)
                command("npm install -g @openai/codex")
            }
            if loggedOut || r.best == nil {
                Text("在“终端”里登录一次（用你的 ChatGPT 账号），然后再点“一键检查”。").font(.system(size: 11)).foregroundStyle(.secondary)
                command("codex login")
            }
            if r.mixedVersions, verdict.ok {
                Text("这台 Mac 上有不同版本的 codex。新模型只有新版本才有，想用的话点“改用这个”。").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct CodexSettings: View {
    @Environment(AppModel.self) private var model
    @State private var checking = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("连接") {
                LabeledContent("状态") {
                    HStack {
                        switch model.codexState {
                        case .ready(let v): Label("已连接 · \(v)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        case .checking: ProgressView().controlSize(.small); Text("检查中…")
                        case .missing: Label("未找到 codex", systemImage: "xmark.circle.fill").foregroundStyle(.orange)
                        case .error(let e): Label(model.codexNeedsLogin ? "还没有登录" : e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(3)
                        }
                        Spacer()
                        Button("重新检测") { Task { await ShellEnvironment.shared.load(force: true); await model.refreshCodex() } }
                        Button(model.codexChecking ? "检查中…" : "一键检查") { Task { await model.checkCodex() } }
                            .disabled(model.codexChecking)
                            .help("找出这台 Mac 上所有的 codex，看版本、能不能运行、登录了没有；连不上时自动换到能用的那个")
                    }
                }
                TextField("codex 路径（留空自动检测）", text: $model.settings.codexPath, prompt: Text("自动检测"))
                if let check = model.codexCheck { CodexCheckResult(check: check) }
                if let rl = model.rateLimit {
                    LabeledContent("本周期用量") {
                        HStack {
                            ProgressView(value: min(1, rl.usedPercent / 100)).frame(width: 140)
                            Text("\(Int(rl.usedPercent))%")
                            if let r = rl.resetsAt { Text("· \(r.relativeString)重置").foregroundStyle(.secondary) }
                        }
                    }
                }
                Text("本应用通过本机的 Codex CLI（使用你的 ChatGPT / Codex 订阅）调用模型。其它 Mac 上只需安装 Codex CLI 并运行 codex login 即可使用：\nnpm install -g @openai/codex && codex login")
                    .font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("默认模型") {
                modelPicker("对话", model: $model.settings.chatModel, effort: $model.settings.chatEffort)
                modelPicker("AI 精读", model: $model.settings.summaryModel, effort: $model.settings.summaryEffort)
                modelPicker("翻译", model: $model.settings.translateModel, effort: $model.settings.translateEffort)
                Text("翻译建议使用较低的思考强度（更快、更省额度）；对话和精读可以使用更高强度。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    func modelPicker(_ title: String, model m: Binding<String>, effort: Binding<String>) -> some View {
        let selected = model.models.first { $0.id == m.wrappedValue } ?? model.models.first(where: \.isDefault)
        let efforts = selected?.efforts.isEmpty == false ? selected!.efforts : ["low", "medium", "high"]
        return LabeledContent(title) {
            HStack {
                Picker("", selection: m) {
                    Text("Codex 默认").tag("")
                    ForEach(model.models) { Text($0.displayName).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 180)
                Picker("", selection: effort) {
                    ForEach(efforts, id: \.self) { Text("思考：" + EffortLabel.label($0)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
            }
        }
    }
}

struct TranslateSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("翻译") {
                Stepper("每篇的并发数：\(model.settings.concurrency)", value: $model.settings.concurrency, in: 1...10)
                Text("一篇论文同时进行的翻译请求数。越大越快，但会更快消耗额度。一般论文约 3~6 分钟。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Stepper("同时翻译的论文：\(model.settings.maxConcurrentTranslations) 篇", value: $model.settings.maxConcurrentTranslations, in: 1...6)
                Text("批量翻译或连续添加多篇论文时，超出的会排队依次进行。可在侧边栏底部的任务中心暂停或调整顺序。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("先提取术语表，保证全文译名统一", isOn: $model.settings.useGlossary)
            }
            Section("译文风格（可选）") {
                TextEditor(text: $model.settings.translationStyle)
                    .font(.system(size: 12.5))
                    .frame(height: 90)
                Text("例如：“Transformer、token 保留英文；attention 统一译为注意力；语气更口语化一些”。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct TypesetSettings: View {
    @Environment(AppModel.self) private var model
    @State private var installing = false
    @State private var installStatus = ""
    @State private var fonts: [String] = []

    var body: some View {
        @Bindable var model = model
        Form {
            Section("TeX 环境") {
                LabeledContent("XeLaTeX") { status(model.toolchain.xelatex) }
                LabeledContent("pdfLaTeX") { status(model.toolchain.pdflatex) }
                LabeledContent("Tectonic") {
                    HStack {
                        status(model.toolchain.tectonic)
                        if model.toolchain.tectonic == nil {
                            Button(installing ? "安装中…" : "一键安装") { installTectonic() }.disabled(installing)
                        }
                    }
                }
                if !installStatus.isEmpty { Text(installStatus).font(.system(size: 11)).foregroundStyle(.secondary) }
                Picker("优先使用", selection: $model.settings.preferredEngine) {
                    ForEach(TeXEngine.allCases) { Text($0.label).tag($0) }
                }
                TextField("额外的 PATH 目录（冒号分隔）", text: $model.settings.extraPath, prompt: Text("例如 /usr/local/texlive/2025/bin/universal-darwin"))
                Text("推荐安装 MacTeX（brew install --cask mactex-no-gui）。没有 TeX 时可一键安装 Tectonic（约 30MB，首次编译会自动下载所需宏包）。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            RetypesetSection()
            CJKCheckSection()
            Section("中文字体") {
                fontPicker("正文（宋体）", selection: $model.settings.fontMain, auto: CJKFontSet.detectDefault().main)
                fontPicker("标题（黑体）", selection: $model.settings.fontSans, auto: CJKFontSet.detectDefault().sans)
                fontPicker("强调（楷体）", selection: $model.settings.fontItalic, auto: CJKFontSet.detectDefault().italic ?? "无")
                LabeledContent("行距") {
                    HStack {
                        Slider(value: $model.settings.lineSpread, in: 1.0...1.4, step: 0.05).frame(width: 180)
                        Text(String(format: "%.2f", model.settings.lineSpread)).monospacedDigit()
                    }
                }
                Text("修改字体或行距后，在论文的翻译菜单中选择「仅重新编译中文 PDF」即可生效，无需重新翻译。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            fonts = CJKFontSet.installedCJKFamilies()
            model.toolchain = TeXToolchain.detect()
        }
    }

    @ViewBuilder
    func status(_ path: String?) -> some View {
        if let path {
            Label(path, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        } else {
            Label("未安装", systemImage: "minus.circle").foregroundStyle(.secondary).font(.system(size: 11))
        }
    }

    func fontPicker(_ title: String, selection: Binding<String>, auto: String) -> some View {
        Picker(title, selection: selection) {
            Text("自动（\(auto)）").tag("")
            ForEach(fonts, id: \.self) { Text($0).tag($0) }
        }
    }

    func installTectonic() {
        installing = true
        Task {
            do {
                _ = try await TectonicInstaller.install { s in Task { @MainActor in installStatus = s } }
                model.toolchain = TeXToolchain.detect()
            } catch {
                installStatus = "安装失败：\(error.localizedDescription)"
            }
            installing = false
        }
    }
}

struct NetworkSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("代理（用于下载 arXiv 论文）") {
                Picker("模式", selection: $model.settings.proxyMode) {
                    Text("自动（跟随终端的 HTTPS_PROXY）").tag(ProxyMode.automatic)
                    Text("跟随系统设置").tag(ProxyMode.system)
                    Text("自定义").tag(ProxyMode.custom)
                    Text("直连").tag(ProxyMode.direct)
                }
                if model.settings.proxyMode == .custom {
                    TextField("代理地址", text: $model.settings.customProxy, prompt: Text("http://127.0.0.1:7890 或 socks5://127.0.0.1:7890"))
                }
                LabeledContent("当前生效") { Text(HTTPClient.shared.effectiveProxyDescription).foregroundStyle(.secondary) }
                Text("Codex CLI 会继承你在终端（~/.zshrc）中配置的环境变量，包括代理。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}


/// 旧版本排的中文 PDF，一次全部重排
struct RetypesetSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("已有的中文 PDF") {
            HStack {
                let n = model.outdatedPDFs.count
                if let r = model.retypesetting {
                    ProgressView().controlSize(.small)
                    Text("正在重排 \(r.done + 1)/\(r.total)").foregroundStyle(.secondary)
                    Spacer()
                    Button("停止") { model.stopRetypesetting() }
                } else {
                    Text(n > 0 ? "有 \(n) 篇是旧版本排的，译文不变，只重新编译" : "都是用现在的规则排的").foregroundStyle(.secondary)
                    Spacer()
                    Button("全部重新排版") { model.retypesetAll() }.disabled(n == 0)
                }
            }
        }
    }
}

/// 中文排版检查：宏包、字体、样张预览
struct CJKCheckSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            HStack {
                if model.cjkChecking {
                    ProgressView().controlSize(.small)
                    Text("正在编译中文样张…").foregroundStyle(.secondary)
                } else if let r = model.cjkReport {
                    if let best = r.best {
                        Label("可以正常排版中文：\(best.0.rawValue)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label("中文排版有问题，生成的 PDF 可能出现方块", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                } else {
                    Text("检查 TeX 宏包与中文字体是否完整，并编译一段中文样张").foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.cjkReport == nil ? "开始检查" : "重新检查") { Task { await model.runCJKCheck(force: true) } }
                    .disabled(model.cjkChecking)
            }
            if let r = model.cjkReport, !model.cjkChecking {
                if !r.toolchain.hasAny {
                    Text("没有检测到 TeX 引擎。").foregroundStyle(.orange)
                }
                ForEach(r.toolchain.available) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: r.usable[e] != nil ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(r.usable[e] != nil ? .green : .red)
                            Text(e.label).font(.system(size: 12.5, weight: .medium))
                            Spacer()
                        }
                        if let pk = r.packages[e], !pk.isEmpty {
                            Text(pk.map { ($0.found ? "✓ " : "✗ ") + $0.file }.joined(separator: "   "))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(pk.allSatisfy(\.found) ? Color.secondary : Color.orange)
                        }
                        if let p = r.probes[e] {
                            Text("样张：" + p.summary).font(.system(size: 11)).foregroundStyle(p.ok ? Color.secondary : Color.orange)
                        }
                        if let f = r.usable[e] {
                            Text("使用字体：" + (e == .pdflatex ? "文鼎宋体 / 楷体（gbsn、gkai）" : f.summary))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if let best = r.best, let pdf = r.probes[best.0]?.pdf, let img = PDFStrip.image(pdf) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("样张预览（不应出现方块）").font(.system(size: 11)).foregroundStyle(.secondary)
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                    }
                }
                let hint = CJKDoctor.fixHint(r)
                if !hint.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(hint).font(.system(size: 11)).foregroundStyle(.orange).textSelection(.enabled)
                        Button("复制修复命令") { copyToPasteboard(hint) }.controlSize(.small)
                    }
                }
            }
        } header: {
            Text("中文排版检查")
        } footer: {
            Text("翻译时也会自动做同样的检查：字体无法使用时会自动换成可用的字体（最后退回 TeX 自带的 Fandol 字体），不会再生成全是方块的 PDF。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .task { if model.cjkReport == nil && !model.cjkChecking { await model.runCJKCheck(force: false) } }
    }
}

/// 把 PDF 第一页顶部渲染成预览图
enum PDFStrip {
    static func image(_ url: URL, fraction: CGFloat = 0.2, width: CGFloat = 900) -> NSImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let box = page.bounds(for: .cropBox)
        let crop = CGRect(x: box.minX + box.width * 0.12, y: box.maxY - box.height * fraction, width: box.width * 0.76, height: box.height * fraction * 0.85)
        let scale = width / crop.width
        let size = NSSize(width: crop.width * scale, height: crop.height * scale)
        let img = NSImage(size: size)
        img.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else { img.unlockFocus(); return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -crop.minX, y: -crop.minY)
        page.draw(with: .cropBox, to: ctx)
        img.unlockFocus()
        return img
    }
}
