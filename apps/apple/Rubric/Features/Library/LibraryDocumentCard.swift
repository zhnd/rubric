import AppKit
import SwiftUI

struct LibraryBookCard: View {
    let document: DocumentRecord
    let onOpen: () -> Void
    let onRevealInFinder: () -> Void
    let onRelocate: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var coverImage: NSImage?
    @State private var isHovering = false
    @State private var fileExists = true

    private var fileURL: URL? {
        guard let url = URL(string: document.fileURLString), url.isFileURL else { return nil }
        return url
    }

    private var thumbnailCacheKey: String {
        "\(document.id.uuidString)-\(document.fileHash)"
    }

    private var readingProgress: Double {
        LibraryDateFormatter.readingProgress(for: document)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            coverView
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onTapGesture(perform: onOpen)

            VStack(alignment: .leading, spacing: 3) {
                Text(document.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if !document.author.isEmpty {
                    Text(document.author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    if !fileExists {
                        Label("文件已移动", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text("p.\(document.lastPageIndex + 1)/\(max(document.pageCount, 1))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.quaternary)
                        Text(LibraryDateFormatter.conciseRelativeString(from: document.lastOpenedAt))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            documentContextMenuItems
        }
        .task(id: "\(thumbnailCacheKey)-\(document.fileURLString)") {
            guard let fileURL else {
                fileExists = false
                coverImage = nil
                return
            }
            let exists = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: fileURL.path)
            }.value
            guard !Task.isCancelled else { return }
            fileExists = exists
            guard exists else {
                coverImage = nil
                return
            }
            if let cached = LibraryThumbnailCache.shared.cachedThumbnail(cacheKey: thumbnailCacheKey) {
                coverImage = cached
                return
            }
            coverImage = await LibraryThumbnailCache.shared.thumbnail(
                for: fileURL,
                cacheKey: thumbnailCacheKey
            )
        }
    }

    private var coverView: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let coverImage {
                    Image(nsImage: coverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    placeholderCover
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)

            if readingProgress > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.black.opacity(0.08))
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: max(6, geo.size.width * readingProgress))
                    }
                }
                .frame(height: 3)
            }
        }
        .aspectRatio(0.74, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                    lineWidth: 0.75
                )
        )
        .overlay(alignment: .topTrailing) {
            if isHovering {
                Menu {
                    documentContextMenuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 24, height: 24)
                        .background(.regularMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .padding(8)
                .transition(.opacity)
            } else if !fileExists {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Color.orange, in: Circle())
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if document.a2aContextId != nil {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .rubricFloatingGlass(in: Circle())
                    .padding(.trailing, 7)
                    .padding(.bottom, readingProgress > 0 ? 9 : 7)
                    .help("已关联 Agent 对话")
            }
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? (isHovering ? 0.45 : 0.28) : (isHovering ? 0.16 : 0.08)),
            radius: isHovering ? 14 : 8,
            x: 0,
            y: isHovering ? 7 : 3
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.04),
            radius: 2,
            x: 0,
            y: 1
        )
        .scaleEffect(isHovering ? 1.015 : 1.0)
        .offset(y: isHovering ? -2 : 0)
    }

    private var placeholderCover: some View {
        VStack(spacing: 10) {
            Image(systemName: fileExists ? "doc.text" : "doc.questionmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(fileExists ? Color.secondary.opacity(0.55) : Color.orange)
            Text(document.title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.45))
    }

    @ViewBuilder
    private var documentContextMenuItems: some View {
        Button("打开阅读", action: onOpen)
        if fileExists {
            Button("在访达中显示", action: onRevealInFinder)
        }
        Button("重新定位文件…", action: onRelocate)
        Divider()
        Button("从文库移除", role: .destructive, action: onDelete)
    }
}

struct LibraryDocumentRow: View {
    let document: DocumentRecord
    let onOpen: () -> Void
    let onRevealInFinder: () -> Void
    let onRelocate: () -> Void
    let onDelete: () -> Void

    @State private var coverImage: NSImage?
    @State private var isHovering = false
    @State private var fileExists = true

    private static let rowThumbnailSize = CGSize(width: 144, height: 192)

    private var fileURL: URL? {
        guard let url = URL(string: document.fileURLString), url.isFileURL else { return nil }
        return url
    }

    private var thumbnailCacheKey: String {
        "\(document.id.uuidString)-\(document.fileHash)"
    }

    private var readingProgress: Double {
        LibraryDateFormatter.readingProgress(for: document)
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let coverImage {
                    Image(nsImage: coverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary.opacity(0.45))
                        Image(systemName: fileExists ? "doc.text" : "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(fileExists ? Color.secondary : Color.orange)
                    }
                }
            }
            .frame(width: 36, height: 48)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(document.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if !document.author.isEmpty {
                        Text(document.author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let filename = fileURL?.lastPathComponent {
                        Text(filename)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if !fileExists {
                        Label("文件已移动", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer(minLength: 12)

            if document.a2aContextId != nil {
                Label("已关联助手", systemImage: "sparkles")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.1), in: Capsule())
            }

            VStack(alignment: .trailing, spacing: 5) {
                Text("第 \(document.lastPageIndex + 1) / \(max(document.pageCount, 1)) 页")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if readingProgress > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: max(6, geo.size.width * readingProgress))
                        }
                    }
                    .frame(width: 68, height: 3)
                }
            }
            .frame(width: 84, alignment: .trailing)

            Text(LibraryDateFormatter.conciseRelativeString(from: document.lastOpenedAt))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 68, alignment: .trailing)

            Menu {
                Button("打开阅读", action: onOpen)
                if fileExists {
                    Button("在访达中显示", action: onRevealInFinder)
                }
                Button("重新定位文件…", action: onRelocate)
                Divider()
                Button("从文库移除", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 24)
            .opacity(isHovering ? 1 : 0.001)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.045) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture(perform: onOpen)
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button("打开阅读", action: onOpen)
            if fileExists {
                Button("在访达中显示", action: onRevealInFinder)
            }
            Button("重新定位文件…", action: onRelocate)
            Divider()
            Button("从文库移除", role: .destructive, action: onDelete)
        }
        .task(id: "\(thumbnailCacheKey)-\(document.fileURLString)") {
            guard let fileURL else {
                fileExists = false
                coverImage = nil
                return
            }
            let exists = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: fileURL.path)
            }.value
            guard !Task.isCancelled else { return }
            fileExists = exists
            guard exists else {
                coverImage = nil
                return
            }
            if let cached = LibraryThumbnailCache.shared.cachedThumbnail(
                cacheKey: thumbnailCacheKey,
                targetPixelSize: Self.rowThumbnailSize
            ) {
                coverImage = cached
                return
            }
            coverImage = await LibraryThumbnailCache.shared.thumbnail(
                for: fileURL,
                cacheKey: thumbnailCacheKey,
                targetPixelSize: Self.rowThumbnailSize
            )
        }
    }
}
