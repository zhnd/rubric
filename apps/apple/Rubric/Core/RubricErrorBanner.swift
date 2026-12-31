import SwiftUI

/// Shared floating error toast capsule used across Library and RootWorkspaceView.
struct RubricErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
            Button("关闭", action: onDismiss)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .rubricFloatingGlass(in: Capsule(), tint: .orange.opacity(0.22))
        .padding(.bottom, 16)
    }
}
