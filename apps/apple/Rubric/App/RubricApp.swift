import OSLog
import SwiftData
import SwiftUI

@main
struct RubricApp: App {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "RubricApp")

    @NSApplicationDelegateAdaptor(RubricAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.readerCommands) private var readerCommands

    let sharedModelContainer: ModelContainer

    init() {
        let isInMemory = ProcessInfo.processInfo.arguments.contains("--uitest-in-memory")
        let schema = Schema([
            DocumentRecord.self,
            BookmarkRecord.self,
            AnnotationRecord.self,
            TranslationCache.self,
            AgentEndpoint.self
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: isInMemory)
        let container: ModelContainer
        do {
            container = try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            Self.logger.fault("Could not initialize SwiftData ModelContainer: \(error.localizedDescription, privacy: .public)")
            fatalError("Could not initialize SwiftData ModelContainer: \(error)")
        }
        self.sharedModelContainer = container
        ExternalDocumentRouter.shared.configure {
            container.mainContext
        }
    }

    var body: some Scene {
        let _ = registerWindowOpener()

        WindowGroup("Rubric", id: RubricSceneID.main) {
            RootWorkspaceView()
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 1180, height: 780)
        .modelContainer(sharedModelContainer)
        .commands {
            CommandGroup(replacing: .saveItem) {
                Button("保存批注") {
                    readerCommands?.saveAnnotations()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(readerCommands == nil)

                Divider()

                Button("导出 Markdown 读书笔记…") {
                    readerCommands?.exportMarkdownNotes()
                }
                .disabled(readerCommands == nil)

                Button("导出带批注 PDF 副本…") {
                    readerCommands?.exportAnnotatedPDF()
                }
                .disabled(readerCommands == nil)
            }

            CommandGroup(after: .textEditing) {
                Button("在文档中查找") {
                    readerCommands?.toggleSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("查找下一个") {
                    readerCommands?.findNext()
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("查找上一个") {
                    readerCommands?.findPrevious()
                }
                .keyboardShortcut("g", modifiers: [.shift, .command])
                .disabled(readerCommands == nil)

                Button("跳到页码…") {
                    readerCommands?.openGoToPage()
                }
                .keyboardShortcut("g", modifiers: [.option, .command])
                .disabled(readerCommands == nil)
            }

            CommandGroup(after: .toolbar) {
                Button("返回文库") {
                    readerCommands?.returnToLibrary()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(readerCommands == nil)

                Divider()

                Button("单页") {
                    readerCommands?.setDisplayLayout(.singlePage)
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("单页连续") {
                    readerCommands?.setDisplayLayout(.singlePageContinuous)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("双页连续") {
                    readerCommands?.setDisplayLayout(.twoUpContinuous)
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("双页封面单独成页") {
                    readerCommands?.toggleDisplaysAsBook()
                }
                .disabled(readerCommands == nil)

                Divider()

                Button("实际大小") {
                    readerCommands?.actualSize()
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("放大") {
                    readerCommands?.zoomIn()
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("缩小") {
                    readerCommands?.zoomOut()
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("适应窗口") {
                    readerCommands?.zoomToFit()
                }
                .disabled(readerCommands == nil)

                Divider()

                Button("阅读历史后退") {
                    readerCommands?.goBackHistory()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(readerCommands == nil)

                Button("阅读历史前进") {
                    readerCommands?.goForwardHistory()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(readerCommands == nil)

                Divider()

                Button("切换边栏") {
                    readerCommands?.toggleSidebar()
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(readerCommands == nil)

                Button("切换 Agent 检查器") {
                    readerCommands?.toggleInspector()
                }
                .keyboardShortcut("i", modifiers: [.option, .command])
                .disabled(readerCommands == nil)

                Button("翻译所选文本") {
                    readerCommands?.translateSelection()
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(readerCommands == nil)
            }

            CommandMenu("标记") {
                Button("高亮") {
                    readerCommands?.applyHighlight()
                }
                .keyboardShortcut("h", modifiers: [.control, .command])
                .disabled(readerCommands == nil)

                Button("下划线") {
                    readerCommands?.applyUnderline()
                }
                .keyboardShortcut("u", modifiers: [.control, .command])
                .disabled(readerCommands == nil)

                Button("删除线") {
                    readerCommands?.applyStrikeOut()
                }
                .keyboardShortcut("k", modifiers: [.control, .command])
                .disabled(readerCommands == nil)

                Divider()

                Button("添加/取消当前页书签") {
                    readerCommands?.toggleBookmark()
                }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(readerCommands == nil)
            }
        }

        Settings {
            SettingsView(settings: RubricSettingsStore.shared)
        }
    }

    private func registerWindowOpener() {
        let openMainWindow = openWindow
        ExternalDocumentRouter.shared.setOpenWorkspaceWindowAction {
            openMainWindow(id: RubricSceneID.main)
        }
    }
}
