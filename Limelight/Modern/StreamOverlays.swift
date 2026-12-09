//
//  StreamOverlays.swift
//  Moonlight
//
//  The small pieces drawn over the picture while streaming: the statistics panel (which also
//  carries the slow-connection warnings) and the hint capsule. Neither takes touches, so input
//  reaches the stream beneath them. Both sit on a dark material, so their text keeps its
//  contrast over a bright picture as well as over black.
//

import UIKit

/// A rounded panel of text on a dark material. The stream screen places it with `place(in:centered:)`.
@objc(StreamStatsPanel)
final class StreamStatsPanel: UIView {
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    private let symbol = UIImageView()
    private let label = UILabel()
    private var showsSymbol = false
    private var area = CGRect.zero
    private var centered = false

    private static let padding = UIEdgeInsets(top: Theme.Space.small, left: Theme.Space.medium,
                                              bottom: Theme.Space.small, right: Theme.Space.medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        overrideUserInterfaceStyle = .dark
        layer.cornerRadius = Theme.Radius.control
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isHidden = true

        material.frame = bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(material)

        // Monospaced digits keep the numbers from jittering as they change each second. Capped so
        // the panel stays small next to the picture at the largest text sizes.
        label.font = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), maximumPointSize: 20)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 0
        material.contentView.addSubview(label)

        symbol.image = UIImage(systemName: "wifi.exclamationmark")
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        symbol.tintColor = .label
        symbol.contentMode = .center
        material.contentView.addSubview(symbol)

        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .updatesFrequently]

        // The label picks up the new text size during the same trait change, so lay out after it
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            DispatchQueue.main.async { view.relayout() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Shows statistics, or a connection warning (drawn with a warning symbol) when `warning` is set.
    @objc func show(text: String, warning: Bool) {
        label.text = text
        label.textAlignment = warning ? .center : .natural
        showsSymbol = warning
        symbol.isHidden = !warning
        accessibilityLabel = text
        isHidden = false
        relayout()
    }

    @objc func hide() {
        isHidden = true
    }

    /// Sizes the panel to its text and puts it at the top of `area`, at the leading corner or centered.
    @objc func place(in area: CGRect, centered: Bool) {
        let changed = self.area != area || self.centered != centered
        self.area = area
        self.centered = centered
        guard !isHidden, changed else { return }
        relayout()
    }

    fileprivate func relayout() {
        let pad = Self.padding
        let symbolSize = showsSymbol ? symbol.intrinsicContentSize : .zero
        let symbolGap = showsSymbol ? Theme.Space.small : 0
        let maxText = max(0, area.width - pad.left - pad.right - symbolSize.width - symbolGap)
        let text = label.sizeThatFits(CGSize(width: maxText, height: .greatestFiniteMagnitude))
        let textSize = CGSize(width: min(ceil(text.width), maxText),
                              height: min(ceil(text.height), max(0, area.height - pad.top - pad.bottom)))
        let size = CGSize(width: pad.left + symbolSize.width + symbolGap + textSize.width + pad.right,
                          height: pad.top + max(textSize.height, symbolSize.height) + pad.bottom)

        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let x: CGFloat
        if centered {
            x = area.midX - size.width / 2
        } else {
            x = rightToLeft ? area.maxX - size.width : area.minX
        }
        frame = CGRect(x: x, y: area.minY, width: size.width, height: size.height).integral

        let contentHeight = size.height - pad.top - pad.bottom
        var cursor = rightToLeft ? size.width - pad.left : pad.left
        if showsSymbol {
            let width = symbolSize.width
            symbol.frame = CGRect(x: rightToLeft ? cursor - width : cursor, y: pad.top,
                                  width: width, height: contentHeight)
            cursor += (rightToLeft ? -1 : 1) * (width + symbolGap)
        }
        label.frame = CGRect(x: rightToLeft ? cursor - textSize.width : cursor,
                             y: pad.top + (contentHeight - textSize.height) / 2,
                             width: textSize.width, height: textSize.height)
    }
}

/// A capsule that shows hints one after another, each for a few seconds, then fades away.
@objc(StreamHintView)
final class StreamHintView: UIView {
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    private let symbol = UIImageView()
    private let label = UILabel()
    private var generation = 0
    private var area = CGRect.zero

    /// How long each hint stays fully visible
    private static let holdTime: TimeInterval = 4
    private static let padding = UIEdgeInsets(top: Theme.Space.medium, left: Theme.Space.large,
                                              bottom: Theme.Space.medium, right: Theme.Space.large)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        overrideUserInterfaceStyle = .dark
        layer.cornerCurve = .continuous
        clipsToBounds = true
        alpha = 0

        material.frame = bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(material)

        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .center
        material.contentView.addSubview(label)

        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)
        symbol.tintColor = .label
        symbol.contentMode = .center
        material.contentView.addSubview(symbol)

        isAccessibilityElement = true
        accessibilityTraits = .staticText

        // The label picks up the new text size during the same trait change, so lay out after it
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            DispatchQueue.main.async { view.relayout() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Shows each hint in turn, with the SF Symbol of the same index beside it.
    @objc func show(hints: [String], symbols: [String]) {
        generation += 1
        showHint(at: 0, hints: hints, symbols: symbols, generation: generation)
    }

    @objc func hide() {
        generation += 1
        layer.removeAllAnimations()
        alpha = 0
    }

    private func showHint(at index: Int, hints: [String], symbols: [String], generation: Int) {
        guard generation == self.generation, index < hints.count else {
            return
        }
        label.text = hints[index]
        symbol.image = index < symbols.count ? UIImage(systemName: symbols[index]) : nil
        accessibilityLabel = hints[index]
        relayout()
        UIAccessibility.post(notification: .announcement, argument: hints[index])

        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: 0.5, delay: Self.holdTime, options: [.allowUserInteraction]) {
                self.alpha = 0
            } completion: { finished in
                if finished {
                    self.showHint(at: index + 1, hints: hints, symbols: symbols, generation: generation)
                }
            }
        }
    }

    /// Sizes the capsule to its hint and puts it at the bottom center of `area`.
    @objc func place(in area: CGRect) {
        let changed = self.area != area
        self.area = area
        guard alpha > 0, changed else { return }
        relayout()
    }

    fileprivate func relayout() {
        let pad = Self.padding
        let symbolSize = symbol.image == nil ? .zero : symbol.intrinsicContentSize
        let symbolGap = symbol.image == nil ? 0 : Theme.Space.small
        let maxText = max(0, area.width - pad.left - pad.right - symbolSize.width - symbolGap)
        let text = label.sizeThatFits(CGSize(width: maxText, height: .greatestFiniteMagnitude))
        let textSize = CGSize(width: min(ceil(text.width), maxText), height: ceil(text.height))
        let contentHeight = max(textSize.height, symbolSize.height)
        let size = CGSize(width: pad.left + symbolSize.width + symbolGap + textSize.width + pad.right,
                          height: pad.top + contentHeight + pad.bottom)
        frame = CGRect(x: area.midX - size.width / 2, y: area.maxY - size.height,
                       width: size.width, height: size.height).integral
        // A capsule while it's one line; a rounded rectangle once large text wraps it
        layer.cornerRadius = min(size.height / 2, Theme.Radius.card + Theme.Space.small)

        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var cursor = rightToLeft ? size.width - pad.left : pad.left
        if symbol.image != nil {
            symbol.frame = CGRect(x: rightToLeft ? cursor - symbolSize.width : cursor, y: pad.top,
                                  width: symbolSize.width, height: contentHeight)
            cursor += (rightToLeft ? -1 : 1) * (symbolSize.width + symbolGap)
        }
        label.frame = CGRect(x: rightToLeft ? cursor - textSize.width : cursor,
                             y: pad.top + (contentHeight - textSize.height) / 2,
                             width: textSize.width, height: textSize.height)
    }
}

/// A small card in the middle of the picture while the stream reconnects at a new size, over the
/// last frame of the old one. Lighter than the starting card: the stream is only resizing.
@objc(StreamResizeOverlay)
final class StreamResizeOverlay: UIView {
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
    private var area = CGRect.zero

    private static let padding = UIEdgeInsets(top: Theme.Space.medium, left: Theme.Space.large,
                                              bottom: Theme.Space.medium, right: Theme.Space.large)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        overrideUserInterfaceStyle = .dark
        layer.cornerRadius = Theme.Radius.card
        layer.cornerCurve = .continuous
        clipsToBounds = true
        alpha = 0

        material.frame = bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(material)

        spinner.color = .label
        material.contentView.addSubview(spinner)

        label.text = String(localized: "Resizing…")
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .center
        material.contentView.addSubview(label)

        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .updatesFrequently]
        accessibilityLabel = String(localized: "Resizing the picture to fit the screen")

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            DispatchQueue.main.async { view.relayout() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc func show() {
        show(title: nil)
    }

    @objc(showWithTitle:) func show(title: String?) {
        let customTitle = (title?.isEmpty == false) ? title : nil
        label.text = customTitle ?? String(localized: "Resizing…")
        accessibilityLabel = customTitle ?? String(localized: "Resizing the picture to fit the screen")
        spinner.startAnimating()
        relayout()
        UIAccessibility.post(notification: .announcement, argument: accessibilityLabel)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
            self.alpha = 1
        }
    }

    @objc func hide() {
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState]) {
            self.alpha = 0
        } completion: { finished in
            if finished {
                self.spinner.stopAnimating()
            }
        }
    }

    /// Sizes the card to its text and centers it in `area`.
    @objc func place(in area: CGRect) {
        let changed = self.area != area
        self.area = area
        guard alpha > 0, changed else { return }
        relayout()
    }

    private func relayout() {
        let pad = Self.padding
        let spinnerSize = spinner.intrinsicContentSize
        let maxText = max(0, area.width - pad.left - pad.right - spinnerSize.width - Theme.Space.small)
        let text = label.sizeThatFits(CGSize(width: maxText, height: .greatestFiniteMagnitude))
        let textSize = CGSize(width: min(ceil(text.width), maxText), height: ceil(text.height))
        let contentHeight = max(textSize.height, spinnerSize.height)
        let size = CGSize(width: pad.left + spinnerSize.width + Theme.Space.small + textSize.width + pad.right,
                          height: pad.top + contentHeight + pad.bottom)
        frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                       width: size.width, height: size.height).integral

        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let spinnerX = rightToLeft ? size.width - pad.left - spinnerSize.width : pad.left
        spinner.frame = CGRect(x: spinnerX, y: pad.top + (contentHeight - spinnerSize.height) / 2,
                               width: spinnerSize.width, height: spinnerSize.height)
        let labelX = rightToLeft ? pad.right : pad.left + spinnerSize.width + Theme.Space.small
        label.frame = CGRect(x: labelX, y: pad.top + (contentHeight - textSize.height) / 2,
                             width: textSize.width, height: textSize.height)
    }
}

/// A compact floating pill shown while the stream picture is zoomed, letting the user see the
/// current zoom level and tap to reset to 1.0×.
@objc(StreamZoomBadge)
final class StreamZoomBadge: UIView {
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let symbol = UIImageView()
    private let label = UILabel()
    private var area = CGRect.zero
    private var isShowing = false

    @objc var onReset: (() -> Void)?

    private static let padding = UIEdgeInsets(top: Theme.Space.small, left: Theme.Space.medium,
                                              bottom: Theme.Space.small, right: Theme.Space.medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .dark
        layer.cornerCurve = .continuous
        clipsToBounds = true
        alpha = 0
        isHidden = true

        material.frame = bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        material.isUserInteractionEnabled = false
        addSubview(material)

        symbol.image = UIImage(systemName: "magnifyingglass")
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        symbol.tintColor = .label
        symbol.contentMode = .center
        material.contentView.addSubview(symbol)

        label.font = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), maximumPointSize: 18)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 1
        material.contentView.addSubview(label)

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = String(localized: "Resets zoom to fit the screen")

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            DispatchQueue.main.async { view.relayout() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let padX = max(0, (Theme.minimumTarget - bounds.width) / 2)
        let padY = max(0, (Theme.minimumTarget - bounds.height) / 2)
        return bounds.insetBy(dx: -padX, dy: -padY).contains(point)
    }

    override func accessibilityActivate() -> Bool {
        handleTap()
        return true
    }

    @objc private func handleTap() {
        onReset?()
    }

    @objc func update(scale: CGFloat) {
        if scale > 1.02 {
            let formatted = String(format: "%.1f× · %@", scale, String(localized: "Reset"))
            let textChanged = label.text != formatted
            if textChanged {
                label.text = formatted
                accessibilityLabel = String(format: String(localized: "Zoomed %.1f×, reset zoom"), scale)
            }
            if !isShowing {
                isShowing = true
                isHidden = false
                relayout()
                UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.alpha = 1
                }
            } else if textChanged {
                relayout()
            }
        } else if isShowing || !isHidden || alpha > 0 {
            isShowing = false
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
                self.alpha = 0
            } completion: { _ in
                if !self.isShowing {
                    self.isHidden = true
                }
            }
        }
    }

    @objc func place(in area: CGRect) {
        let changed = self.area != area
        self.area = area
        guard !isHidden, changed else { return }
        relayout()
    }

    private func relayout() {
        let pad = Self.padding
        let symbolSize = symbol.intrinsicContentSize
        let symbolGap = Theme.Space.xSmall
        let maxText = max(0, area.width - pad.left - pad.right - symbolSize.width - symbolGap)
        let text = label.sizeThatFits(CGSize(width: maxText, height: .greatestFiniteMagnitude))
        let textSize = CGSize(width: min(ceil(text.width), maxText), height: ceil(text.height))
        let contentHeight = max(textSize.height, symbolSize.height)
        let size = CGSize(width: pad.left + symbolSize.width + symbolGap + textSize.width + pad.right,
                          height: pad.top + contentHeight + pad.bottom)
        frame = CGRect(x: area.midX - size.width / 2, y: area.minY,
                       width: size.width, height: size.height).integral
        layer.cornerRadius = size.height / 2

        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var cursor = rightToLeft ? size.width - pad.left : pad.left
        symbol.frame = CGRect(x: rightToLeft ? cursor - symbolSize.width : cursor, y: pad.top,
                              width: symbolSize.width, height: contentHeight)
        cursor += (rightToLeft ? -1 : 1) * (symbolSize.width + symbolGap)
        label.frame = CGRect(x: rightToLeft ? cursor - textSize.width : cursor,
                             y: pad.top + (contentHeight - textSize.height) / 2,
                             width: textSize.width, height: textSize.height)
    }
}
