//
//  SettingsEntry.swift
//  Moonlight
//
//  The one way into the Settings screen, so the Computers screen doesn't need to know how
//  Settings is built.
//

import SwiftUI
import UIKit

@objc(ModernSettings)
final class ModernSettings: NSObject {
    /// A view controller showing Settings, ready to present as a sheet (a form sheet on iPad).
    @objc static func makeViewController() -> UIViewController {
        makeViewController(scrolledTo: nil)
    }

    private static func makeViewController(scrolledTo section: SettingsSection?) -> UIViewController {
        let controller = UIHostingController(rootView: SettingsView(initialSection: section))
        controller.modalPresentationStyle = UIDevice.current.userInterfaceIdiom == .pad ? .formSheet : .pageSheet
        return controller
    }

    private static var launchObserver: NSObjectProtocol?

    /// For checking the screen in debug builds: with the launch argument
    /// `-MLShowModernSettings YES`, presents Settings as soon as the first scene is active.
    /// `-MLModernSettingsSection audio` (or video, touch, controllers, advanced) scrolls it to a
    /// section. Only AppDelegate's `#if DEBUG` block calls this. (Swift code can't use `#if DEBUG`
    /// here yet, because the target doesn't set DEBUG in SWIFT_ACTIVE_COMPILATION_CONDITIONS.)
    @objc static func presentAtLaunchIfRequested() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "MLShowModernSettings") else { return }
        let section = defaults.string(forKey: "MLModernSettingsSection").flatMap(SettingsSection.init(rawValue:))
        launchObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { notification in
            MainActor.assumeIsolated {
                guard let scene = notification.object as? UIWindowScene,
                      var top = scene.windows.first?.rootViewController else { return }
                if let launchObserver {
                    NotificationCenter.default.removeObserver(launchObserver)
                }
                launchObserver = nil
                while let presented = top.presentedViewController {
                    top = presented
                }
                top.present(makeViewController(scrolledTo: section), animated: false)
            }
        }
    }
}
