import Foundation
import Testing
@testable import PaperCore

@Suite("Codex 更新后认得出来")
struct CodexStampTests {
    @Test("可执行文件被换掉、或者链接指到了新版本：样子都会变；没动就不变")
    func stamp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-stamp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("1.0/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("1.1/bin"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("1.0/bin/codex"), new = dir.appendingPathComponent("1.1/bin/codex")
        try Data("old".utf8).write(to: old)
        try Data("old".utf8).write(to: new)
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: new.path)

        // Homebrew 那样：bin/codex 是个链接，更新时指到带新版本号的目录
        let link = dir.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
        let a = try #require(CodexService.stamp(of: link.path))
        #expect(CodexService.stamp(of: link.path) == a)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: new)
        #expect(CodexService.stamp(of: link.path) != a)

        // 应用包里那样：同一个位置的文件被换掉（时间或大小变了）
        let b = try #require(CodexService.stamp(of: old.path))
        try FileManager.default.setAttributes([.modificationDate: past.addingTimeInterval(60)], ofItemAtPath: old.path)
        let c = try #require(CodexService.stamp(of: old.path))
        #expect(c != b)
        try Data("newer".utf8).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: past.addingTimeInterval(60)], ofItemAtPath: old.path)
        #expect(CodexService.stamp(of: old.path) != c)

        #expect(CodexService.stamp(of: dir.appendingPathComponent("missing").path) == nil)
    }
}

@Suite("一键检查 Codex")
struct CodexDoctorTests {
    private func executable(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test("按顺序找：设置里填的、终端的 PATH、常见位置；同一个文件只列一次；Node 版本管理器里新版本在前")
    func searchPaths() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-doctor-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let brew = home.appendingPathComponent("brew/bin/codex")
        try executable(brew)
        try executable(home.appendingPathComponent(".nvm/versions/node/v20.11.0/bin/codex"))
        try executable(home.appendingPathComponent(".nvm/versions/node/v22.3.0/bin/codex"))
        try executable(home.appendingPathComponent(".npm-global/bin/codex"))
        // 一个指向 brew 那份的链接：不该再列一次
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".local/bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".local/bin/codex"), withDestinationURL: brew)
        // 不可执行的不算
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".bun/bin"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: home.appendingPathComponent(".bun/bin/codex"))

        let found = CodexDoctor.searchPaths(home: home.path, pathDirs: [home.appendingPathComponent("brew/bin").path, "/nonexistent/dir"],
                                            override: " /nonexistent/bin/codex ")
            .filter { $0.path.hasPrefix(home.path) || $0.origin == "设置里填的" }
        let rel = found.map { $0.path.replacingOccurrences(of: home.path + "/", with: "") }
        #expect(rel == ["/nonexistent/bin/codex", "brew/bin/codex", ".npm-global/bin/codex", ".nvm/versions/node/v22.3.0/bin/codex", ".nvm/versions/node/v20.11.0/bin/codex"])
        #expect(found[0].origin == "设置里填的")
        #expect(found[1].origin == "终端的 PATH")
        #expect(found[2].origin == "npm" && found[3].origin == "npm")
        // 没填路径时不多出一行
        #expect(CodexDoctor.searchPaths(home: home.path, pathDirs: [], override: "  ").allSatisfy { $0.origin != "设置里填的" })
    }

    @Test("版本号、谁更新、挑哪一个")
    func versions() {
        #expect(CodexDoctor.versionNumber("codex-cli 0.177.4\n") == "0.177.4")
        #expect(CodexDoctor.versionNumber("codex 1.0.0-beta.2") == "1.0.0-beta.2")
        #expect(CodexDoctor.versionNumber("command not found") == nil)
        #expect(CodexDoctor.isNewer("0.177.4", than: "0.98.0"))
        #expect(!CodexDoctor.isNewer("0.98.0", than: "0.177.4"))
        func c(_ p: String, _ v: String?) -> CodexDoctor.Candidate { .init(path: p, origin: "", realPath: p, version: v, problem: v == nil ? "x" : nil) }
        // 版本最新的；一样新时取排在前面的；运行不了的不算
        #expect(CodexDoctor.pickBest([c("/a", nil), c("/b", "0.98.0"), c("/c", "0.177.4"), c("/d", "0.177.4")])?.path == "/c")
        #expect(CodexDoctor.pickBest([c("/a", nil)]) == nil)
        var r = CodexDoctor.Report()
        r.candidates = [c("/b", "0.98.0"), c("/c", "0.177.4"), c("/a", nil)]
        #expect(r.mixedVersions && r.working.count == 2)
    }

    @Test("登录状态：命令行的说法、后台进程的说法")
    func login() {
        #expect(CodexDoctor.parseLogin(exitCode: 0, output: "Logged in using ChatGPT\n") == .loggedIn("Logged in using ChatGPT"))
        #expect(CodexDoctor.parseLogin(exitCode: 1, output: "Not logged in\n") == .notLoggedIn)
        #expect(CodexDoctor.parseLogin(exitCode: 2, output: "error: unrecognized subcommand 'status'\n") == .unknown("error: unrecognized subcommand 'status'"))
        // 要求登录而没有账号才算没登录；用自己的模型服务（不要求登录）不算
        #expect(CodexService.needsLogin(accountRead: ["account": NSNull(), "requiresOpenaiAuth": true]))
        #expect(CodexService.needsLogin(accountRead: ["requiresOpenaiAuth": true]))
        #expect(!CodexService.needsLogin(accountRead: ["account": NSNull(), "requiresOpenaiAuth": false]))
        #expect(!CodexService.needsLogin(accountRead: ["account": ["type": "chatgpt"], "requiresOpenaiAuth": true]))
        #expect(!CodexService.needsLogin(accountRead: [:]))
    }
}
