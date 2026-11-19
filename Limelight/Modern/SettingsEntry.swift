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
    /// A view controller showing Settings, ready to present as a sheet.
    @objc static func makeViewController() -> UIViewController {
        // Placeholder until the Settings screen is built.
        let controller = UIHostingController(rootView: Text("Settings").padding())
        controller.modalPresentationStyle = .formSheet
        return controller
    }
}
