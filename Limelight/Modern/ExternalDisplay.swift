//
//  ExternalDisplay.swift
//  Moonlight
//
//  A display connected to the iPhone or iPad by cable or AirPlay. While a stream is running, its
//  picture goes there, full screen, and this device keeps the touch surface and the host keys.
//  When no stream is running the app shows nothing there, so the system keeps mirroring.
//
//  This covers a display the system mirrors to. An iPad that extends its desktop to a display
//  (Stage Manager) moves the app's own window there instead, and the stream follows that
//  window's size like any other resize.
//

import UIKit

@objc(ExternalDisplay)
final class ExternalDisplay: NSObject {
    /// Posted on the main queue when a display is connected or disconnected.
    @objc static let didChangeNotification = Notification.Name("ExternalDisplayDidChangeNotification")

    private static weak var scene: UIWindowScene?
    private static var window: UIWindow?

    /// Whether a display is connected that the picture can go to.
    @objc static var isConnected: Bool {
        scene != nil
    }

    /// The display's size in pixels, with both dimensions even as video encoders need. Zero when
    /// none is connected.
    @objc static var pixelSize: CGSize {
        guard let screen = scene?.screen else { return .zero }
        func even(_ points: CGFloat) -> CGFloat {
            let pixels = Int((points * screen.scale).rounded(.down))
            return CGFloat(max(2, pixels - pixels % 2))
        }
        return CGSize(width: even(screen.bounds.width), height: even(screen.bounds.height))
    }

    /// The display's fastest refresh rate, or 0 when none is connected.
    @objc static var frameRate: Int {
        guard let screen = scene?.screen else { return 0 }
        return max(30, screen.maximumFramesPerSecond)
    }

    /// The view on the display that the picture's layers go in, filling it. Shows the app's
    /// window there, which ends the system's mirroring until `hide()`. Nil when no display is
    /// connected.
    @objc static func pictureView() -> UIView? {
        guard let scene else { return nil }
        if window == nil {
            let controller = UIViewController()
            controller.view.backgroundColor = .black
            let made = UIWindow(windowScene: scene)
            made.rootViewController = controller
            made.isHidden = false
            window = made
        }
        return window?.rootViewController?.view
    }

    /// Takes the app's window off the display, with any picture in it.
    @objc static func hide() {
        window?.isHidden = true
        window = nil
    }

    fileprivate static func connected(_ connecting: UIWindowScene) {
        scene = connecting
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    fileprivate static func disconnected(_ disconnecting: UIWindowScene) {
        guard scene === disconnecting || scene == nil else { return }
        hide()
        scene = nil
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

/// The scene the system makes for a connected display. `AppDelegate` names this class for scenes
/// with the external display role.
@objc(ExternalDisplaySceneDelegate)
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        ExternalDisplay.connected(windowScene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        ExternalDisplay.disconnected(windowScene)
    }
}

/// Shown on this device while the picture is on a connected display, so a dark screen isn't
/// mistaken for a stream that stopped.
@objc(ExternalDisplayNotice)
final class ExternalDisplayNotice: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        let image = UIImageView(image: UIImage(systemName: "tv"))
        image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .largeTitle)
        image.tintColor = .white
        image.contentMode = .scaleAspectFit

        let title = UILabel()
        title.text = "Showing on the connected display"
        title.font = .preferredFont(forTextStyle: .headline)

        let detail = UILabel()
        detail.text = "Touch here to control the computer."
        detail.font = .preferredFont(forTextStyle: .subheadline)

        for label in [title, detail] {
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .white
            label.numberOfLines = 0
            label.textAlignment = .center
        }

        let stack = UIStackView(arrangedSubviews: [image, title, detail])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        isAccessibilityElement = true
        accessibilityLabel = "Showing on the connected display. Touch here to control the computer."
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }
}
