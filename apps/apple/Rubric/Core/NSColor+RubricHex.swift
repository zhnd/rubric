import AppKit

extension NSColor {
    convenience init?(rubricHexString: String) {
        let cleaned = rubricHexString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let red = CGFloat((value >> 16) & 0xFF) / 255.0
        let green = CGFloat((value >> 8) & 0xFF) / 255.0
        let blue = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    /// Converts any `NSColor` to an uppercase `#RRGGBB` sRGB hex string.
    var rubricHexString: String {
        guard let srgb = usingColorSpace(.sRGB) else {
            return "#007AFF"
        }
        let r = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
        let g = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
        let b = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Alias kept for PDF annotation callers expecting explicit RGB hex formatting.
    var rubricRGBHexString: String {
        rubricHexString
    }
}
