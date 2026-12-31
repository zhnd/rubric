import Foundation
import Observation

enum RubricSettingsKeys {
    static let agyBinaryPath = "rubric.agyBinaryPath"
    static let agyModel = "rubric.agyModel"
    static let agyEffort = "rubric.agyEffort"
    static let useNoServer = "rubric.useNoServer"
    static let targetLanguage = "rubric.targetLanguage"
    static let paperTheme = "rubric.paperTheme"
    static let displayLayout = "rubric.displayLayout"
    static let displaysAsBook = "rubric.displaysAsBook"
    static let markupKind = "rubric.markupKind"
    static let markupColor = "rubric.markupColor"
}

@Observable
@MainActor
final class RubricSettingsStore {
    static let shared = RubricSettingsStore()

    @ObservationIgnored
    private let userDefaults: UserDefaults

    var agyBinaryPath: String {
        didSet { userDefaults.set(agyBinaryPath, forKey: RubricSettingsKeys.agyBinaryPath) }
    }

    var agyModel: String {
        didSet { userDefaults.set(agyModel, forKey: RubricSettingsKeys.agyModel) }
    }

    var agyEffort: String {
        didSet { userDefaults.set(agyEffort, forKey: RubricSettingsKeys.agyEffort) }
    }

    var useNoServer: Bool {
        didSet { userDefaults.set(useNoServer, forKey: RubricSettingsKeys.useNoServer) }
    }

    var targetLanguageIdentifier: String {
        didSet { userDefaults.set(targetLanguageIdentifier, forKey: RubricSettingsKeys.targetLanguage) }
    }

    var paperThemeRaw: String {
        didSet { userDefaults.set(paperThemeRaw, forKey: RubricSettingsKeys.paperTheme) }
    }

    var displayLayoutRaw: String {
        didSet { userDefaults.set(displayLayoutRaw, forKey: RubricSettingsKeys.displayLayout) }
    }

    var displaysAsBook: Bool {
        didSet { userDefaults.set(displaysAsBook, forKey: RubricSettingsKeys.displaysAsBook) }
    }

    var preferredMarkupKindRaw: String {
        didSet { userDefaults.set(preferredMarkupKindRaw, forKey: RubricSettingsKeys.markupKind) }
    }

    var preferredMarkupColorRaw: String {
        didSet { userDefaults.set(preferredMarkupColorRaw, forKey: RubricSettingsKeys.markupColor) }
    }

    var paperTheme: PDFPaperTheme {
        get { PDFPaperTheme(rawValue: paperThemeRaw) ?? .original }
        set { paperThemeRaw = newValue.rawValue }
    }

    var displayLayout: PDFDisplayLayout {
        get { PDFDisplayLayout(rawValue: displayLayoutRaw) ?? .singlePageContinuous }
        set { displayLayoutRaw = newValue.rawValue }
    }

    var preferredMarkupKind: PDFMarkupKind {
        get { PDFMarkupKind(rawValue: preferredMarkupKindRaw) ?? .highlight }
        set { preferredMarkupKindRaw = newValue.rawValue }
    }

    var preferredMarkupColor: PDFMarkupColor {
        get { PDFMarkupColor(rawValue: preferredMarkupColorRaw) ?? .yellow }
        set { preferredMarkupColorRaw = newValue.rawValue }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let storedPath = userDefaults.string(forKey: RubricSettingsKeys.agyBinaryPath)
        self.agyBinaryPath = (storedPath?.isEmpty == false) ? (storedPath ?? "/opt/homebrew/bin/agy") : "/opt/homebrew/bin/agy"
        self.agyModel = userDefaults.string(forKey: RubricSettingsKeys.agyModel) ?? ""
        self.agyEffort = userDefaults.string(forKey: RubricSettingsKeys.agyEffort) ?? ""
        self.useNoServer = userDefaults.bool(forKey: RubricSettingsKeys.useNoServer)
        let storedLang = userDefaults.string(forKey: RubricSettingsKeys.targetLanguage)
        self.targetLanguageIdentifier = (storedLang?.isEmpty == false) ? (storedLang ?? "zh-Hans") : "zh-Hans"
        self.paperThemeRaw = userDefaults.string(forKey: RubricSettingsKeys.paperTheme) ?? PDFPaperTheme.original.rawValue
        self.displayLayoutRaw = userDefaults.string(forKey: RubricSettingsKeys.displayLayout) ?? PDFDisplayLayout.singlePageContinuous.rawValue
        self.displaysAsBook = userDefaults.bool(forKey: RubricSettingsKeys.displaysAsBook)
        self.preferredMarkupKindRaw = userDefaults.string(forKey: RubricSettingsKeys.markupKind) ?? PDFMarkupKind.highlight.rawValue
        self.preferredMarkupColorRaw = userDefaults.string(forKey: RubricSettingsKeys.markupColor) ?? PDFMarkupColor.yellow.rawValue
    }

    func makeLocalAgyConfig() -> LocalAgyConfig {
        LocalAgyConfig(
            binaryPath: agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "/opt/homebrew/bin/agy"
                : agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines),
            model: agyModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : agyModel.trimmingCharacters(in: .whitespacesAndNewlines),
            effort: agyEffort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : agyEffort.trimmingCharacters(in: .whitespacesAndNewlines),
            useNoServer: useNoServer
        )
    }
}
