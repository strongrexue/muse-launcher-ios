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

extension View {
    /// A List presented on a glass sheet: plain rows with no opaque
    /// scroll background, so the sheet's transparent glass shows through.
    /// Use with `glassListRow()` on every row: List rows paint their own
    /// white system background by default, and `.scrollContentBackground`
    /// alone does not remove it (same bug the drawer Tasks tab had).
    func glassList() -> some View {
        self
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.clear)
    }

    /// One row of a glass-sheet List: transparent background.
    func glassListRow() -> some View {
        listRowBackground(Color.clear)
    }

    /// A bottom sheet with a transparent glass background: the page behind
    /// the sheet shows through instead of the milky frosted material.
    /// Applied at the presentation site (BrowserView), not inside the
    /// sheet's own view: the sheet's background belongs to the container.
    func glassSheet() -> some View {
        self
            .presentationBackground(Color.clear)
            .presentationCornerRadius(24)
    }
}
