import Foundation

enum LibraryFilter: String, CaseIterable, Identifiable, Hashable {
    case all = "全部文档"
    case recent = "最近阅读"
    case inProgress = "正在阅读"
    case withAgent = "已关联助手"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .all: return "books.vertical"
        case .recent: return "clock"
        case .inProgress: return "book.pages"
        case .withAgent: return "sparkles"
        }
    }

    func matches(_ document: DocumentRecord, now: Date = .now) -> Bool {
        switch self {
        case .all:
            return true
        case .recent:
            let sevenDaysAgo = now.addingTimeInterval(-7 * 24 * 3600)
            return document.lastOpenedAt >= sevenDaysAgo
        case .inProgress:
            return document.lastPageIndex > 0 && document.lastPageIndex < max(document.pageCount - 1, 1)
        case .withAgent:
            return document.a2aContextId != nil
        }
    }
}

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case lastOpened = "最近阅读"
    case title = "标题"
    case pageCount = "页数"

    var id: String { rawValue }

    func sort(_ documents: [DocumentRecord]) -> [DocumentRecord] {
        switch self {
        case .lastOpened:
            return documents.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        case .title:
            return documents.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .pageCount:
            return documents.sorted { lhs, rhs in
                if lhs.pageCount != rhs.pageCount {
                    return lhs.pageCount > rhs.pageCount
                }
                return lhs.lastOpenedAt > rhs.lastOpenedAt
            }
        }
    }
}

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case grid = "网格"
    case list = "列表"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

/// Concise Chinese relative timestamp formatter (avoids SwiftUI's noisy English "17 min, 19 secs" format).
enum LibraryDateFormatter {
    static func conciseRelativeString(from date: Date, now: Date = .now) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))

        if elapsed < 60 {
            return "刚刚"
        }
        if elapsed < 3600 {
            let minutes = Int(elapsed / 60)
            return "\(minutes) 分钟前"
        }
        if elapsed < 24 * 3600 {
            let hours = Int(elapsed / 3600)
            return "\(hours) 小时前"
        }

        let calendar = Calendar.current
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        if elapsed < 7 * 24 * 3600 {
            let days = max(2, Int(elapsed / (24 * 3600)))
            return "\(days) 天前"
        }

        let dateYear = calendar.component(.year, from: date)
        let nowYear = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        if dateYear == nowYear {
            return "\(month)月\(day)日"
        } else {
            return "\(dateYear)年\(month)月\(day)日"
        }
    }

    static func readingProgress(for document: DocumentRecord) -> Double {
        let total = max(document.pageCount, 1)
        guard total > 1 else { return 0 }
        let clampedIndex = min(max(document.lastPageIndex, 0), total - 1)
        if clampedIndex == 0 { return 0 }
        return Double(clampedIndex + 1) / Double(total)
    }
}
