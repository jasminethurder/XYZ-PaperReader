import CoreImage
import Foundation
import PaperCore

/// 应用设置（JSON 存在 UserDefaults 中）
struct AppSettings: Codable, Equatable {
    var libraryPath: String = AppPaths.defaultLibraryDirectory.path

    // 导入
    var autoTranslate: Bool = true
    var autoSummarize: Bool = true
    var autoSummaryKind: String = "brief"   // brief / detailed / both
    /// 新论文自动放进合适的文件夹
    var autoFile: Bool = true
    /// 归类时发现几篇论文自成一派，就新建一个领域（文件夹）
    var autoDomains: Bool = true
    var watchClipboard: Bool = true
    /// 每天自动看一次有没有新版本（只提示，不自动安装）
    var autoCheckUpdates: Bool = true
    /// 自动联网查询 arXiv 论文的会议 / 期刊和被引次数
    var lookupVenues: Bool = true

    // Codex
    var codexPath: String = ""
    var chatModel: String = ""        // 空 = 使用 Codex 默认模型
    var chatEffort: String = "medium"
    var chatWebSearch: Bool = false
    var translateModel: String = ""
    var translateEffort: String = "low"
    var summaryModel: String = ""
    var summaryEffort: String = "medium"
    var concurrency: Int = 5
    /// 同时翻译的论文篇数（其余排队）
    var maxConcurrentTranslations: Int = 2
    var useGlossary: Bool = true
    var translationStyle: String = ""

    // 排版
    var preferredEngine: TeXEngine = .xelatex
    var fontMain: String = ""
    var fontSans: String = ""
    var fontItalic: String = ""
    var lineSpread: Double = 1.0
    var extraPath: String = ""

    // 网络
    var proxyMode: ProxyMode = .automatic
    var customProxy: String = ""

    // 阅读
    var defaultReadingMode: ReadingMode = .translated
    var pdfDarkMode: Bool = false
    var syncScroll: Bool = true
    var bilingualFontSize: Double = 16
    var showInspector: Bool = true
    var showPDFNav: Bool = false
    /// 选中文字后自动翻译
    var translateOnSelect: Bool = false
    /// 对照模式：点击段落时高亮另一侧的对应段落
    var clickToLocate: Bool = true
    /// 对照模式：鼠标停在某一段上时，两侧一起标出这一段
    var hoverParagraph: Bool = true
    /// 选中文字后在旁边显示工具条（高亮、翻译、提问…）
    var selectionBar: Bool = true
    /// PDF 的页面颜色
    var pdfTheme: PDFTheme = .original
    /// 打开论文时回到上次的阅读模式
    var rememberMode: Bool = true

    // 外观
    var look: Look = .ink
    var motion: MotionLevel = .full
    /// 案头的画：auto = 随时辰变化
    var landscape: LandscapeChoice = .auto
    /// 书架上默认用自动生成的书衣，还是论文首页
    var pageCovers: Bool = false

    // 同步
    /// 在多台 Mac 之间同步文献库
    var syncEnabled: Bool = false
    /// 同步文件夹的位置；空 = iCloud 云盘里的「Paper Reader」
    var syncFolder: String = ""

    static let key = "PaperReader.settings.v1"

    static func load() -> AppSettings {
        #if DEMO
        // 演示版每次从默认设置开始，文献库只用脚本指定的那一个，绝不碰平常的文献库
        guard let library = ProcessInfo.processInfo.environment["PR_DEMO_LIBRARY"], library.contains("/build/demo/") else { fatalError("PR_DEMO_LIBRARY") }
        var demo = AppSettings()
        demo.libraryPath = library
        demo.watchClipboard = false
        return demo
        #else
        #if DEBUG && !DEMO
        // 同步的实机检查：用脚本给的隔离目录，不读系统里存的设置
        if let probe = SyncProbe.settings() { return probe }
        #endif
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
        #endif
    }

    func save() {
        #if DEBUG && !DEMO
        if SyncProbe.active { return }
        #endif
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    init() {}

    // 宽松解码，新增字段不会导致旧设置丢失
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.defaults
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decode(T.self, forKey: k)) ?? def }
        libraryPath = v(.libraryPath, d.libraryPath)
        autoTranslate = v(.autoTranslate, d.autoTranslate)
        autoSummarize = v(.autoSummarize, d.autoSummarize)
        autoSummaryKind = v(.autoSummaryKind, d.autoSummaryKind)
        autoFile = v(.autoFile, d.autoFile)
        autoDomains = v(.autoDomains, d.autoDomains)
        watchClipboard = v(.watchClipboard, d.watchClipboard)
        autoCheckUpdates = v(.autoCheckUpdates, d.autoCheckUpdates)
        lookupVenues = v(.lookupVenues, d.lookupVenues)
        codexPath = v(.codexPath, d.codexPath)
        chatModel = v(.chatModel, d.chatModel)
        chatEffort = v(.chatEffort, d.chatEffort)
        chatWebSearch = v(.chatWebSearch, d.chatWebSearch)
        translateModel = v(.translateModel, d.translateModel)
        translateEffort = v(.translateEffort, d.translateEffort)
        summaryModel = v(.summaryModel, d.summaryModel)
        summaryEffort = v(.summaryEffort, d.summaryEffort)
        concurrency = v(.concurrency, d.concurrency)
        maxConcurrentTranslations = v(.maxConcurrentTranslations, d.maxConcurrentTranslations)
        useGlossary = v(.useGlossary, d.useGlossary)
        translationStyle = v(.translationStyle, d.translationStyle)
        preferredEngine = v(.preferredEngine, d.preferredEngine)
        fontMain = v(.fontMain, d.fontMain)
        fontSans = v(.fontSans, d.fontSans)
        fontItalic = v(.fontItalic, d.fontItalic)
        lineSpread = v(.lineSpread, d.lineSpread)
        extraPath = v(.extraPath, d.extraPath)
        proxyMode = v(.proxyMode, d.proxyMode)
        customProxy = v(.customProxy, d.customProxy)
        defaultReadingMode = v(.defaultReadingMode, d.defaultReadingMode)
        pdfDarkMode = v(.pdfDarkMode, d.pdfDarkMode)
        syncScroll = v(.syncScroll, d.syncScroll)
        bilingualFontSize = v(.bilingualFontSize, d.bilingualFontSize)
        showInspector = v(.showInspector, d.showInspector)
        showPDFNav = v(.showPDFNav, d.showPDFNav)
        translateOnSelect = v(.translateOnSelect, d.translateOnSelect)
        clickToLocate = v(.clickToLocate, d.clickToLocate)
        hoverParagraph = v(.hoverParagraph, d.hoverParagraph)
        selectionBar = v(.selectionBar, d.selectionBar)
        rememberMode = v(.rememberMode, d.rememberMode)
        look = v(.look, d.look)
        motion = v(.motion, d.motion)
        landscape = v(.landscape, d.landscape)
        pageCovers = v(.pageCovers, d.pageCovers)
        syncEnabled = v(.syncEnabled, d.syncEnabled)
        syncFolder = v(.syncFolder, d.syncFolder)
        // 以前只有“夜间模式”开关：没有新字段时沿用它
        pdfTheme = v(.pdfTheme, pdfDarkMode ? .dark : .original)
    }

    static let defaults = AppSettings()

    var libraryURL: URL { URL(fileURLWithPath: (libraryPath as NSString).expandingTildeInPath, isDirectory: true) }

    /// 根据设置生成字体配置（未设置的项使用自动检测结果）
    var fontSet: CJKFontSet {
        var f = CJKFontSet.detectDefault()
        if !fontMain.isEmpty { f.main = fontMain; f.mainBold = fontMain == "Songti SC" ? "Songti SC Bold" : nil }
        if !fontSans.isEmpty { f.sans = fontSans; f.sansBold = fontSans == "PingFang SC" ? "PingFang SC Semibold" : nil }
        if !fontItalic.isEmpty { f.italic = fontItalic }
        return f
    }
}

/// 案头画哪一幅
enum LandscapeChoice: String, Codable, CaseIterable, Identifiable {
    case auto, dawn, day, dusk, night, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "随时辰变化"
        case .none: return "不显示"
        default: return InkHour(rawValue: rawValue)?.label ?? rawValue
        }
    }

    /// 深色外观下总是夜景
    func hour(dark: Bool, now: Date = Date()) -> InkHour? {
        switch self {
        case .none: return nil
        case .auto: return dark ? .night : InkHour.at(now)
        default: return InkHour(rawValue: rawValue)
        }
    }
}

/// PDF 页面颜色：只影响显示，不修改文件
enum PDFTheme: String, Codable, CaseIterable, Identifiable {
    case original, sepia, green, gray, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: return "原色"
        case .sepia: return "米黄"
        case .green: return "豆沙绿"
        case .gray: return "浅灰"
        case .dark: return "夜间（反色）"
        }
    }
    /// 把白纸变成这个颜色，黑字不变（相当于正片叠底）
    var tint: (r: Double, g: Double, b: Double)? {
        switch self {
        case .sepia: return (0.976, 0.945, 0.860)
        case .green: return (0.800, 0.910, 0.812)
        case .gray: return (0.895, 0.895, 0.900)
        case .original, .dark: return nil
        }
    }

    /// 图层滤镜。Core Image 在线性空间里计算，直接乘系数、直接反色得到的颜色都偏浅，所以：
    /// 底色用按色彩空间换算的白点滤镜；夜间先换到显示空间再反色，并转回色相（红的还是红的），最后压低对比度
    var filters: [CIFilter] {
        if self == .dark {
            guard let toDisplay = CIFilter(name: "CILinearToSRGBToneCurve"), let invert = CIFilter(name: "CIColorInvert"), let hue = CIFilter(name: "CIHueAdjust"),
                  let soften = CIFilter(name: "CIColorMatrix"), let toLinear = CIFilter(name: "CISRGBToneCurveToLinear") else { return [] }
            hue.setValue(Float.pi, forKey: kCIInputAngleKey)
            let s = 0.80, dark = 0.11
            soften.setValue(CIVector(x: s, y: 0, z: 0, w: 0), forKey: "inputRVector")
            soften.setValue(CIVector(x: 0, y: s, z: 0, w: 0), forKey: "inputGVector")
            soften.setValue(CIVector(x: 0, y: 0, z: s, w: 0), forKey: "inputBVector")
            soften.setValue(CIVector(x: dark, y: dark, z: dark, w: 0), forKey: "inputBiasVector")
            return [toDisplay, invert, hue, soften, toLinear]
        }
        guard let c = tint, let space = CGColorSpace(name: CGColorSpace.sRGB), let color = CIColor(red: c.r, green: c.g, blue: c.b, colorSpace: space),
              let white = CIFilter(name: "CIWhitePointAdjust") else { return [] }
        white.setValue(color, forKey: kCIInputColorKey)
        return [white]
    }
}

enum ReadingMode: String, Codable, CaseIterable, Identifiable {
    case original, translated, sideBySide, bilingual
    /// 网页导入的论文：在 app 内打开原网站（交互图表、视频都能用）
    case web
    /// 网页导入的论文：原网站，每段下面插入译文
    case webTranslated
    var id: String { rawValue }

    /// 所有论文都有的四种模式
    static let standard: [ReadingMode] = [.original, .translated, .sideBySide, .bilingual]
    /// 网页导入的论文多两种
    static let forWebPapers: [ReadingMode] = standard + [.web, .webTranslated]

    var isPDF: Bool { self == .original || self == .translated || self == .sideBySide }
    var isWeb: Bool { self == .web || self == .webTranslated }

    var label: String {
        switch self {
        case .original: return "原文"
        case .translated: return "中文"
        case .sideBySide: return "对照"
        case .bilingual: return "双语"
        case .web: return "网页"
        case .webTranslated: return "网页翻译"
        }
    }
    var symbol: String {
        switch self {
        case .original: return "doc.text"
        case .translated: return "character.book.closed.zh"
        case .sideBySide: return "rectangle.split.2x1"
        case .bilingual: return "text.justify.leading"
        case .web: return "globe"
        case .webTranslated: return "globe.asia.australia"
        }
    }
    var help: String {
        switch self {
        case .original: return "英文原版 PDF"
        case .translated: return "编译后的中文 PDF"
        case .sideBySide: return "左右对照：原文与中文 PDF 同步滚动"
        case .bilingual: return "逐段双语对照（网页排版，可调字号）"
        case .web: return "在 app 内打开原网页（交互图表、视频都能用，需要联网）"
        case .webTranslated: return "原网页，每段下面显示译文"
        }
    }
}

enum EffortLabel {
    static func label(_ e: String) -> String {
        switch e {
        case "minimal": return "极低"
        case "low": return "低"
        case "medium": return "中"
        case "high": return "高"
        case "xhigh": return "很高"
        case "max": return "最高"
        case "ultra": return "极致"
        default: return e
        }
    }
}
