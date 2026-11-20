//
//  HostsCell.swift
//  Moonlight
//
//  A card on the Computers screen: the computer's name, and its state as a symbol and in words.
//

import UIKit

/// What a card says about a computer. The words always go with the symbol, so the state never
/// depends on color alone.
enum HostCardStatus: Equatable {
    case online
    case notPaired
    case offline
    case checking

    init(host: TemporaryHost) {
        switch host.state {
        case .online:
            switch host.pairState {
            case .paired: self = .online
            case .unpaired: self = .notPaired
            default: self = .checking
            }
        case .offline:
            self = .offline
        default:
            self = .checking
        }
    }

    var title: String {
        switch self {
        case .online: return "Online"
        case .notPaired: return "Not paired"
        case .offline: return "Offline"
        case .checking: return "Checking…"
        }
    }

    /// What tapping the card does, for VoiceOver.
    func hint(tapAction: HostCardAction) -> String {
        switch self {
        case .online: return tapAction.hint
        case .notPaired: return "Starts pairing."
        case .offline: return "Shows ways to wake it or get help."
        case .checking: return "Connects when Moonlight knows its state."
        }
    }

    /// nil while checking, which shows a spinner instead.
    var symbolName: String? {
        switch self {
        case .online: return "checkmark.circle.fill"
        case .notPaired: return "lock.fill"
        case .offline: return "moon.zzz.fill"
        case .checking: return nil
        }
    }

    /// Tints the chip behind the words. The words and symbol themselves use the label color, so
    /// they keep their contrast on any tint.
    var chipColor: UIColor {
        switch self {
        case .online: return .mlOnline
        case .notPaired: return .mlAttention
        case .offline, .checking: return .systemGray
        }
    }
}

/// What an online, paired computer is running, if anything.
enum HostRunningApp {
    /// The app's name, an empty string when something is running but its name isn't known yet,
    /// or nil when nothing is running.
    static func name(on host: TemporaryHost) -> String? {
        guard HostCardStatus(host: host) == .online, let current = host.currentGame, current != "0" else { return nil }
        let apps = host.appList as? Set<TemporaryApp> ?? []
        return apps.first { $0.id == current }?.name ?? ""
    }

    /// The card's status words while something runs.
    static func statusTitle(_ name: String) -> String {
        name.isEmpty ? "Running" : "Running \(name)"
    }
}

/// The two things an online, paired computer's card can do. One is what a tap does (the user
/// default `computerTapAction`); the other is the card's button.
@objc(HostCardAction)
enum HostCardAction: Int {
    case apps
    case desktop

    /// The tap action the user chose; apps unless they chose the desktop.
    static var tapAction: HostCardAction {
        UserDefaults.standard.string(forKey: StreamPreferenceKeys.computerTapAction) == "desktop" ? .desktop : .apps
    }

    var other: HostCardAction { self == .apps ? .desktop : .apps }

    /// The button's words, short enough for a card.
    var buttonTitle: String {
        switch self {
        case .apps: return "Apps"
        case .desktop: return "Desktop"
        }
    }

    /// The full name, for menus and VoiceOver.
    var title: String {
        switch self {
        case .apps: return "Show Apps"
        case .desktop: return "Connect to Desktop"
        }
    }

    var symbolName: String {
        switch self {
        case .apps: return "square.grid.2x2"
        case .desktop: return "display"
        }
    }

    var hint: String {
        switch self {
        case .apps: return "Shows its apps."
        case .desktop: return "Connects to its desktop."
        }
    }
}

/// The tap action, for Objective-C.
@objc(HostCardActions)
final class HostCardActions: NSObject {
    @objc static var tapActionIsDesktop: Bool { HostCardAction.tapAction == .desktop }
}

final class HostCell: UICollectionViewCell {
    static let reuseIdentifier = "HostCell"

    private static let padding = Theme.Space.large
    private static let gap = Theme.Space.small
    private static let chipInsets = NSDirectionalEdgeInsets(top: Theme.Space.xSmall, leading: Theme.Space.small,
                                                             bottom: Theme.Space.xSmall, trailing: Theme.Space.small + 2)
    private static let spinnerSize: CGFloat = 20

    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let chip = UIView()
    private let statusSymbol = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private var status: HostCardStatus = .checking
    /// The card's button: whichever of Apps and Desktop a tap doesn't do. Shown only for online,
    /// paired computers.
    private let actionButton = UIButton(type: .system)
    private var buttonAction: HostCardAction?
    private var chipAtBottom: NSLayoutConstraint!
    private var chipAboveButton: NSLayoutConstraint!
    /// Called when the card's button is used, by touch or by VoiceOver.
    var onAction: ((HostCardAction, UIView) -> Void)?
    /// Quits what the computer is running. In the card's top corner, only while something runs.
    private let quitButton = UIButton(type: .system)
    /// Called when Quit is used, by touch or by VoiceOver.
    var onQuit: ((UIView) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        iconView.image = UIImage(systemName: "desktopcomputer")
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .largeTitle)
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .vertical)

        nameLabel.font = .preferredFont(forTextStyle: .headline)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail
        // Keep the name at its own height under the icon; spare room goes above the chip
        nameLabel.setContentHuggingPriority(.required, for: .vertical)
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .label
        statusLabel.numberOfLines = 1

        statusSymbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        statusSymbol.tintColor = .label
        statusSymbol.contentMode = .scaleAspectFit
        spinner.hidesWhenStopped = true
        spinner.color = .label

        let chipStack = UIStackView(arrangedSubviews: [statusSymbol, spinner, statusLabel])
        chipStack.axis = .horizontal
        chipStack.alignment = .center
        chipStack.spacing = Theme.Space.xSmall
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(chipStack)
        chip.layer.cornerCurve = .continuous

        var buttonConfig = UIButton.Configuration.gray()
        buttonConfig.baseForegroundColor = .label
        buttonConfig.imagePadding = Theme.Space.small
        buttonConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .subheadline)
        buttonConfig.cornerStyle = .medium
        buttonConfig.titleLineBreakMode = .byTruncatingTail
        buttonConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        actionButton.configuration = buttonConfig
        actionButton.addAction(UIAction { [weak self] _ in
            guard let self, let action = self.buttonAction else { return }
            self.onAction?(action, self)
        }, for: .primaryActionTriggered)
        actionButton.isHidden = true

        var quitConfig = UIButton.Configuration.gray()
        quitConfig.title = "Quit"
        quitConfig.image = UIImage(systemName: "stop.fill")
        quitConfig.baseForegroundColor = .label
        quitConfig.imagePadding = Theme.Space.xSmall
        quitConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1)
        quitConfig.cornerStyle = .capsule
        quitConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        quitButton.configuration = quitConfig
        quitButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onQuit?(self)
        }, for: .primaryActionTriggered)
        quitButton.isHidden = true
        quitButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [iconView, nameLabel, chip, actionButton, quitButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }

        let pad = Self.padding
        let insets = Self.chipInsets
        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: pad),
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: pad),

            quitButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            quitButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -pad),
            quitButton.leadingAnchor.constraint(greaterThanOrEqualTo: iconView.trailingAnchor, constant: Self.gap),
            quitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
            quitButton.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),

            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: Self.gap),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: pad),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -pad),

            chip.topAnchor.constraint(greaterThanOrEqualTo: nameLabel.bottomAnchor, constant: Self.gap),
            chip.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: pad),
            chip.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -pad),

            actionButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: pad),
            actionButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -pad),
            actionButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -pad),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),

            chipStack.topAnchor.constraint(equalTo: chip.topAnchor, constant: insets.top),
            chipStack.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -insets.bottom),
            chipStack.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: insets.leading),
            chipStack.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -insets.trailing),
            // Every chip is as tall as the spinner, so chips line up across a row
            chipStack.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.spinnerSize),
            spinner.widthAnchor.constraint(equalToConstant: Self.spinnerSize),
            spinner.heightAnchor.constraint(equalToConstant: Self.spinnerSize),
        ])

        chipAtBottom = chip.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -pad)
        chipAboveButton = chip.bottomAnchor.constraint(equalTo: actionButton.topAnchor, constant: -Self.gap)
        chipAtBottom.isActive = true

        isAccessibilityElement = true
        accessibilityTraits = .button
        hoverStyle = UIHoverStyle(shape: .rect(cornerRadius: Theme.Radius.card))

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitVerticalSizeClass.self]) { (cell: HostCell, _: UITraitCollection) in
            cell.nameLabel.numberOfLines = Self.nameLines(for: cell.traitCollection)
        }
        nameLabel.numberOfLines = Self.nameLines(for: traitCollection)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        // A cell resized while off screen (such as after turning the device under the Apps
        // screen) can keep the name's one-line size from its old width; wrap at the new one.
        nameLabel.preferredMaxLayoutWidth = max(0, contentView.bounds.width - Self.padding * 2)
        super.layoutSubviews()
        chip.layer.cornerRadius = chip.bounds.height / 2
    }

    /// Shows the computer. `tapAction` is what tapping an online, paired card does; its button
    /// offers the other action.
    func configure(with host: TemporaryHost, tapAction: HostCardAction) {
        status = HostCardStatus(host: host)
        nameLabel.numberOfLines = Self.nameLines(for: traitCollection)
        nameLabel.text = host.name
        let running = HostRunningApp.name(on: host)
        statusLabel.text = running.map(HostRunningApp.statusTitle) ?? status.title
        quitButton.isHidden = running == nil
        let quitTitle = (running ?? "").isEmpty ? "Quit Running App" : "Quit \(running ?? "")"
        quitButton.accessibilityLabel = quitTitle

        if let symbol = status.symbolName {
            statusSymbol.image = UIImage(systemName: symbol)
            statusSymbol.isHidden = false
            spinner.stopAnimating()
        } else {
            statusSymbol.isHidden = true
            spinner.startAnimating()
        }
        chip.backgroundColor = status.chipColor.withAlphaComponent(0.2)

        // Offline computers drop the card's fill and keep an outline, so they read as dimmed while
        // their words keep full contrast. The icon fades only partway: secondaryLabel measured
        // 3.3:1 on the light background, and this stays above 4.5:1 in both appearances.
        iconView.tintColor = status == .offline ? UIColor.label.withAlphaComponent(0.7) : .label

        accessibilityLabel = host.name
        accessibilityValue = statusLabel.text
        accessibilityHint = status.hint(tapAction: tapAction)

        // Online, paired computers offer both actions: the tap does one, the button the other
        let action: HostCardAction? = status == .online ? tapAction.other : nil
        buttonAction = action
        if let action {
            var config = actionButton.configuration
            config?.title = action.buttonTitle
            config?.image = UIImage(systemName: action.symbolName)
            actionButton.configuration = config
            actionButton.accessibilityLabel = action.title
            actionButton.isHidden = false
            chipAtBottom.isActive = false
            chipAboveButton.isActive = true
            // The card is one VoiceOver element, so its button is one of its actions
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
                guard let self else { return false }
                self.onAction?(action, self)
                return true
            }]
        } else {
            actionButton.isHidden = true
            chipAboveButton.isActive = false
            chipAtBottom.isActive = true
            accessibilityCustomActions = nil
        }
        if running != nil {
            accessibilityCustomActions = (accessibilityCustomActions ?? []) + [UIAccessibilityCustomAction(name: quitTitle) { [weak self] _ in
                guard let self else { return false }
                self.onQuit?(self)
                return true
            }]
        }
        setNeedsUpdateConfiguration()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        background.cornerRadius = Theme.Radius.card
        if status == .offline {
            background.backgroundColor = .clear
            background.strokeColor = .separator
            background.strokeWidth = 1
        } else {
            background.backgroundColor = .mlCard
        }
        if state.isHighlighted || state.isSelected {
            background.backgroundColor = .systemFill
        }
        backgroundConfiguration = background
    }

    private static func nameLines(for traits: UITraitCollection) -> Int {
        if traits.preferredContentSizeCategory.isAccessibilityCategory {
            return 3
        }
        // A phone on its side is short, and its cards are wide: one line, so more rows show
        return traits.verticalSizeClass == .compact ? 1 : 2
    }

    /// The card's height at a width, sized for the longest name it shows so a row of cards lines up.
    static func height(for traits: UITraitCollection, withButton: Bool) -> CGFloat {
        let icon = UIFont.preferredFont(forTextStyle: .largeTitle, compatibleWith: traits).lineHeight
        let name = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits).lineHeight
            * CGFloat(nameLines(for: traits))
        let status = max(UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).lineHeight, spinnerSize)
        let chip = status + chipInsets.top + chipInsets.bottom
        // A few points spare so rounding in the symbol and label sizes never squeezes the name
        var height = padding * 2 + icon + gap + name + gap + chip + Theme.Space.small
        if withButton {
            let title = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight
            // The button's own insets are about 7 points above and below its title
            height += gap + max(Theme.minimumTarget, title + 14)
        }
        return ceil(height)
    }
}
