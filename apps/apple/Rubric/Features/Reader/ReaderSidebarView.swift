import PDFKit
import SwiftUI

enum ReaderSidebarTab: String, CaseIterable, Identifiable {
    case outline = "目录"
    case thumbnails = "缩略图"
    case annotations = "批注"
    case bookmarks = "书签"

    var id: String { rawValue }
}

struct ReaderSidebarView: View {
    @Binding var selectedTab: ReaderSidebarTab
    let document: PDFDocument?
    let outlineItems: [OutlineItem]
    let currentPage: Int
    let annotationItems: [PDFAnnotationItem]
    let bookmarks: [BookmarkRecord]
    let isCurrentPageBookmarked: Bool

    let onJumpToPage: (Int, [[Double]]?, Bool) -> Void
    let onEditAnnotation: (PDFAnnotationItem) -> Void
    let onDeleteAnnotation: (UUID) -> Void
    let onSendAnnotationToAgent: (PDFAnnotationItem) -> Void
    let onSummarizeAnnotationsWithAgent: ([PDFAnnotationItem]) -> Void
    let onToggleCurrentBookmark: () -> Void
    let onRenameBookmark: (BookmarkRecord, String) -> Void
    let onDeleteBookmark: (BookmarkRecord) -> Void

    @State private var renamingBookmark: BookmarkRecord?
    @State private var renameDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            switch selectedTab {
            case .outline:
                outlineTabContent
            case .thumbnails:
                thumbnailsTabContent
            case .annotations:
                ReaderAnnotationsSidebarTab(
                    annotationItems: annotationItems,
                    onJumpToPage: onJumpToPage,
                    onEditAnnotation: onEditAnnotation,
                    onDeleteAnnotation: onDeleteAnnotation,
                    onSendAnnotationToAgent: onSendAnnotationToAgent,
                    onSummarizeAnnotationsWithAgent: onSummarizeAnnotationsWithAgent
                )
            case .bookmarks:
                bookmarksTabContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $renamingBookmark) { bookmark in
            VStack(alignment: .leading, spacing: 12) {
                Text("重命名书签 (p.\(bookmark.pageIndex + 1))")
                    .font(.headline)
                TextField("书签名称", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        commitRename(bookmark)
                    }
                HStack {
                    Spacer()
                    Button("取消") {
                        renamingBookmark = nil
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("保存") {
                        commitRename(bookmark)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
            .frame(width: 280)
        }
    }

    // MARK: - Outline Tab

    private var outlineTabContent: some View {
        Group {
            if outlineItems.isEmpty {
                ContentUnavailableView(
                    "无文档目录",
                    systemImage: "list.bullet.indent",
                    description: Text("该 PDF 未包含书签目录，可切换至缩略图浏览。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(outlineItems, children: \.sidebarChildren) { item in
                    Button {
                        onJumpToPage(item.page, nil, true)
                    } label: {
                        HStack {
                            Text(item.title)
                                .lineLimit(2)
                                .font(.callout)
                            Spacer()
                            Text("p.\(item.page)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
            }
        }
    }

    // MARK: - Thumbnails Tab

    private var thumbnailsTabContent: some View {
        Group {
            if let doc = document {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(0..<doc.pageCount, id: \.self) { index in
                            let oneBasedPage = index + 1
                            PDFThumbnailTile(
                                document: doc,
                                pageIndex: index,
                                pageNumber: oneBasedPage,
                                isCurrentPage: currentPage == oneBasedPage
                            ) {
                                onJumpToPage(oneBasedPage, nil, false)
                            }
                        }
                    }
                    .padding(10)
                }
            } else {
                ContentUnavailableView("未加载 PDF", systemImage: "doc")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Bookmarks Tab

    private var bookmarksTabContent: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    onToggleCurrentBookmark()
                } label: {
                    Label(
                        isCurrentPageBookmarked ? "取消当前页书签" : "收藏当前页 (p.\(currentPage))",
                        systemImage: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark"
                    )
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)

            Divider()

            if bookmarks.isEmpty {
                ContentUnavailableView(
                    "暂无书签",
                    systemImage: "bookmark",
                    description: Text("按 ⌘D 快速收藏当前页。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(bookmarks) { bookmark in
                    Button {
                        onJumpToPage(bookmark.pageIndex + 1, nil, true)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "bookmark.fill")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text(bookmark.title)
                                .font(.callout)
                                .lineLimit(2)
                            Spacer()
                            Text("p.\(bookmark.pageIndex + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("跳转至此页") {
                            onJumpToPage(bookmark.pageIndex + 1, nil, true)
                        }
                        Button("重命名…") {
                            renameDraft = bookmark.title
                            renamingBookmark = bookmark
                        }
                        Divider()
                        Button("删除书签", role: .destructive) {
                            onDeleteBookmark(bookmark)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    private func commitRename(_ bookmark: BookmarkRecord) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onRenameBookmark(bookmark, trimmed)
        }
        renamingBookmark = nil
    }
}

private extension OutlineItem {
    var sidebarChildren: [OutlineItem]? {
        children.isEmpty ? nil : children
    }
}

private final class SidebarThumbnailCache: @unchecked Sendable {
    static let shared = SidebarThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 240
    }

    func cached(forKey key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: NSImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

private struct SendablePDFPageBox: @unchecked Sendable {
    let page: PDFPage
}

private struct PDFThumbnailTile: View {
    let document: PDFDocument
    let pageIndex: Int
    let pageNumber: Int
    let isCurrentPage: Bool
    let onSelect: () -> Void

    @State private var thumbnailImage: NSImage?

    private var cacheKey: String {
        "\(ObjectIdentifier(document).hashValue)-\(pageIndex)"
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 6) {
                Group {
                    if let thumbnailImage {
                        Image(nsImage: thumbnailImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.quaternary.opacity(0.4))
                            .frame(width: 148, height: 196)
                    }
                }
                .background(Color.white)
                .frame(maxWidth: 168, maxHeight: 224)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isCurrentPage ? Color.accentColor : Color.primary.opacity(0.14),
                            lineWidth: isCurrentPage ? 3.5 : 0.75
                        )
                )
                .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)

                Text("\(pageNumber)")
                    .font(.caption.monospacedDigit().weight(isCurrentPage ? .semibold : .regular))
                    .foregroundStyle(isCurrentPage ? Color.accentColor : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .task(id: cacheKey) {
            if let cached = SidebarThumbnailCache.shared.cached(forKey: cacheKey) {
                thumbnailImage = cached
                return
            }
            guard let page = document.page(at: pageIndex) else { return }
            let box = SendablePDFPageBox(page: page)
            let key = cacheKey
            let rendered: NSImage? = await Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return nil }
                return box.page.thumbnail(of: CGSize(width: 320, height: 420), for: .cropBox)
            }.value
            guard !Task.isCancelled, let rendered else { return }
            SidebarThumbnailCache.shared.store(rendered, forKey: key)
            thumbnailImage = rendered
        }
    }
}
