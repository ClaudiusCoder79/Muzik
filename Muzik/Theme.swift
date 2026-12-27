import SwiftUI
import UIKit

/// How Muzik looks: like the rest of the iPhone, or always light or dark.
enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "theme"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    fileprivate var style: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Sets the look of the whole window, so the player, settings and messages follow it too.
struct ThemeSetter: UIViewRepresentable {
    let theme: Theme

    func makeUIView(context: Context) -> Setter {
        let view = Setter()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.style = theme.style
        return view
    }

    func updateUIView(_ view: Setter, context: Context) { view.style = theme.style }

    final class Setter: UIView {
        var style = UIUserInterfaceStyle.unspecified { didSet { apply() } }

        /// Runs before anything is drawn, so the app doesn't flash in the other colours first.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}
