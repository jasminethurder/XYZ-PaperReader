import CryptoKit
import Foundation

/// 检查更新和一键更新。
///
/// 新版本从 GitHub Releases 来。应用没有 Apple 签名，所以靠这几样把关：只从本项目的发布页下载（HTTPS）；
/// 下载的文件和 GitHub 给出的大小、SHA-256 一致；解压出来确实是这个应用、版本对得上、签名没有损坏。
/// 哪一样不对都不会动现在的应用。替换由一个小脚本在应用退出之后做，换不成就把旧的放回去。
public enum AppUpdate {
    public static let repository = "jasminethurder/XYZ-PaperReader"
    public static let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!

    public struct Release: Equatable, Sendable {
        public var version: String
        public var notes: String
        public var page: URL
        public var asset: URL
        public var size: Int
        /// 小写十六进制
        public var sha256: String
        public var published: Date?
    }

    public enum UpdateError: LocalizedError, Equatable {
        case rateLimited
        case server(Int)
        case badReply
        case noAsset(String)
        case mismatch(String)
        case cannotReplace(String)

        public var errorDescription: String? {
            switch self {
            case .rateLimited: return "GitHub 暂时不答复（同一网络查询太频繁），过一小时再试"
            case .server(let c): return "GitHub 没有正常答复（HTTP \(c)）"
            case .badReply: return "看不懂 GitHub 的答复"
            case .noAsset(let v): return "\(v) 的发布页里没有可以自动安装的文件，请到发布页手动下载"
            case .mismatch(let s): return "下载的文件没有通过检查（\(s)），没有安装"
            case .cannotReplace(let s): return s
            }
        }
    }

    // MARK: 版本号

    /// “v1.10.2” → [1, 10, 2]；带 beta 之类后缀的不认
    public static func numbers(_ version: String) -> [Int]? {
        var s = Substring(version.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var out: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 6, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }

    public static func isNewer(_ a: String, than b: String) -> Bool {
        guard var x = numbers(a), var y = numbers(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    // MARK: 查询

    /// 是不是本项目作者名下某个仓库的发布页 / 下载地址。
    /// 仓库以后可能改名：GitHub 会把旧地址的查询转到新仓库，答复里的地址用的是新名字，所以只固定作者，不固定仓库名
    static func isOwnRelease(_ link: String, download: Bool) -> Bool {
        let owner = repository.prefix { $0 != "/" }
        let rest = download ? "download/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+" : "tag/[A-Za-z0-9._-]+"
        return !link.contains("..") && link.range(of: "^https://github\\.com/\(owner)/[A-Za-z0-9._-]+/releases/\(rest)$", options: .regularExpression) != nil
    }

    /// 整理 GitHub 的答复。草稿、预发布、版本号不规则的返回 nil；有新版本但缺少能用的文件时报错
    public static func parse(_ data: Data, localPrefix: String? = nil) throws -> Release? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = o["tag_name"] as? String else { throw UpdateError.badReply }
        if o["draft"] as? Bool == true || o["prerelease"] as? Bool == true { return nil }
        guard let nums = numbers(tag) else { return nil }
        let version = nums.map(String.init).joined(separator: ".")
        let found = (o["assets"] as? [[String: Any]] ?? []).first { a in
            (a["name"] as? String)?.hasSuffix("-macOS-universal.zip") == true && (a["state"] as? String ?? "uploaded") == "uploaded"
        }
        guard let found, let link = found["browser_download_url"] as? String, localPrefix.map({ link.hasPrefix($0) }) ?? isOwnRelease(link, download: true), let asset = URL(string: link),
              let size = found["size"] as? Int, size > 0, size < 500 << 20,
              let digest = (found["digest"] as? String)?.lowercased(), digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy(\.isHexDigit) else { throw UpdateError.noAsset(version) }
        let page = (o["html_url"] as? String).flatMap { isOwnRelease($0, download: false) ? URL(string: $0) : nil } ?? releasesPage
        return Release(version: version, notes: plainNotes(o["body"] as? String ?? ""), page: page, asset: asset, size: size,
                       sha256: String(digest.dropFirst(7)), published: (o["published_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) })
    }

    /// 更新说明只留文字：去掉图片和 HTML 标签；“下载与安装”往后是给第一次安装的人看的，也去掉
    static func plainNotes(_ md: String) -> String {
        var s = md.replacingOccurrences(of: "\r\n", with: "\n")
        for (p, r) in [(#"!\[[^\]]*\]\([^)]*\)"#, ""), (#"<[^>\n]{1,300}>"#, ""), (#"(?s)(^|\n)#+ *下载与安装.*"#, ""), (#"\n{3,}"#, "\n\n")] {
            s = s.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12_000))
    }

    /// 最新的正式版本；feed 只在检查时换成本机文件
    public static func latest(feed: URL = latestURL) async throws -> Release? {
        #if DEBUG
        if feed.isFileURL { return try parse(Data(contentsOf: feed), localPrefix: feed.deletingLastPathComponent().absoluteString) }
        #endif
        let (data, http) = try await HTTPClient.shared.data(from: feed, retryStatus: false)
        switch http.statusCode {
        case 200: return try parse(data)
        case 404: return nil
        case 403, 429: throw UpdateError.rateLimited
        default: throw UpdateError.server(http.statusCode)
        }
    }

    // MARK: 下载和检查

    static func sha256(of file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verify(_ file: URL, _ r: Release) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size == r.size else { throw UpdateError.mismatch("大小不对，可能没有下载完整") }
        guard try sha256(of: file) == r.sha256 else { throw UpdateError.mismatch("校验值不对") }
    }

    /// 下载、校验、解压，返回可以换上去的新应用。work 是放临时文件的目录
    public static func prepare(_ r: Release, bundleId: String, in work: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let zip = work.appendingPathComponent("update.zip")
        #if DEBUG
        if r.asset.isFileURL {
            try FileManager.default.copyItem(at: r.asset, to: zip)
            try verify(zip, r)
            return try await unpack(zip, version: r.version, bundleId: bundleId, in: work)
        }
        #endif
        _ = try await HTTPClient.shared.download(from: r.asset, to: zip, progress: progress, validate: { try verify($0, r) })
        return try await unpack(zip, version: r.version, bundleId: bundleId, in: work)
    }

    static func unpack(_ zip: URL, version: String, bundleId: String, in work: URL) async throws -> URL {
        let dir = work.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let r = try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path], timeout: 180)
        guard r.succeeded else { throw UpdateError.mismatch("解压失败") }
        try? FileManager.default.removeItem(at: zip)
        let apps = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first, let v = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              v.isDirectory == true, v.isSymbolicLink != true else { throw UpdateError.mismatch("里面没有应用") }
        try await validate(app, version: version, bundleId: bundleId)
        return app
    }

    static func validate(_ app: URL, version: String, bundleId: String, system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) async throws {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw UpdateError.mismatch("应用不完整") }
        guard info["CFBundleIdentifier"] as? String == bundleId else { throw UpdateError.mismatch("不是这个应用") }
        guard let v = info["CFBundleShortVersionString"] as? String, numbers(v) != nil, !isNewer(v, than: version), !isNewer(version, than: v) else {
            throw UpdateError.mismatch("版本号和发布页对不上")
        }
        if let min = info["LSMinimumSystemVersion"] as? String, isNewer(min, than: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)") {
            throw UpdateError.cannotReplace("新版本需要 macOS \(min) 或更新的系统，没有安装")
        }
        guard let exe = info["CFBundleExecutable"] as? String, !exe.contains("/"),
              FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(exe)").path) else { throw UpdateError.mismatch("应用不完整") }
        let sign = try await ProcessRunner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], timeout: 120)
        guard sign.succeeded else { throw UpdateError.mismatch("签名已损坏") }
    }

    // MARK: 替换

    /// 现在这个应用能不能就地替换；不能时返回给用户看的原因
    public static func obstacle(for app: URL, fm: FileManager = .default) -> String? {
        if app.path.contains("/AppTranslocation/") {
            return "应用是从下载的位置直接打开的，macOS 不让它更新自己。先退出，把 XYZ PaperReader 拖进「应用程序」再打开"
        }
        guard app.pathExtension == "app" else { return "现在运行的不是打包好的应用，不能自动更新" }
        guard fm.isWritableFile(atPath: app.deletingLastPathComponent().path), fm.isWritableFile(atPath: app.path) else {
            return "没有权限替换 \(app.deletingLastPathComponent().path) 里的应用，请到发布页手动下载"
        }
        return nil
    }

    /// 和应用在同一个磁盘上的临时目录，换的时候只是改名，不会换到一半
    public static func workDirectory(for app: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    }

    /// 参数：进程号 现在的应用 新应用 临时目录 打开应用的命令。
    /// 等应用退出（最多 60 秒，没退出就什么都不做）→ 旧的挪开 → 新的放上去 → 打开。哪一步不成就把旧的放回去
    static let swapScript = """
    pid="$1"; app="$2"; new="$3"; work="$4"; opener="$5"
    n=0
    while kill -0 "$pid" 2>/dev/null; do
      n=$((n + 1)); [ "$n" -gt 300 ] && exit 2
      sleep 0.2
    done
    old="$work/old.app"
    if ! mv "$app" "$old"; then "$opener" "$app"; rm -rf "$work"; exit 1; fi
    if mv "$new" "$app" && "$opener" "$app"; then
      rm -rf "$work"
      exit 0
    fi
    [ -e "$app" ] && mv "$app" "$work/failed.app"
    if mv "$old" "$app"; then "$opener" "$app"; rm -rf "$work"; fi
    exit 1
    """

    /// 启动替换脚本，之后应用应当马上退出
    public static func startSwap(app: URL, with new: URL, work: URL, pid: Int32 = ProcessInfo.processInfo.processIdentifier, opener: String = "/usr/bin/open") throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", swapScript, "paper-reader-update", String(pid), app.path, new.path, work.path, opener]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }
}
