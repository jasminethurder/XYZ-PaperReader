import SwiftUI
import WebKit
import PDFKit
import PaperCore

/// 在隐藏的 WebView 里打开网页，用 Resources/web/extract.js 提取文章结构。
/// 用浏览器自己的 DOM：HTML5 标签、不规范的 HTML、靠脚本渲染的页面都能处理。
@MainActor
final class WebPageLoader: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    enum LoaderError: LocalizedError {
        case timeout, noResult
        var errorDescription: String? {
            switch self {
            case .timeout: return "网页加载超时"
            case .noResult: return "无法读取网页内容"
            }
        }
    }

    private let webView: WKWebView
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    private init(javaScript: Bool) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = javaScript
        config.mediaTypesRequiringUserActionForPlayback = .all
        // DOM 解析完就开始提取，不必等图片、内嵌的交互图表等全部加载完（那可能要几十秒）
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: "window.webkit.messageHandlers.prReady.postMessage(1)",
                                       injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = ucc
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 1600), configuration: config)
        super.init()
        ucc.add(WeakScriptHandler(self), name: "prReady")
        webView.navigationDelegate = self
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { complete(.success(())) }
    }

    /// 用已经下载的 HTML 提取（不执行网页自己的脚本，快且安全）
    static func extract(data: Data, encoding: String?, baseURL: URL) async throws -> WebDocument {
        let loader = WebPageLoader(javaScript: false)
        return try await loader.run(settle: 0) {
            loader.webView.load(data, mimeType: "text/html", characterEncodingName: encoding ?? "utf-8", baseURL: baseURL)
        }
    }

    /// 完整加载网页（执行脚本），用于正文由脚本生成的页面
    static func extract(url: URL) async throws -> WebDocument {
        let loader = WebPageLoader(javaScript: true)
        return try await loader.run(settle: 3) {
            loader.webView.load(URLRequest(url: url, timeoutInterval: 30))
        }
    }

    private func run(settle: Double, load: () -> Void) async throws -> WebDocument {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            continuation = c
            load()
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
                MainActor.assumeIsolated { self?.complete(.failure(LoaderError.timeout)) }
            }
        }
        if settle > 0 { try await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000)) }
        let script = try String(contentsOf: WebResources.directory.appendingPathComponent("extract.js"), encoding: .utf8)
        let json: String = try await withCheckedThrowingContinuation { c in
            webView.evaluateJavaScript(script) { result, error in
                if let s = result as? String { c.resume(returning: s) } else { c.resume(throwing: error ?? LoaderError.noResult) }
            }
        }
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "prReady")
        return try JSONDecoder().decode(WebDocument.self, from: Data(json.utf8))
    }

    private func complete(_ result: Result<Void, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        finished = true
        c.resume(with: result)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { complete(.success(())) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { complete(.failure(error)) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { complete(.failure(error)) }
    }

    /// 页面加载完成后不再允许它自己跳转到别的页面
    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                             decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        MainActor.assumeIsolated {
            let mainFrame = navigationAction.targetFrame?.isMainFrame ?? false
            decisionHandler(mainFrame && finished ? .cancel : .allow)
        }
    }
}

extension AppModel {
    /// 应用内打开网页时使用的代理（与下载、Codex 一致；“跟随系统”时返回 nil）
    var webProxy: ShellEnvironment.ProxySetting? {
        switch settings.proxyMode {
        case .custom: return ShellEnvironment.parseProxy(settings.customProxy)
        case .automatic: return ShellEnvironment.shared.proxyFromEnvironment
        case .system, .direct: return nil
        }
    }

    /// 粘贴的链接：arXiv → 按 arXiv 论文添加；其它网页或 PDF 链接 → 网页导入
    func addLink(_ input: String, collection: String? = nil) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHTTP = s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://")
        if ArxivID.looksLikeArxiv(s) || (!isHTTP && ArxivID.parse(s) != nil) {
            addArxiv(s, collection: collection)
        } else if WebURL.normalize(s) != nil {
            addWebPage(s, collection: collection)
        } else {
            toast("无法识别的链接", error: true)
        }
    }

    /// 能否当作链接添加（arXiv 编号或网址）
    static func canAddLink(_ s: String) -> Bool {
        ArxivID.parse(s) != nil || WebURL.normalize(s) != nil
    }

    @discardableResult
    func addWebPage(_ input: String, collection: String? = nil, reveal: Bool = true) -> String? {
        guard let url = WebURL.normalize(input) else {
            toast("无法识别的链接", error: true)
            return nil
        }
        let pid = WebURL.paperId(for: url)
        if paper(pid) != nil {
            if reveal {
                selection = [pid]
                toast("这个网页已经在文献库中")
            }
            return pid
        }
        var p = Paper(id: pid, origin: .web, title: "正在获取网页：\(url.host ?? url.absoluteString)…")
        p.sourceURL = url.absoluteString
        p.sourceKind = .webPage
        p.tags = ["网页"]
        if let collection { p.collections = [collection] }
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        if reveal {
            selection = [pid]
            if sidebar != .all, sidebar != nil {
                if case .collection(let c) = sidebar, c == collection {} else { sidebar = .all }
            }
        }
        importWeb(pid, url: url)
        return pid
    }

    func importWeb(_ pid: String, url: URL) {
        let files = files(pid)
        runJob(pid, .download, label: "导入网页", retry: { [weak self] in self?.importWeb(pid, url: url) }) { [weak self] rep in
            guard let self else { return }
            rep.report("下载网页", -1, nil)
            let (data, resp) = try await HTTPClient.shared.data(from: url)
            guard (200..<300).contains(resp.statusCode) else { throw HTTPError.status(resp.statusCode, url) }
            let finalURL = resp.url ?? url
            try FileManager.default.ensureDirectory(files.dir)
            // 链接本身就是 PDF
            if Self.isPDF(data, resp) {
                try await self.finishWebPDF(pid, data: data, doc: nil, files: files, rep: rep)
                return
            }
            try FileManager.default.ensureDirectory(files.webDir)
            try? data.write(to: files.webHTML, options: .atomic)

            rep.report("提取正文", -1, nil)
            var doc = try await WebPageLoader.extract(data: data, encoding: resp.textEncodingName, baseURL: finalURL)
            if doc.textLength < 1500 {
                // 正文可能是脚本生成的：完整加载一次再提取
                rep.report("页面由脚本生成，正在完整加载…", -1, nil)
                if let live = try? await WebPageLoader.extract(url: finalURL), live.textLength > doc.textLength { doc = live }
            }
            doc.url = url.absoluteString

            // 学术论文的落地页（arXiv、带 PDF 的会议页面）：改用论文本身
            if let a = doc.arxivId, let aid = ArxivID.parse(a) {
                self.papers.removeAll { $0.id == pid }
                _ = try? self.store.trash(pid)
                self.addArxiv(aid.versioned)
                return
            }
            if let pdf = doc.pdfURL, let pdfURL = URL(string: pdf), doc.textLength < 4000 {
                rep.report("下载论文 PDF", -1, nil)
                let (pdata, presp) = try await HTTPClient.shared.data(from: pdfURL)
                if Self.isPDF(pdata, presp) {
                    try await self.finishWebPDF(pid, data: pdata, doc: doc, files: files, rep: rep)
                    return
                }
            }
            guard doc.textLength >= 200 else {
                throw PipelineError.aborted("没能从这个网页中提取到正文。可以在浏览器中把网页存为 PDF，再拖进窗口导入。")
            }

            doc = await Self.downloadImages(doc, to: files.webImagesDir) { f in rep.report("下载图片", f, nil) }
            try doc.save(to: files.webDocument)
            rep.report("排版原文 PDF", -1, nil)
            let finalDoc = doc
            try await Task.detached(priority: .userInitiated) {
                try WebPDFRenderer.render(finalDoc, imagesDir: files.webImagesDir, to: files.originalPDF)
            }.value
            try? TextFile.write(doc.fullText, to: files.fulltext)
            try? TextFile.write(doc.citation, to: files.bibtex)
            self.update(pid) { p in
                p.title = doc.title.isEmpty ? (url.host ?? "网页") : doc.title
                p.authors = doc.authors
                p.abstract = doc.abstract
                p.published = doc.publishedDate
                p.comment = doc.siteName
                p.sourceURL = url.absoluteString
                p.sourceKind = .webPage
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            // 另一台 Mac 上导入过、这里只是把原文重新取回来：译文和总结已经同步过来了，不再自动处理
            if self.sync.remoteOrigin.contains(pid) { return }
            self.toast("已导入网页：\(doc.title)")
            self.autoProcess(pid)
        }
    }

    static func isPDF(_ data: Data, _ resp: HTTPURLResponse) -> Bool {
        if data.starts(with: Array("%PDF".utf8)) { return true }
        return (resp.mimeType ?? "").lowercased() == "application/pdf" && data.count > 1000
    }

    /// 链接指向 PDF（或落地页提供了论文 PDF）：按本地 PDF 的方式导入
    private func finishWebPDF(_ pid: String, data: Data, doc: WebDocument?, files: PaperFiles, rep: JobReporter) async throws {
        try data.write(to: files.originalPDF, options: .atomic)
        let pdf = PDFDocument(url: files.originalPDF)
        let attrs = pdf?.documentAttributes ?? [:]
        let pdfTitle = (attrs[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        update(pid) { p in
            p.sourceKind = .pdfOnly
            if let doc, !doc.title.isEmpty { p.title = doc.title } else if pdfTitle.count >= 4 { p.title = pdfTitle }
            if let doc {
                p.authors = doc.authors
                p.abstract = doc.abstract
                p.published = doc.publishedDate
                p.comment = doc.siteName
            }
        }
        if let doc { try? TextFile.write(doc.citation, to: files.bibtex) }
        NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
        if (doc == nil || doc?.authors.isEmpty == true) && codexState.isReady {
            rep.report("AI 识别论文信息", -1, nil)
            try? await refineMetadata(pid)
        }
        _ = await Task.detached { PaperText.fullText(files: files) }.value
        toast("已导入 PDF：\(paper(pid)?.displayTitle ?? "")")
        autoProcess(pid)
    }

    /// 下载文章中的图片（视频封面）到本地，最多 80 张，每张不超过 15 MB
    static func downloadImages(_ doc: WebDocument, to dir: URL, progress: @escaping @Sendable (Double) -> Void) async -> WebDocument {
        var doc = doc
        let targets = doc.blocks.indices.filter { doc.blocks[$0].img?.isEmpty == false }.prefix(80)
        guard !targets.isEmpty else { return doc }
        try? FileManager.default.ensureDirectory(dir)
        let jobs = targets.map { ($0, doc.blocks[$0].img!) }
        var done = 0
        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let (i, src) = jobs[next]
                next += 1
                group.addTask { (i, await Self.saveImage(src, index: i, to: dir)) }
            }
            for _ in 0..<4 { add() }
            for await (i, name) in group {
                if let name { doc.blocks[i].image = name }
                done += 1
                progress(Double(done) / Double(jobs.count))
                add()
            }
        }
        return doc
    }

    private static func saveImage(_ src: String, index: Int, to dir: URL) async -> String? {
        var data: Data?
        var ext = "img"
        if src.hasPrefix("data:image/"), let comma = src.firstIndex(of: ",") {
            let header = src[..<comma]
            ext = String(header.dropFirst("data:image/".count).prefix { $0 != ";" })
            data = header.contains("base64") ? Data(base64Encoded: String(src[src.index(after: comma)...])) : nil
        } else if let url = URL(string: src), let (d, resp) = try? await HTTPClient.shared.data(from: url), (200..<300).contains(resp.statusCode) {
            data = d
            let pathExt = url.pathExtension.lowercased()
            ext = !pathExt.isEmpty && pathExt.count <= 5 ? pathExt : (resp.mimeType?.split(separator: "/").last.map(String.init) ?? "img")
        }
        guard let data, data.count > 100, data.count < 15_000_000 else { return nil }
        let name = "\(index).\(ext.replacingOccurrences(of: "svg+xml", with: "svg"))"
        do {
            try data.write(to: dir.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }
}
