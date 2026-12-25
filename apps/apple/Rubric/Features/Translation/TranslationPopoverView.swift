import AppKit
import SwiftUI

struct TranslationPopoverView: View {
    let coordinator: TranslationCoordinator
    let dictionaryService: DictionaryLookupService
    let onHighlight: (String, Int, [[Double]]) -> Void
    let onAskAgent: (String, Int, [[Double]]) -> Void
    let onDeepTranslateWithAgent: (String, Int, [[Double]]) -> Void

    @State private var measuredBodyHeight: CGFloat = 0
    @State private var showFullSource: Bool = false
    @State private var showAllSenses: Bool = false
    @State private var copiedFeedback: Bool = false

    private let maxBodyScrollHeight: CGFloat = 270

    var body: some View {
        switch coordinator.panelMode {
        case .hidden:
            EmptyView()

        case .active(let request, let dictionaryEntry):
            cardContainer(width: request.isShortTerm ? 360 : 400) {
                VStack(alignment: .leading, spacing: 0) {
                    headerBar(request: request, dictionaryEntry: dictionaryEntry)

                    Divider()
                        .opacity(0.55)

                    ScrollView(.vertical, showsIndicators: measuredBodyHeight > maxBodyScrollHeight) {
                        VStack(alignment: .leading, spacing: 10) {
                            if request.isShortTerm {
                                shortTermBody(request: request, dictionaryEntry: dictionaryEntry)
                            } else {
                                paragraphBody(request: request)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { newHeight in
                            if abs(measuredBodyHeight - newHeight) > 0.5 {
                                measuredBodyHeight = newHeight
                            }
                        }
                    }
                    .frame(
                        height: measuredBodyHeight > 0
                            ? min(measuredBodyHeight, maxBodyScrollHeight)
                            : nil
                    )

                    Divider()
                        .opacity(0.55)

                    footerBar(request: request)
                }
            }
            .id(request.sourceText + "|\(request.page)")
            .onChange(of: request.sourceText) { _, _ in
                measuredBodyHeight = 0
                showFullSource = false
                showAllSenses = false
                copiedFeedback = false
            }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private func headerBar(
        request: TranslationRequestSnapshot,
        dictionaryEntry: DictionaryEntry?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                if request.isShortTerm {
                    Text(request.sourceText)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } else {
                    Image(systemName: "character.book.closed.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                    Text("翻译")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                if let langTag = languageBadgeText() {
                    Text(langTag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                if case .translated(_, _, let fromCache) = coordinator.phase, fromCache {
                    Text("缓存")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Spacer(minLength: 4)

                HeaderIconButton(
                    systemImage: dictionaryService.isSpeaking ? "speaker.wave.3.fill" : "speaker.wave.2",
                    helpText: "朗读原文",
                    isActive: dictionaryService.isSpeaking
                ) {
                    dictionaryService.speak(request.sourceText)
                }

                HeaderIconButton(
                    systemImage: copiedFeedback ? "checkmark" : "doc.on.doc",
                    helpText: copiedFeedback ? "已复制" : "复制译文",
                    isActive: copiedFeedback
                ) {
                    copyBestText(request: request)
                }

                HeaderIconButton(
                    systemImage: "xmark",
                    helpText: "关闭 (Esc)"
                ) {
                    coordinator.dismiss()
                }
            }

            if request.isShortTerm,
               let entry = dictionaryEntry,
               !entry.phonetics.isEmpty,
               !entry.isStemFallback {
                HStack(spacing: 8) {
                    ForEach(entry.phonetics, id: \.self) { phonetic in
                        Text(phonetic)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Short Term Body

    @ViewBuilder
    private func shortTermBody(
        request: TranslationRequestSnapshot,
        dictionaryEntry: DictionaryEntry?
    ) -> some View {
        // 1. Primary concise translation strip
        translationHighlightStrip

        // 2. Structured Oxford / System dictionary definitions
        if let entry = dictionaryEntry, !entry.sections.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if entry.isStemFallback {
                    HStack(spacing: 5) {
                        Image(systemName: "link")
                            .font(.system(size: 10, weight: .semibold))
                        Text("词根词典 · \(entry.headword)")
                            .font(.system(size: 11, weight: .medium))
                        if let firstPhonetic = entry.phonetics.first {
                            Text(firstPhonetic)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.secondary)
                }

                ForEach(entry.sections) { section in
                    dictionarySectionView(section)
                }
            }
        } else if request.trigger == .dictionaryOnly {
            Text("系统词典未收录该词条，已自动使用系统翻译。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }

        // 3. Context sentence card (especially helpful for paper terms like "Agentic")
        if let contextSentence = request.contextSentence {
            contextSentenceBlock(
                sentence: contextSentence,
                highlightTerm: request.sourceText
            )
        }
    }

    @ViewBuilder
    private var translationHighlightStrip: some View {
        Group {
            switch coordinator.phase {
            case .idle:
                EmptyView()

            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在翻译…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            case .translated(let translatedText, _, _):
                Text(translatedText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 0.5)
                    )

            case .failed(let message):
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func dictionarySectionView(_ section: DictionarySection) -> some View {
        let visibleLimit = showAllSenses ? section.senses.count : 3
        let visibleSenses = Array(section.senses.prefix(visibleLimit))
        let hiddenCount = max(section.senses.count - visibleSenses.count, 0)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(section.badge)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.11), in: Capsule())

                if let inflection = section.inflectionNote {
                    Text(inflection)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            ForEach(visibleSenses) { sense in
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if let idxLabel = sense.indexLabel {
                            Text("\(idxLabel).")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(minWidth: 14, alignment: .trailing)
                        }
                        Text(sense.meaning)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary.opacity(0.92))
                            .lineSpacing(2.5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ForEach(sense.examples, id: \.self) { example in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(example)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineSpacing(2)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.leading, sense.indexLabel == nil ? 6 : 20)
                    }
                }
            }

            if hiddenCount > 0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showAllSenses = true
                    }
                } label: {
                    Text("展开其余 \(hiddenCount) 条释义")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)
            }
        }
    }

    @ViewBuilder
    private func contextSentenceBlock(sentence: String, highlightTerm: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "text.quote")
                    .font(.system(size: 10))
                Text("所在句语境")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                if coordinator.isContextTranslating {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .foregroundStyle(.secondary)

            Text(highlightedAttributedSentence(sentence, term: highlightTerm))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineSpacing(2.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let contextTranslation = coordinator.contextTranslation {
                Text(contextTranslation)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }

    // MARK: - Paragraph Body

    @ViewBuilder
    private func paragraphBody(request: TranslationRequestSnapshot) -> some View {
        // Collapsible cleaned source text preview
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                showFullSource.toggle()
            }
        } label: {
            HStack(alignment: .top, spacing: 6) {
                Text(request.sourceText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(showFullSource ? nil : 2)
                    .lineSpacing(2.5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: showFullSource ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)

        switch coordinator.phase {
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在离线翻译…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)

        case .translated(let translatedText, _, _):
            Text(translatedText)
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .lineSpacing(4.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .failed(let message):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                    .padding(.top, 2)
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private func footerBar(request: TranslationRequestSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("p.\(request.page)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.05), in: Capsule())

            if request.trigger == .ctrlMouse {
                Text("⌃ 鼠标直译")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Button {
                onHighlight(request.sourceText, request.page, request.rects)
            } label: {
                Image(systemName: "highlighter")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("高亮此选区")

            Button {
                let agentText = buildAgentContextText(for: request)
                coordinator.dismiss()
                onAskAgent(agentText, request.page, request.rects)
            } label: {
                Text("问 Agent")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            Button {
                let agentText = buildAgentContextText(for: request)
                coordinator.dismiss()
                onDeepTranslateWithAgent(agentText, request.page, request.rects)
            } label: {
                Label("AI 精译", systemImage: "sparkles")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.02))
    }

    // MARK: - Helpers

    @ViewBuilder
    private func cardContainer<Content: View>(
        width: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: width)
            .background(
                Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.07), radius: 3, x: 0, y: 1)
            .shadow(color: .black.opacity(0.16), radius: 18, x: 0, y: 8)
    }

    private func languageBadgeText() -> String? {
        let targetName = shortLanguageLabel(coordinator.targetLanguageIdentifier)
        if case .translated(_, let detected, _) = coordinator.phase,
           let detected,
           !detected.isEmpty {
            let sourceName = shortLanguageLabel(detected)
            if sourceName != targetName {
                return "\(sourceName) → \(targetName)"
            }
        }
        return targetName
    }

    private func shortLanguageLabel(_ identifier: String) -> String {
        let lower = identifier.lowercased()
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh_hant") { return "繁中" }
        if lower.hasPrefix("zh") { return "中文" }
        if lower.hasPrefix("en") { return "EN" }
        if lower.hasPrefix("ja") { return "JA" }
        if lower.hasPrefix("ko") { return "KO" }
        if lower.hasPrefix("fr") { return "FR" }
        if lower.hasPrefix("de") { return "DE" }
        return String(identifier.prefix(2)).uppercased()
    }

    private func highlightedAttributedSentence(_ sentence: String, term: String) -> AttributedString {
        var attributed = AttributedString(sentence)
        if let range = attributed.range(of: term, options: .caseInsensitive) {
            attributed[range].foregroundColor = .primary
            attributed[range].font = .system(size: 12, weight: .semibold)
            attributed[range].backgroundColor = Color.accentColor.opacity(0.14)
        }
        return attributed
    }

    private func buildAgentContextText(for request: TranslationRequestSnapshot) -> String {
        if request.isShortTerm, let sentence = request.contextSentence {
            return "\(request.sourceText)\n\nContext: \(sentence)"
        }
        return request.sourceText
    }

    private func copyBestText(request: TranslationRequestSnapshot) {
        let textToCopy: String
        if case .translated(let translatedText, _, _) = coordinator.phase {
            textToCopy = translatedText
        } else {
            textToCopy = request.sourceText
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textToCopy, forType: .string)

        copiedFeedback = true
        Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(1200))
            } catch {
                return
            }
            copiedFeedback = false
        }
    }
}

private struct HeaderIconButton: View {
    let systemImage: String
    let helpText: String
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    isHovering ? Color.primary.opacity(0.08) : Color.clear,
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
