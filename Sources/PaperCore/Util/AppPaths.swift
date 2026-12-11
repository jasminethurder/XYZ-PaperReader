import Foundation

public enum AppPaths {
    public static let appName = "PaperReader"

    /// ~/Library/Application Support/PaperReader
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let url = base.appendingPathComponent(appName, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 应用私有工具目录（如自动下载的 tectonic）
    public static var toolsDirectory: URL {
        supportDirectory.appendingPathComponent("bin", isDirectory: true)
    }

    /// Codex 线程的工作目录（只读沙箱下运行，不会写入）
    public static var codexWorkDirectory: URL {
        let url = supportDirectory.appendingPathComponent("codex-work", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 默认文献库位置：~/PaperReader Library
    /// （放在主目录下而不是“文稿”中：macOS 对文稿/桌面/下载等文件夹有隐私保护，
    ///   访问时会弹窗请求授权，且未正式签名的应用每次更新后都可能需要重新授权）
    public static var defaultLibraryDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("PaperReader Library", isDirectory: true)
    }

    /// 路径是否在会被 iCloud 云盘或其他网盘自动同步的位置里
    public static func isCloudSynced(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        let p = url.standardizedFileURL.path
        return ["Library/Mobile Documents", "Library/CloudStorage"].map { home + "/" + $0 }.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// 只按字面整理路径：去掉多余的 "/"、"." 和 ".."，把 /private/tmp、/private/var、/private/etc 写成短的那种。
    /// 不看磁盘，所以同一个设置每次算出来都一样。（系统的 standardizedFileURL 只在路径已经存在时才去掉 /private，
    /// 同一个文件夹建好前后会得到两种写法。）
    public static func lexicalPath(_ url: URL) -> String {
        var parts: [String] = []
        for c in (url.path as NSString).expandingTildeInPath.split(separator: "/", omittingEmptySubsequences: true) {
            switch c {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(c))
            }
        }
        if parts.count >= 2, parts[0] == "private", ["tmp", "var", "etc"].contains(parts[1]) { parts.removeFirst() }
        return ("/" + parts.joined(separator: "/")).precomposedStringWithCanonicalMapping
    }

    /// 实际位置：已经存在的那一段解析掉符号链接，还没建好的部分原样接在后面
    public static func resolvedPath(_ url: URL) -> String {
        var parts = lexicalPath(url).split(separator: "/").map(String.init)
        var tail: [String] = []
        while true {
            if let real = realpath("/" + parts.joined(separator: "/"), nil) {
                defer { free(real) }
                let base = String(cString: real)
                if tail.isEmpty { return base }
                return (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
            }
            guard let last = parts.popLast() else { return "/" + tail.reversed().joined(separator: "/") }
            tail.append(last)
        }
    }

    /// inner 是不是 outer 本身，或者在它里面。按实际位置比（解析符号链接，不分大小写），两个都可以还没建好
    public static func contains(_ outer: URL, _ inner: URL) -> Bool {
        let key = { (u: URL) in resolvedPath(u).precomposedStringWithCanonicalMapping.lowercased() }
        let o = key(outer), i = key(inner)
        return i == o || i.hasPrefix(o == "/" ? o : o + "/")
    }

    /// 路径是否位于 macOS 隐私保护的文件夹中（访问时会弹出授权请求）
    public static func isPrivacyProtected(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        let p = url.standardizedFileURL.path
        let protected = ["Documents", "Desktop", "Downloads", "Library/Mobile Documents", "Pictures", "Movies", "Music"].map { home + "/" + $0 }
        return protected.contains { p == $0 || p.hasPrefix($0 + "/") } || p.hasPrefix("/Volumes/")
    }
}

public extension FileManager {
    func ensureDirectory(_ url: URL) throws {
        try createDirectory(at: url, withIntermediateDirectories: true)
    }

    func fileExists(_ url: URL) -> Bool { fileExists(atPath: url.path) }

    func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 递归列出目录下所有文件（跳过隐藏文件）
    func allFiles(under root: URL) -> [URL] {
        guard let e = enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in e {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { result.append(url) }
        }
        return result
    }

    func copyReplacing(_ src: URL, to dst: URL) throws {
        if fileExists(atPath: dst.path) { try removeItem(at: dst) }
        try copyItem(at: src, to: dst)
    }
}

public extension URL {
    /// 相对于某个根目录的路径
    func relativePath(from root: URL) -> String {
        let a = standardizedFileURL.resolvingSymlinksInPath().path
        let b = root.standardizedFileURL.resolvingSymlinksInPath().path
        if a.hasPrefix(b + "/") { return String(a.dropFirst(b.count + 1)) }
        return lastPathComponent
    }
}

public enum JSONFile {
    /// 两份 JSON 的内容是不是一样（键的顺序、空白不算）
    public static func sameContent(_ a: Data, _ b: Data) -> Bool {
        if a == b { return true }
        guard let x = try? JSONSerialization.jsonObject(with: a, options: [.fragmentsAllowed]) as? NSObject,
              let y = try? JSONSerialization.jsonObject(with: b, options: [.fragmentsAllowed]) as? NSObject else { return false }
        return x.isEqual(y)
    }

    /// 内容没变就不动文件，返回有没有写。
    /// 同一份内容每次编码出来键的顺序都可能不同；照写的话文件每次都“变了”，同步时会被当成一次改动传给别的设备。
    @discardableResult
    public static func writeIfChanged(_ data: Data, to url: URL) throws -> Bool {
        // 内容一样时长度必然一样（只是顺序不同），先比长度：翻译过程中反复保存时不用每次都把旧文件读出来
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue == data.count,
           let old = try? Data(contentsOf: url), sameContent(old, data) { return false }
        try data.write(to: url, options: .atomic)
        return true
    }
}

public enum TextFile {
    /// 读取文本文件：优先 UTF-8，失败时退回 Latin-1（部分老 arXiv 源码不是 UTF-8）
    public static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    public static func write(_ s: String, to url: URL) throws {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        try s.data(using: .utf8)!.write(to: url, options: .atomic)
    }
}
