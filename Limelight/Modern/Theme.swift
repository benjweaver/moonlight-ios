//
//  Theme.swift
//  Moonlight
//
//  Shared look for the app's screens: spacing, corner radii, and colors. Everything here comes
//  from the system (semantic colors, Dynamic Type styles), so light and dark appearances, Increase
//  Contrast, and larger text sizes work without extra code.
//

import SwiftUI
import UIKit

enum Theme {
    /// Spacing steps, in points. Use these instead of one-off numbers.
    enum Space {
        static let xSmall: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let xLarge: CGFloat = 24
        static let xxLarge: CGFloat = 32
    }

    /// Corner radii, always drawn with the continuous curve.
    enum Radius {
        static let control: CGFloat = 10
        static let card: CGFloat = 16
        static let artwork: CGFloat = 12
    }

    /// The smallest touch target, from the Human Interface Guidelines.
    static let minimumTarget: CGFloat = 44

    /// Width a host or app card aims for; grids fit as many columns as the width allows.
    static let hostCardWidth: CGFloat = 160
    static let appCardWidth: CGFloat = 132

    /// Box art is shown at the 3:4 shape the host sends it in.
    static let artworkAspect: CGFloat = 3.0 / 4.0
}

extension UIColor {
    /// Behind a screen's content.
    @objc static var mlBackground: UIColor { .systemGroupedBackground }
    /// A card or a grouped row on that background.
    @objc static var mlCard: UIColor { .secondarySystemGroupedBackground }
    /// A host that is online and paired.
    @objc static var mlOnline: UIColor { .systemGreen }
    /// A host that needs attention: offline, or not paired yet.
    @objc static var mlAttention: UIColor { .systemOrange }
}

extension Color {
    static var mlBackground: Color { Color(uiColor: .mlBackground) }
    static var mlCard: Color { Color(uiColor: .mlCard) }
}
