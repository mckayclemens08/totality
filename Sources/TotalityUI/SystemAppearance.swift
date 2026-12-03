#if canImport(UIKit)
import UIKit

/// Puts the glass look's fonts on the parts iOS draws itself: navigation bar titles and back buttons,
/// segmented controls and search bars. SwiftUI views take Geist from `Typeface`; these don't.
/// Colours stay with the system so they follow Light and Dark.
public enum SystemAppearance {
    @MainActor public static func apply() {
        BundledFonts.register()
        func font(_ name: String, _ size: CGFloat, _ style: UIFont.TextStyle) -> UIFont? {
            UIFont(name: name, size: size).map { UIFontMetrics(forTextStyle: style).scaledFont(for: $0) }
        }
        let nav = UINavigationBar.appearance()
        if let large = font("GeistSerif-Regular", 34, .largeTitle) {
            nav.largeTitleTextAttributes = [.font: large]
        }
        if let inline = font("Geist-Medium", 17, .headline) {
            nav.titleTextAttributes = [.font: inline]
        }
        if let item = font("Geist-Regular", 17, .body) {
            for state in [UIControl.State.normal, .highlighted, .disabled] {
                UIBarButtonItem.appearance().setTitleTextAttributes([.font: item], for: state)
            }
        }
        if let segment = font("Geist-Medium", 14, .subheadline) {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: segment], for: .normal)
        }
        if let field = font("Geist-Regular", 17, .body) {
            UITextField.appearance(whenContainedInInstancesOf: [UISearchBar.self]).font = field
        }
        // Action sheets and alerts take the accent, the text colour itself, not the system blue (2026-12-03).
        UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor = UIColor { traits in
            (traits.userInterfaceStyle == .dark ? Theme.dark : Theme.light).accent.platformColor
        }
    }
}
#endif
