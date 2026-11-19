//
//  StreamKeyboardBar.swift
//  Moonlight
//
//  The bar of extra keys above the on-screen keyboard while streaming: Escape, Tab, the
//  modifiers, and Forward Delete, which a touch keyboard doesn't have. StreamView makes the
//  keys here and keeps what each one sends; a held modifier is the button's selected state.
//

import UIKit

@objc(StreamKeyboardBar)
final class StreamKeyboardBar: NSObject {
    /// Every key is at least this wide and tall to touch, though drawn a little smaller.
    private static let keySize = Theme.minimumTarget
    private static let barHeight = Theme.minimumTarget + Theme.Space.small

    /// A held key's fill: the system blue at its higher-contrast shade, so the symbol on it
    /// keeps 4.5:1 (white on light, black on dark) where the standard shade falls short.
    static let heldFill = UIColor { traits in
        UIColor.systemBlue.resolvedColor(with: traits.modifyingTraits { $0.accessibilityContrast = .high })
    }
    static let heldSymbol = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .white
    }

    /// A key showing an SF Symbol, or the named bundled image when `symbolName` is nil.
    @objc static func makeKey(symbolName: String?, imageName: String?, label: String) -> UIButton {
        let image: UIImage?
        if let symbolName {
            image = UIImage(systemName: symbolName,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        } else if let imageName, let bundled = UIImage(named: imageName) {
            image = scaledTemplate(bundled, side: 24)
        } else {
            image = nil
        }

        let button = UIButton(type: .custom)
        button.configuration = .plain()
        button.configurationUpdateHandler = { button in
            var config = button.isSelected ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
            config.image = image
            config.contentInsets = .zero
            config.baseForegroundColor = button.isSelected ? heldSymbol : .label
            config.baseBackgroundColor = heldFill
            config.background.cornerRadius = Theme.Radius.control
            config.background.backgroundInsets = NSDirectionalEdgeInsets(top: Theme.Space.xSmall, leading: 2,
                                                                         bottom: Theme.Space.xSmall, trailing: 2)
            button.configuration = config
        }
        button.accessibilityLabel = label
        button.isPointerInteractionEnabled = true
        // The bar keeps its height at large text sizes, so touch and hold shows the key enlarged
        button.showsLargeContentViewer = true
        button.largeContentTitle = label
        button.largeContentImage = image
        button.translatesAutoresizingMaskIntoConstraints = false
        let preferredWidth = button.widthAnchor.constraint(equalToConstant: keySize + Theme.Space.small)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: keySize),
            preferredWidth,
            button.heightAnchor.constraint(equalToConstant: keySize),
        ])
        return button
    }

    /// The bar for the keyboard's accessory view: Done at the leading edge, then the keys.
    @objc static func makeBar(doneKey: UIButton, keys: [UIButton], width: CGFloat) -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: width, height: barHeight), inputViewStyle: .default)
        bar.autoresizingMask = .flexibleWidth
        bar.addInteraction(UILargeContentViewerInteraction())

        // The bar sits over the picture, which can be any color, so it gets a thick material
        // of its own (the keyboard's own background is see-through from iOS 26 on)
        let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        material.frame = bar.bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bar.addSubview(material)

        let row = UIStackView(arrangedSubviews: [doneKey] + keys)
        row.axis = .horizontal
        row.alignment = .center
        // Equal widths, so when a narrow phone can't fit the preferred width every key gives up the same
        row.distribution = .fillEqually
        row.spacing = 0
        row.setCustomSpacing(Theme.Space.small, after: doneKey)
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)

        let guide = bar.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Theme.Space.xSmall),
            row.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -Theme.Space.xSmall),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        return bar
    }

    /// Draws a bundled key image at a symbol's size, as a template so it takes the key's color.
    private static func scaledTemplate(_ image: UIImage, side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
    }
}
