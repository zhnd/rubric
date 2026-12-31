import SwiftUI

struct ReaderFloatingOverlays: View {
    let coordinator: ReaderWindowCoordinator
    let hasDocument: Bool
    let containerSize: CGSize
    let onSelectionAction: (PDFSelectionAction, PDFSelectionContext) -> Void
    let onSendQuoteToAgent: (String, Int, [[Double]], QuoteMode) -> Void

    @State private var floatingBarSize: CGSize = CGSize(width: 440, height: 36)
    @State private var translationCardSize: CGSize = CGSize(width: 360, height: 180)
    @State private var editPopoverSize: CGSize = CGSize(width: 320, height: 260)

    private var annotationController: PDFAnnotationController {
        coordinator.annotationController
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let selection = coordinator.navigator.selectionContext,
               hasDocument,
               !coordinator.navigator.markupTool.continuousEnabled,
               annotationController.activeEdit == nil,
               !coordinator.translationCoordinator.isPresented {
                let barOrigin = CoordinateMapper.overlayTopLeftOrigin(
                    anchorRect: selection.viewAnchorRect,
                    containerSize: containerSize,
                    overlaySize: floatingBarSize,
                    preferAbove: true,
                    margin: 12,
                    gap: 10
                )
                SelectionFloatingBar(
                    selection: selection,
                    preferredColor: coordinator.navigator.markupTool.color
                ) { action in
                    onSelectionAction(action, selection)
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                    if newSize.width > 10 && newSize.height > 10 { floatingBarSize = newSize }
                }
                .offset(x: barOrigin.x, y: barOrigin.y)
            }

            if let edit = annotationController.activeEdit, hasDocument {
                let editOrigin = CoordinateMapper.overlayTopLeftOrigin(
                    anchorRect: edit.anchorRect,
                    containerSize: containerSize,
                    overlaySize: editPopoverSize,
                    preferAbove: false,
                    margin: 12,
                    gap: 10
                )
                AnnotationEditPopover(
                    edit: edit,
                    onChangeColor: { annotationController.changeColor(of: $0, to: $1) },
                    onChangeKind: { annotationController.changeKind(of: $0, to: $1) },
                    onSaveNote: { annotationController.updateNote(of: $0, to: $1) },
                    onAskAgent: { onSendQuoteToAgent($0, $1, $2, .ask) },
                    onDelete: { annotationController.deleteAnnotation(id: $0) },
                    onDismiss: { annotationController.dismissEdit() }
                )
                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                    if newSize.width > 10 && newSize.height > 10 { editPopoverSize = newSize }
                }
                .offset(x: editOrigin.x, y: editOrigin.y)
            }

            if let activeRequest = coordinator.translationCoordinator.activeRequest {
                let cardOrigin = CoordinateMapper.overlayTopLeftOrigin(
                    anchorRect: activeRequest.anchorRect,
                    containerSize: containerSize,
                    overlaySize: translationCardSize,
                    preferAbove: false,
                    margin: 12,
                    gap: 10
                )
                TranslationPopoverView(
                    coordinator: coordinator.translationCoordinator,
                    dictionaryService: coordinator.dictionaryService,
                    onHighlight: { _, page, rects in
                        let color = coordinator.navigator.markupTool.color
                        if !rects.isEmpty {
                            _ = coordinator.navigator.applyMarkup(
                                onPage: page,
                                pageRects: rects,
                                kind: .highlight,
                                color: color
                            )
                        } else {
                            _ = coordinator.navigator.applyMarkupToCurrentSelection(
                                kind: .highlight,
                                color: color
                            )
                        }
                    },
                    onAskAgent: { text, page, rects in
                        coordinator.navigator.clearCtrlHoverHighlight()
                        onSendQuoteToAgent(text, page, rects, .ask)
                    },
                    onDeepTranslateWithAgent: { text, page, rects in
                        coordinator.navigator.clearCtrlHoverHighlight()
                        onSendQuoteToAgent(text, page, rects, .deepTranslate)
                    }
                )
                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                    if newSize.width > 10 && newSize.height > 10 { translationCardSize = newSize }
                }
                .offset(x: cardOrigin.x, y: cardOrigin.y)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ReaderStatusBannerOverlay: View {
    let annotationController: PDFAnnotationController

    var body: some View {
        Group {
            if let error = annotationController.lastSaveError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .lineLimit(2)
                    Button("重试") {
                        Task { @MainActor in
                            await annotationController.saveNow(showToast: true)
                        }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    Button {
                        annotationController.lastSaveError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .rubricFloatingGlass(in: Capsule(), tint: .orange.opacity(0.22))
            } else if let status = annotationController.statusMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text(status)
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .rubricFloatingGlass(in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 16)
        .allowsHitTesting(annotationController.lastSaveError != nil)
    }
}

struct ReaderInspectorView: View {
    let bridgeController: WebBridgeController

    var body: some View {
        ZStack {
            WebViewHost(controller: bridgeController)
            if let loadError = bridgeController.isInspectorLoadError {
                VStack(spacing: 10) {
                    Image(systemName: "network.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Agent 面板未能加载")
                        .font(.headline)
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ReaderMissingFileView: View {
    let lastKnownPath: String
    let onRelocate: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 44))
                .foregroundStyle(.orange)
            Text("原始 PDF 文件已移动或删除")
                .font(.title3.weight(.semibold))
            Text(lastKnownPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("重新定位 PDF…", action: onRelocate)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
