import SwiftUI

/// Sets overrideUserInterfaceStyle directly instead of preferredColorScheme: in SwiftUI, going from .dark
/// back to nil (system) does not reset the dark style, and nested preferredColorScheme modifiers conflict.
enum WindowAppearance {
    /// nil follows the system setting.
    static func apply(_ scheme: ColorScheme?) {
        let style: UIUserInterfaceStyle
        switch scheme {
        case .dark: style = .dark
        case .light: style = .light
        default: style = .unspecified
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
