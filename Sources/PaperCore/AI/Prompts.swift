import Foundation

/// 论文上下文（用于提示词）
public struct PaperContext: Sendable {
    public var title: String
    public var authors: [String]
    public var abstract: String
    public var categories: [String]
    public init(title: String, authors: [String], abstract: String, categories: [String]) {
        self.title = title
        self.authors = authors
        self.abstract = abstract
        self.categories = categories
    }
}

public enum Prompts {
    // MARK: 翻译

    public static func translationBase(_ ctx: PaperContext, glossary: [GlossaryEntry], style: String) -> String {
        var s = """
        你是一名资深的学术论文翻译专家，负责把英文学术论文的 LaTeX 源码片段翻译成简体中文。你只做翻译，不运行任何命令，不做任何解释。

        【论文信息】
        标题：\(ctx.title)
        领域：\(ctx.categories.joined(separator: ", "))
        摘要：\(ctx.abstract.prefix(1500))

        【输入格式】
        用户消息由若干 <seg id="N">…</seg> 片段组成，每个片段是一段 LaTeX 文本。

        【输出格式】
        按相同顺序输出全部片段的译文，每个片段写成 <seg id="N">译文</seg>。不要遗漏、合并或拆分片段，不要输出片段以外的任何文字，不要使用代码块。

        【必须遵守的规则】
        1. 形如 [[M12]] 的占位符代表公式、引用、交叉引用、标签、环境边界等。必须原样保留每一个占位符（编号不变、数量不变、不得新增），并放在中文语序中合适的位置。
        2. 保留所有 LaTeX 命令及其结构，例如 \\textbf{…}、\\emph{…}、\\textit{…}、\\section{…}、\\subsection{…}、\\paragraph{…}、\\item、\\footnote{…}、~、\\\\；只翻译其中的自然语言文字。花括号必须配对。不要新增 LaTeX 命令，也不要自己写 $…$ 公式。
        3. 作者自定义的命令（如 \\ours、\\method、\\eg）原样保留。
        4. 中文里出现百分号、&、#、下划线时必须写成 \\%、\\&、\\#、\\_。不要使用 Markdown 语法。
        5. 专有名词：模型名、方法名、数据集名、基准名、缩写（如 Transformer、BERT、ResNet、ImageNet、JEPA、LLM、SGD）保持英文；人名不翻译。
        6. 专业术语译法准确、全文统一，优先使用术语表；重要术语首次出现时可写成“中文（English）”。
        7. 译文要符合中文学术写作习惯：准确、通顺、简洁，可以调整语序，避免逐词直译和翻译腔；不要遗漏任何信息，也不要添加原文没有的内容。
        8. 数学命题（定理、引理、证明）中的逻辑关系词（若、则、当且仅当、不妨设、由此可得）要严谨。
        """
        if !glossary.isEmpty {
            s += "\n\n【术语表】\n" + glossary.prefix(80).map { "- \($0.en) → \($0.zh)" }.joined(separator: "\n")
        }
        let st = style.trimmingCharacters(in: .whitespacesAndNewlines)
        if !st.isEmpty {
            s += "\n\n【用户的额外要求】\n\(st)"
        }
        return s
    }

    public static func translationBatch(_ items: [(id: Int, source: String)], retryNote: String? = nil) -> String {
        var s = "请翻译以下 \(items.count) 个片段：\n\n"
        if let retryNote { s = "注意：\(retryNote)\n\n" + s }
        for it in items {
            s += "<seg id=\"\(it.id)\">\n\(it.source)\n</seg>\n\n"
        }
        return s
    }

    /// 解析模型输出的 <seg id="N">…</seg>
    public static func parseSegments(_ text: String) -> [Int: String] {
        let re = try! NSRegularExpression(pattern: #"<seg\s+id\s*=\s*["']?(\d+)["']?\s*>(.*?)</seg>"#, options: [.dotMatchesLineSeparators])
        let ns = text as NSString
        var out: [Int: String] = [:]
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let id = Int(ns.substring(with: m.range(at: 1))) {
                out[id] = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return out
    }

    // MARK: 术语表

    public static let glossaryBase = """
    你是一名学术翻译助手，负责为英文论文建立“英文术语 → 中文译名”的术语表，用于保证整篇译文的术语统一。只输出 JSON。
    """

    public static func glossaryRequest(_ ctx: PaperContext, excerpt: String) -> String {
        """
        请阅读下面论文的标题、摘要和开头部分，挑出 15~40 个对理解本文最重要、且需要统一译法的专业术语（包括本文提出的新概念）。
        要求：
        - en 为英文原文（保持原大小写），zh 为准确、通行的中文译名；
        - 模型名、数据集名、缩写等保持英文的词不要列入；
        - 若某个概念在中文学界常保留英文，zh 可写成“中文（English）”的形式。

        标题：\(ctx.title)

        摘要：\(ctx.abstract)

        正文开头：
        \(excerpt)
        """
    }

    public static let glossarySchema: [String: Any] = [
        "type": "object",
        "properties": [
            "terms": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": ["en": ["type": "string"], "zh": ["type": "string"]],
                    "required": ["en", "zh"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["terms"],
        "additionalProperties": false,
    ]

    // MARK: 纯文本翻译（无 LaTeX 源码时）

    public static func plainTranslationBase(_ ctx: PaperContext, glossary: [GlossaryEntry]) -> String {
        var s = """
        你是一名资深的学术论文翻译专家。用户会给出从 PDF 中提取的英文论文文本片段（可能有断行、页眉页脚、公式乱码），请翻译成流畅准确的简体中文。

        论文标题：\(ctx.title)

        规则：
        1. 输入是若干 <seg id="N">…</seg>，按同样格式逐段输出 <seg id="N">译文</seg>，不要输出其他内容。
        2. 修复不自然的断行；明显是页眉、页码、乱码的部分可以原样保留。
        3. 公式、变量名、引用编号如 [12] 保持原样；模型名、数据集名、缩写保持英文。
        4. 符合中文学术写作习惯，不要遗漏信息。
        """
        if !glossary.isEmpty {
            s += "\n\n术语表：\n" + glossary.prefix(80).map { "- \($0.en) → \($0.zh)" }.joined(separator: "\n")
        }
        return s
    }

    /// 没有 LaTeX 的文字是从哪里来的
    public enum TextKind: Sendable, Equatable {
        /// 网页，或者没法按版面处理的 PDF
        case plain
        /// 按版面从 PDF 里取的段落；ocr：扫描页识别出来的
        case layout(ocr: Bool)
    }

    public static func textTranslationBase(_ ctx: PaperContext, glossary: [GlossaryEntry], kind: TextKind) -> String {
        switch kind {
        case .plain: return plainTranslationBase(ctx, glossary: glossary)
        case .layout(let ocr): return layoutTranslationBase(ctx, glossary: glossary, ocr: ocr)
        }
    }

    /// 从 PDF 版面里取出来的段落：译文要放回原来的位置
    public static func layoutTranslationBase(_ ctx: PaperContext, glossary: [GlossaryEntry], ocr: Bool) -> String {
        var s = """
        你是一名资深的学术论文翻译专家。用户会给出从英文论文 PDF 中逐段提取的文字，请翻译成流畅准确的简体中文，译文会按原来的版面排成中文 PDF。

        论文标题：\(ctx.title)

        规则：
        1. 输入是若干 <seg id="N">…</seg>，按同样格式逐段输出 <seg id="N">译文</seg>，不要输出其他内容。每段的译文只对应这一段，不要合并、拆分或换行。
        2. 行内公式和变量在提取时丢了上下标和字体（例如 “xt ∈RH×W” 原本是 $x_t \\in \\mathbb{R}^{H \\times W}$）。根据上下文还原成简单的 LaTeX，写在一对 $ 里；拿不准的照原样保留。普通数字、百分比、单位不要写成公式。
        3. 章节编号、“Figure 3” 这类编号译成 “图 3”，“Table 2” 译成 “表 2”；引用编号如 [12] 保持原样；段首的 • 或编号保留。
        4. 模型名、数据集名、方法名、人名和缩写保持英文；译文简洁，符合中文学术写作习惯，不遗漏信息，不加注释。
        """
        if ocr { s += "\n5. 这些文字是从扫描页识别出来的，个别字母可能认错：按上下文理解正确的意思再翻译。" }
        if !glossary.isEmpty {
            s += "\n\n术语表：\n" + glossary.prefix(80).map { "- \($0.en) → \($0.zh)" }.joined(separator: "\n")
        }
        return s
    }

    // MARK: 总结

    public static let summaryBase = """
    你是一位严谨、资深的科研导师，擅长快速读懂论文并向研究生讲清楚它的价值。你只根据提供的论文内容回答，不编造论文中没有的实验数字；如果信息缺失就说明“文中未提及”。用简体中文、Markdown 格式输出，数学公式用 $…$ 或 $$…$$（LaTeX）。不要运行任何命令。
    """

    public static func summaryRequest(_ ctx: PaperContext, fullText: String) -> String {
        """
        请精读下面这篇论文，并按以下结构输出中文解读（使用 Markdown 二级标题，每一节都要有实质内容）：

        ## 一句话总结
        用一句话（不超过 60 字）说明这篇论文做了什么、最重要的结论是什么。

        ## 研究问题与动机
        论文要解决什么问题？为什么重要？已有方法存在什么不足？

        ## 核心方法
        用通俗但准确的语言讲清楚方法的整体思路和关键步骤，必要时给出核心公式并解释每个符号。

        ## 主要创新点
        逐条列出（编号列表），每条先用粗体概括创新点，再说明它“新”在哪里、相比已有工作的区别和意义。

        ## 实验与结果
        实验设置（数据集、基线、指标）和最关键的定量结果（引用文中的具体数字）；有哪些消融或分析支撑了结论。

        ## 局限性与可改进之处
        作者承认的局限，以及你认为潜在的问题、值得追问的地方。

        ## 关键术语
        用表格列出 5~12 个关键术语：| 术语 | 中文 | 含义 |

        ## 阅读建议
        建议的阅读顺序（先看哪些章节/图表），以及读懂本文需要的预备知识。

        ---
        论文标题：\(ctx.title)
        作者：\(ctx.authors.prefix(12).joined(separator: ", "))
        摘要：\(ctx.abstract)

        论文全文（LaTeX 或从 PDF 提取的文本）：
        \(fullText)
        """
    }

    // MARK: 精炼总结

    public static let briefBase = """
    你是一位顶尖的科研导师，擅长用最少的字讲清一篇论文的价值。只依据提供的论文内容，不编造数字。用简体中文，语言极其精炼、具体、信息密度高，不写空话套话（如“具有重要意义”“效果显著”），尽量不用公式。不要运行任何命令。
    """

    public static func briefRequest(_ ctx: PaperContext, fullText: String) -> String {
        """
        请为下面这篇论文写一份“30 秒读懂”的精炼总结，按给定的 JSON 结构输出，各字段要求：
        - tldr：一句话说清做了什么、结论是什么（不超过 45 字）
        - problem：要解决的问题及为什么难（不超过 40 字）
        - method：核心方法的思路（不超过 60 字）
        - innovations：2~4 条创新点；title 不超过 12 字，detail 不超过 40 字，说清“新在哪”
        - results：2~4 条最关键的实验结论，尽量带具体数字（每条不超过 40 字）
        - limitations：1~2 条局限或存疑之处（每条不超过 35 字）
        - takeaway：对读者最有用的一点启发（不超过 40 字）
        - keywords：3~6 个关键词（中文为主，专有名词保留英文）
        - rating：1~5，值得精读的程度
        - difficulty：“入门”、“中等”或“困难”

        论文标题：\(ctx.title)
        摘要：\(ctx.abstract)

        论文全文：
        \(fullText)
        """
    }

    public static let briefSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "tldr": ["type": "string"],
            "problem": ["type": "string"],
            "method": ["type": "string"],
            "innovations": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": ["title": ["type": "string"], "detail": ["type": "string"]],
                    "required": ["title", "detail"],
                    "additionalProperties": false,
                ],
            ],
            "results": ["type": "array", "items": ["type": "string"]],
            "limitations": ["type": "array", "items": ["type": "string"]],
            "takeaway": ["type": "string"],
            "keywords": ["type": "array", "items": ["type": "string"]],
            "rating": ["type": "integer"],
            "difficulty": ["type": "string"],
        ],
        "required": ["tldr", "problem", "method", "innovations", "results", "limitations", "takeaway", "keywords", "rating", "difficulty"],
        "additionalProperties": false,
    ]

    public static func parseBrief(_ text: String) -> BriefSummary? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") { t = String(t[a...b]) }
        guard let data = t.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BriefSummary.self, from: data)
    }

    // MARK: 论文信息识别（本地 PDF）

    public static let metaBase = "你是论文信息提取助手。根据论文前两页的文字识别论文的元数据，只输出 JSON，不要编造。"

    public static func metaRequest(_ text: String) -> String {
        """
        下面是一篇论文 PDF 前两页提取出的文字（可能有断行、页眉）。请识别：
        - title：论文标题（保持原文语言，修复断行）
        - authors：作者姓名列表（不含单位、邮箱、上标符号）
        - abstract：摘要全文（修复断行；没有则为空字符串）
        - year：年份（四位数字字符串，无法判断则为空字符串）

        \(text)
        """
    }

    public static let metaSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "title": ["type": "string"],
            "authors": ["type": "array", "items": ["type": "string"]],
            "abstract": ["type": "string"],
            "year": ["type": "string"],
        ],
        "required": ["title", "authors", "abstract", "year"],
        "additionalProperties": false,
    ]

    // MARK: 问答

    /// - Parameter others: 一起参考的别的论文（编号从 2 起）
    public static func chatDeveloper(_ ctx: PaperContext, fullText: String, others: [ChatPaper] = [], history: [ChatMessage]) -> String {
        let several = others.isEmpty ? "" : """

        - 这次一共给了 \(others.count + 1) 篇论文：[1] 是用户正在读的这篇，其余在【一起参考的论文】里，各有编号。比较时用方法或论文的名字称呼，第一次提到时带上编号，例如“Fast-RUA [2]”；适合用表格对照的就用表格。各篇的设定（任务、数据、模型大小、指标）不同，数字不能直接比时要说明。某一篇没有给全文、材料里找不到依据时直接说明，不要猜。
        - 几篇一起时，出处要写明是哪一篇：<src>[编号] 原文</src>，例如 <src>[2] we fine-tune a 27B model on expert traces</src>。编号后面的原文仍然必须一字不差。
        """
        var s = """
        你是一位耐心、严谨的论文精读助手，正在帮助用户（一名研究者）理解下面这\(others.isEmpty ? "篇" : "几篇")论文。
        - 默认用简体中文回答；专业术语可附英文。回答要准确、有条理，优先依据论文原文，必要时引用原文的关键句或章节/公式编号。
        - 如果问题超出论文内容，可以结合你的知识回答，但要明确区分“论文中说的”和“你的补充”。
        - 标出依据：说到论文里的关键事实（数据、设定、结论、方法细节）时，在那句话后面紧跟 <src>原文</src>，里面从【论文全文】逐字抄一小段连续的原文（8～25 个英文词或 15～40 个汉字），不改写、不翻译、不加省略号，尽量避开公式和引用命令。界面会把它变成可点击的出处，跳到 PDF 里的那句话，所以必须一字不差。每句话最多一个，整个回答一般 3～8 个；你自己的补充和推测不要加。
        - 使用 Markdown；数学公式用 $…$（行内）或 $$…$$（独立成行）的 LaTeX 语法。
        - 不要运行命令或修改文件。\(several)

        【论文信息】\(others.isEmpty ? "" : "（编号 [1]）")
        标题：\(ctx.title)
        作者：\(ctx.authors.prefix(12).joined(separator: ", "))
        摘要：\(ctx.abstract)

        【论文全文】
        \(fullText)
        """
        if !others.isEmpty {
            s += "\n\n【一起参考的论文】\n"
            for o in others {
                s += "\n===== [\(o.number)] \(o.ctx.title) =====\n作者：\(o.ctx.authors.prefix(6).joined(separator: ", "))\n摘要：\(o.ctx.abstract)\n"
                if let n = o.note { s += "（\(n)）\n" }
                if !o.text.isEmpty { s += "全文：\n" + o.text + "\n" }
            }
        }
        let past = history.filter { !$0.failed && $0.role != .system }.suffix(16)
        if !past.isEmpty {
            s += "\n\n【之前的对话记录（供参考）】\n"
            for m in past {
                s += (m.role == .user ? "用户：" : "助手：") + SourceQuotes.replace(m.text) { _ in "" }.prefix(2000) + "\n\n"
            }
        }
        return s
    }

    public static func chatUserMessage(_ text: String, quote: String?) -> String {
        guard let q = quote?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return text }
        return "我选中了论文中的这段内容：\n> \(q.prefix(4000).replacingOccurrences(of: "\n", with: "\n> "))\n\n\(text)"
    }

    /// 对话框里的快捷提问
    public static let quickQuestions: [(String, String)] = [
        ("创新点", "这篇论文最核心的创新点是什么？和之前最相关的工作相比，本质区别在哪里？"),
        ("方法详解", "请一步一步详细讲解这篇论文的方法，包括关键公式的含义和直觉。"),
        ("实验解读", "论文的实验是如何设计的？关键结果说明了什么？有没有不够充分的地方？"),
        ("复现要点", "如果我要复现这篇论文，需要准备什么（数据、超参数、算力、关键实现细节）？有哪些容易踩的坑？"),
        ("批判性思考", "请以审稿人的视角，指出这篇论文的主要弱点、可疑之处和可以追问的问题。"),
        ("后续方向", "基于这篇论文，有哪些值得做的后续研究方向？请给出 3~5 个具体的 idea。"),
        ("通俗解释", "请用通俗易懂的语言（像给本科生讲一样）解释这篇论文在做什么。"),
    ]

    /// 参考了别的论文时的快捷提问
    public static let compareQuestions: [(String, String)] = [
        ("方法对比", "请用表格对比这几篇论文的方法：问题设定、核心思路、模型与规模、训练方式、推理方式。最后用两三句话说清各自的本质区别。"),
        ("实验对比", "对比这几篇论文的实验：用了哪些任务和数据、基线是谁、关键结果如何。哪些数字可以直接比，哪些不能，为什么？"),
        ("共同点与分歧", "这几篇论文有哪些共同的假设和结论？在哪些问题上的看法或结果互相矛盾？"),
        ("各自的位置", "把这几篇论文放在一起看，它们分别推进了什么？能不能算同一个方向或范式？还有什么没有解决？"),
        ("相关工作段落", "请把这几篇论文写成一段英文的 related work（150～200 词），按思路组织而不是逐篇罗列，并附中文对照。"),
    ]

    // MARK: 划词

    public static let selectionBase = """
    你是一名学术翻译与讲解助手。用简体中文回答，简洁准确，不运行命令。数学公式使用 $…$ LaTeX 语法。
    """

    public static func translateSelection(_ text: String, ctx: PaperContext) -> String {
        """
        把下面这段论文内容（来自《\(ctx.title)》）翻译成准确流畅的简体中文。只输出译文。
        若其中的公式在 PDF 提取时变成了乱码，请根据上下文用 LaTeX 还原。

        \(text)
        """
    }

    public static func explainSelection(_ text: String, ctx: PaperContext) -> String {
        """
        下面是论文《\(ctx.title)》中的一段内容。请先给出中文翻译，再用通俗的语言解释它的含义、在论文中的作用，以及涉及的关键概念或公式。

        \(text)
        """
    }

    // MARK: AI 修复编译

    /// mainPath 是主文件相对于工程目录的路径
    public static func fixCompileRequest(mainPath: String, engine: String, errors: String) -> String {
        let main = (mainPath as NSString).lastPathComponent, sub = (mainPath as NSString).deletingLastPathComponent
        return """
        当前目录是一篇被翻译成中文的论文 LaTeX 工程，主文件是 \(mainPath)\(sub.isEmpty ? "" : "（要在 \(sub) 目录里编译）")，使用 \(engine) 编译时失败，或者生成的 PDF 不完整。错误摘要：

        \(errors.prefix(4000))

        请修复导致编译失败的问题：
        1. 只做让它能编译的最小改动，不要改动正常的中文译文内容，不要删除段落，也不要补充或恢复原文里没有启用的内容（例如注释掉的图）；
           主文件里“PaperReader：中文支持”那一段是应用加的，里面的字体在这台 Mac 上可用。你的环境里如果加载不了，可以临时换成 fontset=fandol 来验证，最后要改回来；
        2. 只改 .tex、.sty、.cls、.bib 这类源文件，必要时可以替换出问题的图片；不要改 .aux、.bbl 等编译时生成的文件——应用会在全新的目录里重新套用你的改动再编译一遍，生成的文件不会保留；
        3. 修改后运行 `\(engine) -interaction=nonstopmode -no-shell-escape \(main)` 验证能生成完整的 PDF（必要时运行两次），页数应当和原论文相近；
        4. 最后用两三句中文说明你改了什么。
        """
    }
}
