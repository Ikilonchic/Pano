import SwiftUI

enum Theme {
    private static let brandYellow = UIColor(red: 1, green: 0.839, blue: 0.039, alpha: 1)
    static let brand = Color(uiColor: brandYellow)
    /// Darker in light mode: bright yellow on white has only 1.4:1 contrast.
    static let accent = adaptive(dark: brandYellow, light: UIColor(red: 0.659, green: 0.482, blue: 0, alpha: 1))
    static let danger = Color(uiColor: .systemRed)
    static let success = Color(uiColor: .systemGreen)
    static let link = Color(uiColor: .link)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let panel = Color(uiColor: .secondarySystemGroupedBackground)
    static let panelRaised = Color(uiColor: .tertiarySystemGroupedBackground)
    static let separator = Color(uiColor: .separator)
    static let secondaryText = Color(uiColor: .secondaryLabel)
    static let inactive = Color(white: 0.23)
    static let inactiveText = Color(white: 0.56)
    static let canvas = Color(white: 0.07)
    static let badgeBackground = adaptive(dark: UIColor(red: 0.11, green: 0.16, blue: 0.24, alpha: 1),
                                          light: UIColor(red: 0.86, green: 0.92, blue: 1, alpha: 1))
    static let badgeText = adaptive(dark: UIColor(red: 0.42, green: 0.71, blue: 1, alpha: 1),
                                    light: UIColor(red: 0, green: 0.31, blue: 0.66, alpha: 1))

    enum Scrim {
        static let light = Color.black.opacity(0.45)
        static let medium = Color.black.opacity(0.55)
        static let strong = Color.black.opacity(0.6)
    }

    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}
