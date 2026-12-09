//
//  StreamKeyboardBar.swift
//  Moonlight
//
//  The bar of extra keys above the on-screen keyboard while streaming: Escape, Tab, the
//  modifiers, and Forward Delete, which a touch keyboard doesn't have. StreamView makes the
//  keys here and keeps what each one sends; a held modifier is the button's selected state.
//

import UIKit

/// Button used in the software keyboard accessory bar with 3-state modifier support
/// (0 = off, 1 = one-shot, 2 = locked).
@objc(StreamKeyboardKeyButton)
final class StreamKeyboardKeyButton: UIButton {
    @objc var modifierState: Int = 0 {
        didSet {
            guard modifierState != oldValue else { return }
            isSelected = (modifierState == 2)
            switch modifierState {
            case 1: accessibilityValue = "One-shot"
            case 2: accessibilityValue = "Locked"
            default: accessibilityValue = nil
            }
            setNeedsUpdateConfiguration()
        }
    }
}

@objc(StreamKeyboardBar)
final class StreamKeyboardBar: NSObject {
    /// Every key is at least this wide and tall to touch, though drawn a little smaller.
    private static let keySize = Theme.minimumTarget
    private static let barHeight = Theme.minimumTarget + Theme.Space.small
    private static let pageContainerTag = 4100
    private static let pageStackBaseTag = 4200

    /// A held key's fill: the system blue at its higher-contrast shade, so the symbol on it
    /// keeps 4.5:1 (white on light, black on dark) where the standard shade falls short.
    static let heldFill = UIColor { traits in
        UIColor.systemBlue.resolvedColor(with: traits.modifyingTraits { $0.accessibilityContrast = .high })
    }
    static let heldSymbol = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .white
    }

    private static func makeStyledButton(image: UIImage?, title: String?, label: String, compactWidth: CGFloat? = nil) -> StreamKeyboardKeyButton {
        let button = StreamKeyboardKeyButton(type: .custom)
        button.configuration = .plain()
        button.configurationUpdateHandler = { button in
            let state = (button as? StreamKeyboardKeyButton)?.modifierState ?? (button.isSelected ? 2 : 0)
            var config: UIButton.Configuration
            if state == 2 {
                config = .filled()
                config.baseForegroundColor = heldSymbol
                config.baseBackgroundColor = heldFill
            } else if state == 1 {
                config = .filled()
                config.baseForegroundColor = .systemBlue
                config.baseBackgroundColor = UIColor.systemBlue.withAlphaComponent(0.22)
                config.background.strokeColor = .systemBlue
                config.background.strokeWidth = 1.5
            } else {
                config = .plain()
                config.baseForegroundColor = .label
                config.baseBackgroundColor = heldFill
            }
            config.image = image
            if let title {
                var attrs = AttributeContainer()
                attrs.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                config.attributedTitle = AttributedString(title, attributes: attrs)
            }
            config.contentInsets = .zero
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
        let minW = compactWidth ?? keySize
        let preferredWidth = button.widthAnchor.constraint(equalToConstant: minW + Theme.Space.small)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: minW),
            preferredWidth,
            button.heightAnchor.constraint(equalToConstant: keySize),
        ])
        return button
    }

    /// A key showing an SF Symbol, or the named bundled image when `symbolName` is nil.
    @objc static func makeKey(symbolName: String?, imageName: String?, label: String) -> StreamKeyboardKeyButton {
        let image: UIImage?
        if let symbolName {
            image = UIImage(systemName: symbolName,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        } else if let imageName, let bundled = UIImage(named: imageName) {
            image = scaledTemplate(bundled, side: 24)
        } else {
            image = nil
        }
        return makeStyledButton(image: image, title: nil, label: label)
    }

    /// A compact text-labeled key (e.g. F1-F12, Home, End, PgUp, PgDn, Fn).
    @objc static func makeTextKey(title: String, label: String) -> StreamKeyboardKeyButton {
        makeStyledButton(image: nil, title: title, label: label, compactWidth: 44)
    }

    /// Single-row bar kept for callers needing a fixed array of keys.
    @objc static func makeBar(doneKey: UIButton, keys: [UIButton], width: CGFloat) -> UIView {
        makeMultiPageBar(doneKey: doneKey, pasteKey: nil, pageKey: nil, pages: [keys], width: width)
    }

    /// Multi-page accessory bar: Done, Paste, and Page toggle at the leading edge, followed by
    /// horizontally scrollable pages (Modifiers, Navigation, Function keys).
    @objc static func makeMultiPageBar(doneKey: UIButton,
                                       pasteKey: UIButton?,
                                       pageKey: UIButton?,
                                       pages: [[UIButton]],
                                       width: CGFloat) -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: width, height: barHeight), inputViewStyle: .default)
        bar.autoresizingMask = .flexibleWidth
        bar.addInteraction(UILargeContentViewerInteraction())

        // The bar sits over the picture, which can be any color, so it gets a thick material
        // of its own (the keyboard's own background is see-through from iOS 26 on)
        let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        material.frame = bar.bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bar.addSubview(material)

        var fixedLeading: [UIView] = [doneKey]
        if let pasteKey { fixedLeading.append(pasteKey) }
        if let pageKey { fixedLeading.append(pageKey) }

        let fixedStack = UIStackView(arrangedSubviews: fixedLeading)
        fixedStack.axis = .horizontal
        fixedStack.alignment = .center
        fixedStack.distribution = .fill
        fixedStack.spacing = 2
        fixedStack.translatesAutoresizingMaskIntoConstraints = false
        fixedStack.setContentHuggingPriority(.required, for: .horizontal)
        fixedStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.addSubview(fixedStack)

        let scroller = UIScrollView()
        scroller.tag = pageContainerTag
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceHorizontal = false
        scroller.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(scroller)

        let pageHolder = UIStackView()
        pageHolder.axis = .horizontal
        pageHolder.alignment = .center
        pageHolder.distribution = .fill
        pageHolder.spacing = 0
        pageHolder.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(pageHolder)

        for (index, pageKeys) in pages.enumerated() {
            let stack = UIStackView(arrangedSubviews: pageKeys)
            stack.tag = pageStackBaseTag + index
            stack.axis = .horizontal
            stack.alignment = .center
            stack.distribution = .fill
            stack.spacing = 2
            stack.isHidden = index != 0
            pageHolder.addArrangedSubview(stack)
        }

        let guide = bar.safeAreaLayoutGuide
        let minHolderWidth = pageHolder.widthAnchor.constraint(greaterThanOrEqualTo: scroller.frameLayoutGuide.widthAnchor)
        minHolderWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            fixedStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Theme.Space.xSmall),
            fixedStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            scroller.leadingAnchor.constraint(equalTo: fixedStack.trailingAnchor, constant: Theme.Space.small),
            scroller.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Theme.Space.xSmall),
            scroller.topAnchor.constraint(equalTo: bar.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: bar.bottomAnchor),

            pageHolder.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
            pageHolder.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
            pageHolder.topAnchor.constraint(equalTo: scroller.frameLayoutGuide.topAnchor),
            pageHolder.bottomAnchor.constraint(equalTo: scroller.frameLayoutGuide.bottomAnchor),
            minHolderWidth,
        ])
        return bar
    }

    /// Switches which page stack is visible inside a multi-page bar and resets horizontal scroll.
    @objc static func setPage(_ pageIndex: Int, in bar: UIView) {
        guard let scroller = bar.viewWithTag(pageContainerTag) as? UIScrollView else { return }
        var index = 0
        while let pageView = scroller.viewWithTag(pageStackBaseTag + index) {
            pageView.isHidden = (index != pageIndex)
            index += 1
        }
        scroller.setContentOffset(.zero, animated: false)
    }

    /// Draws a bundled key image at a symbol's size, as a template so it takes the key's color.
    private static func scaledTemplate(_ image: UIImage, side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
    }
}
