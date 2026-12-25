import CoreGraphics
import SwiftUI

/// Preview.app-identical `[ sidebar.left ⌄ ]` view & sidebar dropdown menu.
struct ReaderSidebarViewMenu: View {
    let isSidebarHidden: Bool
    let selectedTab: ReaderSidebarTab
    let displayLayout: PDFDisplayLayout
    let onHideSidebar: () -> Void
    let onSelectSidebarTab: (ReaderSidebarTab) -> Void
    let onSelectDisplayLayout: (PDFDisplayLayout) -> Void

    var body: some View {
        Menu {
            Toggle("隐藏边栏", isOn: Binding(
                get: { isSidebarHidden },
                set: { shouldHide in
                    if shouldHide {
                        onHideSidebar()
                    } else {
                        onSelectSidebarTab(selectedTab)
                    }
                }
            ))

            Toggle("缩略图", isOn: Binding(
                get: { !isSidebarHidden && selectedTab == .thumbnails },
                set: { _ in onSelectSidebarTab(.thumbnails) }
            ))

            Toggle("目录", isOn: Binding(
                get: { !isSidebarHidden && selectedTab == .outline },
                set: { _ in onSelectSidebarTab(.outline) }
            ))

            Toggle("高亮标记和备注", isOn: Binding(
                get: { !isSidebarHidden && selectedTab == .annotations },
                set: { _ in onSelectSidebarTab(.annotations) }
            ))

            Toggle("书签", isOn: Binding(
                get: { !isSidebarHidden && selectedTab == .bookmarks },
                set: { _ in onSelectSidebarTab(.bookmarks) }
            ))

            Divider()

            Toggle("连续滚动", isOn: Binding(
                get: { displayLayout == .singlePageContinuous },
                set: { _ in onSelectDisplayLayout(.singlePageContinuous) }
            ))

            Toggle("单页", isOn: Binding(
                get: { displayLayout == .singlePage },
                set: { _ in onSelectDisplayLayout(.singlePage) }
            ))

            Toggle("双页", isOn: Binding(
                get: { displayLayout == .twoUpContinuous },
                set: { _ in onSelectDisplayLayout(.twoUpContinuous) }
            ))
        } label: {
            Label("视图", systemImage: "sidebar.left")
        }
        .help("切换边栏视图与页面排版")
    }
}

/// Preview.app-aligned native macOS Liquid Glass toolbar for the reader window.
struct ReaderToolbarContent: ToolbarContent {
    let navigator: PDFNavigator
    let annotationController: PDFAnnotationController
    let isSidebarHidden: Bool
    let selectedSidebarTab: ReaderSidebarTab
    let isCurrentPageBookmarked: Bool
    let isSearchPresented: Bool

    let onReturnToLibrary: (() -> Void)?
    let onHideSidebar: () -> Void
    let onSelectSidebarTab: (ReaderSidebarTab) -> Void
    let onToggleBookmark: () -> Void
    let onToggleSearch: () -> Void
    let onMarkupPrimaryClick: () -> Void
    let onSelectMarkup: (PDFMarkupKind, PDFMarkupColor) -> Void
    let onSelectDisplayLayout: (PDFDisplayLayout) -> Void
    let onSetDisplaysAsBook: (Bool) -> Void
    let onSelectPaperTheme: (PDFPaperTheme) -> Void
    let onOpenGoToPage: () -> Void
    let onSaveAnnotations: () -> Void
    let onExportMarkdown: () -> Void
    let onExportAnnotatedPDF: () -> Void

    var body: some ToolbarContent {
        if onReturnToLibrary != nil || isSidebarHidden {
            ToolbarItemGroup(placement: .navigation) {
                if let onReturnToLibrary {
                    Button(action: onReturnToLibrary) {
                        Label("返回文库", systemImage: "chevron.backward")
                    }
                    .help("返回文库 (⌘L)")
                }

                if isSidebarHidden {
                    ReaderSidebarViewMenu(
                        isSidebarHidden: true,
                        selectedTab: selectedSidebarTab,
                        displayLayout: navigator.displayLayout,
                        onHideSidebar: onHideSidebar,
                        onSelectSidebarTab: onSelectSidebarTab,
                        onSelectDisplayLayout: onSelectDisplayLayout
                    )
                }
            }
        }

        // Preview-style Zoom Pill: [ Zoom Out | Actual Size (1:1) | Zoom In ]
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                navigator.zoomOut()
            } label: {
                Label("缩小", systemImage: "minus.magnifyingglass")
            }
            .help("缩小 (⌘-)")

            Button {
                navigator.setActualSize()
            } label: {
                Label("实际大小", systemImage: "1.magnifyingglass")
            }
            .disabled(abs(navigator.scaleFactor - 1.0) < 0.02)
            .help("实际大小 (⌘0)")

            Button {
                navigator.zoomIn()
            } label: {
                Label("放大", systemImage: "plus.magnifyingglass")
            }
            .help("放大 (⌘=)")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        // Preview-style Highlight Split Pill: [ Highlighter | ⌄ ]
        ToolbarItem(placement: .primaryAction) {
            previewStyleMarkupControl
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        // Reading & Document Tools Pill: [ Display & Paper | Bookmark | Search | Share/Export ]
        ToolbarItemGroup(placement: .primaryAction) {
            displayAndPaperMenu

            Button(action: onToggleBookmark) {
                Label("书签", systemImage: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
            }
            .tint(isCurrentPageBookmarked ? Color.accentColor : nil)
            .help(isCurrentPageBookmarked ? "取消当前页书签 (⌘D)" : "收藏当前页 (⌘D)")

            Button(action: onToggleSearch) {
                Label("查找", systemImage: "magnifyingglass")
            }
            .tint(isSearchPresented ? Color.accentColor : nil)
            .help("在文档中查找 (⌘F)")

            exportMenu
        }
    }

    /// Preview.app-identical Highlight split button with vector SF Symbol toolbar icon
    /// and CGImage-backed non-template colored circles in dropdown (zero AppKit dependency).
    private var previewStyleMarkupControl: some View {
        let tool = navigator.markupTool
        return Menu {
            ForEach(PDFMarkupColor.allCases) { color in
                Button {
                    onSelectMarkup(.highlight, color)
                } label: {
                    Label {
                        Text(color.label)
                    } icon: {
                        ReaderToolbarIconRenderer.menuColorCircleIcon(for: color)
                    }
                    .labelStyle(.titleAndIcon)
                }
            }

            Divider()

            Button {
                onSelectMarkup(.underline, tool.color)
            } label: {
                Label("下划线", systemImage: "underline")
                    .labelStyle(.titleAndIcon)
            }

            Button {
                onSelectMarkup(.strikeOut, tool.color)
            } label: {
                Label("删除线", systemImage: "strikethrough")
                    .labelStyle(.titleAndIcon)
            }
        } label: {
            Label("\(tool.color.label)\(tool.kind.label)", systemImage: tool.kind.systemImage)
                .foregroundStyle(tool.continuousEnabled ? Color.accentColor : tool.color.swiftUIColor)
        } primaryAction: {
            onMarkupPrimaryClick()
        }
        .tint(tool.continuousEnabled ? Color.accentColor : nil)
        .accessibilityLabel("\(tool.color.label)\(tool.kind.label)\(tool.continuousEnabled ? "（连续模式已开启）" : "")")
        .help(tool.continuousEnabled
            ? "连续标记已开启（\(tool.color.label)\(tool.kind.label)），点击关闭或按 Esc 退出"
            : "高亮所选文本；未选文本时开启连续标记模式")
    }

    private var displayAndPaperMenu: some View {
        Menu {
            Section("页面视图") {
                ForEach(PDFDisplayLayout.allCases) { layout in
                    Button {
                        onSelectDisplayLayout(layout)
                    } label: {
                        Label(
                            layout.label,
                            systemImage: navigator.displayLayout == layout ? "checkmark" : layout.systemImage
                        )
                    }
                }
                Toggle("双页封面单独成页", isOn: Binding(
                    get: { navigator.displaysAsBook },
                    set: { onSetDisplaysAsBook($0) }
                ))
            }

            Divider()

            Section("护眼纸色") {
                ForEach(PDFPaperTheme.allCases) { theme in
                    Button {
                        onSelectPaperTheme(theme)
                    } label: {
                        Label(
                            theme.label,
                            systemImage: navigator.paperTheme == theme ? "checkmark" : theme.systemImage
                        )
                    }
                }
            }

            Divider()

            Section("缩放与跳转") {
                Button("放大 (⌘=)") { navigator.zoomIn() }
                Button("缩小 (⌘-)") { navigator.zoomOut() }
                Button("实际大小 (⌘0)") { navigator.setActualSize() }
                Button("适应窗口") { navigator.zoomToFit() }
                Divider()
                Button("跳到页码… (⌥⌘G)", action: onOpenGoToPage)
            }
        } label: {
            Label("显示与纸色", systemImage: "textformat.size")
        }
        .menuIndicator(.hidden)
        .help("页面布局、护眼纸色、缩放与跳页")
    }

    private var exportMenu: some View {
        Menu {
            Button(action: onSaveAnnotations) {
                Label(
                    annotationController.hasUnsavedChanges ? "保存批注 (⌘S) •" : "保存批注 (⌘S)",
                    systemImage: "square.and.arrow.down"
                )
            }
            Divider()
            Button(action: onExportMarkdown) {
                Label("导出 Markdown 读书笔记…", systemImage: "doc.plaintext")
            }
            Button(action: onExportAnnotatedPDF) {
                Label("导出带批注 PDF 副本…", systemImage: "square.and.arrow.up")
            }
        } label: {
            Label("导出", systemImage: "square.and.arrow.up")
        }
        .menuIndicator(.hidden)
        .help("保存批注或导出读书笔记")
    }
}

enum ReaderToolbarIconRenderer {
    /// Renders a retina CGImage-backed 14×14 solid colored circle so macOS SwiftUI Menu preserves full color without AppKit.
    @ViewBuilder
    static func menuColorCircleIcon(for color: PDFMarkupColor) -> some View {
        if let cgImage = makeMenuColorCircleCGImage(color: color) {
            Image(decorative: cgImage, scale: 2.0)
                .renderingMode(.original)
        } else {
            Image(systemName: "circle.fill")
                .foregroundStyle(color.swiftUIColor)
        }
    }

    private static func makeMenuColorCircleCGImage(color: PDFMarkupColor) -> CGImage? {
        let pointSize: CGFloat = 14
        let scale: CGFloat = 2
        let pixelSize = Int(pointSize * scale)

        let rgb: (CGFloat, CGFloat, CGFloat)
        switch color {
        case .yellow: rgb = (0.99, 0.82, 0.25)
        case .green: rgb = (0.44, 0.80, 0.34)
        case .blue: rgb = (0.38, 0.68, 0.96)
        case .pink: rgb = (0.96, 0.35, 0.56)
        case .purple: rgb = (0.78, 0.49, 0.86)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        let circleRect = CGRect(x: 1.0, y: 1.0, width: pointSize - 2.0, height: pointSize - 2.0)
        ctx.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
        ctx.fillEllipse(in: circleRect)
        ctx.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 0.16)
        ctx.setLineWidth(0.65)
        ctx.strokeEllipse(in: circleRect.insetBy(dx: 0.325, dy: 0.325))
        return ctx.makeImage()
    }
}
