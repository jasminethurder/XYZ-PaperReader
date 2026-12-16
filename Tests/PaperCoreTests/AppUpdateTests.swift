import Foundation
import Testing
@testable import PaperCore

@Suite("检查更新和一键更新")
struct AppUpdateTests {
    private let fm = FileManager.default

    private func tempDir() throws -> URL {
        let d = fm.temporaryDirectory.appendingPathComponent("update-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d.resolvingSymlinksInPath()
    }

    private func reply(tag: String = "v1.3.0", name: String = "PaperReader-1.3.0-macOS-universal.zip", url: String? = nil, digest: String? = "sha256:" + String(repeating: "Ab", count: 32),
                       draft: Bool = false, pre: Bool = false, body: String = "") throws -> Data {
        var asset: [String: Any] = ["name": name, "size": 1000, "state": "uploaded",
                                    "browser_download_url": url ?? "https://github.com/jasminethurder/XYZ-PaperReader/releases/download/v1.3.0/\(name)"]
        if let digest { asset["digest"] = digest }
        return try JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": pre, "body": body, "published_at": "2026-12-16T01:02:03Z",
                                                           "html_url": "https://github.com/jasminethurder/XYZ-PaperReader/releases/tag/\(tag)", "assets": [asset]])
    }

    @Test("版本号按数字比，不按字符串比")
    func versions() {
        #expect(AppUpdate.isNewer("1.10.0", than: "1.9.9") && AppUpdate.isNewer("v1.3", than: "1.2.9") && AppUpdate.isNewer("2", than: "1.99.99"))
        #expect(!AppUpdate.isNewer("1.2.0", than: "1.2") && !AppUpdate.isNewer("1.2.0", than: "1.2.0") && !AppUpdate.isNewer("1.1.9", than: "1.2.0"))
        #expect(AppUpdate.numbers("1.3.0-beta") == nil && AppUpdate.numbers("") == nil && AppUpdate.numbers("1..2") == nil && !AppUpdate.isNewer("latest", than: "1.0"))
    }

    @Test("读得懂发布信息；草稿、预发布不算；地址不对或没有校验值的不装")
    func parsing() throws {
        let r = try #require(try AppUpdate.parse(reply(body: "![图](https://x/y.webp)\r\n\r\n## 新功能\r\n- **同步** <br>\r\n\r\n## 下载与安装\r\n\r\n1. 下载")))
        #expect(r.version == "1.3.0" && r.size == 1000 && r.sha256 == String(repeating: "ab", count: 32) && r.published != nil)
        #expect(r.notes == "## 新功能\n- **同步**")
        #expect(try AppUpdate.parse(reply(draft: true)) == nil && AppUpdate.parse(reply(pre: true)) == nil && AppUpdate.parse(reply(tag: "nightly")) == nil)
        // 仓库改名之后，GitHub 的答复里是新名字的地址
        let renamed = try #require(try AppUpdate.parse(reply(name: "New-Name-1.3.0-macOS-universal.zip", url: "https://github.com/jasminethurder/New-Name/releases/download/v1.3.0/New-Name-1.3.0-macOS-universal.zip")))
        #expect(renamed.asset.path.hasPrefix("/jasminethurder/New-Name/"))
        let bad: [Data] = [try reply(url: "https://github.com/someone-else/XYZ-PaperReader/releases/download/v1.3.0/PaperReader-1.3.0-macOS-universal.zip"),
                           try reply(url: "https://github.com/jasminethurder.evil/XYZ-PaperReader/releases/download/v1.3.0/PaperReader-1.3.0-macOS-universal.zip"),
                           try reply(digest: nil), try reply(digest: "sha256:123"), try reply(name: "source.zip"),
                           try reply(url: "https://example.com/PaperReader-1.3.0-macOS-universal.zip"),
                           try reply(url: "http://github.com/jasminethurder/XYZ-PaperReader/releases/download/v1.3.0/a.zip"),
                           try reply(url: "https://github.com/jasminethurder/XYZ-PaperReader/releases/download/../../../other/a.zip")]
        for d in bad { #expect(throws: AppUpdate.UpdateError.noAsset("1.3.0")) { try AppUpdate.parse(d) } }
        #expect(throws: AppUpdate.UpdateError.badReply) { try AppUpdate.parse(Data("<html>".utf8)) }
    }

    /// 一个签过名的空壳应用
    private func makeApp(_ app: URL, version: String, id: String = "app.paperreader.updatetest", minSystem: String = "14.0") async throws {
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/PaperReader").path)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "PaperReader",
                                   "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": minSystem]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let r = try await ProcessRunner.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app.path])
        #expect(r.succeeded, "\(r.stderr)")
    }

    private func version(_ app: URL) -> String? {
        (try? PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    @Test("下载的文件逐项检查：大小、校验值、应用标识、版本、系统要求、签名")
    func verification() async throws {
        let d = try tempDir()
        defer { try? fm.removeItem(at: d) }
        let app = d.appendingPathComponent("src/Paper Reader.app"), zip = d.appendingPathComponent("a.zip")
        try await makeApp(app, version: "1.3.0")
        #expect(try await ProcessRunner.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", app.path, zip.path]).succeeded)
        let size = try #require(try fm.attributesOfItem(atPath: zip.path)[.size] as? Int)
        let good = AppUpdate.Release(version: "1.3.0", notes: "", page: AppUpdate.releasesPage, asset: zip, size: size, sha256: try AppUpdate.sha256(of: zip))
        func work(_ n: String) throws -> URL { let w = d.appendingPathComponent(n); try fm.createDirectory(at: w, withIntermediateDirectories: true); return w }

        let new = try await AppUpdate.prepare(good, bundleId: "app.paperreader.updatetest", in: work("w1"))
        #expect(version(new) == "1.3.0")
        var r = good; r.size += 1
        await #expect(throws: AppUpdate.UpdateError.self) { try await AppUpdate.prepare(r, bundleId: "app.paperreader.updatetest", in: work("w2")) }
        r = good; r.sha256 = String(repeating: "0", count: 64)
        await #expect(throws: AppUpdate.UpdateError.mismatch("校验值不对")) { try await AppUpdate.prepare(r, bundleId: "app.paperreader.updatetest", in: work("w3")) }
        r = good; r.version = "1.4.0"
        await #expect(throws: AppUpdate.UpdateError.mismatch("版本号和发布页对不上")) { try await AppUpdate.prepare(r, bundleId: "app.paperreader.updatetest", in: work("w4")) }
        await #expect(throws: AppUpdate.UpdateError.mismatch("不是这个应用")) { try await AppUpdate.prepare(good, bundleId: "com.example.other", in: work("w5")) }
        await #expect(throws: AppUpdate.UpdateError.self) {
            try await AppUpdate.validate(app, version: "1.3.0", bundleId: "app.paperreader.updatetest", system: OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0))
        }
        // 签名之后又被改过
        try Data("x".utf8).write(to: app.appendingPathComponent("Contents/extra"))
        await #expect(throws: AppUpdate.UpdateError.mismatch("签名已损坏")) { try await AppUpdate.validate(app, version: "1.3.0", bundleId: "app.paperreader.updatetest") }
    }

    @Test("替换：等应用退出才动手；打不开新的就换回旧的；新的不见了旧的也还在")
    func swapping() async throws {
        let d = try tempDir()
        defer { try? fm.removeItem(at: d) }
        // 代替 open 的脚本：记下打开的是哪个版本；版本是 6.6.6 时当作打不开
        let opener = d.appendingPathComponent("opener.sh"), log = d.appendingPathComponent("opened.txt")
        try """
        #!/bin/sh
        v=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist")
        echo "$v" >> "\(log.path)"
        [ "$v" != "6.6.6" ]
        """.write(to: opener, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)

        func run(_ name: String, newVersion: String?) async throws -> (code: Int32, version: String?, opened: [String], workGone: Bool) {
            try? fm.removeItem(at: log)
            let app = d.appendingPathComponent("\(name) it's/Paper Reader.app"), work = d.appendingPathComponent("\(name)-work"), new = work.appendingPathComponent("new/Paper Reader.app")
            try await makeApp(app, version: "1.2.0")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            if let newVersion { try await makeApp(new, version: newVersion) }
            // 假装是还没退出的应用
            let running = Process()
            running.executableURL = URL(fileURLWithPath: "/bin/sleep")
            running.arguments = ["1.2"]
            try running.run()
            let p = try AppUpdate.startSwap(app: app, with: new, work: work, pid: running.processIdentifier, opener: opener.path)
            try await Task.sleep(for: .seconds(0.5))
            #expect(version(app) == "1.2.0", "应用还没退出就动了")
            for _ in 0..<100 where p.isRunning { try await Task.sleep(for: .seconds(0.1)) }
            #expect(!p.isRunning)
            let opened = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            return (p.terminationStatus, version(app), opened, !fm.fileExists(atPath: work.path))
        }
        let ok = try await run("ok", newVersion: "1.3.0")
        #expect(ok.code == 0 && ok.version == "1.3.0" && ok.opened == ["1.3.0"] && ok.workGone)
        let broken = try await run("broken", newVersion: "6.6.6")
        #expect(broken.code == 1 && broken.version == "1.2.0" && broken.opened == ["6.6.6", "1.2.0"] && broken.workGone)
        let missing = try await run("missing", newVersion: nil)
        #expect(missing.code == 1 && missing.version == "1.2.0" && missing.opened == ["1.2.0"])
    }

    @Test("不能就地替换的情况说得出原因")
    func obstacles() throws {
        let d = try tempDir()
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.path); try? fm.removeItem(at: d) }
        let app = d.appendingPathComponent("Paper Reader.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(AppUpdate.obstacle(for: app) == nil)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: d.path)
        #expect(AppUpdate.obstacle(for: app)?.contains("没有权限") == true)
        #expect(AppUpdate.obstacle(for: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Paper Reader.app"))?.contains("应用程序") == true)
        #expect(AppUpdate.obstacle(for: URL(fileURLWithPath: "/tmp/PaperReader")) != nil)
    }
}
