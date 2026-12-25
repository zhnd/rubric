import SwiftUI

struct GoToPageSheet: View {
    let currentPage: Int
    let pageCount: Int
    let onGoToPage: (Int) -> Void
    let onCancel: () -> Void

    @State private var inputText: String = ""
    @State private var validationError: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("跳转到页面")
                .font(.headline)

            HStack(spacing: 8) {
                TextField("输入页码", text: $inputText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled(true)
                    .focused($isFocused)
                    .onSubmit {
                        submit()
                    }
                    .onExitCommand {
                        onCancel()
                    }
                    .frame(width: 120)

                Text("/ \(max(pageCount, 1)) 页")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("跳转") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 280)
        .onExitCommand {
            onCancel()
        }
        .onAppear {
            inputText = "\(max(currentPage, 1))"
            isFocused = true
        }
    }

    private func submit() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let page = Int(trimmed), page >= 1, page <= max(pageCount, 1) else {
            validationError = "请输入 1 到 \(max(pageCount, 1)) 之间的整数页码。"
            return
        }
        validationError = nil
        onGoToPage(page)
    }
}
