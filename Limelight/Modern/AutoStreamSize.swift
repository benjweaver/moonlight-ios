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
    /// Bool. The bitrate was set by hand with the slider. Unset, the bitrate is automatic: the
    /// one suggested for the size and frame rate a stream really has.
    @objc static let bitrateManual = "streamBitrateManual"
    /// Bool. A stream doesn't show its hints as it starts (how to end it, how to show the keyboard).
    @objc static let hintsHidden = "streamHintsHidden"
    /// Bool. The stream stays on its side however the device is held (the Rotation Lock key).
    @objc static let landscapeLock = "streamLandscapeLock"
}

@objc(AutoStreamSize)
final class AutoStreamSize: NSObject {
    /// The thickness of a bar kept free for the host keys: a 44-point key and a 6-point gap.
    @objc static let hostKeyBar: CGFloat = 50

    /// The shortest strip beside the picture that can hold a 44-point host key.
    @objc static let minimumKeyStrip: CGFloat = 44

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

    /// Whether a stream to this host offers host keys at all: macOS and Windows do, unreported hosts
    /// default to Windows host keys, and explicit Linux hosts get none.
    @objc static func hostHasKeys(hostPlatform: String?) -> Bool {
        guard let trimmed = hostPlatform?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return true
        }
        let normalized = trimmed.lowercased()
        return normalized == "macos" || normalized == "windows"
    }

    /// Whether a stream to this host shows host keys: the host offers them, and they aren't hidden.
    @objc static func showsHostKeys(hostPlatform: String?) -> Bool {
        guard hostHasKeys(hostPlatform: hostPlatform) else { return false }
        return !UserDefaults.standard.bool(forKey: StreamPreferenceKeys.hostKeysHidden)
    }

    /// How far the picture stays in from each edge of the stream screen: clear of the Dynamic
    /// Island and rounded corners on a phone, and of a bar kept free for the host keys. The
    /// stream screen lays the picture out inside these, and Automatic sizes the stream to what
    /// is left, so the two always agree. It works for either orientation:
    ///
    /// - A phone on its side keeps the strips at both ends free (the island is in one of them);
    ///   with the keys "in the black bars", those strips are where the keys go.
    /// - A phone held upright is the same picture turned: it keeps a strip at the top (the island
    ///   is in it) and one as tall at the bottom, and keys "in the black bars" go in those. So
    ///   the stream is the same size both ways, with its width and height swapped. A phone with
    ///   no island or notch has no strip tall enough, and gets a bar along the bottom instead.
    /// - "Bar along the bottom" and "Bar down the side" add a bar on that edge on any device.
    @objc static func pictureInsets(viewSize: CGSize, safeArea: UIEdgeInsets, hostPlatform: String?) -> UIEdgeInsets {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let upright = viewSize.height > viewSize.width
        let keys = showsHostKeys(hostPlatform: hostPlatform)
        let placement = hostKeysPlacement()
        var insets = UIEdgeInsets.zero

        let uprightStrips = isPhone && upright && safeArea.top >= minimumKeyStrip
        if uprightStrips {
            insets.top = safeArea.top
            insets.bottom = safeArea.top
        } else if isPhone && upright {
            insets.top = safeArea.top
        } else if isPhone {
            let side = max(safeArea.left, safeArea.right)
            insets.left = side
            insets.right = side
        }

        if keys {
            if placement == "bottom" || (placement == "bars" && isPhone && upright && !uprightStrips) {
                insets.bottom = max(insets.bottom, hostKeyBar + safeArea.bottom)
            } else if placement == "side" {
                insets.right = max(insets.right, safeArea.right) + hostKeyBar
            }
        }
        return insets
    }

    /// The size in pixels of the picture's area on a stream screen of this size. Both
    /// dimensions are even, as video encoders need.
    @objc static func pixelSize(viewSize: CGSize, safeArea: UIEdgeInsets, scale: CGFloat, hostPlatform: String?) -> CGSize {
        let insets = pictureInsets(viewSize: viewSize, safeArea: safeArea, hostPlatform: hostPlatform)
        func even(_ points: CGFloat) -> CGFloat {
            let pixels = Int((points * scale).rounded(.down))
            return CGFloat(max(2, pixels - pixels % 2))
        }
        return CGSize(width: even(viewSize.width - insets.left - insets.right),
                      height: even(viewSize.height - insets.top - insets.bottom))
    }

    /// The same, for a window as it is now or turned to landscape when Rotation Lock is enabled.
    @objc static func pixelSize(window: UIWindow, hostPlatform: String?, landscape: Bool) -> CGSize {
        var size = window.bounds.size
        var safe = window.safeAreaInsets
        if landscape && size.height > size.width {
            size = CGSize(width: size.height, height: size.width)
            if UIDevice.current.userInterfaceIdiom == .phone {
                let side = safe.top
                let bottom: CGFloat = safe.bottom > 0 ? 21 : 0
                safe = UIEdgeInsets(top: 0, left: side, bottom: bottom, right: side)
            } else {
                safe = UIEdgeInsets(top: 0, left: 0, bottom: safe.bottom, right: 0)
            }
        }
        return pixelSize(viewSize: size, safeArea: safe,
                         scale: window.screen.scale, hostPlatform: hostPlatform)
    }

    /// The same, for a window as it is now: upright or on its side, whichever way it is held.
    @objc static func pixelSize(window: UIWindow, hostPlatform: String?) -> CGSize {
        pixelSize(window: window, hostPlatform: hostPlatform, landscape: false)
    }
}
