import SwiftUI

/// Applies Liquid Glass on iOS 26+, and falls back to the standard button
/// style on older versions so the app still builds with an iOS 17 deployment
/// target.
struct GlassButtonCompat: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.automatic)
        }
    }
}
