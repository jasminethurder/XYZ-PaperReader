import Foundation

/// 一台参与同步的设备（显示在设置里）
public struct SyncDeviceInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// 应用版本
    public var app: String
    public var updatedAt: Date

    public init(id: String, name: String, app: String, updatedAt: Date) {
        self.id = id
        self.name = name
        self.app = app
        self.updatedAt = updatedAt
    }
}

public enum SyncError: LocalizedError {
    case newerFormat(Int)
    case folderUnavailable(String)
    /// macOS 的隐私保护没有放行（iCloud 云盘、文稿、桌面这些位置要用户点“允许”）
    case noPermission
    case libraryUnavailable
    case libraryLooksEmpty(Int)
    /// 上一轮还没结束
    case busy

    public var errorDescription: String? {
        switch self {
        case .newerFormat: return "同步文件夹是更新版本的 XYZ PaperReader 建的，请先更新这台 Mac 上的应用"
        case .folderUnavailable(let why): return "同步文件夹用不了：\(why)"
        case .noPermission: return "macOS 没有允许 XYZ PaperReader 访问同步文件夹。请在「系统设置 → 隐私与安全性 → 文件与文件夹」里允许 XYZ PaperReader 访问这个位置（默认是 iCloud 云盘），再点「立即同步」"
        case .libraryUnavailable: return "文献库现在读不到，同步已暂停"
        case .libraryLooksEmpty(let n): return "文献库里原来的 \(n) 篇论文都不见了，为安全起见同步已暂停"
        case .busy: return "上一轮同步还没结束"
        }
    }
}

/// 同步文件夹的布局：
///
///     format.json                 格式版本，建好后不再改
///     说明.txt
///     devices/<设备>/device.json   设备名、应用版本
///     devices/<设备>/library.json  文件夹、标签颜色、智能分类
///     devices/<设备>/papers/<论文>.json
///     files/<前两位>/<内容的 SHA-256>.<扩展名>   文档内容，写一次不再改
///
/// 每台设备只写自己的 devices/<设备>/，所以 iCloud 里不会出现两台设备改同一个文件的冲突。
public struct SyncFolder: Sendable {
    public static let formatVersion = 1
    public let root: URL

    public init(root: URL) { self.root = root }

    /// iCloud 云盘在本机的位置
    public static var iCloudDrive: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }
    public static var iCloudDriveAvailable: Bool { FileManager.default.isDirectory(iCloudDrive) }
    /// 软件改过名，这个文件夹名不跟着改：已经在同步的几台 Mac 要继续用同一个文件夹
    public static var defaultRoot: URL { iCloudDrive.appendingPathComponent("Paper Reader", isDirectory: true) }

    /// 同步文件夹和文献库不能互相套着放
    public enum Placement: Equatable, Sendable { case ok, insideLibrary, containsLibrary }

    /// 两个文件夹都可以还没建好；按实际位置比，所以绕一道符号链接也认得出来
    public static func placement(folder: URL, library: URL) -> Placement {
        if AppPaths.contains(library, folder) { return .insideLibrary }
        if AppPaths.contains(folder, library) { return .containsLibrary }
        return .ok
    }

    public var devices: URL { root.appendingPathComponent("devices", isDirectory: true) }
    public var files: URL { root.appendingPathComponent("files", isDirectory: true) }
    var formatURL: URL { root.appendingPathComponent("format.json") }

    public func device(_ id: String) -> URL { devices.appendingPathComponent(id, isDirectory: true) }
    public func deviceInfo(_ id: String) -> URL { device(id).appendingPathComponent("device.json") }
    public func libraryRecord(_ id: String) -> URL { device(id).appendingPathComponent("library.json") }
    public func papers(_ id: String) -> URL { device(id).appendingPathComponent("papers", isDirectory: true) }
    public func paperRecord(device id: String, paper: String) -> URL { papers(id).appendingPathComponent(paper + ".json") }

    public func blob(_ hash: String, name: String) -> URL {
        let ext = (name as NSString).pathExtension
        return files.appendingPathComponent(String(hash.prefix(2)), isDirectory: true)
            .appendingPathComponent(ext.isEmpty ? hash : hash + "." + ext)
    }

    /// 论文编号、设备编号会用作文件名：只接受不带路径的普通名字
    public static func isSafeName(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 120, !s.hasPrefix(".") else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }

    private struct Format: Codable {
        var format: Int
        var app: String
    }

    /// 建好目录；文件夹是更新的格式时报错（不去改看不懂的数据）
    public func prepare(device id: String) throws {
        let fm = FileManager.default
        do {
            try fm.ensureDirectory(papers(id))
            try fm.ensureDirectory(files)
        } catch {
            throw Self.isPermissionError(error) ? SyncError.noPermission : SyncError.folderUnavailable(error.localizedDescription)
        }
        if let data = Self.read(formatURL), let f = try? JSONDecoder().decode(Format.self, from: data) {
            if f.format > Self.formatVersion { throw SyncError.newerFormat(f.format) }
        } else if !fm.fileExists(atPath: formatURL.path) {
            let data = (try? JSONEncoder().encode(Format(format: Self.formatVersion, app: "Paper Reader"))) ?? Data()
            try? Self.write(data, to: formatURL)
            let note = "这个文件夹由 XYZ PaperReader 用来在多台 Mac 之间同步文献库。\n请不要手动修改或删除里面的文件；不想再同步时，在每台 Mac 的「设置 → 同步」里关掉即可。\n这里只有论文的条目、标签、笔记、标注、对话、译文文字这些小文件，原文 PDF 不在这里。\n"
            try? Self.write(Data(note.utf8), to: root.appendingPathComponent("说明.txt"))
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(e.code) { return true }
        if e.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(e.code) { return true }
        if let under = e.userInfo[NSUnderlyingErrorKey] as? NSError { return isPermissionError(under) }
        return false
    }

    // MARK: 读写（文件可能还在 iCloud 上）

    public enum Availability: Sendable { case ready, pending, missing }

    /// 文件在不在本机。被 iCloud 移走的文件：请它下载，这一轮先跳过，不卡住等
    public static func availability(of url: URL) -> Availability {
        var u = url
        u.removeAllCachedResourceValues()
        guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]), v.isRegularFile == true else {
            // 较早的系统上，还没下载的文件是一个叫 “.名字.icloud” 的占位文件
            if FileManager.default.fileExists(atPath: placeholder(for: url).path) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                return .pending
            }
            return .missing
        }
        if v.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            return .pending
        }
        return .ready
    }

    static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
    }

    /// 文件夹里还只是占位文件的那些：请 iCloud 下载，返回个数
    static func requestPlaceholders(in dir: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var n = 0
        for name in names where name.hasPrefix(".") && name.hasSuffix(".icloud") {
            let real = String(name.dropFirst().dropLast(".icloud".count))
            guard !real.isEmpty else { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: dir.appendingPathComponent(real))
            n += 1
        }
        return n
    }

    public static func read(_ url: URL) -> Data? {
        guard availability(of: url) == .ready else { return nil }
        return try? Data(contentsOf: url)
    }

    public static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
    }

    public enum StoreResult: Sendable { case stored, changed, failed }

    /// 把一份文档放进 files/（已经有同样内容时不重复放）。
    /// 复制的过程中文件又被改了（内容和 `hash` 对不上）时返回 `.changed`，什么都不留下
    public func storeBlob(from file: URL, hash: String, name: String) -> StoreResult {
        let fm = FileManager.default
        let target = blob(hash, name: name)
        if fm.fileExists(atPath: target.path) { return .stored }
        do {
            try fm.ensureDirectory(target.deletingLastPathComponent())
            // 先复制成临时名字、核对内容，再改名：别的设备不会看到只写了一半的、或者内容和名字对不上的文件
            let tmp = target.deletingLastPathComponent().appendingPathComponent(".tmp-" + UUID().uuidString)
            try fm.copyItem(at: file, to: tmp)
            guard SyncHash.file(tmp) == hash else {
                try? fm.removeItem(at: tmp)
                return .changed
            }
            do { try fm.moveItem(at: tmp, to: target) } catch {
                try? fm.removeItem(at: tmp)
                return fm.fileExists(atPath: target.path) ? .stored : .failed
            }
            return .stored
        } catch {
            return .failed
        }
    }

    /// 同步文件夹里有哪些设备
    public func deviceIDs() -> [String] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: devices, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return dirs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent).filter(Self.isSafeName).sorted()
    }
}
