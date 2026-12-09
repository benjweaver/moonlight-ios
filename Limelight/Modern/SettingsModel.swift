//
//  SettingsModel.swift
//  Moonlight
//
//  The settings the Settings screen edits, read from and saved to the same Core Data record the
//  old SettingsViewController used (through DataManager), plus the settings kept in user
//  defaults (StreamPreferenceKeys: host keys placement, whether they're hidden, and what tapping a
//  computer does). The choices, defaults, and device checks here follow SettingsViewController.m,
//  so either screen reads what the other wrote. Automatic resolution and frame rate are stored as
//  zeros and resolved through AutoStreamSize (see AutoStreamSize.swift).
//

import AVFoundation
import Observation
import SwiftUI
import UIKit
import VideoToolbox

// MARK: - Choices

/// The codec preference, stored as the raw values of TemporarySettings' CODEC_PREF_* enum.
enum CodecPreference: UInt32, CaseIterable, Identifiable {
    case automatic = 0
    case h264 = 1
    case hevc = 2
    case av1 = 3

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        case .av1: return "AV1"
        }
    }
}

/// On-screen controls, stored as OnScreenControlsLevel (Off, Auto, Simple, Full).
enum OnScreenControlsChoice: Int, CaseIterable, Identifiable {
    case off = 0
    case automatic = 1
    case simple = 2
    case full = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .automatic: return "Automatic"
        case .simple: return "Simple"
        case .full: return "Full"
        }
    }
}

/// Three-finger swipe shortcuts, stored as 0 (off), 1 (Mac host), or 2 (Windows host).
enum SwipeGesturesChoice: Int, CaseIterable, Identifiable {
    case off = 0
    case mac = 1
    case windows = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .mac: return "Mac computer"
        case .windows: return "Windows computer"
        }
    }
}

/// Audio channels, stored as the channel count the stream asks for (the stream lowers it to
/// what the output can play).
enum AudioChoice: Int, CaseIterable, Identifiable {
    case stereo = 2
    case surround51 = 6
    case surround71 = 8

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .stereo: return "Stereo"
        case .surround51: return "5.1 surround"
        case .surround71: return "7.1 surround"
        }
    }
}

/// Where the stream screen puts the host keys, stored in user defaults
/// (StreamPreferenceKeys.hostKeysPlacement) as these strings.
enum HostKeysPlacement: String, CaseIterable, Identifiable {
    case bars
    case bottom
    case side

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bars: return "In the black bars"
        case .bottom: return "Bar along the bottom"
        case .side: return "Bar down the side"
        }
    }

    /// The saved placement, or this kind of device's default, as the stream screen reads it.
    static var current: HostKeysPlacement {
        HostKeysPlacement(rawValue: AutoStreamSize.hostKeysPlacement()) ?? .bars
    }
}

/// What a plain tap on a computer does, stored in user defaults
/// (StreamPreferenceKeys.computerTapAction) as these strings.
enum ComputerTapAction: String, CaseIterable, Identifiable {
    case apps
    case desktop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apps: return "Shows its apps"
        case .desktop: return "Connects to its desktop"
        }
    }

    /// The saved choice; showing the apps when nothing (or something unknown) is saved.
    static var current: ComputerTapAction {
        UserDefaults.standard.string(forKey: StreamPreferenceKeys.computerTapAction)
            .flatMap(ComputerTapAction.init(rawValue:)) ?? .apps
    }
}

/// The resolution choices: Automatic, then the old screen's choices in its order.
enum ResolutionChoice: Int, CaseIterable, Identifiable {
    case automatic, p360, p720, p1080, p2160, safeArea, full, custom

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .p360: return "360p"
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .p2160: return "4K"
        case .safeArea: return "Safe area"
        case .full: return "Full screen"
        case .custom: return "Custom"
        }
    }
}

/// A stream size in pixels.
struct PixelSize: Equatable {
    var width: Int
    var height: Int

    static let zero = PixelSize(width: 0, height: 0)

    /// "1920 × 1080", or an empty string for no size.
    var text: String {
        self == .zero ? "" : "\(width) × \(height)"
    }

    /// "1920 by 1080 pixels", for VoiceOver.
    var spokenText: String {
        self == .zero ? "Not set" : "\(width) by \(height) pixels"
    }
}

// MARK: - What this device can do

/// The device checks the old screen made, in one place.
enum DeviceCapabilities {
    static var hevcDecode: Bool { VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) }
    static var av1Decode: Bool { VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) }

    /// HDR needs HEVC decoding (for HEVC Main10) and a display that can show HDR10.
    static var hdr: Bool { hevcDecode && AVPlayer.eligibleForHDRPlayback }

    /// 4K is offered only on "recent" devices, judged by HEVC decoding (A9 or later).
    static var fourK: Bool { hevcDecode }

    /// The largest custom width or height: the HEVC maximum, or the H.264 one without it.
    static var maximumDimension: Int { hevcDecode ? 8192 : 4096 }
    static let minimumDimension = 256

    /// The app's main window, which the old screen measured for Safe Area and Full, and which
    /// Automatic is worked out for.
    @MainActor static var mainWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first
    }

    /// 120 FPS is offered only on a display that refreshes faster than about 60 Hz.
    @MainActor static var highFrameRate: Bool {
        (mainWindow?.windowScene?.screen.maximumFramesPerSecond ?? 60) > 62
    }

    /// The frame rate Automatic stands for: the display's fastest.
    @MainActor static var automaticFrameRate: Int {
        guard let screen = mainWindow?.windowScene?.screen else { return 60 }
        return AutoStreamSize.frameRate(stored: 0, screen: screen)
    }

    /// The size Automatic stands for on this window as it is held now, for a host that does or
    /// doesn't offer host keys. Settings has no host at hand, so it previews with a Mac ("macos"),
    /// which offers them.
    @MainActor static func automaticSize(hostOffersKeys: Bool) -> PixelSize {
        guard let window = mainWindow else { return .zero }
        let size = AutoStreamSize.pixelSize(window: window, hostPlatform: hostOffersKeys ? "macos" : "linux")
        return PixelSize(width: Int(size.width), height: Int(size.height))
    }
}

// MARK: - Bitrate

enum Bitrate {
    /// The slider's notches, in kilobits per second. The steps are finer at the low end.
    static let table: [Int] = [
        500, 1000, 1500, 2000, 2500, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000,
        12000, 15000, 18000, 20000, 30000, 40000, 50000, 60000, 70000, 80000, 100000,
        120000, 150000,
    ]

    /// The notch for a bitrate: the first one at or above it, or the last.
    static func index(for bitrate: Int) -> Int {
        table.firstIndex { bitrate <= $0 } ?? table.count - 1
    }

    /// "10 Mbps", "1.5 Mbps".
    static func text(_ kbps: Int) -> String {
        let mbps = Double(kbps) / 1000
        return mbps.formatted(.number.precision(.fractionLength(0...1))) + " Mbps"
    }

    /// "10 megabits per second", for VoiceOver.
    static func spokenText(_ kbps: Int) -> String {
        let mbps = Double(kbps) / 1000
        return mbps.formatted(.number.precision(.fractionLength(0...1))) + " megabits per second"
    }

    /// The bitrate Moonlight suggests for a size and frame rate, from Moonlight Qt (and the
    /// Shield's values before it): a factor interpolated from the pixel count, times the frame
    /// rate (growing more slowly above 60 FPS), capped at 100 Mbps.
    ///
    /// Only the pixel count matters, so any size works, upright or on its side: a count between
    /// two rows is interpolated between them, one below the smallest row gets its factor, and one
    /// above the largest gets the largest's.
    ///
    /// The size and rate must be real ones, with Automatic already resolved. Zeros (or anything
    /// else that isn't positive) get the suggestion for 1280 × 720 at 60 FPS rather than a
    /// meaningless number.
    static func suggested(width: Int, height: Int, fps: Int) -> Int {
        guard width > 0, height > 0, fps > 0 else {
            return suggested(width: 1280, height: 720, fps: 60)
        }
        let frameRateFactor = (fps <= 60 ? Float(fps) : sqrtf(Float(fps) / 60) * 60) / 30

        let resTable: [(pixels: Int, factor: Float)] = [
            (640 * 360, 1),
            (854 * 480, 2),
            (1280 * 720, 5),
            (1920 * 1080, 10),
            (2560 * 1440, 20),
            (3840 * 2160, 40),
        ]

        let pixels = width * height
        var resolutionFactor = resTable[resTable.count - 1].factor
        for (i, entry) in resTable.enumerated() {
            if pixels == entry.pixels {
                resolutionFactor = entry.factor
                break
            } else if pixels < entry.pixels {
                if i == 0 {
                    resolutionFactor = entry.factor
                } else {
                    let lower = resTable[i - 1]
                    resolutionFactor = Float(pixels - lower.pixels) / Float(entry.pixels - lower.pixels)
                        * (entry.factor - lower.factor) + lower.factor
                }
                break
            }
        }

        let suggested = Int((resolutionFactor * frameRateFactor).rounded()) * 1000
        return min(suggested, 100_000)
    }
}

/// The suggested bitrate for Objective-C, so whoever starts a stream suggests the same bitrate as
/// the Settings screen: `[SettingsBitrate suggestedKbpsForWidth:height:frameRate:]`.
@objc(SettingsBitrate)
final class SettingsBitrate: NSObject {
    /// The bitrate a stream of this size and rate starts with: the suggested one, unless the
    /// bitrate was set by hand in Settings, which is then used as it is.
    @objc(streamKbpsForWidth:height:frameRate:)
    static func streamKbps(width: Int, height: Int, frameRate: Int) -> Int {
        if UserDefaults.standard.bool(forKey: StreamPreferenceKeys.bitrateManual),
           let stored = DataManager().getSettings()?.bitrate?.intValue, stored > 0 {
            return stored
        }
        return Bitrate.suggested(width: width, height: height, fps: frameRate)
    }

    /// The bitrate in kilobits per second that Moonlight suggests for a stream of this size in
    /// pixels and frame rate. Resolve Automatic (zeros) through AutoStreamSize first.
    @objc(suggestedKbpsForWidth:height:frameRate:)
    static func suggestedKbps(width: Int, height: Int, frameRate: Int) -> Int {
        Bitrate.suggested(width: width, height: height, fps: frameRate)
    }
}

// MARK: - The model

@MainActor
@Observable
final class SettingsModel {
    // Video
    private(set) var resolution: ResolutionChoice = .p720
    /// The size each resolution choice stands for on this device. Custom is .zero until set;
    /// Automatic is what it resolves to now, with the host keys as they're set.
    private(set) var sizes: [ResolutionChoice: PixelSize] = [:]
    /// The stored frame rate: 30, 60, 120, or 0 for Automatic.
    var frameRate: Int = 60 { didSet { if frameRate != oldValue { applySuggestedBitrate(); save() } } }
    /// An index into Bitrate.table, as a Double for the slider.
    var bitrateIndex: Double = 12 {
        didSet {
            guard bitrateIndex != oldValue else { return }
            if loaded && !applyingSuggestedBitrate {
                // Moved by hand: this bitrate is used as it is from now on
                bitrateManual = true
            }
            save()
        }
    }
    /// Whether the bitrate was set by hand. When it wasn't, it is automatic: each stream gets the
    /// bitrate suggested for the size and frame rate it really has.
    private(set) var bitrateManual = false {
        didSet {
            guard loaded, bitrateManual != oldValue else { return }
            UserDefaults.standard.set(bitrateManual, forKey: StreamPreferenceKeys.bitrateManual)
        }
    }
    private var applyingSuggestedBitrate = false

    /// Goes back to the automatic bitrate.
    func useAutomaticBitrate() {
        applySuggestedBitrate()
        save()
    }
    var codec: CodecPreference = .automatic { didSet { if codec != oldValue { save() } } }
    var hdr = false { didSet { if hdr != oldValue { save() } } }
    var smoothestVideo = false { didSet { if smoothestVideo != oldValue { save() } } }

    // Touch and pointer
    var touchscreen = false { didSet { if touchscreen != oldValue { save() } } }
    var touchpadSensitivity: Double = 1.0 {
        didSet {
            guard loaded, touchpadSensitivity != oldValue else { return }
            UserDefaults.standard.set(touchpadSensitivity, forKey: StreamPreferenceKeys.touchpadSensitivity)
        }
    }
    var pencilAsPen = true { didSet { if pencilAsPen != oldValue { save() } } }
    var swipeGestures: SwipeGesturesChoice = .off { didSet { if swipeGestures != oldValue { save() } } }
    var swapCmdCtrlOnWindows = false {
        didSet {
            guard loaded, swapCmdCtrlOnWindows != oldValue else { return }
            UserDefaults.standard.set(swapCmdCtrlOnWindows, forKey: StreamPreferenceKeys.swapCmdCtrlOnWindows)
        }
    }
    var keyboardShiftsScreen = false {
        didSet {
            guard loaded, keyboardShiftsScreen != oldValue else { return }
            UserDefaults.standard.set(keyboardShiftsScreen, forKey: StreamPreferenceKeys.keyboardShiftsScreen)
        }
    }
    /// Stored inverted, as StreamPreferenceKeys.hostKeysHidden.
    var hostKeysShown = true {
        didSet {
            guard loaded, hostKeysShown != oldValue else { return }
            UserDefaults.standard.set(!hostKeysShown, forKey: StreamPreferenceKeys.hostKeysHidden)
            measureAutomaticSize()
        }
    }
    /// Stored inverted, as StreamPreferenceKeys.hintsHidden.
    var hintsShown = true {
        didSet {
            guard loaded, hintsShown != oldValue else { return }
            UserDefaults.standard.set(!hintsShown, forKey: StreamPreferenceKeys.hintsHidden)
        }
    }
    var hostKeysPlacement: HostKeysPlacement = .bars {
        didSet {
            guard loaded, hostKeysPlacement != oldValue else { return }
            UserDefaults.standard.set(hostKeysPlacement.rawValue, forKey: StreamPreferenceKeys.hostKeysPlacement)
            measureAutomaticSize()
        }
    }

    // Computers
    var computerTapAction: ComputerTapAction = .apps {
        didSet {
            guard loaded, computerTapAction != oldValue else { return }
            UserDefaults.standard.set(computerTapAction.rawValue, forKey: StreamPreferenceKeys.computerTapAction)
        }
    }

    // Controllers
    var onScreenControls: OnScreenControlsChoice = .automatic { didSet { if onScreenControls != oldValue { save() } } }
    var multiController = true { didSet { if multiController != oldValue { save() } } }
    var swapButtons = false { didSet { if swapButtons != oldValue { save() } } }

    // Audio
    var audio: AudioChoice = .stereo { didSet { if audio != oldValue { save() } } }
    var playAudioOnComputer = false { didSet { if playAudioOnComputer != oldValue { save() } } }

    // Advanced
    var optimizeGames = true { didSet { if optimizeGames != oldValue { save() } } }
    var statsOverlay = false { didSet { if statsOverlay != oldValue { save() } } }
    var quickResumeOnReturn = true {
        didSet {
            guard loaded, quickResumeOnReturn != oldValue else { return }
            UserDefaults.standard.set(quickResumeOnReturn, forKey: StreamPreferenceKeys.quickResumeOnReturn)
        }
    }
    var x1Mouse = false { didSet { if x1Mouse != oldValue { save() } } }

    // What the device can do, measured once like the old screen's viewDidLoad
    let canDecodeHEVC = DeviceCapabilities.hevcDecode
    let canDecodeAV1 = DeviceCapabilities.av1Decode
    let canShowHDR = DeviceCapabilities.hdr
    let canStream4K = DeviceCapabilities.fourK
    let canShow120 = DeviceCapabilities.highFrameRate
    let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// The frame rate Automatic stands for on this display.
    private(set) var automaticFrameRate = 60
    /// Whether Automatic is larger for a computer that doesn't offer host keys than the size shown
    /// (which assumes one that does), with the host keys as they're set.
    private(set) var automaticGrowsWithoutKeys = false

    /// False while loading, so the property observers don't save half-loaded values.
    private var loaded = false

    /// Watches the window's scene, so Automatic's size follows the device turning or the window
    /// being resized (Split View, Stage Manager).
    @ObservationIgnored private var geometryObservation: NSKeyValueObservation?

    init() {
        load()
        watchWindow()
    }

    // MARK: Derived values

    var bitrate: Int { Bitrate.table[Int(bitrateIndex.rounded())] }

    /// The size the chosen resolution streams at, with Automatic resolved.
    var chosenSize: PixelSize { sizes[resolution] ?? .zero }

    /// The frame rate the chosen one streams at, with Automatic resolved.
    var resolvedFrameRate: Int { frameRate == 0 ? automaticFrameRate : frameRate }

    /// Automatic (0), then the fixed rates this display can show.
    var frameRateChoices: [Int] { canShow120 ? [0, 30, 60, 120] : [0, 30, 60] }

    /// "Automatic (120 FPS)" or "60 FPS".
    func frameRateTitle(_ fps: Int) -> String {
        fps == 0 ? "Automatic (\(automaticFrameRate) FPS)" : "\(fps) FPS"
    }

    /// "Automatic, 120 frames per second", for VoiceOver.
    func frameRateSpokenTitle(_ fps: Int) -> String {
        fps == 0 ? "Automatic, \(automaticFrameRate) frames per second" : "\(fps) frames per second"
    }

    var codecChoices: [CodecPreference] {
        CodecPreference.allCases.filter { codec in
            switch codec {
            case .hevc: return canDecodeHEVC
            case .av1: return canDecodeAV1
            default: return true
            }
        }
    }

    func isAvailable(_ choice: ResolutionChoice) -> Bool {
        choice == .p2160 ? canStream4K : true
    }

    // MARK: Changing the resolution

    /// Picks a preset resolution (not Custom, which goes through setCustomSize).
    func choose(_ choice: ResolutionChoice) {
        guard choice != .custom, isAvailable(choice), choice != resolution else { return }
        resolution = choice
        applySuggestedBitrate()
        save()
    }

    /// The result of entering a custom size.
    enum CustomSizeResult {
        case invalid
        case accepted(PixelSize)
    }

    /// Applies a custom size typed by the person, clamped as the old screen clamped it.
    func setCustomSize(widthText: String, heightText: String) -> CustomSizeResult {
        guard let width = Int(widthText.trimmingCharacters(in: .whitespaces)),
              let height = Int(heightText.trimmingCharacters(in: .whitespaces)),
              width > 0, height > 0 else {
            return .invalid
        }
        let maximum = DeviceCapabilities.maximumDimension
        let minimum = DeviceCapabilities.minimumDimension
        let size = PixelSize(width: max(min(width, maximum), minimum),
                             height: max(min(height, maximum), minimum))
        sizes[.custom] = size
        resolution = .custom
        applySuggestedBitrate()
        save()
        return .accepted(size)
    }

    // MARK: Loading and saving

    /// Reads every setting again, for when the screen appears: the stream screen saves the touch
    /// mode and the host keys settings itself, so values read earlier can be out of date.
    func reload() {
        load()
    }

    private func watchWindow() {
        guard let scene = DeviceCapabilities.mainWindow?.windowScene else { return }
        geometryObservation = scene.observe(\.effectiveGeometry, options: [.new]) { [weak self] _, _ in
            // Measure once the window has taken its new size and safe area
            Task { @MainActor [weak self] in
                self?.measureAutomaticSize()
            }
        }
    }

    /// Works out the size Automatic stands for again, after the host keys settings change or the
    /// window changes size.
    func measureAutomaticSize() {
        let size = DeviceCapabilities.automaticSize(hostOffersKeys: true)
        let grows = DeviceCapabilities.automaticSize(hostOffersKeys: false) != size
        // Assign only changes, so a resize that leaves them alone doesn't redraw the form
        if sizes[.automatic] != size {
            sizes[.automatic] = size
        }
        if automaticGrowsWithoutKeys != grows {
            automaticGrowsWithoutKeys = grows
        }
    }

    private func load() {
        loaded = false
        let settings = DataManager().getSettings()

        // Safe Area and Full come from the main window, in pixels, as the old screen measured it.
        // The old screen ran only in landscape, as streams do; this one can be upright, so measure
        // the window as it is on its side, which also keeps sizes saved by the old screen matching.
        var safeArea = PixelSize.zero
        var full = PixelSize.zero
        if let window = DeviceCapabilities.mainWindow {
            let scale = window.windowScene?.screen.scale ?? window.traitCollection.displayScale
            let bounds = window.bounds
            let insets = window.safeAreaInsets
            let long = max(bounds.width, bounds.height)
            let short = min(bounds.width, bounds.height)
            // On its side, a phone's sensor housing (the top inset when upright) is at one side
            let sideInsets = bounds.height > bounds.width && !isPad
                ? insets.top * 2
                : insets.left + insets.right
            safeArea = PixelSize(width: Int((long - sideInsets) * scale), height: Int(short * scale))
            full = PixelSize(width: Int(long * scale), height: Int(short * scale))
        }

        let stored = PixelSize(width: settings?.width?.intValue ?? 1280,
                               height: settings?.height?.intValue ?? 720)
        var table: [ResolutionChoice: PixelSize] = [
            .p360: PixelSize(width: 640, height: 360),
            .p720: PixelSize(width: 1280, height: 720),
            .p1080: PixelSize(width: 1920, height: 1080),
            .p2160: PixelSize(width: 3840, height: 2160),
            .safeArea: safeArea,
            .full: full,
        ]
        let automatic = AutoStreamSize.isAutomatic(width: stored.width, height: stored.height)
        // The custom entry holds the stored size only when it isn't Automatic or a preset
        let isPreset = table.values.contains(stored)
        table[.custom] = (automatic || isPreset) ? .zero : stored
        sizes = table

        // Automatic for zeros; otherwise the first fixed choice that matches, in the old screen's
        // order (Custom when none of the others do). Automatic's own size never matches a stored
        // one: it changes with the host keys settings, and a fixed size stays fixed.
        resolution = automatic
            ? .automatic
            : ResolutionChoice.allCases.first { $0 != .automatic && table[$0] == stored } ?? .p720

        automaticFrameRate = DeviceCapabilities.automaticFrameRate
        let storedRate = settings?.framerate?.intValue ?? 60
        frameRate = (storedRate == 0 || storedRate == 30 || (storedRate == 120 && canShow120)) ? storedRate : 60

        // Land exactly on a slider notch
        bitrateIndex = Double(Bitrate.index(for: settings?.bitrate?.intValue ?? 10_000))

        let storedCodec = (settings?.value(forKey: "preferredCodec") as? NSNumber)?.uint32Value ?? 0
        let codecChoice = CodecPreference(rawValue: storedCodec) ?? .automatic
        codec = codecChoices.contains(codecChoice) ? codecChoice : .automatic

        hdr = canShowHDR && (settings?.enableHdr ?? false)
        smoothestVideo = settings?.useFramePacing ?? false
        touchscreen = settings?.absoluteTouchMode ?? false
        touchpadSensitivity = Double(HostOverridesStore.effectiveTouchpadSensitivity())
        pencilAsPen = settings?.pencilAsPen ?? true
        swipeGestures = SwipeGesturesChoice(rawValue: settings?.swipeGestures ?? 0) ?? .off
        swapCmdCtrlOnWindows = UserDefaults.standard.bool(forKey: StreamPreferenceKeys.swapCmdCtrlOnWindows)
        keyboardShiftsScreen = UserDefaults.standard.bool(forKey: StreamPreferenceKeys.keyboardShiftsScreen)
        onScreenControls = OnScreenControlsChoice(rawValue: settings?.onscreenControls?.intValue ?? 1) ?? .automatic
        multiController = settings?.multiController ?? true
        swapButtons = settings?.swapABXYButtons ?? false
        audio = AudioChoice(rawValue: settings?.audioConfig?.intValue ?? 2) ?? .stereo
        playAudioOnComputer = settings?.playAudioOnPC ?? false
        optimizeGames = settings?.optimizeGames ?? true
        statsOverlay = settings?.statsOverlay ?? false
        quickResumeOnReturn = HostOverridesStore.quickResumeEnabled()
        x1Mouse = settings?.btMouseSupport ?? false

        hostKeysShown = !UserDefaults.standard.bool(forKey: StreamPreferenceKeys.hostKeysHidden)
        hintsShown = !UserDefaults.standard.bool(forKey: StreamPreferenceKeys.hintsHidden)
        hostKeysPlacement = .current
        computerTapAction = .current
        measureAutomaticSize()
        bitrateManual = UserDefaults.standard.bool(forKey: StreamPreferenceKeys.bitrateManual)

        loaded = true
        if !bitrateManual {
            // Show what Automatic comes to for the size and rate chosen now
            applySuggestedBitrate()
        }
    }

    /// Resets the bitrate to the suggestion for the chosen size and frame rate, as the old
    /// screen did whenever either changed. Automatic counts as the size and rate it resolves to.
    private func applySuggestedBitrate() {
        guard loaded else { return }
        let size = chosenSize
        let suggested = Bitrate.suggested(width: size.width, height: size.height, fps: resolvedFrameRate)
        applyingSuggestedBitrate = true
        bitrateIndex = Double(Bitrate.index(for: suggested))
        applyingSuggestedBitrate = false
        bitrateManual = false
    }

    /// Writes every setting, as the old screen's saveSettings did. Automatic is stored as zeros.
    func save() {
        guard loaded else { return }
        let size = resolution == .automatic ? .zero : chosenSize
        DataManager().saveSettings(withBitrate: bitrate,
                                   framerate: frameRate,
                                   height: size.height,
                                   width: size.width,
                                   audioConfig: audio.rawValue,
                                   onscreenControls: onScreenControls.rawValue,
                                   optimizeGames: optimizeGames,
                                   multiController: multiController,
                                   swapABXYButtons: swapButtons,
                                   audioOnPC: playAudioOnComputer,
                                   preferredCodec: codec.rawValue,
                                   useFramePacing: smoothestVideo,
                                   enableHdr: canShowHDR && hdr,
                                   btMouseSupport: x1Mouse,
                                   absoluteTouchMode: touchscreen,
                                   statsOverlay: statsOverlay,
                                   pencilAsPen: pencilAsPen,
                                   swipeGestures: swipeGestures.rawValue)
    }
}
