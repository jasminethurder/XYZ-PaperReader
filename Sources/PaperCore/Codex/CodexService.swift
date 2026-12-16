import Foundation

public struct CodexModel: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String
    public var efforts: [String]
    public var defaultEffort: String
    public var isDefault: Bool
}

public struct CodexRateLimit: Sendable, Hashable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?
    public var planType: String?
}

/// 线程配置
public struct CodexThreadOptions: Sendable {
    public var model: String?
    public var baseInstructions: String?
    public var developerInstructions: String?
    /// 精简模式：关闭工具、插件、MCP，适合翻译/总结/问答，节省额度并加快速度
    public var lean: Bool = true
    public var webSearch: Bool = false
    public var ephemeral: Bool = true
    public var cwd: URL?
    public var sandbox: String = "read-only"
    public var reasoningSummary: String = "none"

    public init(model: String? = nil, baseInstructions: String? = nil, developerInstructions: String? = nil, lean: Bool = true, webSearch: Bool = false) {
        self.model = model
        self.baseInstructions = baseInstructions
        self.developerInstructions = developerInstructions
        self.lean = lean
        self.webSearch = webSearch
    }
}

public struct CodexTurnResult: Sendable {
    public var text: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var turnId: String
}

/// 回合进行中的事件
public enum CodexStreamEvent: Sendable {
    case text(String)        // 当前完整回答文本
    case reasoning(String)   // 当前完整思考摘要
    case status(String)      // 例如“正在搜索网页”
}

/// Codex 的高层封装：启动/复用 app-server、列出模型、创建线程、执行回合（流式）
public actor CodexService {
    public static let shared = CodexService()

    private var server: CodexAppServer?
    private var models: [CodexModel]?
    private var codexHome: String?
    public private(set) var codexPath: String?
    private var pathOverride: String?
    private var leanConfigCache: [String: Any]?
    private var leanLevel = 0   // 0 = 完整精简配置；1 = 简化；2 = 不覆盖配置（兼容旧版本）
    /// app-server 启动时可执行文件的样子（见 `stamp`）。Codex 更新后对不上，说明后台跑的还是旧版
    private var serverStamp: String?
    /// 每启动一次 app-server 加一：之前建的线程在新的进程里不存在
    public private(set) var generation = 0

    public init() {}

    public func setPathOverride(_ path: String?) {
        let p = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        pathOverride = (p?.isEmpty ?? true) ? nil : p
        server?.stop()
        server = nil
        codexPath = nil
    }

    /// 查找 codex 可执行文件
    public func locate() -> String? {
        if let o = pathOverride, FileManager.default.isExecutableFile(atPath: o) { return o }
        if let p = ShellEnvironment.shared.which("codex") { return p }
        let home = NSHomeDirectory()
        let extra = [
            "/Applications/Codex.app/Contents/Resources/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            // 新版 ChatGPT 桌面版把 codex 放在 codex-cli 子目录里
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "\(home)/.codex/bin/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
        ]
        return extra.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 可执行文件现在的样子：真实位置（Homebrew 的路径里带版本号）、修改时间、大小
    static func stamp(of path: String) -> String? {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let a = try? FileManager.default.attributesOfItem(atPath: real) else { return nil }
        let modified = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(real)|\(Int(modified))|\((a[.size] as? NSNumber)?.int64Value ?? 0)"
    }

    /// 后台的 app-server 启动之后，Codex 更新过（或者换了位置）。
    /// 旧进程不认识新版本才有的模型，要重启才能用上
    public func isOutdated() -> Bool {
        guard let s = server, s.isRunning, let old = serverStamp, let path = locate() else { return false }
        return Self.stamp(of: path) != old
    }

    /// Codex 更新过、而且这会儿没有任务在跑：停掉旧的进程，下次用到时按新版本启动。返回有没有停
    @discardableResult
    public func restartIfUpdated() -> Bool {
        guard isOutdated(), let s = server, s.isIdle, starting == nil else { return false }
        s.stop()
        server = nil
        models = nil
        // 精简配置是按旧版本试出来的，新版本重新试
        leanConfigCache = nil
        leanLevel = 0
        return true
    }

    /// 需要登录而还没有登录。模型列表不登录也取得到，所以“连上了”不等于“能用”，要单独问一次。
    /// 用的是自己的 API 或别的模型服务（不要求 OpenAI 登录）时不算；问不出来时也不算，免得误拦
    public func needsLogin() async -> Bool {
        guard let s = try? await ensureServer(),
              let r = try? await s.request("account/read", ["refreshToken": false], timeout: 20) as? [String: Any] else { return false }
        return Self.needsLogin(accountRead: r)
    }

    static func needsLogin(accountRead r: [String: Any]) -> Bool {
        let required = (r["requiresOpenaiAuth"] as? Bool) ?? false
        let account = r["account"]
        return required && (account == nil || account is NSNull)
    }

    public func version() async -> String? {
        guard let path = locate() else { return nil }
        let r = try? await ProcessRunner.run(path, ["--version"], timeout: 20)
        return r?.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 正在启动中的 app-server（并发调用共享同一次启动，避免启动多个进程）
    private var starting: Task<(CodexAppServer, String), Error>?

    func ensureServer() async throws -> CodexAppServer {
        if let s = server, s.isRunning { return s }
        if let t = starting { return try await t.value.0 }
        let t = Task { try await self.launchServer() }
        starting = t
        defer { starting = nil }
        let (s, path) = try await t.value
        if let old = server, old !== s { old.stop() }
        server = s
        codexPath = path
        serverStamp = Self.stamp(of: path)
        generation += 1
        return s
    }

    private func launchServer() async throws -> (CodexAppServer, String) {
        await ShellEnvironment.shared.load()
        guard let path = locate() else { throw CodexError.notInstalled }
        let s = CodexAppServer(executable: path)
        try await s.start()
        return (s, path)
    }

    public func shutdown() {
        server?.stop()
        server = nil
    }

    // MARK: 模型

    public func listModels(refresh: Bool = false) async throws -> [CodexModel] {
        if let m = models, !refresh { return m }
        if refresh { restartIfUpdated() }
        let s = try await ensureServer()
        let r = try await s.request("model/list", [String: Any](), timeout: 60)
        guard let obj = r as? [String: Any], let data = obj["data"] as? [[String: Any]] else { throw CodexError.rpc("model/list 返回格式异常") }
        let list: [CodexModel] = data.compactMap { m in
            guard let id = (m["model"] as? String) ?? (m["id"] as? String) else { return nil }
            if (m["hidden"] as? Bool) == true { return nil }
            let efforts = (m["supportedReasoningEfforts"] as? [[String: Any]])?.compactMap { $0["reasoningEffort"] as? String } ?? []
            return CodexModel(id: id,
                              displayName: m["displayName"] as? String ?? id,
                              description: m["description"] as? String ?? "",
                              efforts: efforts,
                              defaultEffort: m["defaultReasoningEffort"] as? String ?? (efforts.first ?? "medium"),
                              isDefault: m["isDefault"] as? Bool ?? false)
        }
        models = list
        return list
    }

    public func rateLimit() async -> CodexRateLimit? {
        guard let s = try? await ensureServer(),
              let r = try? await s.request("account/rateLimits/read", nil, timeout: 30) as? [String: Any],
              let rl = r["rateLimits"] as? [String: Any], let primary = rl["primary"] as? [String: Any] else { return nil }
        let used = (primary["usedPercent"] as? Double) ?? Double(primary["usedPercent"] as? Int ?? 0)
        let resets = (primary["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? (primary["resetsAt"] as? Int).map { Date(timeIntervalSince1970: Double($0)) }
        return CodexRateLimit(usedPercent: used, windowMinutes: primary["windowDurationMins"] as? Int, resetsAt: resets, planType: rl["planType"] as? String)
    }

    // MARK: 线程

    func mcpServerNames() -> [String] {
        let home = codexHome ?? (ShellEnvironment.shared.environment["CODEX_HOME"] ?? (NSHomeDirectory() + "/.codex"))
        guard let text = try? String(contentsOfFile: home + "/config.toml", encoding: .utf8) else { return [] }
        let re = try! NSRegularExpression(pattern: #"^\s*\[mcp_servers\.([A-Za-z0-9_\-]+)\]\s*$"#, options: [.anchorsMatchLines])
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    func configOverrides(_ o: CodexThreadOptions) -> [String: Any]? {
        var c: [String: Any] = [:]
        if o.lean {
            switch leanLevel {
            case 0:
                for f in ["apps", "computer_use", "browser_use", "multi_agent", "goals", "plugins", "image_generation", "shell_tool", "sleep_tool", "hooks", "skill_search", "shell_snapshot", "memories"] {
                    c["features.\(f)"] = false
                }
                for name in mcpServerNames() { c["mcp_servers.\(name).enabled"] = false }
                c["project_doc_max_bytes"] = 0
            case 1:
                c["features.shell_tool"] = false
            default:
                break
            }
        }
        if leanLevel < 2 {
            c["web_search"] = o.webSearch ? "live" : "disabled"
            c["model_reasoning_summary"] = o.reasoningSummary
        }
        return c.isEmpty ? nil : c
    }

    public func startThread(_ o: CodexThreadOptions) async throws -> String {
        let s = try await ensureServer()
        var lastError: Error?
        for _ in 0..<3 {
            var p: [String: Any] = [
                "cwd": (o.cwd ?? AppPaths.codexWorkDirectory).path,
                "approvalPolicy": "never",
                "sandbox": o.sandbox,
                "ephemeral": o.ephemeral,
                "serviceName": "paper_reader",
            ]
            if let m = o.model, !m.isEmpty { p["model"] = m }
            if let b = o.baseInstructions { p["baseInstructions"] = b }
            if let d = o.developerInstructions { p["developerInstructions"] = d }
            if let c = configOverrides(o) { p["config"] = c }
            do {
                let r = try await s.request("thread/start", p, timeout: 90)
                guard let obj = r as? [String: Any], let thread = obj["thread"] as? [String: Any], let id = thread["id"] as? String else {
                    throw CodexError.rpc("thread/start 返回格式异常")
                }
                return id
            } catch CodexError.rpc(let msg) {
                // 配置项不被当前 Codex 版本支持时降级重试
                lastError = CodexError.rpc(msg)
                let lower = msg.lowercased()
                // 只认明确与配置项相关的错误；像 “invalid model” 这类错误不应让整个会话永久降级
                let configRelated = ["config", "feature", "override", "mcp_server", "unknown field", "unknown variant", "parse"].contains { lower.contains($0) }
                if configRelated && leanLevel < 2 { leanLevel += 1; continue }
                throw lastError!
            }
        }
        throw lastError ?? CodexError.rpc("thread/start 失败")
    }

    public func releaseThread(_ id: String) async {
        guard let s = server, s.isRunning else { return }
        _ = try? await s.request("thread/unsubscribe", ["threadId": id], timeout: 20)
    }

    /// 执行一个回合，流式返回
    /// - timeout: 整个回合的最长时间
    /// - idleTimeout: 超过这么久没有收到该回合的任何事件就判定为卡住（0 表示不检查）
    public func runTurn(threadId: String, text: String, model: String? = nil, effort: String? = nil,
                        reasoningSummary: String? = nil, outputSchema: [String: Any]? = nil, timeout: TimeInterval = 900,
                        idleTimeout: TimeInterval = 0,
                        onEvent: (@Sendable (CodexStreamEvent) -> Void)? = nil) async throws -> CodexTurnResult {
        let s = try await ensureServer()
        let collector = TurnCollector(threadId: threadId, onEvent: onEvent)
        let token = s.subscribe { method, params in collector.handle(method, params) }
        defer { s.unsubscribe(token) }

        var p: [String: Any] = [
            "threadId": threadId,
            "input": [["type": "text", "text": text, "text_elements": [Any]()]],
        ]
        if let model, !model.isEmpty { p["model"] = model }
        if let effort, !effort.isEmpty { p["effort"] = effort }
        if let reasoningSummary { p["summary"] = reasoningSummary }
        if let outputSchema { p["outputSchema"] = outputSchema }

        return try await withTaskCancellationHandler {
            // turn/start 不随任务取消而放弃：服务端可能已经开始生成，必须拿到回合 ID 才能中断它
            let r = try await s.request("turn/start", p, timeout: 120, cancellable: false)
            if let obj = r as? [String: Any], let turn = obj["turn"] as? [String: Any], let tid = turn["id"] as? String {
                collector.setTurnId(tid)
            }
            if Task.isCancelled {
                if let tid = collector.turnId { s.notifyInterrupt(threadId: threadId, turnId: tid) }
                throw CancellationError()
            }
            do {
                return try await collector.wait(timeout: timeout, idleTimeout: idleTimeout)
            } catch let e as CodexError {
                // 超时 / 卡住：通知服务端停止，否则它会继续生成、消耗额度
                switch e {
                case .timeout, .stalled:
                    if let tid = collector.turnId { s.notifyInterrupt(threadId: threadId, turnId: tid) }
                default: break
                }
                throw e
            }
        } onCancel: {
            collector.cancel()
            if let tid = collector.turnId {
                s.notifyInterrupt(threadId: threadId, turnId: tid)
            }
        }
    }

    /// 一次性问答：新建临时线程 → 执行一个回合 → 释放线程
    public func complete(_ prompt: String, options: CodexThreadOptions, effort: String?, outputSchema: [String: Any]? = nil,
                         timeout: TimeInterval = 900, idleTimeout: TimeInterval = 0,
                         onEvent: (@Sendable (CodexStreamEvent) -> Void)? = nil) async throws -> CodexTurnResult {
        let tid = try await startThread(options)
        defer { Task { await self.releaseThread(tid) } }
        return try await runTurn(threadId: tid, text: prompt, model: options.model, effort: effort,
                                 reasoningSummary: options.reasoningSummary, outputSchema: outputSchema, timeout: timeout,
                                 idleTimeout: idleTimeout, onEvent: onEvent)
    }

    public func interrupt(threadId: String, turnId: String) async {
        guard let s = server else { return }
        _ = try? await s.request("turn/interrupt", ["threadId": threadId, "turnId": turnId], timeout: 20)
    }
}

extension CodexAppServer {
    func notifyInterrupt(threadId: String, turnId: String) {
        Task { _ = try? await self.request("turn/interrupt", ["threadId": threadId, "turnId": turnId], timeout: 20) }
    }
}

/// 收集一个回合的流式事件
final class TurnCollector: @unchecked Sendable {
    let threadId: String
    let onEvent: (@Sendable (CodexStreamEvent) -> Void)?
    private let lock = NSLock()
    private var _turnId: String?
    private var itemOrder: [String] = []
    private var itemText: [String: String] = [:]
    private var finalItems: Set<String> = []
    private var reasoning: [String: String] = [:]
    private var reasoningOrder: [String] = []
    private var continuation: CheckedContinuation<CodexTurnResult, Error>?
    private var finished: Result<CodexTurnResult, Error>?
    private var lastError: String?
    private var inputTokens = 0
    private var outputTokens = 0
    /// 最近一次收到本回合事件的时间（用于检测卡住）
    private var lastActivity = ProcessInfo.processInfo.systemUptime

    init(threadId: String, onEvent: (@Sendable (CodexStreamEvent) -> Void)?) {
        self.threadId = threadId
        self.onEvent = onEvent
    }

    private func touch() {
        lock.lock(); lastActivity = ProcessInfo.processInfo.systemUptime; lock.unlock()
    }

    var turnId: String? { lock.lock(); defer { lock.unlock() }; return _turnId }
    func setTurnId(_ id: String) { lock.lock(); _turnId = id; lock.unlock() }

    private func combinedText() -> String {
        // 优先使用 final_answer 阶段的消息
        let finals = itemOrder.filter { finalItems.contains($0) }
        let ids = finals.isEmpty ? itemOrder : finals
        return ids.compactMap { itemText[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func handle(_ method: String, _ params: [String: Any]) {
        if method == "$/exit" {
            finish(.failure(CodexError.serverExited("Codex 进程退出")))
            return
        }
        guard (params["threadId"] as? String) == threadId else { return }
        touch()
        switch method {
        case "item/agentMessage/delta":
            guard let itemId = params["itemId"] as? String, let delta = params["delta"] as? String else { return }
            lock.lock()
            if itemText[itemId] == nil { itemOrder.append(itemId); itemText[itemId] = "" }
            itemText[itemId]! += delta
            // 没有订阅者时不必每个增量都拼接全文
            let text = onEvent == nil ? nil : combinedText()
            lock.unlock()
            if let text { onEvent?(.text(text)) }
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            guard let itemId = params["itemId"] as? String, let delta = params["delta"] as? String else { return }
            lock.lock()
            if reasoning[itemId] == nil { reasoningOrder.append(itemId); reasoning[itemId] = "" }
            reasoning[itemId]! += delta
            let r = onEvent == nil ? nil : reasoningOrder.compactMap { reasoning[$0] }.joined(separator: "\n\n")
            lock.unlock()
            if let r { onEvent?(.reasoning(r)) }
        case "item/started":
            if let item = params["item"] as? [String: Any], let type = item["type"] as? String {
                if type == "webSearch" { onEvent?(.status("正在联网搜索…")) }
                if type == "commandExecution" { onEvent?(.status("正在执行命令…")) }
            }
        case "item/completed":
            guard let item = params["item"] as? [String: Any], (item["type"] as? String) == "agentMessage", let id = item["id"] as? String else { return }
            lock.lock()
            if itemText[id] == nil { itemOrder.append(id) }
            itemText[id] = item["text"] as? String ?? itemText[id]
            if (item["phase"] as? String) == "final_answer" { finalItems.insert(id) }
            let text = combinedText()
            lock.unlock()
            onEvent?(.text(text))
        case "thread/tokenUsage/updated":
            if let usage = params["tokenUsage"] as? [String: Any], let last = usage["last"] as? [String: Any] {
                lock.lock()
                inputTokens += last["inputTokens"] as? Int ?? 0
                outputTokens += last["outputTokens"] as? Int ?? 0
                lock.unlock()
            }
        case "error":
            if let err = params["error"] as? [String: Any], (params["willRetry"] as? Bool) != true {
                lock.lock(); lastError = err["message"] as? String; lock.unlock()
            }
        case "turn/completed":
            guard let turn = params["turn"] as? [String: Any] else { return }
            let status = turn["status"] as? String ?? "completed"
            lock.lock()
            let text = combinedText()
            let tid = _turnId ?? (turn["id"] as? String ?? "")
            let errMsg = ((turn["error"] as? [String: Any])?["message"] as? String) ?? lastError
            let result = CodexTurnResult(text: text, inputTokens: inputTokens, outputTokens: outputTokens, turnId: tid)
            lock.unlock()
            switch status {
            case "completed": finish(.success(result))
            case "interrupted": finish(.failure(CodexError.cancelled))
            default: finish(.failure(CodexError.turnFailed(errMsg ?? "未知错误")))
            }
        default:
            break
        }
    }

    func cancel() { finish(.failure(CodexError.cancelled)) }

    private func finish(_ r: Result<CodexTurnResult, Error>) {
        lock.lock()
        if finished != nil { lock.unlock(); return }
        finished = r
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: r)
    }

    func wait(timeout: TimeInterval, idleTimeout: TimeInterval = 0) async throws -> CodexTurnResult {
        touch()
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<CodexTurnResult, Error>) in
            lock.lock()
            if let f = finished { lock.unlock(); c.resume(with: f); return }
            continuation = c
            lock.unlock()
            if timeout > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.finish(.failure(CodexError.timeout))
                }
            }
            if idleTimeout > 0 { scheduleIdleCheck(idleTimeout) }
        }
    }

    /// 定期检查是否长时间没有输出
    private func scheduleIdleCheck(_ idle: TimeInterval) {
        let interval = min(15, max(2, idle / 4))
        DispatchQueue.global().asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let done = self.finished != nil
            let silent = ProcessInfo.processInfo.systemUptime - self.lastActivity
            self.lock.unlock()
            if done { return }
            if silent >= idle {
                self.finish(.failure(CodexError.stalled(Int(idle))))
            } else {
                self.scheduleIdleCheck(idle)
            }
        }
    }
}
