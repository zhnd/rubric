import CoreGraphics
import Foundation

struct AcademicTextLine: Sendable, Equatable {
    let text: String
    let bounds: CGRect

    init(text: String, bounds: CGRect) {
        self.text = text
        self.bounds = bounds
    }
}

enum AcademicTextCleaner {
    static func clean(lines: [AcademicTextLine]) -> String {
        let nonEmpty = lines.compactMap { line -> AcademicTextLine? in
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return AcademicTextLine(text: trimmed, bounds: line.bounds)
        }
        guard !nonEmpty.isEmpty else { return "" }
        if nonEmpty.count == 1 {
            return clean(rawText: nonEmpty[0].text)
        }

        let ordered = orderReadingFlow(nonEmpty)
        return joinLines(ordered)
    }

    static func clean(rawText: String) -> String {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var result = ""
        var pendingBlankLine = false

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !result.isEmpty {
                    pendingBlankLine = true
                }
                continue
            }

            if result.isEmpty {
                result = trimmed
                pendingBlankLine = false
                continue
            }

            if pendingBlankLine {
                result += "\n\n" + trimmed
                pendingBlankLine = false
                continue
            }

            if isListItemStart(trimmed) {
                result += "\n" + trimmed
                continue
            }

            if shouldDehyphenate(previous: result, next: trimmed) {
                result.removeLast()
                result += trimmed
            } else if shouldJoinWithoutSpace(previous: result, next: trimmed) {
                result += trimmed
            } else {
                result += " " + trimmed
            }
        }

        return result
    }

    // MARK: - Two-Column Reading Order

    private static func orderReadingFlow(_ lines: [AcademicTextLine]) -> [AcademicTextLine] {
        guard let minX = lines.map(\.bounds.minX).min(),
              let maxX = lines.map(\.bounds.maxX).max() else {
            return lines
        }
        let totalSpan = maxX - minX
        guard totalSpan > 40 else {
            return sortTopToBottom(lines)
        }

        // Narrow lines can belong to left or right column; wide lines span both columns (e.g., title/abstract).
        let narrowThreshold = totalSpan * 0.58
        let narrowLines = lines.filter { $0.bounds.width <= narrowThreshold }
        guard narrowLines.count >= 2 else {
            return sortTopToBottom(lines)
        }

        if let gutterX = findColumnGutter(in: narrowLines) {
            let leftColumn = narrowLines.filter { $0.bounds.maxX <= gutterX }
            let rightColumn = narrowLines.filter { $0.bounds.minX >= gutterX }

            if !leftColumn.isEmpty,
               !rightColumn.isEmpty,
               columnsOverlapVertically(left: leftColumn, right: rightColumn) {
                let wideLines = lines.filter { $0.bounds.width > narrowThreshold }
                let leftTop = leftColumn.map(\.bounds.maxY).max() ?? 0
                let leftBottom = leftColumn.map(\.bounds.minY).min() ?? 0
                let rightTop = rightColumn.map(\.bounds.maxY).max() ?? 0
                let rightBottom = rightColumn.map(\.bounds.minY).min() ?? 0

                let columnsTop = max(leftTop, rightTop)
                let columnsBottom = min(leftBottom, rightBottom)

                let headerWide = sortTopToBottom(wideLines.filter { $0.bounds.midY >= columnsTop })
                let footerWide = sortTopToBottom(wideLines.filter { $0.bounds.midY <= columnsBottom })
                let middleWide = sortTopToBottom(wideLines.filter {
                    $0.bounds.midY < columnsTop && $0.bounds.midY > columnsBottom
                })

                return headerWide
                    + sortTopToBottom(leftColumn)
                    + middleWide
                    + sortTopToBottom(rightColumn)
                    + footerWide
            }
        }

        return sortTopToBottom(lines)
    }

    private static func findColumnGutter(in lines: [AcademicTextLine]) -> CGFloat? {
        guard lines.count >= 2 else { return nil }
        let sorted = lines.sorted { lhs, rhs in
            if lhs.bounds.minX != rhs.bounds.minX {
                return lhs.bounds.minX < rhs.bounds.minX
            }
            return lhs.bounds.maxX < rhs.bounds.maxX
        }

        var bestGutter: CGFloat?
        var bestBalanceScore = -1
        var prefixMaxX = sorted[0].bounds.maxX

        for splitIndex in 0..<(sorted.count - 1) {
            prefixMaxX = max(prefixMaxX, sorted[splitIndex].bounds.maxX)
            let nextMinX = sorted[splitIndex + 1].bounds.minX
            let gap = nextMinX - prefixMaxX
            guard gap >= 8.0 else { continue }

            let leftCount = splitIndex + 1
            let rightCount = sorted.count - leftCount
            let balanceScore = min(leftCount, rightCount) * 1000 + Int(gap)
            if balanceScore > bestBalanceScore {
                bestBalanceScore = balanceScore
                bestGutter = (prefixMaxX + nextMinX) * 0.5
            }
        }

        return bestGutter
    }

    private static func columnsOverlapVertically(left: [AcademicTextLine], right: [AcademicTextLine]) -> Bool {
        guard let leftMinY = left.map(\.bounds.minY).min(),
              let leftMaxY = left.map(\.bounds.maxY).max(),
              let rightMinY = right.map(\.bounds.minY).min(),
              let rightMaxY = right.map(\.bounds.maxY).max() else {
            return false
        }
        // In PDF coordinates, Y increases upwards; overlap or right column starting above left column's bottom indicates 2-column layout.
        return rightMaxY > leftMinY && leftMaxY > rightMinY
    }

    private static func sortTopToBottom(_ lines: [AcademicTextLine]) -> [AcademicTextLine] {
        lines.sorted { lhs, rhs in
            if abs(lhs.bounds.midY - rhs.bounds.midY) > 2.0 {
                return lhs.bounds.midY > rhs.bounds.midY
            }
            return lhs.bounds.minX < rhs.bounds.minX
        }
    }

    // MARK: - Line Joining & Paragraph Preservation

    private static func joinLines(_ ordered: [AcademicTextLine]) -> String {
        let medianHeight = computeMedian(ordered.map { max($0.bounds.height, 8.0) }) ?? 12.0
        var sameColumnSteps: [CGFloat] = []
        for idx in 1..<ordered.count {
            let prev = ordered[idx - 1]
            let curr = ordered[idx]
            let step = prev.bounds.midY - curr.bounds.midY
            if step > 1.0 && step < medianHeight * 2.4 {
                sameColumnSteps.append(step)
            }
        }
        let medianLineStep = computeMedian(sameColumnSteps) ?? (medianHeight * 1.25)
        let columnWidthEstimate = ordered.map(\.bounds.width).max() ?? 0

        var result = ordered[0].text
        for idx in 1..<ordered.count {
            let prev = ordered[idx - 1]
            let curr = ordered[idx]
            let isColumnJump = curr.bounds.midY > prev.bounds.midY + medianHeight * 0.5
            let yStep = prev.bounds.midY - curr.bounds.midY

            if isListItemStart(curr.text) {
                result += "\n" + curr.text
                continue
            }

            if !isColumnJump {
                let isLargeVerticalGap = yStep > medianLineStep * 1.45
                let isShortParagraphEnd = columnWidthEstimate > 0
                    && prev.bounds.width < columnWidthEstimate * 0.72
                    && endsWithSentencePunctuation(prev.text)
                    && startsNewParagraphSentence(curr.text)

                if isLargeVerticalGap || isShortParagraphEnd {
                    result += "\n\n" + curr.text
                    continue
                }
            } else if endsWithSentencePunctuation(prev.text)
                && columnWidthEstimate > 0
                && prev.bounds.width < columnWidthEstimate * 0.72
                && startsNewParagraphSentence(curr.text) {
                result += "\n\n" + curr.text
                continue
            }

            if shouldDehyphenate(previous: result, next: curr.text) {
                result.removeLast()
                result += curr.text
            } else if shouldJoinWithoutSpace(previous: result, next: curr.text) {
                result += curr.text
            } else {
                result += " " + curr.text
            }
        }
        return result
    }

    private static func computeMedian(_ values: [CGFloat]) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }

    private static func shouldDehyphenate(previous: String, next: String) -> Bool {
        guard let lastChar = previous.last, let firstNext = next.first else { return false }
        if lastChar == "\u{00AD}" {
            return true
        }
        guard lastChar == "-" || lastChar == "\u{2010}" else { return false }
        let prefixWithoutHyphen = previous.dropLast()
        guard let charBeforeHyphen = prefixWithoutHyphen.last else { return false }
        // Preserve double hyphens / em-dash approximations like "--"
        if charBeforeHyphen == "-" { return false }
        return charBeforeHyphen.isLetter && firstNext.isLowercase
    }

    private static func shouldJoinWithoutSpace(previous: String, next: String) -> Bool {
        guard let last = previous.unicodeScalars.last,
              let first = next.unicodeScalars.first else {
            return false
        }
        return isCJKScalar(last) && isCJKScalar(first)
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF,
             0x3400...0x4DBF,
             0x3040...0x309F,
             0x30A0...0x30FF,
             0xAC00...0xD7AF,
             0x3000...0x303F,
             0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    private static func isListItemStart(_ text: String) -> Bool {
        let bulletPrefixes = ["• ", "- ", "* ", "· ", "▪ ", "◦ "]
        if bulletPrefixes.contains(where: { text.hasPrefix($0) }) {
            return true
        }
        // Match numbered list prefixes like "1. ", "2) ", "(1) ", "[1] "
        let trimmed = text
        if let match = trimmed.firstMatch(of: /^(\d{1,3}[.)]|\(\d{1,3}\)|\[\d{1,3}\])\s+/) {
            return match.range.lowerBound == trimmed.startIndex
        }
        return false
    }

    private static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return [".", "!", "?", "。", "！", "？", ":"].contains(last)
    }

    private static func startsNewParagraphSentence(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        if first.isUppercase { return true }
        if let scalar = first.unicodeScalars.first, isCJKScalar(scalar) { return true }
        return ["\"", "“", "'", "(", "["].contains(first)
    }
}
