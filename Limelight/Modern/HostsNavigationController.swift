//
//  HostsNavigationController.swift
//  Moonlight
//
//  The app's navigation stack: Computers at the root, a computer's Apps above it, and the stream
//  on top while one is running. A stream can start from either screen, and leaving it returns to
//  the screen it started from.
//

import UIKit

@objc(HostsNavigationController)
final class HostsNavigationController: UINavigationController {
    override func viewDidLoad() {
        super.viewDidLoad()
        navigationBar.prefersLargeTitles = true
        navigationBar.preservesSuperviewLayoutMargins = true
        // To know which way the device is held when a stream that turned the screen ends. This
        // stack lasts as long as the app, so it never stops.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
    }

    /// Whether the stream was on top the last time the stack changed
    private var wasShowingStream = false

    /// The Computers and Apps screens are the ones you browse; anything above them is the stream.
    private var isShowingStream: Bool {
        guard let top = topViewController else { return false }
        return !(top is AppsViewController) && top !== viewControllers.first
    }

    /// Browse in any orientation (upright too on a phone). The stream screen says what it needs:
    /// every orientation when its size follows the display, landscape at a fixed resolution.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if isShowingStream, let top = topViewController {
            return Self.declaresOrientations(top) ? top.supportedInterfaceOrientations : .landscape
        }
        return traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        if isShowingStream, let top = topViewController, Self.declaresOrientations(top) {
            return top.preferredInterfaceOrientationForPresentation
        }
        return super.preferredInterfaceOrientationForPresentation
    }

    /// Whether a stream screen says which orientations it supports. One that doesn't (as the
    /// stream screen didn't before Automatic resolution) streams in landscape, as the app always has.
    private static func declaresOrientations(_ controller: UIViewController) -> Bool {
        let getter = #selector(getter: UIViewController.supportedInterfaceOrientations)
        return type(of: controller).instanceMethod(for: getter) != UIViewController.instanceMethod(for: getter)
    }

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        // A stream that can't be shown the way the device is held: start turning now, while the
        // browsing screen (which allows every way) is still on top, so the stream screen appears
        // already on its side instead of laying out upright first.
        if !viewControllers.isEmpty, !(viewController is AppsViewController),
           let scene = view.window?.windowScene {
            let needs = Self.declaresOrientations(viewController) ? viewController.supportedInterfaceOrientations : .landscape
            if !needs.contains(Self.mask(for: scene.interfaceOrientation)) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: needs)) { _ in }
            }
        }
        super.pushViewController(viewController, animated: animated)
        updateOrientation()
    }

    override func popViewController(animated: Bool) -> UIViewController? {
        defer { updateOrientation() }
        return super.popViewController(animated: animated)
    }

    /// The stream screen leaves by popping to the root. Go back to the screen the stream was
    /// started from instead: a computer's apps, or the Computers screen for a desktop connected
    /// to from there.
    override func popToRootViewController(animated: Bool) -> [UIViewController]? {
        defer { updateOrientation() }
        if isShowingStream, viewControllers.count >= 2 {
            let origin = viewControllers[viewControllers.count - 2]
            return super.popToViewController(origin, animated: animated)
        }
        return super.popToRootViewController(animated: animated)
    }

    override func popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
        defer { updateOrientation() }
        return super.popToViewController(viewController, animated: animated)
    }

    // The stream screen replaces itself in place to start over (Retry, or reconnecting at a new size)
    override func setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        super.setViewControllers(viewControllers, animated: animated)
        updateOrientation()
    }

    private static func interfaceOrientation(for device: UIDeviceOrientation) -> UIInterfaceOrientation? {
        switch device {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        // The device turned left puts the interface's right side up, and the other way round
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default: return nil
        }
    }

    private static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .all
        }
    }

    /// Asks the system to apply what the top screen supports now. When the current orientation
    /// isn't one of them (a landscape-only stream entered from an upright phone), turn the screen
    /// as the stream appears rather than after it has laid out upright.
    private func updateOrientation() {
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = view.window?.windowScene else { return }
        let mask = supportedInterfaceOrientations
        let streaming = isShowingStream
        defer { wasShowingStream = streaming }

        if wasShowingStream && !streaming {
            // Back from a stream that turned the screen (a landscape-only stream entered from an
            // upright phone). Browsing follows the device again, so turn back to the way it's
            // held now rather than staying on its side until the device is turned.
            if let held = Self.interfaceOrientation(for: UIDevice.current.orientation),
               held != scene.interfaceOrientation, mask.contains(Self.mask(for: held)) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: Self.mask(for: held))) { _ in }
            }
            return
        }
        let allowed: Bool
        switch scene.interfaceOrientation {
        case .portrait: allowed = mask.contains(.portrait)
        case .portraitUpsideDown: allowed = mask.contains(.portraitUpsideDown)
        case .landscapeLeft: allowed = mask.contains(.landscapeLeft)
        case .landscapeRight: allowed = mask.contains(.landscapeRight)
        default: allowed = true
        }
        if !allowed {
            // If the system declines, the stream still runs; it just starts the way the device is held.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}
