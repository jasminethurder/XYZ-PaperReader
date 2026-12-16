import Foundation

/// 一键检查：这台 Mac 上有哪些 codex、各是什么版本、能不能运行、登录了没有。
/// 图形界面的应用拿不到终端里的全部环境，别人电脑上的 codex 又装在各种地方（npm、nvm、Homebrew、桌面版自带），
/// 所以把常见位置都看一遍，而不是只靠 PATH
public enum CodexDoctor {
    public struct Candidate: Sendable, Identifiable, Equatable {
        public var path: String
        /// 怎么来的：设置里填的、终端的 PATH、ChatGPT 桌面版自带……
        public var origin: String
        public var realPath: String
        /// 例如 0.177.4；运行不了时为空
        public var version: String?
        public var problem: String?
        public var id: String { path }
        public var works: Bool { version != nil }
    }

    public enum Login: Sendable, Equatable {
        case loggedIn(String)
        case notLoggedIn
        case unknown(String)
    }

    public struct Report: Sendable {
        public var candidates: [Candidate] = []
        /// 能运行的里面版本最新的
        public var best: Candidate?
        public var login: Login?
        public var working: [Candidate] { candidates.filter(\.works) }
        /// 能运行的不止一个版本
        public var mixedVersions: Bool { Set(working.compactMap(\.version)).count > 1 }
    }

    static func origin(of path: String, fromPATH: Bool) -> String {
        if path.contains("/ChatGPT.app/") { return "ChatGPT 桌面版自带" }
        if path.contains("/Codex.app/") { return "Codex 桌面版自带" }
        if path.hasPrefix("/opt/homebrew/") || path.contains("/Cellar/") || path.contains("/homebrew/") { return "Homebrew" }
        if path.contains("/.nvm/") || path.contains("/fnm/") || path.contains("/.volta/") || path.contains("/.asdf/") || path.contains("npm") || path.contains("/node") {
            return "npm"
        }
        if path.contains("/.bun/") { return "bun" }
        if path.contains("/pnpm") { return "pnpm" }
        if path.contains("/.codex/") { return "Codex 自己的目录" }
        return fromPATH ? "终端的 PATH" : "常见位置"
    }

    /// 可能有 codex 的位置，按优先顺序：设置里填的、终端的 PATH、常见安装位置。
    /// 只返回确实存在的可执行文件；设置里填的那个即使不存在也返回，好告诉用户它不对
    static func searchPaths(home: String, pathDirs: [String], override: String?, fm: FileManager = .default) -> [(path: String, origin: String)] {
        var out: [(String, String)] = []
        var seen = Set<String>()
        func add(_ path: String, _ origin: String, always: Bool = false) {
            guard always || fm.isExecutableFile(atPath: path) else { return }
            // 同一个文件的几个链接只列一次
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard seen.insert(real).inserted else { return }
            out.append((path, origin))
        }
        if let o = override?.trimmingCharacters(in: .whitespacesAndNewlines), !o.isEmpty {
            add((o as NSString).expandingTildeInPath, "设置里填的", always: true)
        }
        for dir in pathDirs where !dir.isEmpty {
            let p = (dir as NSString).appendingPathComponent("codex")
            add(p, origin(of: p, fromPATH: true))
        }
        var fixed = [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "\(home)/.codex/bin/codex", "\(home)/.local/bin/codex", "\(home)/bin/codex",
            "\(home)/.npm-global/bin/codex", "\(home)/.npm/bin/codex", "\(home)/.bun/bin/codex", "\(home)/.volta/bin/codex",
            "\(home)/Library/pnpm/codex", "\(home)/.asdf/shims/codex", "\(home)/.local/share/mise/shims/codex",
        ]
        // 各个 Node 版本管理器：每个 Node 版本各有一份全局包
        for base in ["\(home)/.nvm/versions/node", "\(home)/.local/share/fnm/node-versions", "\(home)/Library/Application Support/fnm/node-versions"] {
            let versions = ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            for v in versions {
                fixed.append("\(base)/\(v)/bin/codex")
                fixed.append("\(base)/\(v)/installation/bin/codex")
            }
        }
        for apps in ["/Applications", "\(home)/Applications"] {
            fixed += [
                "\(apps)/Codex.app/Contents/Resources/codex",
                "\(apps)/ChatGPT.app/Contents/Resources/codex",
                "\(apps)/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                "\(apps)/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            ]
        }
        for p in fixed { add(p, origin(of: p, fromPATH: false)) }
        return out
    }

    /// “codex-cli 0.177.4” → “0.177.4”
    static func versionNumber(_ output: String) -> String? {
        guard let r = output.range(of: #"\d+(?:\.\d+)+(?:[-+][0-9A-Za-z.]+)?"#, options: .regularExpression) else { return nil }
        return String(output[r])
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    /// 能运行的里面版本最新的；一样新时取排在前面的（设置里填的、终端里的优先）
    static func pickBest(_ candidates: [Candidate]) -> Candidate? {
        var best: Candidate?
        for c in candidates where c.works {
            if let b = best, let bv = b.version, let cv = c.version, !isNewer(cv, than: bv) { continue }
            best = c
        }
        return best
    }

    static func parseLogin(exitCode: Int32, output: String) -> Login {
        let first = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let lower = output.lowercased()
        if lower.contains("not logged in") { return .notLoggedIn }
        if exitCode == 0, lower.contains("logged in") { return .loggedIn(first) }
        return exitCode == 0 ? .loggedIn(first) : .unknown(first.isEmpty ? "codex login status 没有输出" : String(first.prefix(120)))
    }

    public static func check(override: String?) async -> Report {
        let env = ShellEnvironment.shared.environment
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var report = Report()
        for (path, origin) in searchPaths(home: NSHomeDirectory(), pathDirs: dirs, override: override) {
            var c = Candidate(path: path, origin: origin, realPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
            if !FileManager.default.fileExists(atPath: path) {
                c.problem = "这个位置没有文件"
            } else if !FileManager.default.isExecutableFile(atPath: path) {
                c.problem = "不是可执行文件"
            } else {
                do {
                    let r = try await ProcessRunner.run(path, ["--version"], timeout: 10)
                    if r.timedOut {
                        c.problem = "10 秒内没有响应"
                    } else if let v = versionNumber(r.stdout + "\n" + r.stderr), r.exitCode == 0 {
                        c.version = v
                    } else {
                        let line = (r.stderr + "\n" + r.stdout).split(separator: "\n").first.map(String.init) ?? "退出码 \(r.exitCode)"
                        c.problem = "运行不了：" + String(line.prefix(120))
                    }
                } catch {
                    c.problem = "运行不了：" + error.localizedDescription
                }
            }
            report.candidates.append(c)
        }
        report.best = pickBest(report.candidates)
        if let best = report.best, let r = try? await ProcessRunner.run(best.path, ["login", "status"], timeout: 15), !r.timedOut {
            report.login = parseLogin(exitCode: r.exitCode, output: r.stdout + "\n" + r.stderr)
        }
        return report
    }
}
