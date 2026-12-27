import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The Exprsn Unified design tokens, for SwiftUI.
///
/// Values mirror `web/src/app/tokens.ts` and `web/src/styles/exprsn-unified.css`;
/// keep all three in step. As on the web, never hard-code a color, spacing, or
/// radius in a view: take it from here.
public enum Theme {
    public enum Palette {
        public static let primary = Color(light: 0x0066FF, dark: 0x4A8CF7)
        /// Text and icons on a solid `primary` fill. Dark mode uses near-black
        /// because no blue passes 4.5:1 with white text there (BUG-048).
        public static let onPrimary = Color(light: 0xFFFFFF, dark: 0x0A0A0A)
        public static let secondary = Color(light: 0x7C3AED, dark: 0xA78BFA)

        public static let success = Color(light: 0x059669, dark: 0x10B981)
        public static let warning = Color(light: 0xD97706, dark: 0xF59E0B)
        public static let danger = Color(light: 0xEF4444, dark: 0xF87171)

        public static let background = Color(light: 0xFFFFFF, dark: 0x0A0A0A)
        public static let backgroundSecondary = Color(light: 0xFAFAFA, dark: 0x171717)
        public static let backgroundTertiary = Color(light: 0xF5F5F5, dark: 0x262626)
        public static let surface = Color(light: 0xFFFFFF, dark: 0x1F1F1F)

        public static let textPrimary = Color(light: 0x171717, dark: 0xFAFAFA)
        public static let textSecondary = Color(light: 0x525252, dark: 0xD4D4D4)
        public static let textMuted = Color(light: 0x737373, dark: 0xA3A3A3)

        public static let border = Color(light: 0xE5E5E5, dark: 0x404040)

        /// The brand gradient: primary into secondary. Theme-invariant.
        public static let brandGradient = LinearGradient(
            colors: [Color(hex: 0x0066FF), Color(hex: 0x7C3AED)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// `--exprsn-radius-*`, in points.
    public enum Radius {
        public static let small: CGFloat = 6
        public static let medium: CGFloat = 8
        public static let large: CGFloat = 12
        public static let extraLarge: CGFloat = 16
        public static let huge: CGFloat = 24
    }

    /// A 4-point spacing scale.
    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
    }

    /// The widest a form should grow on iPad and Mac.
    public static let formWidth: CGFloat = 380
}

public extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// A color that follows the system appearance.
    init(light: UInt32, dark: UInt32) {
        #if os(watchOS)
        // watchOS is always dark.
        self.init(hex: dark)
        #elseif canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? dark : light))
        })
        #elseif canImport(AppKit)
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light))
        })
        #endif
    }
}
