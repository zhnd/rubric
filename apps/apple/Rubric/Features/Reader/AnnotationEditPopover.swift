import SwiftUI

struct AnnotationEditPopover: View {
    let edit: ActiveAnnotationEdit
    let onChangeColor: (UUID, PDFMarkupColor) -> Void
    let onChangeKind: (UUID, PDFMarkupKind) -> Void
    let onSaveNote: (UUID, String) -> Void
    let onAskAgent: (String, Int, [[Double]]) -> Void
    let onDelete: (UUID) -> Void
    let onDismiss: () -> Void

    @State private var draftNote: String = ""
    @State private var lastLoadedID: UUID?
    @FocusState private var isNoteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if edit.kind.isTextMarkup {
                kindPickerRow
            }

            if !edit.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(edit.excerpt)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .lineSpacing(2)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("附注")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                TextEditor(text: $draftNote)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 68, maxHeight: 110)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isNoteFocused ? 0.35 : 0.12), lineWidth: 1)
                    )
                    .focused($isNoteFocused)
            }

            footerRow
        }
        .padding(12)
        .frame(width: 320)
        .background(
            Color(nsColor: .windowBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.07), radius: 3, x: 0, y: 1)
        .shadow(color: .black.opacity(0.16), radius: 18, x: 0, y: 8)
        .onAppear {
            syncDraftIfNeeded()
        }
        .onChange(of: edit.id) { _, _ in
            commitDraftIfNeeded(for: lastLoadedID)
            syncDraftIfNeeded()
        }
        .onChange(of: edit.note) { _, updatedNote in
            if draftNote != updatedNote && !isNoteFocused {
                draftNote = updatedNote
            }
        }
        .onDisappear {
            commitDraftIfNeeded(for: edit.id)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(PDFMarkupColor.allCases) { color in
                    Button {
                        onChangeColor(edit.id, color)
                    } label: {
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 17, height: 17)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(edit.color == color ? 0.65 : 0.16), lineWidth: edit.color == color ? 2 : 0.75)
                            )
                            .overlay {
                                if edit.color == color {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(color == .yellow ? Color.black.opacity(0.75) : Color.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("换为\(color.label)")
                }
            }

            Spacer()

            Button(role: .destructive) {
                lastLoadedID = nil
                onDelete(edit.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("删除批注")

            Button {
                commitDraftIfNeeded(for: edit.id)
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
    }

    private var kindPickerRow: some View {
        Picker("标记类型", selection: Binding(
            get: { edit.kind },
            set: { newKind in
                commitDraftIfNeeded(for: edit.id)
                onChangeKind(edit.id, newKind)
            }
        )) {
            ForEach(PDFMarkupKind.textMarkupCases) { kind in
                Text(kind.label).tag(kind)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var footerRow: some View {
        HStack(spacing: 8) {
            Text("p.\(edit.page)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.05), in: Capsule())

            Spacer()

            Button {
                commitDraftIfNeeded(for: edit.id)
                let payload = buildAgentText()
                onDismiss()
                onAskAgent(payload, edit.page, edit.pageRects)
            } label: {
                Label("问 Agent", systemImage: "sparkles")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(buildAgentText().isEmpty)

            Button("保存") {
                commitDraftIfNeeded(for: edit.id)
                onDismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func syncDraftIfNeeded() {
        lastLoadedID = edit.id
        draftNote = edit.note
        if edit.kind == .note && edit.note.isEmpty {
            isNoteFocused = true
        }
    }

    private func commitDraftIfNeeded(for targetID: UUID?) {
        guard let targetID else { return }
        onSaveNote(targetID, draftNote)
    }

    private func buildAgentText() -> String {
        let trimmedExcerpt = edit.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = draftNote.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if !trimmedExcerpt.isEmpty {
            parts.append(trimmedExcerpt)
        }
        if !trimmedNote.isEmpty {
            parts.append("[\(edit.kind.label)批注] \(trimmedNote)")
        }
        return parts.joined(separator: "\n\n")
    }
}
