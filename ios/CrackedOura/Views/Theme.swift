import SwiftUI
import UIKit

enum Theme {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let canvas = dynamic(
        light: UIColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1), // #F6F7F9
        dark: UIColor(red: 0.043, green: 0.055, blue: 0.082, alpha: 1)   // #0B0E15
    )
    static let surface = dynamic(
        light: .white,
        dark: UIColor(red: 0.078, green: 0.102, blue: 0.149, alpha: 1)   // #141A26
    )
    static let surfaceSubtle = dynamic(
        light: UIColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1),
        dark: UIColor(red: 0.114, green: 0.145, blue: 0.208, alpha: 1)
    )
    static let border = dynamic(
        light: UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 0.08),
        dark: UIColor(red: 0.580, green: 0.639, blue: 0.722, alpha: 0.16)
    )

    static let textPrimary = dynamic(
        light: UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 1), // #0F172A
        dark: UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1)   // #F1F5F9
    )
    static let textSecondary = dynamic(
        light: UIColor(red: 0.200, green: 0.255, blue: 0.333, alpha: 1),
        dark: UIColor(red: 0.796, green: 0.835, blue: 0.882, alpha: 1)
    )
    static let textMuted = dynamic(
        light: UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1),
        dark: UIColor(red: 0.580, green: 0.639, blue: 0.722, alpha: 1)
    )
    static let textFaint = dynamic(
        light: UIColor(red: 0.580, green: 0.639, blue: 0.722, alpha: 1),
        dark: UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1)
    )

    static let emerald = dynamic(
        light: UIColor(red: 0.020, green: 0.588, blue: 0.412, alpha: 1), // #059669
        dark: UIColor(red: 0.204, green: 0.827, blue: 0.600, alpha: 1)   // #34D399
    )
    static let emeraldSoft = dynamic(
        light: UIColor(red: 0.925, green: 0.992, blue: 0.961, alpha: 1),
        dark: UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 0.16)
    )
    static let rose = dynamic(
        light: UIColor(red: 0.882, green: 0.114, blue: 0.282, alpha: 1), // #E11D48
        dark: UIColor(red: 0.984, green: 0.443, blue: 0.522, alpha: 1)   // #FB7185
    )
    static let roseSoft = dynamic(
        light: UIColor(red: 1.000, green: 0.945, blue: 0.949, alpha: 1),
        dark: UIColor(red: 0.957, green: 0.247, blue: 0.369, alpha: 0.16)
    )
    static let amber = dynamic(
        light: UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1), // #D97706
        dark: UIColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 1)   // #FBBF24
    )
    static let amberSoft = dynamic(
        light: UIColor(red: 1.000, green: 0.984, blue: 0.922, alpha: 1),
        dark: UIColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 0.16)
    )
    static let blue = dynamic(
        light: UIColor(red: 0.008, green: 0.518, blue: 0.780, alpha: 1), // #0284C7
        dark: UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1)   // #38BDF8
    )
    static let blueSoft = dynamic(
        light: UIColor(red: 0.941, green: 0.976, blue: 1.000, alpha: 1),
        dark: UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 0.16)
    )

    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)
}

struct EditorialCardModifier: ViewModifier {
    @Environment(\.colorScheme) var colorScheme
    var padding: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.035),
                        radius: colorScheme == .dark ? 10 : 8,
                        x: 0,
                        y: 2
                    )
            )
    }
}

extension View {
    func editorialCard(padding: CGFloat = 18) -> some View {
        modifier(EditorialCardModifier(padding: padding))
    }
}
