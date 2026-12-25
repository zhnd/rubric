import SwiftUI

struct ReaderAnnotationsSidebarTab: View {
    let annotationItems: [PDFAnnotationItem]
    let onJumpToPage: (Int, [[Double]]?, Bool) -> Void
    let onEditAnnotation: (PDFAnnotationItem) -> Void
    let onDeleteAnnotation: (UUID) -> Void
    let onSendAnnotationToAgent: (PDFAnnotationItem) -> Void
    let onSummarizeAnnotationsWithAgent: ([PDFAnnotationItem]) -> Void

    @State private var searchQuery: String = ""
    @State private var selectedKindFilter: PDFMarkupKind?
    @State private var selectedColorFilter: PDFMarkupColor?

    private var filteredAnnotations: [PDFAnnotationItem] {
        annotationItems.filter {
            $0.matches(
                query: searchQuery,
                kindFilter: selectedKindFilter,
                colorFilter: selectedColorFilter
            )
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
                .padding(10)

            Divider()

            if annotationItems.isEmpty {
                ContentUnavailableView(
                    "暂无批注",
                    systemImage: "highlighter",
                    description: Text("拖选文本后可添加高亮、下划线、删除线或便签，与 Preview 完全互通。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredAnnotations.isEmpty {
                ContentUnavailableView(
                    "无匹配批注",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("调整搜索词或筛选条件后重试。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredAnnotations) { item in
                    AnnotationSidebarRow(
                        item: item,
                        onJump: {
                            onJumpToPage(item.page, item.pageRects, true)
                        },
                        onEdit: {
                            onEditAnnotation(item)
                        },
                        onSendToAgent: {
                            onSendAnnotationToAgent(item)
                        },
                        onDelete: {
                            onDeleteAnnotation(item.id)
                        }
                    )
                }
                .listStyle(.sidebar)
            }
        }
    }

    private var filterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("搜索摘录或附注…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            HStack(spacing: 6) {
                Menu {
                    Button {
                        selectedKindFilter = nil
                    } label: {
                        if selectedKindFilter == nil {
                            Label("全部类型", systemImage: "checkmark")
                        } else {
                            Text("全部类型")
                        }
                    }
                    Divider()
                    ForEach(PDFMarkupKind.allCases) { kind in
                        Button {
                            selectedKindFilter = kind
                        } label: {
                            Label(kind.label, systemImage: selectedKindFilter == kind ? "checkmark" : kind.systemImage)
                        }
                    }
                } label: {
                    Text(selectedKindFilter?.label ?? "全部")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Button {
                        selectedColorFilter = nil
                    } label: {
                        Circle()
                            .strokeBorder(
                                selectedColorFilter == nil ? Color.accentColor : Color.secondary.opacity(0.45),
                                lineWidth: selectedColorFilter == nil ? 2 : 1
                            )
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.plain)
                    .help("全部颜色")

                    ForEach(PDFMarkupColor.allCases) { color in
                        Button {
                            selectedColorFilter = (selectedColorFilter == color) ? nil : color
                        } label: {
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            selectedColorFilter == color ? Color.primary : Color.primary.opacity(0.18),
                                            lineWidth: selectedColorFilter == color ? 1.8 : 0.6
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .help("筛选\(color.label)")
                    }
                }
            }

            if !filteredAnnotations.isEmpty {
                Button {
                    onSummarizeAnnotationsWithAgent(filteredAnnotations)
                } label: {
                    Label("让 Agent 总结批注 (\(filteredAnnotations.count))", systemImage: "sparkles")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

private struct AnnotationSidebarRow: View {
    let item: PDFAnnotationItem
    let onJump: () -> Void
    let onEdit: () -> Void
    let onSendToAgent: () -> Void
    let onDelete: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onJump) {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(item.color.swiftUIColor)
                        .frame(width: 3.5)
                        .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: item.kind.systemImage)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Text(item.kind.label)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("p.\(item.page)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if !item.excerpt.isEmpty {
                            Text(item.excerpt)
                                .font(.callout)
                                .lineLimit(3)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                        }

                        if !item.note.isEmpty {
                            Text(item.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        } else if item.excerpt.isEmpty {
                            Text("空白便签")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            if isHovering {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("删除批注")
            }
        }
        .padding(.vertical, 2)
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button("跳转定位", action: onJump)
            Button("编辑批注…", action: onEdit)
            Button("发给 Agent", action: onSendToAgent)
            Divider()
            Button("删除批注", role: .destructive, action: onDelete)
        }
    }
}
