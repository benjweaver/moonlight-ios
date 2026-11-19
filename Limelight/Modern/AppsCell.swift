//
//  AppsCell.swift
//  Moonlight
//
//  One app on the Apps screen: its box art at 3:4 with its name beneath, a placeholder with the
//  name when there's no art, and a badge when it's running or hidden.
//

import UIKit

final class AppCell: UICollectionViewCell {
    private static let gap = Theme.Space.small

    /// Two lines of name, or three at the accessibility text sizes.
    private static func nameLines(for traits: UITraitCollection) -> Int {
        traits.preferredContentSizeCategory.isAccessibilityCategory ? 3 : 2
    }

    private let artView = UIView()
    private let imageView = UIImageView()
    private let placeholder = UIStackView()
    private let placeholderName = UILabel()
    private let badge = AppBadge()
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        artView.backgroundColor = .mlCard
        artView.layer.cornerRadius = Theme.Radius.artwork
        artView.layer.cornerCurve = .continuous
        artView.clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true

        let symbol = UIImageView(image: UIImage(systemName: "gamecontroller.fill"))
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title1)
        // secondaryLabel measures 3.3:1 on the light tile; this softer label color stays above 4.5:1
        symbol.tintColor = UIColor.label.withAlphaComponent(0.7)
        symbol.contentMode = .scaleAspectFit
        placeholderName.font = .preferredFont(forTextStyle: .headline)
        placeholderName.adjustsFontForContentSizeCategory = true
        placeholderName.textColor = .label
        placeholderName.textAlignment = .center
        placeholderName.numberOfLines = 0
        // The name is also under the art at full size; this copy stops growing so it fits the tile
        placeholder.maximumContentSizeCategory = .extraExtraLarge
        placeholder.addArrangedSubview(symbol)
        placeholder.addArrangedSubview(placeholderName)
        placeholder.axis = .vertical
        placeholder.alignment = .center
        placeholder.spacing = Theme.Space.small

        nameLabel.font = .preferredFont(forTextStyle: .subheadline)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = Self.nameLines(for: traitCollection)
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        nameLabel.lineBreakMode = .byTruncatingTail

        for view in [imageView, placeholder, badge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            artView.addSubview(view)
        }
        for view in [artView, nameLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }

        let inset = Theme.Space.small
        NSLayoutConstraint.activate([
            artView.topAnchor.constraint(equalTo: contentView.topAnchor),
            artView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            artView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            artView.heightAnchor.constraint(equalTo: artView.widthAnchor, multiplier: 1 / Theme.artworkAspect),

            imageView.topAnchor.constraint(equalTo: artView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: artView.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: artView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: artView.trailingAnchor),

            placeholder.centerYAnchor.constraint(equalTo: artView.centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: artView.leadingAnchor, constant: Theme.Space.medium),
            placeholder.trailingAnchor.constraint(equalTo: artView.trailingAnchor, constant: -Theme.Space.medium),
            placeholder.topAnchor.constraint(greaterThanOrEqualTo: artView.topAnchor, constant: Theme.Space.xLarge * 1.5),
            placeholder.bottomAnchor.constraint(lessThanOrEqualTo: artView.bottomAnchor, constant: -Theme.Space.medium),

            badge.topAnchor.constraint(equalTo: artView.topAnchor, constant: inset),
            badge.leadingAnchor.constraint(equalTo: artView.leadingAnchor, constant: inset),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: artView.trailingAnchor, constant: -inset),

            nameLabel.topAnchor.constraint(equalTo: artView.bottomAnchor, constant: Self.gap),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
        hoverStyle = UIHoverStyle(shape: .rect(cornerRadius: Theme.Radius.artwork))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func configure(name: String, art: UIImage?, isRunning: Bool, isHidden: Bool) {
        nameLabel.numberOfLines = Self.nameLines(for: traitCollection)
        nameLabel.text = name
        placeholderName.text = name
        imageView.image = art
        imageView.isHidden = art == nil
        placeholder.isHidden = art != nil

        if isRunning {
            badge.show(symbol: "play.fill", text: "Running")
        } else if isHidden {
            badge.show(symbol: "eye.slash.fill", text: "Hidden")
        } else {
            badge.isHidden = true
        }
        // Hidden apps are shown only when asked for; fade their art, but not their words.
        imageView.alpha = isHidden ? 0.4 : 1
        placeholder.alpha = isHidden ? 0.6 : 1

        accessibilityLabel = name
        var value: [String] = []
        if isRunning { value.append("Running") }
        if isHidden { value.append("Hidden") }
        accessibilityValue = value.joined(separator: ", ")
        accessibilityHint = isRunning ? "Resumes the stream." : "Starts streaming it."
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15) {
                self.artView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            }
        }
    }

    /// The cell's height at a width: the art, then room for the lines of name.
    static func height(forWidth width: CGFloat, traits: UITraitCollection) -> CGFloat {
        let name = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight
        return ceil(width / Theme.artworkAspect + gap + name * CGFloat(nameLines(for: traits)) + Theme.Space.xSmall)
    }
}

/// A small label on the art. It sits on its own dark backing so it reads on any artwork.
private final class AppBadge: UIView {
    private let symbol = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // A fixed dark scrim rather than a system fill: the art behind it can be any color, and
        // the white words on it need the same contrast in light and dark appearance.
        backgroundColor = UIColor.black.withAlphaComponent(0.72)
        layer.cornerCurve = .continuous
        // It grows with the text size, but stops before it covers most of the art
        maximumContentSizeCategory = .accessibilityMedium

        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1, scale: .small)
        symbol.tintColor = .white
        label.font = .preferredFont(forTextStyle: .caption1, bold: true)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white

        let stack = UIStackView(arrangedSubviews: [symbol, label])
        stack.spacing = Theme.Space.xSmall
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Theme.Space.xSmall),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Space.xSmall),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.small),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.small),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(symbol name: String, text: String) {
        symbol.image = UIImage(systemName: name)
        label.text = text
        isHidden = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

private extension UIFont {
    /// A Dynamic Type font, bold when asked; it keeps scaling with the user's text size.
    static func preferredFont(forTextStyle style: UIFont.TextStyle, bold: Bool) -> UIFont {
        var descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style)
        if bold, let boldDescriptor = descriptor.withSymbolicTraits(.traitBold) {
            descriptor = boldDescriptor
        }
        return UIFont(descriptor: descriptor, size: 0)
    }
}
