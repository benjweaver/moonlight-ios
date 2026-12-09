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

    @objc var displayTitle: String? {
        didSet {
            guard displayTitle != oldValue else { return }
            setNeedsUpdateConfiguration()
        }
    }

    @objc var isChromeControl: Bool = false {
        didSet {
            guard isChromeControl != oldValue else { return }
            setNeedsUpdateConfiguration()
        }
    }
}

@objc(StreamKeyboardBar)
final class StreamKeyboardBar: NSObject {
    /// Every key is at least 44pt tall to touch, drawn as a clean compact keycap inside it.
    private static let keyHeight = Theme.minimumTarget
    private static let iconKeyWidth: CGFloat = 40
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

    private static func makeStyledButton(image: UIImage?,
                                         title: String?,
                                         label: String,
                                         width: CGFloat,
                                         isChrome: Bool = false,
                                         isPagePill: Bool = false) -> StreamKeyboardKeyButton {
        let button = StreamKeyboardKeyButton(type: .custom)
        button.isChromeControl = isChrome
        button.displayTitle = title
        button.configuration = .plain()
        button.configurationUpdateHandler = { button in
            let keyButton = button as? StreamKeyboardKeyButton
            let state = keyButton?.modifierState ?? (button.isSelected ? 2 : 0)
            let activeTitle = keyButton?.displayTitle ?? title
            let chrome = keyButton?.isChromeControl ?? isChrome

            var config: UIButton.Configuration
            if chrome && isPagePill {
                config = .filled()
                config.baseForegroundColor = .label
                config.baseBackgroundColor = .tertiarySystemFill
                config.background.strokeColor = .separator
                config.background.strokeWidth = 0.75
                config.background.cornerRadius = 8
                config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2)
                config.imagePlacement = .trailing
                config.imagePadding = 3
            } else if chrome {
                config = .plain()
                config.baseForegroundColor = .label
                config.background.cornerRadius = 8
                config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 2, bottom: 5, trailing: 2)
            } else if state == 2 {
                config = .filled()
                config.baseForegroundColor = heldSymbol
                config.baseBackgroundColor = heldFill
                config.background.cornerRadius = 8
                config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 2, bottom: 5, trailing: 2)
            } else if state == 1 {
                config = .filled()
                config.baseForegroundColor = .systemBlue
                config.baseBackgroundColor = UIColor.systemBlue.withAlphaComponent(0.20)
                config.background.strokeColor = .systemBlue
                config.background.strokeWidth = 1.25
                config.background.cornerRadius = 8
                config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 2, bottom: 5, trailing: 2)
            } else {
                config = .filled()
                config.baseForegroundColor = .label
                config.baseBackgroundColor = .secondarySystemFill
                config.background.cornerRadius = 8
                config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 2, bottom: 5, trailing: 2)
            }
            config.image = image
            if let activeTitle {
                var attrs = AttributeContainer()
                attrs.font = UIFont.systemFont(ofSize: isPagePill ? 12 : 13, weight: .semibold)
                config.attributedTitle = AttributedString(activeTitle, attributes: attrs)
            }
            config.contentInsets = .zero
            button.configuration = config
        }
        button.accessibilityLabel = label
        button.isPointerInteractionEnabled = true
        // The bar keeps its height at large text sizes, so touch and hold shows the key enlarged
        button.showsLargeContentViewer = true
        button.largeContentTitle = label
        button.largeContentImage = image
        button.translatesAutoresizingMaskIntoConstraints = false
        let widthConstraint = button.widthAnchor.constraint(equalToConstant: width)
        widthConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: width),
            widthConstraint,
            button.heightAnchor.constraint(equalToConstant: keyHeight),
        ])
        return button
    }

    /// A key showing an SF Symbol, or the named bundled image when `symbolName` is nil.
    @objc static func makeKey(symbolName: String?, imageName: String?, label: String) -> StreamKeyboardKeyButton {
        let image: UIImage?
        if let symbolName {
            image = UIImage(systemName: symbolName,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        } else if let imageName, let bundled = UIImage(named: imageName) {
            image = scaledTemplate(bundled, side: 21)
        } else {
            image = nil
        }
        return makeStyledButton(image: image, title: nil, label: label, width: iconKeyWidth)
    }

    /// A compact text-labeled keycap (e.g. F1-F12, Home, End, PgUp, PgDn).
    @objc static func makeTextKey(title: String, label: String) -> StreamKeyboardKeyButton {
        makeStyledButton(image: nil, title: title, label: label, width: title.count >= 4 ? 52 : 44)
    }

    /// A plain bar control (Done, Paste) visually separated from the scrollable keycaps.
    @objc static func makeChromeKey(symbolName: String, label: String, emphasized: Bool) -> StreamKeyboardKeyButton {
        let weight: UIImage.SymbolWeight = emphasized ? .semibold : .medium
        let image = UIImage(systemName: symbolName,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: weight))
        return makeStyledButton(image: image, title: nil, label: label, width: iconKeyWidth, isChrome: true)
    }

    /// Compact pill switcher showing the active bar page ("Keys", "Nav", "Fn").
    @objc static func makePageButton(title: String, label: String) -> StreamKeyboardKeyButton {
        let chevron = UIImage(systemName: "chevron.up.chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        return makeStyledButton(image: chevron, title: title, label: label, width: 62, isChrome: true, isPagePill: true)
    }

    @objc static func updatePageButton(_ button: UIButton, title: String) {
        if let keyButton = button as? StreamKeyboardKeyButton {
            keyButton.displayTitle = title
            keyButton.accessibilityValue = title
        } else {
            var config = button.configuration ?? .plain()
            config.title = title
            button.configuration = config
        }
    }

    private static func makeDivider() -> UIView {
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 0.5),
            divider.heightAnchor.constraint(equalToConstant: 22),
        ])
        return divider
    }

    /// Single-row bar kept for callers needing a fixed array of keys.
    @objc static func makeBar(doneKey: UIButton, keys: [UIButton], width: CGFloat) -> UIView {
        makeMultiPageBar(doneKey: doneKey, pasteKey: nil, pageKey: nil, pages: [keys], width: width)
    }

    /// Balanced 3-zone accessory bar:
    /// Leading page switcher | centered horizontally-scrollable keycap page | Trailing Paste + Done.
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

        var leadingViews: [UIView] = []
        if let pageKey {
            leadingViews.append(pageKey)
            leadingViews.append(makeDivider())
        }
        let leadingStack = UIStackView(arrangedSubviews: leadingViews)
        leadingStack.axis = .horizontal
        leadingStack.alignment = .center
        leadingStack.distribution = .fill
        leadingStack.spacing = 6
        leadingStack.translatesAutoresizingMaskIntoConstraints = false
        leadingStack.setContentHuggingPriority(.required, for: .horizontal)
        leadingStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        leadingStack.isHidden = leadingViews.isEmpty
        bar.addSubview(leadingStack)

        var trailingViews: [UIView] = [makeDivider()]
        if let pasteKey {
            trailingViews.append(pasteKey)
        }
        trailingViews.append(doneKey)
        let trailingStack = UIStackView(arrangedSubviews: trailingViews)
        trailingStack.axis = .horizontal
        trailingStack.alignment = .center
        trailingStack.distribution = .fill
        trailingStack.spacing = 4
        trailingStack.translatesAutoresizingMaskIntoConstraints = false
        trailingStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.addSubview(trailingStack)

        let scroller = UIScrollView()
        scroller.tag = pageContainerTag
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceHorizontal = true
        scroller.contentInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        scroller.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(scroller)

        let leadingSpacer = UIView()
        leadingSpacer.translatesAutoresizingMaskIntoConstraints = false
        let trailingSpacer = UIView()
        trailingSpacer.translatesAutoresizingMaskIntoConstraints = false

        var holderSubviews: [UIView] = [leadingSpacer]
        for (index, pageKeys) in pages.enumerated() {
            let stack = UIStackView(arrangedSubviews: pageKeys)
            stack.tag = pageStackBaseTag + index
            stack.axis = .horizontal
            stack.alignment = .center
            stack.distribution = .fill
            stack.spacing = 5
            stack.isHidden = index != 0
            holderSubviews.append(stack)
        }
        holderSubviews.append(trailingSpacer)

        let pageHolder = UIStackView(arrangedSubviews: holderSubviews)
        pageHolder.axis = .horizontal
        pageHolder.alignment = .center
        pageHolder.distribution = .fill
        pageHolder.spacing = 0
        pageHolder.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(pageHolder)

        let spacerCollapse = leadingSpacer.widthAnchor.constraint(equalToConstant: 0)
        spacerCollapse.priority = .defaultLow
        let equalSpacers = leadingSpacer.widthAnchor.constraint(equalTo: trailingSpacer.widthAnchor)
        equalSpacers.priority = .defaultHigh

        let guide = bar.safeAreaLayoutGuide
        let scrollerLeading = pageKey != nil
            ? scroller.leadingAnchor.constraint(equalTo: leadingStack.trailingAnchor, constant: 2)
            : scroller.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Theme.Space.xSmall)

        NSLayoutConstraint.activate([
            leadingStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Theme.Space.xSmall),
            leadingStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            trailingStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Theme.Space.xSmall),
            trailingStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            scrollerLeading,
            scroller.trailingAnchor.constraint(equalTo: trailingStack.leadingAnchor, constant: -2),
            scroller.topAnchor.constraint(equalTo: bar.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: bar.bottomAnchor),

            pageHolder.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
            pageHolder.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
            pageHolder.topAnchor.constraint(equalTo: scroller.frameLayoutGuide.topAnchor),
            pageHolder.bottomAnchor.constraint(equalTo: scroller.frameLayoutGuide.bottomAnchor),
            pageHolder.widthAnchor.constraint(greaterThanOrEqualTo: scroller.frameLayoutGuide.widthAnchor, constant: -8),

            spacerCollapse,
            equalSpacers,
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
        scroller.setContentOffset(CGPoint(x: -scroller.contentInset.left, y: 0), animated: false)
        scroller.setNeedsLayout()
    }

    /// Draws a bundled key image at a symbol's size, as a template so it takes the key's color.
    private static func scaledTemplate(_ image: UIImage, side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
    }
}
