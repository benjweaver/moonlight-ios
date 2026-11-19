//
//  HostsNavigationController.swift
//  Moonlight
//
//  The app's navigation stack: Computers at the root, a computer's Apps above it, and the stream
//  on top while one is running.
//

import UIKit

@objc(HostsNavigationController)
final class HostsNavigationController: UINavigationController {
    override func viewDidLoad() {
        super.viewDidLoad()
        navigationBar.prefersLargeTitles = true
        navigationBar.preservesSuperviewLayoutMargins = true
    }

    /// The Computers and Apps screens are the ones you browse; anything above them is the stream.
    private var isShowingStream: Bool {
        guard let top = topViewController else { return false }
        return !(top is AppsViewController) && top !== viewControllers.first
    }

    // Browse in any orientation; stream in landscape, as the app always has.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if isShowingStream {
            return .landscape
        }
        return traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        super.pushViewController(viewController, animated: animated)
        updateOrientation()
    }

    override func popViewController(animated: Bool) -> UIViewController? {
        defer { updateOrientation() }
        return super.popViewController(animated: animated)
    }

    /// The stream screen leaves by popping to the root. When it was started from a computer's apps,
    /// go back to those apps instead, the way the old single screen kept them showing.
    override func popToRootViewController(animated: Bool) -> [UIViewController]? {
        defer { updateOrientation() }
        if let apps = viewControllers.last(where: { $0 is AppsViewController }), apps !== topViewController {
            return super.popToViewController(apps, animated: animated)
        }
        return super.popToRootViewController(animated: animated)
    }

    override func popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
        defer { updateOrientation() }
        return super.popToViewController(viewController, animated: animated)
    }

    private func updateOrientation() {
        setNeedsUpdateOfSupportedInterfaceOrientations()
        if isShowingStream, let scene = view.window?.windowScene, scene.interfaceOrientation.isPortrait {
            // If the system declines, the stream still runs; it just starts upright.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        }
    }
}
