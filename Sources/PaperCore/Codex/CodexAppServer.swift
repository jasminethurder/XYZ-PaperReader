import Foundation

public enum CodexError: LocalizedError {
    case notInstalled
    case notLoggedIn
    case serverExited(String)
    case rpc(String)
    case turnFailed(String)
    case timeout
    /// 超过一定时间没有任何输出（可能卡住）
    case stalled(Int)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return "找不到 Codex CLI。请先安装：npm install -g @openai/codex，然后运行 codex login 登录。也可以在设置中手动指定 codex 路径。"
        case .notLoggedIn: return "Codex 尚未登录，请在终端运行 codex login"
        case .serverExited(let s): return "Codex 进程意外退出：\(s)"
        case .rpc(let s): return "Codex 调用失败：\(s)"
        case .turnFailed(let s): return "Codex 回答失败：\(s)"
        case .timeout: return "Codex 响应超时"
        case .stalled(let s): return "Codex 超过 \(s) 秒没有输出，已中止本次请求"
        case .cancelled: return "已取消"
        }
    }

    /// 额度用尽、未登录等：重试没有意义
    public var isQuotaOrAuth: Bool {
        switch self {
        case .notInstalled, .notLoggedIn: return true
        case .rpc(let s), .turnFailed(let s):
            let m = s.lowercased()
            return m.contains("usage limit") || m.contains("quota") || m.contains("unauthorized") || m.contains("not logged in")
                || m.contains("codex login") || m.contains("401")
        default: return false
        }
    }

    /// 速率限制：等一会儿再试
    public var isRateLimited: Bool {
        switch self {
        case .rpc(let s), .turnFailed(let s):
            let m = s.lowercased()
            return m.contains("rate limit") || m.contains("too many requests") || m.contains("429")
        default: return false
        }
    }
}

/// 简单的线程安全字典
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func with<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

/// 与 `codex app-server` 子进程通信（换行分隔的 JSON-RPC，经 stdio）
public final class CodexAppServer: @unchecked Sendable {
    public typealias JSON = [String: Any]
    public typealias NotificationHandler = @Sendable (_ method: String, _ params: JSON) -> Void

    private let executable: String
    private var process: Process?
    private var stdinHandle: FileHandle?
    private let writeQueue = DispatchQueue(label: "codex.appserver.write")
    private let state = LockedBox(State())
    private var stderrTail = LockedBox("")
    public private(set) var userAgent: String = ""

    struct State {
        var nextId = 1
        var pending: [Int: CheckedContinuation<Any, Error>] = [:]
        var handlers: [UUID: NotificationHandler] = [:]
        var buffer = Data()
        var running = false
    }

    public init(executable: String) {
        self.executable = executable
    }

    /// 所有运行中的 app-server 进程（应用退出时统一结束）
    private static let registry = LockedBox<[Int32: Process]>([:])

    public static func terminateAll() {
        let ps = registry.with { Array($0.values) }
        for p in ps where p.isRunning { p.terminate() }
    }

    public var isRunning: Bool { state.with { $0.running } && (process?.isRunning ?? false) }

    /// 没有等着答复的请求，也没有正在进行的回合（回合进行时会订阅通知）
    public var isIdle: Bool { state.with { $0.pending.isEmpty && $0.handlers.isEmpty } }

    public func start() async throws {
        if isRunning { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["app-server"]
        p.environment = ShellEnvironment.shared.environment
        p.currentDirectoryURL = AppPaths.codexWorkDirectory
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.receive(d)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let s = String(decoding: d, as: UTF8.self)
            self?.stderrTail.with { t in t = String((t + s).suffix(4000)) }
        }
        p.terminationHandler = { [weak self] proc in
            self?.handleExit(code: proc.terminationStatus)
        }
        do { try p.run() } catch { throw CodexError.serverExited(error.localizedDescription) }
        process = p
        stdinHandle = inPipe.fileHandleForWriting
        state.with { $0.running = true }
        let pid = p.processIdentifier
        Self.registry.with { $0[pid] = p }

        let result = try await request("initialize", [
            "clientInfo": ["name": "paper_reader", "title": "XYZ PaperReader", "version": "1.0.0"],
            "capabilities": ["experimentalApi": false, "requestAttestation": false],
        ], timeout: 60)
        if let r = result as? JSON { userAgent = r["userAgent"] as? String ?? "" }
        notify("initialized", nil)
    }

    public func stop() {
        state.with { $0.running = false }
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    private func handleExit(code: Int32) {
        if let pid = process?.processIdentifier { _ = Self.registry.with { $0.removeValue(forKey: pid) } }
        let tail = stderrTail.with { $0 }
        let pending: [CheckedContinuation<Any, Error>] = state.with { s in
            s.running = false
            let all = Array(s.pending.values)
            s.pending.removeAll()
            return all
        }
        for c in pending { c.resume(throwing: CodexError.serverExited("退出码 \(code)。\(tail.suffix(600))")) }
        // 通知订阅者
        let handlers = state.with { Array($0.handlers.values) }
        for h in handlers { h("$/exit", ["code": Int(code)]) }
    }

    // MARK: 发送

    private func send(_ obj: JSON) throws {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
        guard let handle = stdinHandle else { throw CodexError.serverExited("未启动") }
        writeQueue.sync {
            var d = data
            d.append(0x0A)
            try? handle.write(contentsOf: d)
        }
    }

    public func notify(_ method: String, _ params: Any?) {
        var obj: JSON = ["method": method]
        if let params { obj["params"] = params }
        try? send(obj)
    }

    /// 发送请求并等待响应。
    /// - cancellable: 为 true 时任务取消会立即结束等待；像 turn/start 这种“服务端已经开始干活”的请求应传 false，
    ///   等拿到回合 ID 后再发送中断，否则服务端会在后台继续生成、消耗额度。
    public func request(_ method: String, _ params: Any?, timeout: TimeInterval = 120, cancellable: Bool = true) async throws -> Any {
        let id: Int = state.with { s in let i = s.nextId; s.nextId += 1; return i }
        var obj: JSON = ["id": id, "method": method]
        if let params { obj["params"] = params }
        let message = obj
        let wait: () async throws -> Any = {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Any, Error>) in
                let alive = self.state.with { s -> Bool in
                    guard s.running else { return false }
                    s.pending[id] = cont
                    return true
                }
                guard alive else { cont.resume(throwing: CodexError.serverExited("未运行")); return }
                // 进入前已被取消：onCancel 可能在登记之前就执行过了
                if cancellable && Task.isCancelled {
                    if let c = self.state.with({ $0.pending.removeValue(forKey: id) }) { c.resume(throwing: CancellationError()) }
                    return
                }
                do { try self.send(message) } catch {
                    if let c = self.state.with({ $0.pending.removeValue(forKey: id) }) { c.resume(throwing: error) }
                    return
                }
                if timeout > 0 {
                    let state = self.state
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if let c = state.with({ $0.pending.removeValue(forKey: id) }) { c.resume(throwing: CodexError.timeout) }
                    }
                }
            }
        }
        guard cancellable else { return try await wait() }
        return try await withTaskCancellationHandler {
            try await wait()
        } onCancel: {
            if let c = self.state.with({ $0.pending.removeValue(forKey: id) }) { c.resume(throwing: CancellationError()) }
        }
    }

    // MARK: 订阅通知

    @discardableResult
    public func subscribe(_ handler: @escaping NotificationHandler) -> UUID {
        let token = UUID()
        state.with { $0.handlers[token] = handler }
        return token
    }

    public func unsubscribe(_ token: UUID) {
        _ = state.with { $0.handlers.removeValue(forKey: token) }
    }

    // MARK: 接收

    private func receive(_ data: Data) {
        let lines: [Data] = state.with { s in
            s.buffer.append(data)
            var out: [Data] = []
            while let nl = s.buffer.firstIndex(of: 0x0A) {
                let line = s.buffer[s.buffer.startIndex..<nl]
                out.append(Data(line))
                s.buffer.removeSubrange(s.buffer.startIndex...nl)
            }
            return out
        }
        for line in lines where !line.isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: JSON) {
        let method = obj["method"] as? String
        if let method, obj["id"] != nil {
            // 服务器发来的请求（审批等）——本应用不允许执行命令或改文件，一律拒绝
            respondToServerRequest(id: obj["id"]!, method: method, params: obj["params"] as? JSON ?? [:])
            return
        }
        if let method {
            let params = obj["params"] as? JSON ?? [:]
            let handlers = state.with { Array($0.handlers.values) }
            for h in handlers { h(method, params) }
            return
        }
        // 响应
        guard let idAny = obj["id"] else { return }
        let id = (idAny as? Int) ?? Int("\(idAny)") ?? -1
        guard let cont = state.with({ $0.pending.removeValue(forKey: id) }) else { return }
        if let err = obj["error"] as? JSON {
            cont.resume(throwing: CodexError.rpc(err["message"] as? String ?? "\(err)"))
        } else {
            cont.resume(returning: obj["result"] ?? NSNull())
        }
    }

    private func respondToServerRequest(id: Any, method: String, params: JSON) {
        var result: JSON
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            result = ["decision": "decline"]
        case "applyPatchApproval", "execCommandApproval":
            result = ["decision": "abort"]
        case "item/permissions/requestApproval":
            result = ["permissions": [:], "scope": "turn"]
        case "item/tool/requestUserInput":
            result = ["answers": [:]]
        case "mcpServer/elicitation/request":
            result = ["action": "decline"]
        default:
            try? send(["id": id, "error": ["code": -32601, "message": "not supported by XYZ PaperReader"]])
            return
        }
        try? send(["id": id, "result": result])
    }
}
