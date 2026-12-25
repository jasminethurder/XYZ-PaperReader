import Foundation

/// 网络代理模式
public enum ProxyMode: String, Codable, CaseIterable, Sendable {
    case automatic   // 若终端环境变量中有 HTTPS_PROXY 则使用，否则跟随系统
    case system      // 跟随系统代理设置
    case custom      // 使用自定义地址
    case direct      // 不使用代理
}

public final class HTTPClient: @unchecked Sendable {
    public static let shared = HTTPClient()

    private let lock = NSLock()
    private var _session: URLSession
    private var mode: ProxyMode = .automatic
    private var customProxy: String = ""

    public static let userAgent = "PaperReader/1.0 (macOS; academic reading tool)"

    private init() {
        _session = Self.makeSession(proxy: nil, direct: false)
    }

    public var session: URLSession { lock.lock(); defer { lock.unlock() }; return _session }

    /// 根据代理设置重建 URLSession
    public func configure(mode: ProxyMode, custom: String) {
        var proxy: ShellEnvironment.ProxySetting? = nil
        var direct = false
        var child: ShellEnvironment.ChildProxy = .inherit
        switch mode {
        case .automatic: proxy = ShellEnvironment.shared.proxyFromEnvironment
        case .system: proxy = nil
        case .custom:
            proxy = ShellEnvironment.parseProxy(custom)
            if let proxy { child = .custom(proxy) }
        case .direct:
            direct = true
            child = .direct
        }
        // Codex、TeX 等子进程也使用同样的代理（以前只有下载生效）
        ShellEnvironment.shared.setChildProxy(child)
        let s = Self.makeSession(proxy: proxy, direct: direct)
        lock.lock()
        self.mode = mode
        self.customProxy = custom
        let old = _session
        _session = s
        lock.unlock()
        old.finishTasksAndInvalidate()
    }

    /// 当前生效的代理描述（用于设置页展示）
    public var effectiveProxyDescription: String {
        lock.lock(); let mode = self.mode; let custom = self.customProxy; lock.unlock()
        switch mode {
        case .automatic:
            if let p = ShellEnvironment.shared.proxyFromEnvironment { return "\(p.scheme)://\(p.host):\(p.port)（来自终端环境变量）" }
            return "跟随系统设置"
        case .system: return "跟随系统设置"
        case .custom: return ShellEnvironment.parseProxy(custom).map { "\($0.scheme)://\($0.host):\($0.port)" } ?? "（地址无效）"
        case .direct: return "直连"
        }
    }

    static func makeSession(proxy: ShellEnvironment.ProxySetting?, direct: Bool) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if direct {
            config.connectionProxyDictionary = [:]
        } else if let p = proxy {
            var dict: [AnyHashable: Any] = [:]
            if p.scheme.hasPrefix("socks") {
                dict[kCFNetworkProxiesSOCKSEnable as String] = 1
                dict[kCFNetworkProxiesSOCKSProxy as String] = p.host
                dict[kCFNetworkProxiesSOCKSPort as String] = p.port
            } else {
                dict[kCFNetworkProxiesHTTPEnable as String] = 1
                dict[kCFNetworkProxiesHTTPProxy as String] = p.host
                dict[kCFNetworkProxiesHTTPPort as String] = p.port
                dict[kCFNetworkProxiesHTTPSEnable as String] = 1
                dict[kCFNetworkProxiesHTTPSProxy as String] = p.host
                dict[kCFNetworkProxiesHTTPSPort as String] = p.port
            }
            dict[kCFNetworkProxiesExceptionsList as String] = ["localhost", "127.0.0.1", "::1"]
            config.connectionProxyDictionary = dict
        }
        return URLSession(configuration: config)
    }

    // MARK: 重试

    static let maxAttempts = 3

    /// 网络抖动类错误可以重试；取消、证书、地址错误等不重试
    static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let u = error as? URLError else { return false }
        switch u.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .notConnectedToInternet, .resourceUnavailable, .badServerResponse, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    /// 429 / 5xx 可以重试
    static func isRetryableStatus(_ code: Int) -> Bool { code == 429 || (500...599).contains(code) }

    /// 重试前的等待：优先使用服务器给的 Retry-After（最多 60 秒），否则指数退避
    static func backoff(attempt: Int, response: HTTPURLResponse?) -> UInt64 {
        if let s = response?.value(forHTTPHeaderField: "Retry-After"), let sec = Double(s.trimmingCharacters(in: .whitespaces)) {
            return UInt64(min(60, max(1, sec)) * 1_000_000_000)
        }
        return UInt64(pow(2.0, Double(attempt)) * 1_500_000_000)
    }

    /// - retryStatus: 遇到 429 / 5xx 是否自动重试
    public func data(from url: URL, retryStatus: Bool = true) async throws -> (Data, HTTPURLResponse) {
        try await send(URLRequest(url: url), retryStatus: retryStatus)
    }

    /// 发送一段 JSON（只用于查询，重复发送没有副作用，所以同样会重试）
    public func post(_ url: URL, json: Data, retryStatus: Bool = true) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = json
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(req, retryStatus: retryStatus)
    }

    private func send(_ request: URLRequest, retryStatus: Bool) async throws -> (Data, HTTPURLResponse) {
        var req = request
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        var attempt = 0
        while true {
            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if retryStatus && Self.isRetryableStatus(http.statusCode) && attempt + 1 < Self.maxAttempts {
                    try await Task.sleep(nanoseconds: Self.backoff(attempt: attempt, response: http))
                    attempt += 1
                    continue
                }
                return (data, http)
            } catch {
                guard Self.isTransient(error), attempt + 1 < Self.maxAttempts else { throw error }
                try await Task.sleep(nanoseconds: Self.backoff(attempt: attempt, response: nil))
                attempt += 1
            }
        }
    }

    /// 下载文件到指定位置，带进度回调（0...1，未知总长时为 -1）。
    /// 先下载到临时文件，`validate` 通过后才替换目标文件，失败时保留原来的文件。
    public func download(from url: URL, to destination: URL, progress: (@Sendable (Double) -> Void)? = nil,
                         validate: ((URL) throws -> Void)? = nil) async throws -> HTTPURLResponse {
        var req = URLRequest(url: url)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        var attempt = 0
        while true {
            do {
                let delegate = DownloadProgressDelegate(progress: progress)
                let (tmp, resp) = try await session.download(for: req, delegate: delegate)
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                guard (200..<300).contains(http.statusCode) else {
                    try? FileManager.default.removeItem(at: tmp)
                    if Self.isRetryableStatus(http.statusCode) && attempt + 1 < Self.maxAttempts {
                        try await Task.sleep(nanoseconds: Self.backoff(attempt: attempt, response: http))
                        attempt += 1
                        continue
                    }
                    throw HTTPError.status(http.statusCode, url)
                }
                defer { try? FileManager.default.removeItem(at: tmp) }
                try validate?(tmp)
                try FileManager.default.ensureDirectory(destination.deletingLastPathComponent())
                // 临时文件可能在另一个卷上（文献库放在外置盘时），moveItem 会自动跨卷复制
                if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                try FileManager.default.moveItem(at: tmp, to: destination)
                return http
            } catch {
                guard Self.isTransient(error), attempt + 1 < Self.maxAttempts else { throw error }
                try await Task.sleep(nanoseconds: Self.backoff(attempt: attempt, response: nil))
                attempt += 1
            }
        }
    }
}

public enum HTTPError: LocalizedError {
    case status(Int, URL)
    public var errorDescription: String? {
        switch self {
        case .status(let code, let url): return "请求失败（HTTP \(code)）：\(url.absoluteString)"
        }
    }
}

final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: (@Sendable (Double) -> Void)?
    private var lastReport = Date.distantPast
    init(progress: (@Sendable (Double) -> Void)?) { self.progress = progress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let progress else { return }
        let now = Date()
        if now.timeIntervalSince(lastReport) < 0.1 { return }
        lastReport = now
        if totalBytesExpectedToWrite > 0 {
            progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        } else {
            progress(-1)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // async API 会自行处理文件
    }
}
