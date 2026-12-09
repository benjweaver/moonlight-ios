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
    /// Bool. Swaps Command and Control for hardware keyboards when streaming to non-Mac hosts.
    @objc static let swapCmdCtrlOnWindows = "streamSwapCmdCtrlOnWindows"
    /// Double. Relative pointer speed multiplier in Touchpad mode (default 1.0).
    @objc static let touchpadSensitivity = "streamTouchpadSensitivity"
    /// Bool. Brief background switches auto-resume instead of immediately closing the stream (default true).
    @objc static let quickResumeOnReturn = "streamQuickResumeOnReturn"
    /// Bool. Scrolls the stream upward to keep tapped fields visible above the on-screen keyboard (default false).
    @objc static let keyboardShiftsScreen = "streamKeyboardShiftsScreen"
    /// Dictionary keyed by host UUID storing per-host setting overrides.
    @objc static let hostProfileOverrides = "hostProfileOverrides"
    /// Custom host key order per platform ("macos" / "windows").
    static let hostKeysOrderPrefix = "hostKeysOrder_"
    /// Custom disabled host key IDs per platform ("macos" / "windows").
    static let hostKeysDisabledPrefix = "hostKeysDisabled_"
}

/// Per-host setting overrides persisted in UserDefaults keyed by host UUID.
@objc(HostOverridesStore)
final class HostOverridesStore: NSObject {
    @objc static let hostKeysChangedNotification = Notification.Name("HostKeysPreferencesDidChangeNotification")

    static let keyTouchMode = "touchMode"                   // "touchscreen" | "touchpad"
    static let keyOnScreenControls = "onScreenControls"     // Int (0..3)
    static let keyHostKeysVisibility = "hostKeysVisibility" // "show" | "hide"
    static let keyHostKeysPlacement = "hostKeysPlacement"   // "bars" | "bottom" | "side"
    static let keyPlayAudioOnPC = "playAudioOnPC"           // Bool
    static let keySwapCmdCtrl = "swapCmdCtrlOnWindows"      // Bool
    static let keyResolution = "resolution"                 // "automatic" | "1080p" | "1440p" | "4k"
    static let keyBitrateKbps = "bitrateKbps"               // Int

    private static let cacheLock = NSLock()
    private static var cachedRoot: [String: [String: Any]]?
    private static var cacheObserver: NSObjectProtocol?

    private static func installDefaultsObserverIfNeededLocked() {
        guard cacheObserver == nil else { return }
        cacheObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: nil
        ) { _ in
            cacheLock.lock()
            cachedRoot = nil
            cacheLock.unlock()
        }
    }

    private static var rootDictionary: [String: [String: Any]] {
        get {
            cacheLock.lock()
            installDefaultsObserverIfNeededLocked()
            if let cached = cachedRoot {
                cacheLock.unlock()
                return cached
            }
            cacheLock.unlock()

            let loaded = (UserDefaults.standard.dictionary(forKey: StreamPreferenceKeys.hostProfileOverrides) as? [String: [String: Any]]) ?? [:]
            cacheLock.lock()
            cachedRoot = loaded
            cacheLock.unlock()
            return loaded
        }
        set {
            cacheLock.lock()
            installDefaultsObserverIfNeededLocked()
            cachedRoot = newValue
            cacheLock.unlock()
            UserDefaults.standard.set(newValue, forKey: StreamPreferenceKeys.hostProfileOverrides)
        }
    }

    static func dictionary(forHostUUID uuid: String?) -> [String: Any] {
        guard let uuid, !uuid.isEmpty else { return [:] }
        return rootDictionary[uuid] ?? [:]
    }

    static func update(hostUUID: String, _ mutate: (inout [String: Any]) -> Void) {
        guard !hostUUID.isEmpty else { return }
        var all = rootDictionary
        var entry = all[hostUUID] ?? [:]
        mutate(&entry)
        if entry.isEmpty {
            all.removeValue(forKey: hostUUID)
        } else {
            all[hostUUID] = entry
        }
        rootDictionary = all
    }

    @objc static func hasOverrides(hostUUID: String?) -> Bool {
        !dictionary(forHostUUID: hostUUID).isEmpty
    }

    @objc static func clearOverrides(hostUUID: String) {
        guard !hostUUID.isEmpty else { return }
        var all = rootDictionary
        all.removeValue(forKey: hostUUID)
        rootDictionary = all
    }

    @objc static func effectiveHostKeysHidden(hostUUID: String?) -> Bool {
        if let visibility = dictionary(forHostUUID: hostUUID)[keyHostKeysVisibility] as? String {
            if visibility == "hide" { return true }
            if visibility == "show" { return false }
        }
        return UserDefaults.standard.bool(forKey: StreamPreferenceKeys.hostKeysHidden)
    }

    @objc static func effectiveHostKeysPlacement(hostUUID: String?) -> String {
        if let saved = dictionary(forHostUUID: hostUUID)[keyHostKeysPlacement] as? String,
           ["bars", "bottom", "side"].contains(saved) {
            return saved
        }
        if let global = UserDefaults.standard.string(forKey: StreamPreferenceKeys.hostKeysPlacement),
           ["bars", "bottom", "side"].contains(global) {
            return global
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? "bottom" : "bars"
    }

    @objc static func effectiveAbsoluteTouchMode(hostUUID: String?, globalDefault: Bool) -> Bool {
        if let mode = dictionary(forHostUUID: hostUUID)[keyTouchMode] as? String {
            if mode == "touchscreen" { return true }
            if mode == "touchpad" { return false }
        }
        return globalDefault
    }

    @objc static func effectiveOnScreenControls(hostUUID: String?, globalDefault: Int) -> Int {
        if let level = dictionary(forHostUUID: hostUUID)[keyOnScreenControls] as? NSNumber {
            return level.intValue
        }
        return globalDefault
    }

    @objc static func effectivePlayAudioOnPC(hostUUID: String?, globalDefault: Bool) -> Bool {
        if let playOnPC = dictionary(forHostUUID: hostUUID)[keyPlayAudioOnPC] as? NSNumber {
            return playOnPC.boolValue
        }
        return globalDefault
    }

    @objc static func effectiveSwapCmdCtrlOnWindows(hostUUID: String?) -> Bool {
        if let swap = dictionary(forHostUUID: hostUUID)[keySwapCmdCtrl] as? NSNumber {
            return swap.boolValue
        }
        return UserDefaults.standard.bool(forKey: StreamPreferenceKeys.swapCmdCtrlOnWindows)
    }

    /// Returns CGSize.zero when no host resolution override is set, (-1, -1) for Automatic, or a fixed pixel size.
    @objc static func effectiveResolutionOverride(hostUUID: String?) -> CGSize {
        guard let res = dictionary(forHostUUID: hostUUID)[keyResolution] as? String else { return .zero }
        switch res {
        case "automatic": return CGSize(width: -1, height: -1)
        case "1080p": return CGSize(width: 1920, height: 1080)
        case "1440p": return CGSize(width: 2560, height: 1440)
        case "4k": return CGSize(width: 3840, height: 2160)
        default: return .zero
        }
    }

    @objc static func effectiveBitrateKbps(hostUUID: String?) -> Int {
        if let kbps = dictionary(forHostUUID: hostUUID)[keyBitrateKbps] as? NSNumber {
            return max(0, kbps.intValue)
        }
        return 0
    }

    @objc static func effectiveTouchpadSensitivity() -> CGFloat {
        let obj = UserDefaults.standard.object(forKey: StreamPreferenceKeys.touchpadSensitivity)
        if let val = (obj as? NSNumber)?.doubleValue, val >= 0.4, val <= 2.5 {
            return CGFloat(val)
        }
        return 1.0
    }

    @objc static func quickResumeEnabled() -> Bool {
        if UserDefaults.standard.object(forKey: StreamPreferenceKeys.quickResumeOnReturn) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: StreamPreferenceKeys.quickResumeOnReturn)
    }
}

/// Specification of a single key or macro in the host key bar or Macros menu.
@objc(HostKeySpec)
final class HostKeySpec: NSObject {
    @objc let id: String
    @objc let label: String
    @objc let symbol: String
    @objc let vkCode: Int16
    @objc let modifiers: [NSNumber]
    @objc let side: Int      // 0 = left bar (app controls), 1 = right bar (host shortcuts)
    @objc let group: Int     // 0 = app, 1 = system, 2 = edit
    @objc let enabledByDefault: Bool
    @objc let isMacro: Bool
    @objc let shortcutSummary: String

    init(id: String,
         label: String,
         symbol: String,
         vkCode: Int16 = 0,
         modifiers: [Int16] = [],
         side: Int,
         group: Int,
         enabledByDefault: Bool = true,
         isMacro: Bool = false,
         shortcutSummary: String = "") {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.vkCode = vkCode
        self.modifiers = modifiers.map { NSNumber(value: $0) }
        self.side = side
        self.group = group
        self.enabledByDefault = enabledByDefault
        self.isMacro = isMacro
        self.shortcutSummary = shortcutSummary
    }
}

/// Ordered catalog and user-customizable layout for Mac and Windows host keys.
@objc(HostKeyCatalog)
final class HostKeyCatalog: NSObject {
    private static let cmd: Int16 = 0x5B       // VK_LWIN (Command on Mac, Win on Windows)
    private static let shift: Int16 = 0xA0     // VK_LSHIFT
    private static let ctrl: Int16 = 0xA2      // VK_LCONTROL
    private static let alt: Int16 = 0xA4       // VK_LMENU (Option on Mac, Alt on Windows)

    @objc static func defaultSpecs(forMac isMac: Bool) -> [HostKeySpec] {
        let appKeys: [HostKeySpec] = [
            HostKeySpec(id: "rotationLock", label: "Rotation Lock", symbol: "lock.rotation.open", side: 0, group: 0),
            HostKeySpec(id: "keyboard", label: "Keyboard", symbol: "keyboard", side: 0, group: 0),
            HostKeySpec(id: "touchMode", label: "Touch Mode", symbol: "hand.point.up.left", side: 0, group: 0),
            HostKeySpec(id: "gameControls", label: "Game Controls", symbol: "gamecontroller", side: 0, group: 0),
        ]

        if isMac {
            return appKeys + [
                HostKeySpec(id: "dock", label: "Dock", symbol: "dock.rectangle", vkCode: 0x72, modifiers: [ctrl], side: 1, group: 1),
                HostKeySpec(id: "menuBar", label: "Menu Bar", symbol: "menubar.rectangle", vkCode: 0x77, modifiers: [ctrl], side: 1, group: 1),
                HostKeySpec(id: "missionControl", label: "Mission Control", symbol: "rectangle.3.group", vkCode: 0x26, modifiers: [ctrl], side: 1, group: 1),
                HostKeySpec(id: "appSwitcher", label: "App Switcher", symbol: "rectangle.stack", vkCode: 0x09, modifiers: [cmd], side: 1, group: 1),
                HostKeySpec(id: "escape", label: "Escape", symbol: "escape", vkCode: 0x1B, modifiers: [], side: 1, group: 2),
                HostKeySpec(id: "undo", label: "Undo", symbol: "arrow.uturn.backward", vkCode: 0x5A, modifiers: [cmd], side: 1, group: 2),
                HostKeySpec(id: "copy", label: "Copy", symbol: "doc.on.doc", vkCode: 0x43, modifiers: [cmd], side: 1, group: 2),
                HostKeySpec(id: "paste", label: "Paste", symbol: "doc.on.clipboard", vkCode: 0x56, modifiers: [cmd], side: 1, group: 2),
                HostKeySpec(id: "search", label: "Spotlight", symbol: "magnifyingglass", vkCode: 0x20, modifiers: [cmd], side: 0, group: 0),
                HostKeySpec(id: "redo", label: "Redo", symbol: "arrow.uturn.forward", vkCode: 0x5A, modifiers: [cmd, shift], side: 1, group: 2),
                HostKeySpec(id: "selectAll", label: "Select All", symbol: "selection.pin.in.out", vkCode: 0x41, modifiers: [cmd], side: 1, group: 2),
                HostKeySpec(id: "closeWindow", label: "Close Window", symbol: "xmark.square", vkCode: 0x57, modifiers: [cmd], side: 1, group: 2),
                HostKeySpec(id: "screenshot", label: "Screenshot", symbol: "camera.viewfinder", vkCode: 0x35, modifiers: [cmd, shift], side: 1, group: 2),
                HostKeySpec(id: "appWindows", label: "App Windows", symbol: "macwindow.on.rectangle", vkCode: 0x28, modifiers: [ctrl], side: 1, group: 1),
                HostKeySpec(id: "showDesktop", label: "Show Desktop", symbol: "menubar.dock.rectangle", vkCode: 0x7A, modifiers: [], side: 1, group: 1),
                HostKeySpec(id: "forceQuit", label: "Force Quit", symbol: "exclamationmark.triangle", vkCode: 0x1B, modifiers: [cmd, alt], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "⌥⌘⎋"),
                HostKeySpec(id: "lockScreen", label: "Lock Screen", symbol: "lock.display", vkCode: 0x51, modifiers: [ctrl, cmd], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "⌃⌘Q"),
                HostKeySpec(id: "commandPalette", label: "Command Palette", symbol: "terminal", vkCode: 0x50, modifiers: [cmd, shift], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "⇧⌘P"),
                HostKeySpec(id: "quickOpen", label: "Quick Open", symbol: "bolt.horizontal", vkCode: 0x4B, modifiers: [cmd], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "⌘K"),
                HostKeySpec(id: "newTab", label: "New Tab", symbol: "plus.rectangle.on.rectangle", vkCode: 0x54, modifiers: [cmd], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "⌘T"),
                HostKeySpec(id: "addressBar", label: "Address Bar", symbol: "globe", vkCode: 0x4C, modifiers: [cmd], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "⌘L"),
                HostKeySpec(id: "interrupt", label: "Interrupt", symbol: "stop.circle", vkCode: 0x43, modifiers: [ctrl], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "⌃C"),
                HostKeySpec(id: "playPause", label: "Play / Pause", symbol: "playpause", vkCode: 0xB3, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Media"),
                HostKeySpec(id: "volumeMute", label: "Host Mute", symbol: "speaker.slash", vkCode: 0xAD, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Audio"),
                HostKeySpec(id: "volumeDown", label: "Volume Down", symbol: "speaker.wave.1", vkCode: 0xAE, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Audio"),
                HostKeySpec(id: "volumeUp", label: "Volume Up", symbol: "speaker.wave.3", vkCode: 0xAF, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Audio"),
            ]
        } else {
            return appKeys + [
                HostKeySpec(id: "start", label: "Start", symbol: "square.grid.2x2", vkCode: cmd, modifiers: [], side: 1, group: 1),
                HostKeySpec(id: "taskView", label: "Task View", symbol: "rectangle.on.rectangle", vkCode: 0x09, modifiers: [cmd], side: 1, group: 1),
                HostKeySpec(id: "switchApps", label: "Switch Apps", symbol: "rectangle.stack", vkCode: 0x09, modifiers: [alt], side: 1, group: 1),
                HostKeySpec(id: "showDesktop", label: "Show Desktop", symbol: "desktopcomputer", vkCode: 0x44, modifiers: [cmd], side: 1, group: 1),
                HostKeySpec(id: "escape", label: "Escape", symbol: "escape", vkCode: 0x1B, modifiers: [], side: 1, group: 2),
                HostKeySpec(id: "undo", label: "Undo", symbol: "arrow.uturn.backward", vkCode: 0x5A, modifiers: [ctrl], side: 1, group: 2),
                HostKeySpec(id: "copy", label: "Copy", symbol: "doc.on.doc", vkCode: 0x43, modifiers: [ctrl], side: 1, group: 2),
                HostKeySpec(id: "paste", label: "Paste", symbol: "doc.on.clipboard", vkCode: 0x56, modifiers: [ctrl], side: 1, group: 2),
                HostKeySpec(id: "search", label: "Search", symbol: "magnifyingglass", vkCode: 0x53, modifiers: [cmd], side: 0, group: 0),
                HostKeySpec(id: "redo", label: "Redo", symbol: "arrow.uturn.forward", vkCode: 0x59, modifiers: [ctrl], side: 1, group: 2),
                HostKeySpec(id: "selectAll", label: "Select All", symbol: "selection.pin.in.out", vkCode: 0x41, modifiers: [ctrl], side: 1, group: 2),
                HostKeySpec(id: "closeWindow", label: "Close", symbol: "xmark.square", vkCode: 0x57, modifiers: [ctrl], side: 1, group: 2),
                HostKeySpec(id: "screenshot", label: "Screenshot", symbol: "camera.viewfinder", vkCode: 0x53, modifiers: [cmd, shift], side: 1, group: 2),
                HostKeySpec(id: "fileExplorer", label: "File Explorer", symbol: "folder", vkCode: 0x45, modifiers: [cmd], side: 1, group: 1),
                HostKeySpec(id: "taskManager", label: "Task Manager", symbol: "cpu", vkCode: 0x1B, modifiers: [ctrl, shift], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Ctrl+Shift+Esc"),
                HostKeySpec(id: "lockPC", label: "Lock PC", symbol: "lock.display", vkCode: 0x4C, modifiers: [cmd], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Win+L"),
                HostKeySpec(id: "displaySwitch", label: "Display Switch", symbol: "rectangle.connected.to.line.below", vkCode: 0x50, modifiers: [cmd], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Win+P"),
                HostKeySpec(id: "closeApp", label: "Close App", symbol: "xmark.circle", vkCode: 0x73, modifiers: [alt], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "Alt+F4"),
                HostKeySpec(id: "commandPalette", label: "Command Palette", symbol: "terminal", vkCode: 0x50, modifiers: [ctrl, shift], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "Ctrl+Shift+P"),
                HostKeySpec(id: "quickOpen", label: "Quick Open", symbol: "bolt.horizontal", vkCode: 0x4B, modifiers: [ctrl], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "Ctrl+K"),
                HostKeySpec(id: "newTab", label: "New Tab", symbol: "plus.rectangle.on.rectangle", vkCode: 0x54, modifiers: [ctrl], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "Ctrl+T"),
                HostKeySpec(id: "addressBar", label: "Address Bar", symbol: "globe", vkCode: 0x4C, modifiers: [ctrl], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "Ctrl+L"),
                HostKeySpec(id: "interrupt", label: "Interrupt", symbol: "stop.circle", vkCode: 0x43, modifiers: [ctrl], side: 1, group: 2, enabledByDefault: false, isMacro: true, shortcutSummary: "Ctrl+C"),
                HostKeySpec(id: "playPause", label: "Play / Pause", symbol: "playpause", vkCode: 0xB3, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Media"),
                HostKeySpec(id: "volumeMute", label: "Host Mute", symbol: "speaker.slash", vkCode: 0xAD, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Audio"),
                HostKeySpec(id: "volumeDown", label: "Volume Down", symbol: "speaker.wave.1", vkCode: 0xAE, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Audio"),
                HostKeySpec(id: "volumeUp", label: "Volume Up", symbol: "speaker.wave.3", vkCode: 0xAF, modifiers: [], side: 1, group: 1, enabledByDefault: false, isMacro: true, shortcutSummary: "Audio"),
            ]
        }
    }

    private static func platformKey(_ isMac: Bool) -> String { isMac ? "macos" : "windows" }

    static func orderedSpecs(forMac isMac: Bool) -> [HostKeySpec] {
        let defaults = defaultSpecs(forMac: isMac)
        let byID = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })
        let savedOrder = UserDefaults.standard.stringArray(forKey: StreamPreferenceKeys.hostKeysOrderPrefix + platformKey(isMac)) ?? []
        var result: [HostKeySpec] = []
        var seen = Set<String>()
        for id in savedOrder {
            if let spec = byID[id], !seen.contains(id) {
                result.append(spec)
                seen.insert(id)
            }
        }
        for spec in defaults where !seen.contains(spec.id) {
            result.append(spec)
        }
        return result
    }

    static func disabledIDs(forMac isMac: Bool) -> Set<String> {
        let key = StreamPreferenceKeys.hostKeysDisabledPrefix + platformKey(isMac)
        if let stored = UserDefaults.standard.stringArray(forKey: key) {
            return Set(stored)
        }
        return Set(defaultSpecs(forMac: isMac).filter { !$0.enabledByDefault }.map(\.id))
    }

    static func save(orderedIDs: [String], disabledIDs: Set<String>, forMac isMac: Bool) {
        let suffix = platformKey(isMac)
        UserDefaults.standard.set(orderedIDs, forKey: StreamPreferenceKeys.hostKeysOrderPrefix + suffix)
        UserDefaults.standard.set(Array(disabledIDs), forKey: StreamPreferenceKeys.hostKeysDisabledPrefix + suffix)
        NotificationCenter.default.post(name: HostOverridesStore.hostKeysChangedNotification, object: nil)
    }

    static func reset(forMac isMac: Bool) {
        let suffix = platformKey(isMac)
        UserDefaults.standard.removeObject(forKey: StreamPreferenceKeys.hostKeysOrderPrefix + suffix)
        UserDefaults.standard.removeObject(forKey: StreamPreferenceKeys.hostKeysDisabledPrefix + suffix)
        NotificationCenter.default.post(name: HostOverridesStore.hostKeysChangedNotification, object: nil)
    }

    @objc static func activeKeys(forMac isMac: Bool) -> [HostKeySpec] {
        let disabled = disabledIDs(forMac: isMac)
        return orderedSpecs(forMac: isMac).filter { !disabled.contains($0.id) }
    }

    @objc static func macroKeys(forMac isMac: Bool) -> [HostKeySpec] {
        defaultSpecs(forMac: isMac).filter(\.isMacro)
    }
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

    /// The host keys' placement for a specific host (or global default when `hostUUID` is nil).
    @objc static func hostKeysPlacement(hostUUID: String?) -> String {
        HostOverridesStore.effectiveHostKeysPlacement(hostUUID: hostUUID)
    }

    /// The global host keys placement.
    @objc static func hostKeysPlacement() -> String {
        hostKeysPlacement(hostUUID: nil)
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
    @objc static func showsHostKeys(hostPlatform: String?, hostUUID: String?) -> Bool {
        guard hostHasKeys(hostPlatform: hostPlatform) else { return false }
        return !HostOverridesStore.effectiveHostKeysHidden(hostUUID: hostUUID)
    }

    /// Whether a stream to this host shows host keys using global defaults.
    @objc static func showsHostKeys(hostPlatform: String?) -> Bool {
        showsHostKeys(hostPlatform: hostPlatform, hostUUID: nil)
    }

    /// How far the picture stays in from each edge of the stream screen.
    @objc static func pictureInsets(viewSize: CGSize, safeArea: UIEdgeInsets, hostPlatform: String?, hostUUID: String?) -> UIEdgeInsets {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let upright = viewSize.height > viewSize.width
        let keys = showsHostKeys(hostPlatform: hostPlatform, hostUUID: hostUUID)
        let placement = hostKeysPlacement(hostUUID: hostUUID)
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

    @objc static func pictureInsets(viewSize: CGSize, safeArea: UIEdgeInsets, hostPlatform: String?) -> UIEdgeInsets {
        pictureInsets(viewSize: viewSize, safeArea: safeArea, hostPlatform: hostPlatform, hostUUID: nil)
    }

    /// The size in pixels of the picture's area on a stream screen of this size. Both
    /// dimensions are even, as video encoders need.
    @objc static func pixelSize(viewSize: CGSize, safeArea: UIEdgeInsets, scale: CGFloat, hostPlatform: String?, hostUUID: String?) -> CGSize {
        let insets = pictureInsets(viewSize: viewSize, safeArea: safeArea, hostPlatform: hostPlatform, hostUUID: hostUUID)
        func even(_ points: CGFloat) -> CGFloat {
            let pixels = Int((points * scale).rounded(.down))
            return CGFloat(max(2, pixels - pixels % 2))
        }
        return CGSize(width: even(viewSize.width - insets.left - insets.right),
                      height: even(viewSize.height - insets.top - insets.bottom))
    }

    @objc static func pixelSize(viewSize: CGSize, safeArea: UIEdgeInsets, scale: CGFloat, hostPlatform: String?) -> CGSize {
        pixelSize(viewSize: viewSize, safeArea: safeArea, scale: scale, hostPlatform: hostPlatform, hostUUID: nil)
    }

    /// The same, for a window as it is now or turned to landscape when Rotation Lock is enabled.
    @objc static func pixelSize(window: UIWindow, hostPlatform: String?, hostUUID: String?, landscape: Bool) -> CGSize {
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
                         scale: window.screen.scale, hostPlatform: hostPlatform, hostUUID: hostUUID)
    }

    /// The same, for a window as it is now or turned to landscape when Rotation Lock is enabled.
    @objc static func pixelSize(window: UIWindow, hostPlatform: String?, landscape: Bool) -> CGSize {
        pixelSize(window: window, hostPlatform: hostPlatform, hostUUID: nil, landscape: landscape)
    }

    /// The same, for a window as it is now: upright or on its side, whichever way it is held.
    @objc static func pixelSize(window: UIWindow, hostPlatform: String?) -> CGSize {
        pixelSize(window: window, hostPlatform: hostPlatform, hostUUID: nil, landscape: false)
    }
}
