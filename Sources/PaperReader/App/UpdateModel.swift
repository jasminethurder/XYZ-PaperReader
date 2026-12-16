import AppKit
import PaperCore
import SwiftUI

/// 检查更新：每天自动看一次，有新版本时侧边栏底部出现按钮，点一下就下载、替换、重新打开
@MainActor @Observable
final class UpdateModel {
    enum Phase: Equatable {
        case idle, checking, upToDate, available
        case downloading(Double)
        /// 正在校验、退出
        case installing
        case failed(String)
    }

    @ObservationIgnored weak var app: AppModel?
    private(set) var phase: Phase = .idle
    private(set) var release: AppUpdate.Release?
    private(set) var lastCheck = UserDefaults.standard.object(forKey: "update.lastCheck") as? Date
    /// 主窗口里的更新说明
    var showSheet = false
    @ObservationIgnored private var task: Task<Void, Never>?

    static let pendingKey = "update.pending"
    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    var busy: Bool {
        switch phase {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private var feed: URL {
        #if DEBUG && !DEMO
        if SyncProbe.active, let f = ProcessInfo.processInfo.environment["PR_UPDATE_FEED"] { return URL(fileURLWithPath: f) }
        #endif
        return AppUpdate.latestURL
    }

    /// 启动后：上次更新有没有换成，然后按需检查一次
    func launched() {
        if let wanted = UserDefaults.standard.string(forKey: Self.pendingKey) {
            UserDefaults.standard.removeObject(forKey: Self.pendingKey)
            if AppUpdate.isNewer(wanted, than: current) {
                app?.toast("没有更新成功，现在仍是 \(current)", error: true, actionLabel: "打开发布页") { NSWorkspace.shared.open(AppUpdate.releasesPage) }
            } else {
                app?.toast("已更新到 \(current)", symbol: "checkmark.circle")
            }
        }
        checkIfDue()
    }

    /// 自动检查：一天最多一次，失败不打扰
    func checkIfDue() {
        #if DEMO
        return
        #else
        #if DEBUG
        if SyncProbe.active { return }
        #endif
        guard app?.settings.autoCheckUpdates == true, !busy, Bundle.main.bundleURL.pathExtension == "app" else { return }
        if let lastCheck, abs(Date().timeIntervalSince(lastCheck)) < 24 * 3600 { return }
        check(manual: false)
        #endif
    }

    func check(manual: Bool) {
        guard !busy else { return }
        let before = phase
        phase = .checking
        task = Task {
            do {
                let r = try await AppUpdate.latest(feed: feed)
                lastCheck = Date()
                UserDefaults.standard.set(lastCheck, forKey: "update.lastCheck")
                if let r, AppUpdate.isNewer(r.version, than: current) {
                    release = r
                    phase = .available
                    if manual { showSheet = true }
                } else {
                    release = nil
                    phase = .upToDate
                    if manual { app?.toast("已经是最新版本（\(current)）", symbol: "checkmark.circle") }
                }
            } catch {
                if manual {
                    phase = .failed(error.localizedDescription)
                    app?.toast("检查更新失败：\(error.localizedDescription)", error: true, actionLabel: "打开发布页") { NSWorkspace.shared.open(AppUpdate.releasesPage) }
                } else {
                    // 自动检查没成：今天不再试，原来知道的新版本仍然显示
                    lastCheck = Date()
                    phase = before
                }
            }
        }
    }

    func cancel() {
        guard case .downloading = phase else { return }
        task?.cancel()
    }

    /// 下载 → 校验 → 退出 → 换上新的 → 重新打开
    func install() {
        guard let r = release, !busy else { return }
        let bundle = Bundle.main.bundleURL
        if let why = AppUpdate.obstacle(for: bundle) { phase = .failed(why); return }
        phase = .downloading(0)
        task = Task {
            var work: URL?
            do {
                let w = try AppUpdate.workDirectory(for: bundle)
                work = w
                let new = try await AppUpdate.prepare(r, bundleId: Bundle.main.bundleIdentifier ?? "", in: w) { p in
                    Task { @MainActor in
                        if case .downloading = self.phase { self.phase = p >= 1 ? .installing : .downloading(max(0, p)) }
                    }
                }
                try Task.checkCancellation()
                phase = .installing
                let helper = try AppUpdate.startSwap(app: bundle, with: new, work: w)
                UserDefaults.standard.set(r.version, forKey: Self.pendingKey)
                // 开着的弹窗会挡住退出
                showSheet = false
                for win in NSApp.windows { win.preventsApplicationTerminationWhenModal = false }
                try? await Task.sleep(for: .seconds(0.5))
                NSApp.terminate(nil)
                // 走到这里说明没有马上退出；再等一会儿，还不退就算了，应用保持原样
                try? await Task.sleep(for: .seconds(20))
                helper.terminate()
                UserDefaults.standard.removeObject(forKey: Self.pendingKey)
                throw AppUpdate.UpdateError.cannotReplace("应用没有能退出，这次没有更新。关掉打开的弹窗后再试一次")
            } catch {
                if let work { try? FileManager.default.removeItem(at: work) }
                if error is CancellationError || (error as? URLError)?.code == .cancelled { phase = .available } else { phase = .failed(error.localizedDescription) }
            }
        }
    }
}

/// 更新说明和“更新并重新打开”
struct UpdateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let u = model.updater
        VStack(alignment: .leading, spacing: 12) {
            if let r = u.release {
                VStack(alignment: .leading, spacing: 3) {
                    Text("XYZ PaperReader \(r.version)").font(.system(size: 17, weight: .semibold))
                    Text(subtitle(r)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if r.notes.isEmpty { Text("这个版本没有写更新说明。").foregroundStyle(.secondary) }
                        ForEach(Array(r.notes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in noteLine(line) }
                    }
                    .font(.system(size: 12.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(height: 260)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                if !model.activeJobs.isEmpty {
                    Label("有 \(model.activeJobs.count) 个任务正在进行，现在更新会中断它们。", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11.5)).foregroundStyle(.orange)
                }
                if case .failed(let why) = u.phase {
                    Label(why, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    Button("打开发布页") { NSWorkspace.shared.open(r.page) }.buttonStyle(.link)
                    Spacer()
                    switch u.phase {
                    case .downloading(let p):
                        ProgressView(value: p).frame(width: 130)
                        Text("\(Int(p * 100))%").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
                        Button("停止") { u.cancel() }
                    case .installing:
                        ProgressView().controlSize(.small)
                        Text("正在检查并替换，马上重新打开…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    default:
                        Button("以后再说") { dismiss() }.keyboardShortcut(.cancelAction)
                        Button("更新并重新打开") { u.install() }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(u.phase == .installing)
    }

    func subtitle(_ r: AppUpdate.Release) -> String {
        var s = "现在是 \(model.updater.current) · \(ByteCountFormatter.string(fromByteCount: Int64(r.size), countStyle: .file))"
        if let d = r.published { s += " · \(d.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))) 发布" }
        return s
    }

    @ViewBuilder func noteLine(_ raw: String) -> some View {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("#") {
            Text(inline(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))).font(.system(size: 13.5, weight: .semibold)).padding(.top, 4)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                Text(inline(String(line.dropFirst(2)))).fixedSize(horizontal: false, vertical: true)
            }
        } else if !line.isEmpty {
            Text(inline(line)).fixedSize(horizontal: false, vertical: true)
        }
    }

    func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// 侧边栏底部：有新版本时的按钮
struct UpdateFooterRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let u = model.updater
        if let r = u.release {
            Button { u.showSheet = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Palette.accent).font(.system(size: 11))
                    Text("有新版本 \(r.version)").font(.system(size: 11.5)).lineLimit(1)
                    Spacer()
                    if case .downloading(let p) = u.phase {
                        Text("\(Int(p * 100))%").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        Text("更新").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("看看更新了什么，一键更新")
        }
    }
}

/// 设置 → 通用里的“更新”
struct UpdateSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        let u = model.updater
        Section("更新") {
            LabeledContent("当前版本 \(u.current)") {
                HStack(spacing: 8) {
                    if u.busy { ProgressView().controlSize(.small) }
                    Text(status).foregroundStyle(.secondary)
                    if u.release != nil {
                        Button("查看并更新…") {
                            openWindow(id: "main")
                            u.showSheet = true
                        }
                    } else {
                        Button("检查更新") { openWindow(id: "main"); u.check(manual: true) }.disabled(u.busy)
                    }
                }
            }
            Toggle("每天自动检查一次", isOn: $model.settings.autoCheckUpdates)
            Text("从 GitHub 的发布页查询，不发送任何个人信息。有新版本时只提示，点了“更新”才会下载和替换；文献库和设置不受影响。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    var status: String {
        let u = model.updater
        switch u.phase {
        case .checking: return "正在检查…"
        case .downloading(let p): return "正在下载 \(Int(p * 100))%"
        case .installing: return "正在替换…"
        case .failed: return "上次没有成功"
        default:
            if let r = u.release { return "有新版本 \(r.version)" }
            return u.phase == .upToDate ? "已经是最新版本" : u.lastCheck.map { "上次检查：\($0.relativeString)" } ?? ""
        }
    }
}
