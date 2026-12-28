import SwiftUI

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        }
    }
}

enum Theme {
    static let graphite = Color(nsColor: .dynamic(light: 0xE9E9EB, dark: 0x242426))
    static let sidebar = Color(nsColor: .dynamic(light: 0xDEDEE1, dark: 0x1D1D1F))
    static let bubble = Color(nsColor: .dynamic(light: 0xD9D9DD, dark: 0x3B3B3F))
    static let field = Color(nsColor: .dynamic(light: 0xFFFFFF, dark: 0x2E2E31))
    static let codeBox = Color(nsColor: .dynamic(light: 0xF7F7F8, dark: 0x1C1C1E))
    static let border = Color.primary.opacity(0.14)
}

/// A borderless symbol button with a name for VoiceOver and the tooltip.
struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 13
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(label)
        .accessibilityLabel(label)
    }
}
