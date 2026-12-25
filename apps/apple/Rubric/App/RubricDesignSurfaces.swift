import SwiftUI

/// Modern SwiftUI surface primitives: adopts native macOS 26 Liquid Glass (`glassEffect`)
/// on Tahoe+ while falling back cleanly to `.regularMaterial` on macOS 15 Sequoia.
/// Strictly reserved for floating controls, popovers, badges, and status capsules — never PDF paper canvas.
extension View {
    @ViewBuilder
    func rubricFloatingGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        if #available(macOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self
                .glassEffect(baseGlass, in: shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay {
                    if let tint {
                        shape.fill(tint.opacity(0.18))
                            .allowsHitTesting(false)
                    }
                }
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.07), radius: 3, x: 0, y: 1)
                .shadow(color: .black.opacity(0.16), radius: 16, x: 0, y: 6)
        }
    }

    func rubricControlFieldSurface(
        cornerRadius: CGFloat = 8,
        isFocused: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(.background.opacity(0.72), in: shape)
            .overlay(
                shape.strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12),
                    lineWidth: 1
                )
            )
    }
}
