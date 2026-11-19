//
//  AutoStreamSize.swift
//  Moonlight
//
//  The "Automatic" choices for resolution and frame rate: the stream is sized to the part of
//  this device's display the picture will fill, at the display's fastest refresh rate.
//
//  Stored settings mark Automatic with zero: a width and height of 0, or a frame rate of 0.
//  Whoever starts a stream resolves those here just before it starts.
//

import UIKit

/// User defaults shared by the Settings screen, the Computers screen, and the stream screen.
@objc(StreamPreferenceKeys)
final class StreamPreferenceKeys: NSObject {
    /// Where the host keys go: "bars", "bottom", or "side". Unset means bottom on iPad, bars on iPhone.
    @objc static let hostKeysPlacement = "hostKeysPlacement"
    /// Bool. The host keys are hidden; the picture gets their space.
    @objc static let hostKeysHidden = "hostKeysHidden"
    /// What tapping a computer does: "apps" (show its apps, the default) or "desktop" (connect to its desktop).
    @objc static let computerTapAction = "computerTapAction"
}

@objc(AutoStreamSize)
final class AutoStreamSize: NSObject {
    /// The thickness of a bar kept free for the host keys: a 44-point key and a 6-point gap.
    @objc static let hostKeyBar: CGFloat = 50

    /// Whether a stored width and height mean Automatic.
    @objc static func isAutomatic(width: Int, height: Int) -> Bool {
        width == 0 || height == 0
    }

    /// The frame rate to stream at: the stored one, or the display's fastest when it is 0.
    @objc static func frameRate(stored: Int, screen: UIScreen) -> Int {
        stored > 0 ? stored : max(30, screen.maximumFramesPerSecond)
    }

    /// The host keys' placement, with the default for this kind of device.
    @objc static func hostKeysPlacement() -> String {
        let saved = UserDefaults.standard.string(forKey: StreamPreferenceKeys.hostKeysPlacement)
        if let saved, ["bars", "bottom", "side"].contains(saved) {
            return saved
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? "bottom" : "bars"
    }

    /// Whether a stream to this host shows host keys: the host says what system it runs, and the
    /// keys aren't hidden.
    @objc static func showsHostKeys(hostPlatform: String?) -> Bool {
        guard let hostPlatform, ["macos", "windows"].contains(hostPlatform) else { return false }
        return !UserDefaults.standard.bool(forKey: StreamPreferenceKeys.hostKeysHidden)
    }

    /// The size in pixels of the area the picture fills on this window when streaming in
    /// landscape: the window, less a bar for the host keys when they have one, and on a phone
    /// less the strips beside the picture that the Dynamic Island and rounded corners cut into.
    /// Both dimensions are even, as video encoders need.
    @objc static func pixelSize(window: UIWindow, hostPlatform: String?) -> CGSize {
        let bounds = window.bounds
        // Streams run in landscape, but the window may be upright when this is asked.
        var width = max(bounds.width, bounds.height)
        var height = min(bounds.width, bounds.height)
        let insets = window.safeAreaInsets
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let upright = bounds.height > bounds.width

        // The insets a landscape window has. A phone held upright reports its sensor housing at
        // the top; on its side that inset is on both sides, and the home indicator's is 21 points.
        let sideInset: CGFloat
        let bottomInset: CGFloat
        if isPhone && upright {
            sideInset = insets.top
            bottomInset = insets.bottom > 0 ? 21 : 0
        } else {
            sideInset = max(insets.left, insets.right)
            bottomInset = insets.bottom
        }

        let keys = showsHostKeys(hostPlatform: hostPlatform)
        let placement = hostKeysPlacement()
        if keys && placement == "bottom" {
            height -= hostKeyBar + bottomInset
            if isPhone {
                width -= sideInset * 2
            }
        } else if keys && placement == "side" {
            width -= hostKeyBar + sideInset
            if isPhone {
                width -= sideInset
            }
        } else if isPhone {
            // The strips beside the picture, which also hold the host keys when they are shown.
            width -= sideInset * 2
        }

        let scale = window.screen.scale
        func even(_ points: CGFloat) -> CGFloat {
            let pixels = Int((points * scale).rounded(.down))
            return CGFloat(max(2, pixels - pixels % 2))
        }
        return CGSize(width: even(width), height: even(height))
    }
}
