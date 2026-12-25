import SwiftUI

struct SelectionFloatingBar: View {
    let selection: PDFSelectionContext
    let preferredColor: PDFMarkupColor
    let onAction: (PDFSelectionAction) -> Void

    var body: some View {
        HStack(spacing: 3) {
            if selection.isShortTerm {
                FloatingActionButton(
                    title: "查词",
                    systemImage: "book.closed",
                    helpText: "系统词典与翻译"
                ) {
                    onAction(.lookup)
                }
                dividerLine
            }

            HStack(spacing: 4) {
                ForEach(PDFMarkupColor.allCases) { color in
                    ColorDotButton(
                        color: color,
                        isSelected: color == preferredColor
                    ) {
                        onAction(.markup(.highlight, color))
                    }
                }
                if selection.hasOverlappingMarkup {
                    FloatingIconButton(
                        systemImage: "eraser",
                        helpText: "移除选区内的标记"
                    ) {
                        onAction(.removeMarkup)
                    }
                }
            }
            .padding(.horizontal, 3)

            dividerLine

            FloatingIconButton(
                systemImage: "underline",
                helpText: "下划线 (⌃⌘U)"
            ) {
                onAction(.markup(.underline, preferredColor))
            }

            FloatingIconButton(
                systemImage: "strikethrough",
                helpText: "删除线 (⌃⌘K)"
            ) {
                onAction(.markup(.strikeOut, preferredColor))
            }

            FloatingIconButton(
                systemImage: "note.text.badge.plus",
                helpText: "高亮并添加批注"
            ) {
                onAction(.addNote(preferredColor))
            }

            dividerLine

            FloatingActionButton(
                title: "翻译",
                systemImage: "character.book.closed",
                helpText: "翻译选区 (⌘T 或按住 Ctrl + 鼠标)"
            ) {
                onAction(.translate)
            }

            FloatingActionButton(
                title: "问 Agent",
                systemImage: "sparkles",
                isAccent: true,
                helpText: "携带页码上下文提问"
            ) {
                onAction(.askAgent)
            }

            FloatingIconButton(
                systemImage: "doc.on.doc",
                helpText: "复制清洗后的文本"
            ) {
                onAction(.copy)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            Color(nsColor: .windowBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.07), radius: 3, x: 0, y: 1)
        .shadow(color: .black.opacity(0.15), radius: 14, x: 0, y: 6)
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 1)
    }
}

private struct ColorDotButton: View {
    let color: PDFMarkupColor
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.swiftUIColor)
                .frame(width: 13, height: 13)
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(isSelected ? 0.55 : 0.18), lineWidth: isSelected ? 1.5 : 0.75)
                )
                .scaleEffect(isHovering ? 1.18 : 1.0)
                .animation(.easeOut(duration: 0.1), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help("\(color.label)高亮 (⌃⌘H)")
    }
}

private struct FloatingIconButton: View {
    let systemImage: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .background(
                    isHovering ? Color.primary.opacity(0.07) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(helpText)
    }
}

private struct FloatingActionButton: View {
    let title: String
    let systemImage: String
    var isAccent: Bool = false
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isAccent ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                isHovering ? Color.primary.opacity(0.07) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(helpText)
    }
}
