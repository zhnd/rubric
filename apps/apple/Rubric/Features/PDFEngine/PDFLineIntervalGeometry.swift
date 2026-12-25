import CoreGraphics
import Foundation
import PDFKit

struct PDFQuadrilateralData: Equatable, Sendable {
    let bounds: CGRect
    let points: [CGPoint]

    var nsValues: [NSValue] {
        points.map { NSValue(point: $0) }
    }
}

extension PDFAnnotationEngine {
    /// Builds union `bounds` and Z-pattern `quadrilateralPoints` (Upper-Left, Upper-Right, Lower-Left, Lower-Right)
    /// relative to `bounds.origin`, per Apple PDFKit & ISO 32000-1 specification.
    nonisolated static func makeQuadrilateralData(for lineRects: [CGRect]) -> PDFQuadrilateralData? {
        let validRects = lineRects.filter { rect in
            rect.width > 0.1 &&
            rect.height > 0.1 &&
            rect.origin.x.isFinite &&
            rect.origin.y.isFinite &&
            rect.size.width.isFinite &&
            rect.size.height.isFinite
        }
        guard let first = validRects.first else { return nil }

        let bounds = validRects.dropFirst().reduce(first) { $0.union($1) }
        var points: [CGPoint] = []
        points.reserveCapacity(validRects.count * 4)

        for rect in validRects {
            let ul = CGPoint(x: rect.minX - bounds.minX, y: rect.maxY - bounds.minY)
            let ur = CGPoint(x: rect.maxX - bounds.minX, y: rect.maxY - bounds.minY)
            let ll = CGPoint(x: rect.minX - bounds.minX, y: rect.minY - bounds.minY)
            let lr = CGPoint(x: rect.maxX - bounds.minX, y: rect.minY - bounds.minY)
            points.append(ul)
            points.append(ur)
            points.append(ll)
            points.append(lr)
        }

        return PDFQuadrilateralData(bounds: bounds, points: points)
    }

    /// Converts an annotation's `quadrilateralPoints` back into absolute PDF page-space line rectangles.
    /// Supports both standard bounds-relative coordinates (PDFKit/Preview) and absolute page-space fallback.
    static func extractLineRects(from annotation: PDFAnnotation) -> [CGRect] {
        let bounds = annotation.bounds
        let quadValues = annotation.quadrilateralPoints
            ?? (annotation.value(forAnnotationKey: .quadPoints) as? [NSValue])
        guard let values = quadValues,
              values.count >= 4,
              values.count.isMultiple(of: 4) else {
            return [bounds]
        }

        let rawPoints = values.map(\.pointValue)
        let epsilon: CGFloat = 12.0
        let allRelative = rawPoints.allSatisfy { pt in
            pt.x >= -epsilon &&
            pt.y >= -epsilon &&
            pt.x <= bounds.width + epsilon &&
            pt.y <= bounds.height + epsilon
        }
        let allAbsolute = rawPoints.allSatisfy { pt in
            bounds.insetBy(dx: -epsilon, dy: -epsilon).contains(pt)
        }

        let offset: CGPoint
        if allRelative {
            offset = bounds.origin
        } else if allAbsolute {
            offset = .zero
        } else {
            offset = bounds.origin
        }

        var rects: [CGRect] = []
        rects.reserveCapacity(rawPoints.count / 4)
        let expandedBounds = bounds.insetBy(dx: -16.0, dy: -16.0)

        var idx = 0
        while idx + 3 < rawPoints.count {
            let quad = rawPoints[idx..<(idx + 4)].map {
                CGPoint(x: $0.x + offset.x, y: $0.y + offset.y)
            }
            if let minX = quad.map(\.x).min(),
               let maxX = quad.map(\.x).max(),
               let minY = quad.map(\.y).min(),
               let maxY = quad.map(\.y).max(),
               maxX > minX, maxY > minY {
                let candidate = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                if candidate.intersects(expandedBounds) {
                    rects.append(candidate)
                }
            }
            idx += 4
        }

        return rects.isEmpty ? [bounds] : rects
    }

    // MARK: - Line-Interval Geometry (Zero-Stacking Preview Semantics)

    nonisolated static func areSameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let verticalOverlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let minHeight = min(a.height, b.height)
        guard minHeight > 0.1 else { return false }
        return verticalOverlap >= minHeight * 0.45
    }

    nonisolated static func rectsOverlap(_ a: CGRect, _ b: CGRect, horizontalTolerance: CGFloat = 1.0) -> Bool {
        guard areSameLine(a, b) else { return false }
        let horizontalOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        return horizontalOverlap > horizontalTolerance
    }

    nonisolated static func rectSetsOverlap(_ lhs: [CGRect], _ rhs: [CGRect], horizontalTolerance: CGFloat = 1.0) -> Bool {
        for a in lhs {
            for b in rhs where rectsOverlap(a, b, horizontalTolerance: horizontalTolerance) {
                return true
            }
        }
        return false
    }

    /// Subtracts `cutters` from `source` on matching text lines, discarding sub-3pt glyph-edge slivers.
    nonisolated static func subtractRects(
        _ source: [CGRect],
        removing cutters: [CGRect],
        minWidth: CGFloat = 3.0
    ) -> [CGRect] {
        var current = source
        for cutter in cutters {
            var next: [CGRect] = []
            for rect in current {
                guard areSameLine(rect, cutter) else {
                    next.append(rect)
                    continue
                }
                let overlapMinX = max(rect.minX, cutter.minX)
                let overlapMaxX = min(rect.maxX, cutter.maxX)
                if overlapMaxX - overlapMinX <= 1.0 {
                    next.append(rect)
                    continue
                }
                let leftWidth = overlapMinX - rect.minX
                if leftWidth >= minWidth {
                    next.append(CGRect(x: rect.minX, y: rect.minY, width: leftWidth, height: rect.height))
                }
                let rightWidth = rect.maxX - overlapMaxX
                if rightWidth >= minWidth {
                    next.append(CGRect(x: overlapMaxX, y: rect.minY, width: rightWidth, height: rect.height))
                }
            }
            current = next
        }
        return current
    }

    /// Merges overlapping or adjacent rects on the same line without bridging across two-column gutters.
    nonisolated static func mergeLineRects(_ rects: [CGRect], adjacencyGap: CGFloat = 2.0) -> [CGRect] {
        let valid = rects.filter { $0.width > 0.1 && $0.height > 0.1 }
        guard !valid.isEmpty else { return [] }

        var lineGroups: [[CGRect]] = []
        for rect in valid {
            if let idx = lineGroups.firstIndex(where: { group in
                group.contains { areSameLine($0, rect) }
            }) {
                lineGroups[idx].append(rect)
            } else {
                lineGroups.append([rect])
            }
        }

        var merged: [CGRect] = []
        for group in lineGroups {
            let sorted = group.sorted { $0.minX < $1.minX }
            var current = sorted[0]
            for next in sorted.dropFirst() {
                if next.minX <= current.maxX + adjacencyGap {
                    let minX = min(current.minX, next.minX)
                    let maxX = max(current.maxX, next.maxX)
                    let minY = min(current.minY, next.minY)
                    let maxY = max(current.maxY, next.maxY)
                    current = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                } else {
                    merged.append(current)
                    current = next
                }
            }
            merged.append(current)
        }

        return merged.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 2.0 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }
    }

    nonisolated static func combineNotes(_ notes: [String]) -> String {
        var unique: [String] = []
        for raw in notes {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !unique.contains(trimmed) else { continue }
            unique.append(trimmed)
        }
        return unique.joined(separator: "\n")
    }
}
