import SwiftUI

struct PDFSearchOverlayView: View {
    @Binding var query: String
    @Binding var caseSensitive: Bool
    @Binding var showResultsList: Bool
    let matches: [PDFSearchMatch]
    let activeIndex: Int
    var isFocused: FocusState<Bool>.Binding

    let onQueryChanged: () -> Void
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onSelectMatch: (Int) -> Void
    let onDismiss: () -> Void

    private var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchHeaderRow

            if showResultsList && !matches.isEmpty {
                Divider()
                    .opacity(0.6)
                resultsListView
            }
        }
        .frame(width: 368)
        .background(
            Color(nsColor: .windowBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.07), radius: 3, x: 0, y: 1)
        .shadow(color: .black.opacity(0.15), radius: 16, x: 0, y: 6)
        .onExitCommand {
            onDismiss()
        }
    }

    private var searchHeaderRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("在文档中搜索…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused(isFocused)
                    .onSubmit {
                        onNext()
                    }
                    .onExitCommand {
                        onDismiss()
                    }
                    .onChange(of: query) { _, _ in
                        onQueryChanged()
                    }

                if hasQuery {
                    Button {
                        query = ""
                        onQueryChanged()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索词")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isFocused.wrappedValue ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12),
                        lineWidth: 1
                    )
            )

            if hasQuery {
                if matches.isEmpty {
                    Text("无匹配")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize()
                } else {
                    Text("\(min(activeIndex + 1, matches.count))/\(matches.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            SearchIconToggleButton(
                systemImage: "textformat",
                isActive: caseSensitive,
                helpText: caseSensitive ? "已区分大小写" : "区分大小写"
            ) {
                caseSensitive.toggle()
                onQueryChanged()
            }

            HStack(spacing: 1) {
                SearchIconButton(
                    systemImage: "chevron.up",
                    isDisabled: matches.isEmpty,
                    helpText: "上一个匹配项 (⇧⌘G)",
                    action: onPrevious
                )
                SearchIconButton(
                    systemImage: "chevron.down",
                    isDisabled: matches.isEmpty,
                    helpText: "下一个匹配项 (⌘G)",
                    action: onNext
                )
            }

            if !matches.isEmpty {
                SearchIconToggleButton(
                    systemImage: "list.bullet",
                    isActive: showResultsList,
                    helpText: showResultsList ? "收起匹配列表" : "展开全部匹配结果"
                ) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        showResultsList.toggle()
                    }
                }
            }

            SearchIconButton(
                systemImage: "xmark",
                isDisabled: false,
                helpText: "关闭搜索 (Esc)",
                action: onDismiss
            )
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
    }

    private var resultsListView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                        let isSelected = index == activeIndex
                        Button {
                            onSelectMatch(index)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(highlightedSnippet(match.snippet, query: query))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text("p.\(match.page)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 220)
            .onChange(of: activeIndex) { _, newIdx in
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(newIdx, anchor: .center)
                }
            }
        }
    }

    private func highlightedSnippet(_ snippet: String, query: String) -> AttributedString {
        var attributed = AttributedString(snippet)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return attributed }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart..<attributed.endIndex].range(of: trimmed, options: options) {
            attributed[range].backgroundColor = Color.accentColor.opacity(0.22)
            attributed[range].font = .system(size: 12, weight: .semibold)
            searchStart = range.upperBound
        }
        return attributed
    }
}

private struct SearchIconButton: View {
    let systemImage: String
    let isDisabled: Bool
    let helpText: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isDisabled ? .quaternary : .secondary)
                .frame(width: 22, height: 22)
                .background(
                    (!isDisabled && isHovering) ? Color.primary.opacity(0.07) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(helpText)
    }
}

private struct SearchIconToggleButton: View {
    let systemImage: String
    let isActive: Bool
    let helpText: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
                .frame(width: 22, height: 22)
                .background(
                    isActive
                        ? Color.accentColor.opacity(0.14)
                        : (isHovering ? Color.primary.opacity(0.07) : Color.clear),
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
