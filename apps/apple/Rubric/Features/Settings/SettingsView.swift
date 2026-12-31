import OSLog
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "SettingsView")

    @Bindable var settings: RubricSettingsStore
    @State private var isPickingAgyBinary = false
    @State private var pickerErrorMessage: String?

    private var isAgyBinaryExecutable: Bool {
        let trimmed = settings.agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return FileManager.default.isExecutableFile(atPath: trimmed)
    }

    var body: some View {
        Form {
            Section("本地 agy CLI") {
                HStack(spacing: 8) {
                    TextField("agy 可执行文件路径", text: $settings.agyBinaryPath)
                        .textFieldStyle(.roundedBorder)

                    Button("浏览…") {
                        isPickingAgyBinary = true
                    }
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(isAgyBinaryExecutable ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(pickerErrorMessage ?? (isAgyBinaryExecutable ? "已检测到可执行文件" : "未检测到可执行文件，请检查路径"))
                        .font(.caption)
                        .foregroundStyle(pickerErrorMessage != nil ? .orange : .secondary)
                }

                TextField("模型覆盖（可选，留空使用 agy 默认）", text: $settings.agyModel)
                    .textFieldStyle(.roundedBorder)

                Picker("推理强度（Effort）", selection: $settings.agyEffort) {
                    Text("默认").tag("")
                    Text("Low").tag("low")
                    Text("Medium").tag("medium")
                    Text("High").tag("high")
                }

                Toggle("禁用共享守护进程（--no-server）", isOn: $settings.useNoServer)
                Text("默认不传 --no-server，以允许复用本机常驻 agy server 降低首字延迟。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("系统翻译") {
                Picker("默认目标语言", selection: $settings.targetLanguageIdentifier) {
                    Text("简体中文 (zh-Hans)").tag("zh-Hans")
                    Text("繁體中文 (zh-Hant)").tag("zh-Hant")
                    Text("English (en)").tag("en")
                    Text("日本語 (ja)").tag("ja")
                    Text("한국어 (ko)").tag("ko")
                    Text("Français (fr)").tag("fr")
                    Text("Deutsch (de)").tag("de")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 340)
        .fileImporter(
            isPresented: $isPickingAgyBinary,
            allowedContentTypes: [.unixExecutable, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    settings.agyBinaryPath = url.path
                    pickerErrorMessage = nil
                }
            case .failure(let error):
                Self.logger.error("Failed selecting agy binary: \(error.localizedDescription, privacy: .public)")
                pickerErrorMessage = "选择文件失败：\(error.localizedDescription)"
            }
        }
    }
}
