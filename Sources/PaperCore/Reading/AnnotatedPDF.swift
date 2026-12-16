import Foundation
import PDFKit

/// 把我们的标注写进一份 PDF 副本，方便在“预览”、Acrobat、Zotero 等软件里查看。原文件不变
public enum AnnotatedPDF {
    public enum Failure: LocalizedError {
        case unreadable, writeFailed, sameFile
        public var errorDescription: String? {
            switch self {
            case .unreadable: return "无法打开 PDF"
            case .writeFailed: return "写入 PDF 失败"
            case .sameFile: return "这是论文的原文件，请换个名字或位置保存"
            }
        }
    }

    /// - Returns: 写入的标注条数（页码超出范围的会跳过）
    @discardableResult
    public static func export(_ source: URL, appending supplements: [URL] = [], items: [PaperAnnotation], to target: URL) throws -> Int {
        let real = { (u: URL) in u.standardizedFileURL.resolvingSymlinksInPath().path }
        guard !([source] + supplements).map(real).contains(real(target)) else { throw Failure.sameFile }
        let loaded = supplements.isEmpty ? PDFDocument(url: source) : try PaperPDF.document(at: source, appending: supplements)
        guard let doc = loaded else { throw Failure.unreadable }
        var written = 0
        for item in items {
            guard item.page >= 0, item.page < doc.pageCount, let page = doc.page(at: item.page), !item.rects.isEmpty else { continue }
            page.addAnnotation(annotation(item))
            written += 1
        }
        guard doc.write(to: target) else { throw Failure.writeFailed }
        return written
    }

    /// 多行选区合成一条标注：外框是并集，每一行是一个四边形
    static func annotation(_ item: PaperAnnotation) -> PDFAnnotation {
        let rects = item.rects.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        let bounds = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        let type: PDFAnnotationSubtype = item.kind == .underline ? .underline : (item.kind == .strike ? .strikeOut : .highlight)
        let a = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
        a.quadrilateralPoints = rects.flatMap { r -> [NSValue] in
            let x0 = r.minX - bounds.minX, x1 = r.maxX - bounds.minX, y0 = r.minY - bounds.minY, y1 = r.maxY - bounds.minY
            return [NSValue(point: CGPoint(x: x0, y: y1)), NSValue(point: CGPoint(x: x1, y: y1)),
                    NSValue(point: CGPoint(x: x0, y: y0)), NSValue(point: CGPoint(x: x1, y: y0))]
        }
        a.color = color(item.colorHex, alpha: item.kind == .highlight ? 0.5 : 1)
        a.contents = item.note.isEmpty ? nil : item.note
        a.userName = "XYZ PaperReader"
        a.modificationDate = item.createdAt
        return a
    }

    static func color(_ hex: String, alpha: CGFloat) -> NSColor {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFFD54F
        return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
    }
}
