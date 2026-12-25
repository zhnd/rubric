import AppKit
import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "LibraryView")

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \DocumentRecord.lastOpenedAt, order: .reverse) private var documents: [DocumentRecord]

    @State private var selectedFilter: LibraryFilter = .all
    @State private var sortOrder: LibrarySortOrder = .lastOpened
    @State private var viewMode: LibraryViewMode = .grid
    @State private var searchQuery: String = ""
    @State private var importErrorMessage: String?
    @State private var isDropTargeted = false
    @State private var isImportPickerPresented = false
    @State private var relocatingDocument: DocumentRecord?

    private let gridColumns = [
        GridItem(.adaptive(minimum: 164, maximum: 194), spacing: 26, alignment: .top)
    ]

    private var filteredDocuments: [DocumentRecord] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = documents.filter { doc in
            guard selectedFilter.matches(doc) else { return false }
            guard !query.isEmpty else { return true }
            return doc.title.localizedCaseInsensitiveContains(query)
                || doc.author.localizedCaseInsensitiveContains(query)
        }
        return sortOrder.sort(matching)
    }

    private var subtitleText: String {
        if documents.isEmpty {
            return "拖放或导入 PDF 开始阅读"
        }
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "匹配 \(filteredDocuments.count) / \(documents.count) 篇文档"
        }
        return "共 \(filteredDocuments.count) 篇文档"
    }

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(white: 0.11)
            : Color(red: 0.968, green: 0.968, blue: 0.974)
    }

    var body: some View {
        NavigationSplitView {
            LibrarySidebarView(
                selectedFilter: $selectedFilter,
                documents: documents
            )
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(canvasBackground)
                .navigationTitle(selectedFilter.rawValue)
                .navigationSubtitle(subtitleText)
                .searchable(text: $searchQuery, placement: .toolbar, prompt: "搜索标题或作者")
                .toolbar {
                    libraryToolbar
                }
        }
        .overlay(alignment: .bottom) {
            if let importErrorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(importErrorMessage)
                        .font(.callout)
                    Button("关闭") {
                        self.importErrorMessage = nil
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .rubricFloatingGlass(in: Capsule(), tint: .orange.opacity(0.22))
                .padding(.bottom, 16)
            }
        }
        .overlay {
            if isDropTargeted {
                dropTargetOverlay
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .fileImporter(
            isPresented: $isImportPickerPresented,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                importURLs(urls)
            case .failure(let error):
                importErrorMessage = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: Binding(
                get: { relocatingDocument != nil },
                set: { if !$0 { relocatingDocument = nil } }
            ),
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            guard let doc = relocatingDocument else { return }
            relocatingDocument = nil
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                completeRelocateDocument(doc, to: url)
            case .failure(let error):
                importErrorMessage = error.localizedDescription
            }
        }
        .task {
            openUITestPDFIfConfigured()
        }
    }

    // MARK: - Detail Content

    @ViewBuilder
    private var detailContent: some View {
        if documents.isEmpty {
            emptyLibraryView
        } else if filteredDocuments.isEmpty {
            emptyFilterView
        } else if viewMode == .grid {
            ScrollView {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 30) {
                    ForEach(filteredDocuments) { doc in
                        LibraryBookCard(
                            document: doc,
                            onOpen: { openDocument(doc) },
                            onRevealInFinder: { revealInFinder(doc) },
                            onRelocate: { relocateDocument(doc) },
                            onDelete: { deleteDocument(doc) }
                        )
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filteredDocuments) { doc in
                        LibraryDocumentRow(
                            document: doc,
                            onOpen: { openDocument(doc) },
                            onRevealInFinder: { revealInFinder(doc) },
                            onRelocate: { relocateDocument(doc) },
                            onDelete: { deleteDocument(doc) }
                        )
                        if doc.id != filteredDocuments.last?.id {
                            Divider()
                                .padding(.leading, 62)
                                .opacity(0.5)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("视图模式", selection: $viewMode) {
                ForEach(LibraryViewMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.systemImage)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("切换网格或列表视图")

            Menu {
                Picker("排序方式", selection: $sortOrder) {
                    ForEach(LibrarySortOrder.allCases) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
            }
            .menuIndicator(.hidden)
            .help("排序方式：\(sortOrder.rawValue)")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItem(placement: .primaryAction) {
            Button(action: presentImportPanel) {
                Label("导入 PDF", systemImage: "plus")
            }
            .keyboardShortcut("o", modifiers: .command)
            .help("导入 PDF 文档 (⌘O)")
        }
    }

    // MARK: - Empty & Drop States

    private var emptyLibraryView: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 56, height: 74)
                    .shadow(color: .black.opacity(0.08), radius: 6, x: 0, y: 3)
                    .rotationEffect(.degrees(-6))
                    .offset(x: -10, y: 2)

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 58, height: 76)
                    .overlay(
                        VStack(spacing: 5) {
                            Image(systemName: "doc.richtext")
                                .font(.system(size: 22, weight: .light))
                                .foregroundStyle(Color.accentColor)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.secondary.opacity(0.25))
                                .frame(width: 28, height: 3)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.secondary.opacity(0.18))
                                .frame(width: 22, height: 3)
                        }
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)
                    .rotationEffect(.degrees(3))
            }
            .padding(.bottom, 4)

            VStack(spacing: 6) {
                Text("开始构建你的论文与电子书文库")
                    .font(.title3.weight(.semibold))
                Text("将本地 PDF 拖放到此处，或按 ⌘O 选择文件导入。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Button(action: presentImportPanel) {
                Label("导入 PDF 文档…", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var emptyFilterView: some View {
        ContentUnavailableView {
            Label(
                searchQuery.isEmpty ? "当前分类暂无文档" : "未找到匹配文档",
                systemImage: searchQuery.isEmpty ? selectedFilter.systemImage : "magnifyingglass"
            )
        } description: {
            Text(searchQuery.isEmpty ? "切换到「全部文档」查看文库中的所有 PDF。" : "尝试更换标题或作者关键词。")
        } actions: {
            if !searchQuery.isEmpty {
                Button("清除搜索") {
                    searchQuery = ""
                }
            } else if selectedFilter != .all {
                Button("查看全部文档") {
                    selectedFilter = .all
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dropTargetOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                )
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.accentColor)
                Text("松开以导入 PDF 至 Rubric 文库")
                    .font(.headline)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(14)
        .allowsHitTesting(false)
    }

    // MARK: - Actions

    private func openUITestPDFIfConfigured() {
        let args = ProcessInfo.processInfo.arguments
        guard let flagIdx = args.firstIndex(of: "--uitest-pdf-path"),
              args.indices.contains(flagIdx + 1) else {
            return
        }
        let pdfPath = args[flagIdx + 1]
        let fileURL = URL(fileURLWithPath: pdfPath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        importURLs([fileURL])
    }

    private func openDocument(_ doc: DocumentRecord) {
        doc.lastOpenedAt = .now
        do {
            try modelContext.save()
        } catch {
            Self.logger.error("Failed updating lastOpenedAt: \(error.localizedDescription, privacy: .public)")
        }
        openWindow(id: "reader", value: doc.id)
    }

    private func revealInFinder(_ doc: DocumentRecord) {
        guard let url = URL(string: doc.fileURLString),
              url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else {
            importErrorMessage = "找不到原始 PDF 文件，请先重新定位。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func presentImportPanel() {
        isImportPickerPresented = true
    }

    private func relocateDocument(_ doc: DocumentRecord) {
        relocatingDocument = doc
    }

    private func completeRelocateDocument(_ doc: DocumentRecord, to url: URL) {
        do {
            let oldKey = "\(doc.id.uuidString)-\(doc.fileHash)"
            _ = try DocumentImporter.relocateDocument(doc, to: url, modelContext: modelContext)
            LibraryThumbnailCache.shared.invalidate(cacheKey: oldKey)
            importErrorMessage = nil
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    private func deleteDocument(_ doc: DocumentRecord) {
        let docID = doc.id
        let cacheKey = "\(doc.id.uuidString)-\(doc.fileHash)"
        do {
            let annotationDescriptor = FetchDescriptor<AnnotationRecord>(
                predicate: #Predicate { $0.documentId == docID }
            )
            for annotation in try modelContext.fetch(annotationDescriptor) {
                modelContext.delete(annotation)
            }
            let bookmarkDescriptor = FetchDescriptor<BookmarkRecord>(
                predicate: #Predicate { $0.documentId == docID }
            )
            for bookmark in try modelContext.fetch(bookmarkDescriptor) {
                modelContext.delete(bookmark)
            }
            modelContext.delete(doc)
            try modelContext.save()
            LibraryThumbnailCache.shared.invalidate(cacheKey: cacheKey)
        } catch {
            Self.logger.error("Failed deleting document: \(error.localizedDescription, privacy: .public)")
            importErrorMessage = "移除文档失败：\(error.localizedDescription)"
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    Task { @MainActor in
                        importErrorMessage = error.localizedDescription
                    }
                    return
                }
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let fileURL = url,
                      fileURL.pathExtension.lowercased() == "pdf" else {
                    return
                }
                Task { @MainActor in
                    importURLs([fileURL])
                }
            }
        }
        return true
    }

    private func importURLs(_ urls: [URL]) {
        var lastOpenedDoc: DocumentRecord?
        for url in urls {
            do {
                let record = try DocumentImporter.importDocument(from: url, modelContext: modelContext)
                lastOpenedDoc = record
                importErrorMessage = nil
            } catch {
                Self.logger.error("PDF import failed: \(error.localizedDescription, privacy: .public)")
                importErrorMessage = error.localizedDescription
            }
        }
        if urls.count == 1, let doc = lastOpenedDoc {
            openDocument(doc)
        }
    }
}
