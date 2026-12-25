import AppKit
import CoreImage
import Foundation
import PDFKit
import SwiftUI

enum PDFMarkupKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case highlight
    case underline
    case strikeOut
    case note

    var id: String { rawValue }

    var label: String {
        switch self {
        case .highlight: return "高亮"
        case .underline: return "下划线"
        case .strikeOut: return "删除线"
        case .note: return "便签"
        }
    }

    var systemImage: String {
        switch self {
        case .highlight: return "highlighter"
        case .underline: return "underline"
        case .strikeOut: return "strikethrough"
        case .note: return "note.text"
        }
    }

    var isTextMarkup: Bool {
        self != .note
    }

    static var textMarkupCases: [PDFMarkupKind] {
        [.highlight, .underline, .strikeOut]
    }

    var pdfSubtype: PDFAnnotationSubtype {
        switch self {
        case .highlight: return .highlight
        case .underline: return .underline
        case .strikeOut: return .strikeOut
        case .note: return .text
        }
    }

    init?(pdfAnnotationType: String?) {
        guard let raw = pdfAnnotationType?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let normalized = raw
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        switch normalized {
        case "highlight":
            self = .highlight
        case "underline", "squiggly":
            self = .underline
        case "strikeout":
            self = .strikeOut
        case "text":
            self = .note
        default:
            return nil
        }
    }
}

enum PDFMarkupColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case yellow
    case green
    case blue
    case pink
    case purple

    var id: String { rawValue }

    var label: String {
        switch self {
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .pink: return "粉红色"
        case .purple: return "紫色"
        }
    }

    var swatchHex: String {
        switch self {
        case .yellow: return "#FACC15"
        case .green: return "#4ADE80"
        case .blue: return "#60A5FA"
        case .pink: return "#F472B6"
        case .purple: return "#C084FC"
        }
    }

    var swiftUIColor: Color {
        let rgb = lineRGB
        return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1.0)
    }

    private var highlightRGB: (r: Double, g: Double, b: Double) {
        switch self {
        // Preview-inspired soft pastel sRGB values blended cleanly with Multiply over dark text.
        case .yellow: return (1.00, 0.94, 0.42)
        case .green: return (0.58, 0.94, 0.56)
        case .blue: return (0.56, 0.84, 1.00)
        case .pink: return (1.00, 0.65, 0.78)
        case .purple: return (0.82, 0.67, 1.00)
        }
    }

    private var lineRGB: (r: Double, g: Double, b: Double) {
        switch self {
        case .yellow: return (0.91, 0.71, 0.06)
        case .green: return (0.18, 0.70, 0.30)
        case .blue: return (0.19, 0.52, 0.92)
        case .pink: return (0.89, 0.27, 0.55)
        case .purple: return (0.58, 0.31, 0.86)
        }
    }

    func nsColor(for kind: PDFMarkupKind) -> NSColor {
        let rgb = kind == .highlight ? highlightRGB : lineRGB
        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1.0)
    }

    init?(hexString: String) {
        guard let nsColor = NSColor(rubricHexString: hexString) else {
            return nil
        }
        self = PDFMarkupColor.nearest(to: nsColor)
    }

    private var previewCanonicalRGB: (r: Double, g: Double, b: Double) {
        switch self {
        case .yellow: return (1.00, 1.00, 0.00)
        case .green: return (0.50, 1.00, 0.50)
        case .blue: return (0.50, 0.80, 1.00)
        case .pink: return (1.00, 0.70, 0.80)
        case .purple: return (0.80, 0.60, 1.00)
        }
    }

    static func nearest(to color: NSColor) -> PDFMarkupColor {
        guard let srgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) else {
            return .yellow
        }
        let r = Double(srgb.redComponent)
        let g = Double(srgb.greenComponent)
        let b = Double(srgb.blueComponent)

        var bestColor: PDFMarkupColor = .yellow
        var bestDistance = Double.greatestFiniteMagnitude

        for candidate in PDFMarkupColor.allCases {
            for palette in [candidate.highlightRGB, candidate.lineRGB, candidate.previewCanonicalRGB] {
                let dr = r - palette.r
                let dg = g - palette.g
                let db = b - palette.b
                let dist = dr * dr + dg * dg + db * db
                if dist < bestDistance {
                    bestDistance = dist
                    bestColor = candidate
                }
            }
        }
        return bestColor
    }
}

struct PDFMarkupToolState: Equatable, Sendable {
    var continuousEnabled: Bool = false
    var kind: PDFMarkupKind = .highlight
    var color: PDFMarkupColor = .yellow
}

struct PDFAnnotationItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let pageIndex: Int
    let page: Int
    let kind: PDFMarkupKind
    let color: PDFMarkupColor
    let colorHex: String
    let bounds: CGRect
    let pageRects: [[Double]]
    let excerpt: String
    let note: String
    let author: String
    let modificationDate: Date?

    func matches(query: String, kindFilter: PDFMarkupKind?, colorFilter: PDFMarkupColor?) -> Bool {
        if let kindFilter, kind != kindFilter {
            return false
        }
        if let colorFilter, color != colorFilter {
            return false
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if excerpt.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if note.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        return "p.\(page)".localizedCaseInsensitiveContains(trimmed)
    }

    func agentContextText() -> String {
        let trimmedExcerpt = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [String] = []
        if !trimmedExcerpt.isEmpty {
            sections.append(trimmedExcerpt)
        }
        if !trimmedNote.isEmpty {
            sections.append("[\(kind.label)批注] \(trimmedNote)")
        }
        return sections.joined(separator: "\n\n")
    }
}

enum PDFDisplayLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case singlePage
    case singlePageContinuous
    case twoUpContinuous

    var id: String { rawValue }

    var label: String {
        switch self {
        case .singlePage: return "单页"
        case .singlePageContinuous: return "单页连续"
        case .twoUpContinuous: return "双页连续"
        }
    }

    var systemImage: String {
        switch self {
        case .singlePage: return "doc"
        case .singlePageContinuous: return "doc.text"
        case .twoUpContinuous: return "book.open"
        }
    }

    var pdfDisplayMode: PDFDisplayMode {
        switch self {
        case .singlePage: return .singlePage
        case .singlePageContinuous: return .singlePageContinuous
        case .twoUpContinuous: return .twoUpContinuous
        }
    }
}

enum PDFPaperTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case original
    case sepia
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: return "原色"
        case .sepia: return "暖纸"
        case .dark: return "暗色"
        }
    }

    var systemImage: String {
        switch self {
        case .original: return "sun.max"
        case .sepia: return "book.pages"
        case .dark: return "moon"
        }
    }

    var canvasBackgroundColor: NSColor {
        switch self {
        case .original:
            return NSColor.textBackgroundColor
        case .sepia:
            return NSColor(srgbRed: 0.90, green: 0.85, blue: 0.76, alpha: 1.0)
        case .dark:
            return NSColor(srgbRed: 0.14, green: 0.14, blue: 0.15, alpha: 1.0)
        }
    }

    /// Pure Core Image color filters applied strictly to the PDF paper layer (never blur / Material / Liquid Glass).
    func makeContentFilters() -> [CIFilter] {
        switch self {
        case .original:
            return []
        case .sepia:
            guard let matrix = CIFilter(name: "CIColorMatrix") else { return [] }
            matrix.setDefaults()
            matrix.setValue(CIVector(x: 0.86, y: 0.00, z: 0.00, w: 0.00), forKey: "inputRVector")
            matrix.setValue(CIVector(x: 0.00, y: 0.84, z: 0.00, w: 0.00), forKey: "inputGVector")
            matrix.setValue(CIVector(x: 0.00, y: 0.00, z: 0.78, w: 0.00), forKey: "inputBVector")
            matrix.setValue(CIVector(x: 0.00, y: 0.00, z: 0.00, w: 1.00), forKey: "inputAVector")
            matrix.setValue(CIVector(x: 0.10, y: 0.08, z: 0.06, w: 0.00), forKey: "inputBiasVector")
            return [matrix]
        case .dark:
            guard let invert = CIFilter(name: "CIColorInvert"),
                  let matrix = CIFilter(name: "CIColorMatrix") else {
                return []
            }
            invert.setDefaults()
            matrix.setDefaults()
            matrix.setValue(CIVector(x: 0.76, y: 0.00, z: 0.00, w: 0.00), forKey: "inputRVector")
            matrix.setValue(CIVector(x: 0.00, y: 0.75, z: 0.00, w: 0.00), forKey: "inputGVector")
            matrix.setValue(CIVector(x: 0.00, y: 0.00, z: 0.72, w: 0.00), forKey: "inputBVector")
            matrix.setValue(CIVector(x: 0.00, y: 0.00, z: 0.00, w: 1.00), forKey: "inputAVector")
            matrix.setValue(CIVector(x: 0.11, y: 0.11, z: 0.12, w: 0.00), forKey: "inputBiasVector")
            return [invert, matrix]
        }
    }
}

enum ReadingNotesMarkdownExporter {
    static func export(
        title: String,
        author: String,
        items: [PDFAnnotationItem],
        exportedAt: Date = .now
    ) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withSpaceBetweenDateAndTime]
        formatter.timeZone = .current
        let timestamp = formatter.string(from: exportedAt)

        var lines: [String] = [
            "# \(title)",
            ""
        ]
        if !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("- **作者**：\(author.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        lines.append("- **导出时间**：\(timestamp)")
        lines.append("- **批注总数**：\(items.count)")
        lines.append("")

        guard !items.isEmpty else {
            lines.append("_暂无批注。_")
            lines.append("")
            return lines.joined(separator: "\n")
        }

        let sorted = items.sorted { lhs, rhs in
            if lhs.pageIndex != rhs.pageIndex {
                return lhs.pageIndex < rhs.pageIndex
            }
            if abs(lhs.bounds.maxY - rhs.bounds.maxY) > 2.0 {
                return lhs.bounds.maxY > rhs.bounds.maxY
            }
            return lhs.bounds.minX < rhs.bounds.minX
        }

        let grouped = Dictionary(grouping: sorted, by: \.page)
        for page in grouped.keys.sorted() {
            lines.append("## 第 \(page) 页")
            lines.append("")

            let pageItems = grouped[page] ?? []
            for item in pageItems {
                lines.append("### [\(item.kind.label) · \(item.color.label)] (p.\(page))")
                lines.append("")

                let excerpt = item.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !excerpt.isEmpty {
                    let quoted = excerpt
                        .components(separatedBy: .newlines)
                        .map { "> \($0)" }
                        .joined(separator: "\n")
                    lines.append(quoted)
                    lines.append("")
                }

                let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty {
                    lines.append("**批注**：\(note)")
                    lines.append("")
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    static func buildAgentSummaryPrompt(title: String, items: [PDFAnnotationItem]) -> String {
        let header = "请帮我系统总结以下来自《\(title)》的全部阅读批注与核心观点，按主题归纳并保留 `[p.N]` 页码引用："
        let body = export(title: title, author: "", items: items)
        return "\(header)\n\n\(body)"
    }
}

extension NSColor {
    convenience init?(rubricHexString: String) {
        let cleaned = rubricHexString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let red = CGFloat((value >> 16) & 0xFF) / 255.0
        let green = CGFloat((value >> 8) & 0xFF) / 255.0
        let blue = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    var rubricRGBHexString: String {
        guard let srgb = usingColorSpace(.sRGB) else {
            return "#FACC15"
        }
        let r = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
        let g = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
        let b = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
