//
//  SettingsView.swift
//  Moonlight
//
//  The Settings form: Computers, Video, Touch and Pointer, Controllers, Audio, and Advanced.
//  Every change is saved as it is made (see SettingsModel).
//

import SwiftUI

/// Sections the debug launch argument -MLModernSettingsSection can scroll to.
enum SettingsSection: String, CaseIterable {
    case computers, video, touch, controllers, audio, advanced
}

struct SettingsView: View {
    @State private var model = SettingsModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    /// A section to scroll to when the screen opens (used by debug screenshots).
    var initialSection: SettingsSection?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    computersSection
                    videoSection
                    touchSection
                    controllersSection
                    audioSection
                    advancedSection
                }
                .onAppear {
                    // Read everything again: the stream screen saves some settings itself
                    model.reload()
                    if let initialSection {
                        proxy.scrollTo(initialSection, anchor: .top)
                    }
                }
            }
            // The model also watches the window's scene; this catches the sheet itself resizing
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                model.measureAutomaticSize()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.reload()
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: Computers

    private var computersSection: some View {
        Section {
            Picker("Tapping a computer", selection: $model.computerTapAction) {
                ForEach(ComputerTapAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
            .settingsPickerValue()
        } header: {
            Text("Computers").id(SettingsSection.computers)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter(model.computerTapAction == .apps
                 ? "Connecting to a computer's desktop stays one tap away on its card."
                 : "Showing a computer's apps stays one tap away on its card.")
        }
    }

    // MARK: Video

    @ViewBuilder private var videoSection: some View {
        Section {
            NavigationLink {
                ResolutionPicker(model: model)
            } label: {
                LabeledContent("Resolution") {
                    // One text, so its lines line up whether it sits beside the label or,
                    // at accessibility sizes, below it
                    Text("\(Text(model.resolution.title))\n\(Text(model.chosenSize.text).font(.footnote).monospacedDigit())")
                        .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                        .foregroundStyle(Color.settingsSecondaryText)
                }
            }
            .accessibilityValue("\(model.resolution.title), \(model.chosenSize.spokenText)")

            Picker("Frame rate", selection: $model.frameRate) {
                ForEach(model.frameRateChoices, id: \.self) { fps in
                    Text(model.frameRateTitle(fps))
                        .accessibilityLabel(model.frameRateSpokenTitle(fps))
                        .tag(fps)
                }
            }
            .settingsPickerValue()

            BitrateSlider(model: model)
        } header: {
            Text("Video").id(SettingsSection.video)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter(videoFooter)
        }

        Section {
            Picker("Codec", selection: $model.codec) {
                ForEach(model.codecChoices) { codec in
                    Text(codec.title).tag(codec)
                }
            }
            .settingsPickerValue()

            Toggle("HDR", isOn: $model.hdr)
                .disabled(!model.canShowHDR)
        } footer: {
            SettingsFooter(codecFooter)
        }

        Section {
            Picker("Frame pacing", selection: $model.smoothestVideo) {
                Text("Lowest latency").tag(false)
                Text("Smoothest video").tag(true)
            }
            .settingsPickerValue()
        } footer: {
            SettingsFooter("Smoothest video waits for the display to be ready for each frame, which adds a little delay.")
        }
    }

    private var videoFooter: String {
        var text = "Set the game to this resolution for the sharpest picture. The bitrate is automatic, following the stream's size and frame rate, until you move its slider. Changing the resolution or frame rate makes it automatic again."
        if model.resolution == .automatic {
            text += model.automaticGrowsWithoutKeys
                ? " Automatic is worked out when a stream starts, and is a little larger for computers that don't offer host keys."
                : " Automatic is worked out when a stream starts."
        }
        if model.frameRate == 0 {
            text += " Automatic frame rate is this display's fastest."
        }
        if !model.canShow120 {
            text += " 120 FPS needs a display faster than 60 Hz."
        }
        return text
    }

    private var codecFooter: String {
        var text = model.canShowHDR
            ? "HDR is used when the computer and the game support it."
            : "HDR isn't available: this device can't decode HEVC or its display can't show HDR."
        if !model.canDecodeHEVC || !model.canDecodeAV1 {
            text += " Only codecs this device decodes in hardware are listed."
        }
        return text
    }

    // MARK: Touch and pointer

    @ViewBuilder private var touchSection: some View {
        Section {
            Picker("Touch mode", selection: $model.touchscreen) {
                Text("Touchpad").tag(false)
                Text("Touchscreen").tag(true)
            }
            .settingsPickerValue()

            TouchpadSpeedSlider(model: model)

            Toggle("Use Apple Pencil as a pen", isOn: $model.pencilAsPen)
                .disabled(!model.isPad)
        } header: {
            Text("Touch and pointer").id(SettingsSection.touch)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter(model.isPad
                 ? "Touchpad moves the pointer like a trackpad; Touchscreen clicks where you touch. As a pen, Apple Pencil sends pressure and tilt to computers that support it."
                 : "Touchpad moves the pointer like a trackpad; Touchscreen clicks where you touch. Apple Pencil works only on iPad.")
        }

        Section {
            Picker("Three-finger swipe", selection: $model.swipeGestures) {
                ForEach(SwipeGesturesChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .settingsPickerValue()
        } footer: {
            SettingsFooter("In Touchscreen and Touchpad modes, swiping with three fingers switches spaces or desktops and opens Mission Control or Task View.")
        }

        Section {
            Toggle("Swap Command and Control on Windows", isOn: $model.swapCmdCtrlOnWindows)
            Toggle("Shift screen for keyboard", isOn: $model.keyboardShiftsScreen)
        } footer: {
            SettingsFooter("Swaps Command and Control on hardware keyboards for Windows or other non-Mac computers. Shift screen scrolls tapped fields above the on-screen keyboard and can also be toggled by touching and holding the Keyboard host key.")
        }

        Section {
            Toggle("Show host keys", isOn: $model.hostKeysShown)

            Picker("Host keys placement", selection: $model.hostKeysPlacement) {
                ForEach(HostKeysPlacement.allCases) { placement in
                    Text(placement.title).tag(placement)
                }
            }
            .settingsPickerValue()
            .disabled(!model.hostKeysShown)

            NavigationLink("Customize Host Keys") {
                HostKeysEditorView(initialIsMac: true)
            }
        } footer: {
            SettingsFooter(model.hostKeysShown
                 ? "Host keys are shortcuts for the computer, such as Dock and Mission Control, shown beside the picture when Touch mode is Touchscreen."
                 : "Host keys are hidden, and the picture gets their space. To bring them back during a stream, tap the screen with four fingers.")
        }
    }

    // MARK: Controllers

    @ViewBuilder private var controllersSection: some View {
        Section {
            Picker("On-screen controls", selection: $model.onScreenControls) {
                ForEach(OnScreenControlsChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .settingsPickerValue()
        } header: {
            Text("Controllers").id(SettingsSection.controllers)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter("Automatic shows the buttons a connected controller lacks, and hides them when a keyboard or mouse is connected. On-screen controls work in either touch mode and can also be turned on or off during a stream from the host keys menu.")
        }

        Section {
            Picker("Multiple controllers", selection: $model.multiController) {
                Text("Automatic").tag(true)
                Text("Single").tag(false)
            }
            .settingsPickerValue()

            Toggle("Swap A/B and X/Y buttons", isOn: $model.swapButtons)
        } footer: {
            SettingsFooter("Automatic gives each controller its own player; Single sends every controller as player 1. Swapping suits Nintendo-style layouts.")
        }
    }

    // MARK: Audio

    private var audioSection: some View {
        Section {
            Picker("Channels", selection: $model.audio) {
                ForEach(AudioChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .settingsPickerValue()

            Toggle("Play audio on the computer", isOn: $model.playAudioOnComputer)
        } header: {
            Text("Audio").id(SettingsSection.audio)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter("Surround sound uses as many channels as your speakers or headphones have.")
        }
    }

    // MARK: Advanced

    @ViewBuilder private var advancedSection: some View {
        Section {
            Toggle("Optimize game settings", isOn: $model.optimizeGames)
        } header: {
            Text("Advanced").id(SettingsSection.advanced)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter("Lets the computer change a game's settings to suit the stream, where it supports that.")
        }

        Section {
            Toggle("Statistics overlay", isOn: $model.statsOverlay)
        } footer: {
            SettingsFooter("Shows the stream's frame rate, latency, and dropped frames over the picture.")
        }

        Section {
            Toggle("Show hints", isOn: $model.hintsShown)
        } footer: {
            SettingsFooter("Short tips over the picture, such as how to end a stream as it starts and how to bring hidden keys back. To end a stream, swipe in from the left edge; for the keyboard, tap with three fingers; to show or hide the keys, tap with four.")
        }

        Section {
            Toggle("Quick resume on app switch", isOn: $model.quickResumeOnReturn)
        } footer: {
            SettingsFooter("Keeps the stream ready to reconnect automatically if you switch apps and return within 2 minutes.")
        }

        Section {
            Toggle("Citrix X1 mouse", isOn: $model.x1Mouse)
        } footer: {
            SettingsFooter("Connects a Citrix X1 Bluetooth mouse to the stream.")
        }
    }
}

// MARK: - Bitrate

private struct BitrateSlider: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            LabeledContent("Bitrate") {
                Text(model.bitrateManual ? Bitrate.text(model.bitrate) : "Automatic (\(Bitrate.text(model.bitrate)))")
                    .monospacedDigit()
                    .foregroundStyle(Color.settingsSecondaryText)
            }
            .accessibilityHidden(true)

            Slider(value: $model.bitrateIndex,
                   in: 0...Double(Bitrate.table.count - 1),
                   step: 1) {
                Text("Bitrate")
            } minimumValueLabel: {
                Image(systemName: "tortoise")
                    .accessibilityHidden(true)
            } maximumValueLabel: {
                Image(systemName: "hare")
                    .accessibilityHidden(true)
            }
            .accessibilityValue(model.bitrateManual ? Bitrate.spokenText(model.bitrate)
                                : "Automatic, \(Bitrate.spokenText(model.bitrate))")

            if model.bitrateManual {
                Button("Use Automatic Bitrate") {
                    model.useAutomaticBitrate()
                }
            }
        }
        .padding(.vertical, Theme.Space.xSmall)
    }
}

// MARK: - Resolution

private struct ResolutionPicker: View {
    @Bindable var model: SettingsModel

    @State private var editingCustom = false
    @State private var widthText = ""
    @State private var heightText = ""
    @State private var showCustomNote = false

    var body: some View {
        Form {
            Section {
                ForEach(ResolutionChoice.allCases) { choice in
                    row(choice)
                }
            } footer: {
                SettingsFooter(footer)
            }

            Section {
                if let url = URL(string: "https://moonlight-stream.org/custom-resolution") {
                    Link(destination: url) {
                        Label("About custom resolutions", systemImage: "safari")
                    }
                }
            }
        }
        .navigationTitle("Resolution")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Custom resolution", isPresented: $editingCustom) {
            TextField("Width", text: $widthText)
                .keyboardType(.numberPad)
            TextField("Height", text: $heightText)
                .keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Use") {
                if case .accepted = model.setCustomSize(widthText: widthText, heightText: heightText) {
                    showCustomNote = true
                }
            }
            // Nothing to use until both fields hold a number
            .disabled(Int(widthText.trimmingCharacters(in: .whitespaces)) == nil
                || Int(heightText.trimmingCharacters(in: .whitespaces)) == nil)
        } message: {
            Text("Enter a width and height in pixels, from \(DeviceCapabilities.minimumDimension) to \(DeviceCapabilities.maximumDimension).")
        }
        .alert("Custom resolution chosen", isPresented: $showCustomNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your computer may not switch its display to a custom resolution, so you may need to set it yourself in the game. "
                + "A resolution your device or computer doesn't support can cause streaming errors.")
        }
    }

    private var footer: String {
        var text = "With Automatic, the stream matches this screen and follows it: turning the device or resizing the window reconnects the stream at the new size. "
        text += model.automaticGrowsWithoutKeys
            ? "The size shown is worked out again when a stream starts, and is a little larger for computers that don't offer host keys. "
            : "The size shown is worked out again when a stream starts. "
        text += "With any other choice, the stream stays on its side at that size."
        text += " Safe area leaves out the edges that the camera housing and rounded corners cover. Full screen uses the whole display."
        if !model.canStream4K {
            text += " 4K needs a device that can decode HEVC in hardware."
        }
        return text
    }

    private func detail(_ choice: ResolutionChoice, size: PixelSize, available: Bool) -> String {
        if choice == .custom && size == .zero {
            return "Enter a size"
        }
        if choice == .automatic {
            return "Matches this display, \(size.text)"
        }
        return available ? size.text : "\(size.text), needs HEVC decoding"
    }

    private func accessibilityValue(_ choice: ResolutionChoice, size: PixelSize, available: Bool) -> String {
        if !available {
            return "\(size.spokenText), needs HEVC decoding"
        }
        switch choice {
        case .custom where size == .zero: return "Not set"
        case .automatic: return "Matches this display, \(size.spokenText)"
        default: return size.spokenText
        }
    }

    private func row(_ choice: ResolutionChoice) -> some View {
        let size = model.sizes[choice] ?? .zero
        let selected = model.resolution == choice
        let available = model.isAvailable(choice)
        return Button {
            if choice == .custom {
                let current = model.sizes[.custom] ?? .zero
                widthText = current == .zero ? "" : String(current.width)
                heightText = current == .zero ? "" : String(current.height)
                editingCustom = true
            } else {
                model.choose(choice)
            }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    // Explicit label colors, because a button would tint plain secondary text
                    Text(choice.title)
                        .foregroundStyle(available ? Color(uiColor: .label) : Color.settingsSecondaryText)
                    Text(detail(choice, size: size, available: available))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.settingsSecondaryText)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: Theme.minimumTarget)
            .contentShape(Rectangle())
        }
        .disabled(!available)
        .accessibilityLabel(choice.title)
        .accessibilityValue(accessibilityValue(choice, size: size, available: available))
        .accessibilityHint(choice == .custom ? "Enter a width and height" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Text colors

extension Color {
    /// Secondary text for footers and values. The system's secondary label measures about 3.3:1
    /// on grouped backgrounds, under the 4.5:1 these screens need; the primary label at 60%
    /// measures about 5.6:1 in light appearance and 6.9:1 in dark, and still follows Increase
    /// Contrast because it comes from the label color.
    static var settingsSecondaryText: Color {
        Color(uiColor: UIColor.label.withAlphaComponent(0.6))
    }
}

extension View {
    /// Draws a menu picker's current value in the secondary text color (a menu picker draws its
    /// value in its tint), rather than the system's lower-contrast gray.
    func settingsPickerValue() -> some View {
        tint(Color.settingsSecondaryText)
    }
}

/// A section footer in the secondary text color that meets the contrast these screens need.
private struct SettingsFooter: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .foregroundStyle(Color.settingsSecondaryText)
    }
}

// MARK: - Touchpad speed

private struct TouchpadSpeedSlider: View {
    @Bindable var model: SettingsModel

    private var speedText: String {
        model.touchpadSensitivity.formatted(.number.precision(.fractionLength(1...2))) + "×"
    }

    private var isModified: Bool {
        abs(model.touchpadSensitivity - 1.0) > 0.01
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            LabeledContent("Touchpad speed") {
                Text(speedText)
                    .monospacedDigit()
                    .foregroundStyle(Color.settingsSecondaryText)
            }
            .accessibilityHidden(true)

            Slider(value: $model.touchpadSensitivity, in: 0.4...2.5, step: 0.05) {
                Text("Touchpad speed")
            } minimumValueLabel: {
                Image(systemName: "tortoise")
                    .accessibilityHidden(true)
            } maximumValueLabel: {
                Image(systemName: "hare")
                    .accessibilityHidden(true)
            }
            .accessibilityValue(speedText)

            if isModified {
                Button("Reset") {
                    model.touchpadSensitivity = 1.0
                }
            }
        }
        .padding(.vertical, Theme.Space.xSmall)
    }
}

// MARK: - Host Keys Editor

@objc(HostKeysEditorEntry)
final class HostKeysEditorEntry: NSObject {
    @objc(makeViewControllerWithIsMac:)
    static func makeViewController(isMac: Bool) -> UIViewController {
        let controller = UIHostingController(rootView: HostKeysEditorModal(initialIsMac: isMac))
        controller.modalPresentationStyle = UIDevice.current.userInterfaceIdiom == .pad ? .formSheet : .pageSheet
        return controller
    }
}

private struct HostKeysEditorModal: View {
    let initialIsMac: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HostKeysEditorView(initialIsMac: initialIsMac)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

struct HostKeysEditorView: View {
    @State private var isMac: Bool
    @State private var specs: [HostKeySpec] = []
    @State private var disabledIDs: Set<String> = []

    init(initialIsMac: Bool = true) {
        _isMac = State(initialValue: initialIsMac)
    }

    var body: some View {
        List {
            Section {
                Picker("Computer type", selection: $isMac) {
                    Text("Mac").tag(true)
                    Text("Windows").tag(false)
                }
                .pickerStyle(.segmented)
            } footer: {
                SettingsFooter("Drag keys to reorder them in the host key bar, and turn off keys you don't need.")
            }

            Section("Keys") {
                ForEach(specs, id: \.id) { spec in
                    Toggle(isOn: toggleBinding(for: spec.id)) {
                        HStack(spacing: Theme.Space.medium) {
                            Image(systemName: spec.symbol)
                                .frame(width: 24)
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                            Text(spec.label)
                            if !spec.shortcutSummary.isEmpty {
                                Spacer(minLength: Theme.Space.small)
                                Text(spec.shortcutSummary)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Color.settingsSecondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(uiColor: .tertiarySystemFill),
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        .frame(minHeight: Theme.minimumTarget - Theme.Space.small)
                    }
                }
                .onMove(perform: moveSpecs)
            }

            Section {
                Button("Reset to Defaults", role: .destructive) {
                    HostKeyCatalog.reset(forMac: isMac)
                    withAnimation {
                        reloadSpecs()
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Customize Host Keys")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reloadSpecs()
        }
        .onChange(of: isMac) { _, _ in
            reloadSpecs()
        }
    }

    private func toggleBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !disabledIDs.contains(id) },
            set: { enabled in
                if enabled {
                    disabledIDs.remove(id)
                } else {
                    disabledIDs.insert(id)
                }
                persist()
            }
        )
    }

    private func moveSpecs(from source: IndexSet, to destination: Int) {
        specs.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    private func reloadSpecs() {
        specs = HostKeyCatalog.orderedSpecs(forMac: isMac)
        disabledIDs = HostKeyCatalog.disabledIDs(forMac: isMac)
    }

    private func persist() {
        HostKeyCatalog.save(orderedIDs: specs.map(\.id), disabledIDs: disabledIDs, forMac: isMac)
    }
}

// MARK: - Per-Host Settings

@objc(HostSettingsEntry)
final class HostSettingsEntry: NSObject {
    @objc(makeViewControllerWithHostUUID:hostName:hostPlatform:)
    static func makeViewController(hostUUID: String, hostName: String, hostPlatform: String?) -> UIViewController {
        let controller = UIHostingController(rootView: HostSettingsModal(hostUUID: hostUUID,
                                                                         hostName: hostName,
                                                                         hostPlatform: hostPlatform))
        controller.modalPresentationStyle = UIDevice.current.userInterfaceIdiom == .pad ? .formSheet : .pageSheet
        return controller
    }
}

private struct HostSettingsModal: View {
    let hostUUID: String
    let hostName: String
    let hostPlatform: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HostSettingsView(hostUUID: hostUUID, hostName: hostName, hostPlatform: hostPlatform)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

@MainActor
@Observable
private final class HostSettingsModel {
    let hostUUID: String
    let hostName: String
    let hostPlatform: String?

    var touchMode: String = "" { didSet { persistString(touchMode, key: HostOverridesStore.keyTouchMode) } }
    var onScreenControls: Int = -1 { didSet { persistOnScreenControls() } }
    var hostKeysVisibility: String = "" { didSet { persistString(hostKeysVisibility, key: HostOverridesStore.keyHostKeysVisibility) } }
    var hostKeysPlacement: String = "" { didSet { persistString(hostKeysPlacement, key: HostOverridesStore.keyHostKeysPlacement) } }
    var resolution: String = "" { didSet { persistString(resolution, key: HostOverridesStore.keyResolution) } }
    var playAudioOnPC: Int = -1 { didSet { persistBool(playAudioOnPC, key: HostOverridesStore.keyPlayAudioOnPC) } }
    var swapCmdCtrl: Int = -1 { didSet { persistBool(swapCmdCtrl, key: HostOverridesStore.keySwapCmdCtrl) } }
    private(set) var hasOverrides = false

    private var loaded = false

    init(hostUUID: String, hostName: String, hostPlatform: String?) {
        self.hostUUID = hostUUID
        self.hostName = hostName
        self.hostPlatform = hostPlatform
        load()
    }

    func load() {
        loaded = false
        let dict = HostOverridesStore.dictionary(forHostUUID: hostUUID)

        if let mode = dict[HostOverridesStore.keyTouchMode] as? String,
           ["touchscreen", "touchpad"].contains(mode) {
            touchMode = mode
        } else {
            touchMode = ""
        }

        if let osc = (dict[HostOverridesStore.keyOnScreenControls] as? NSNumber)?.intValue,
           (0...3).contains(osc) {
            onScreenControls = osc
        } else {
            onScreenControls = -1
        }

        if let visibility = dict[HostOverridesStore.keyHostKeysVisibility] as? String,
           ["show", "hide"].contains(visibility) {
            hostKeysVisibility = visibility
        } else {
            hostKeysVisibility = ""
        }

        if let placement = dict[HostOverridesStore.keyHostKeysPlacement] as? String,
           ["bars", "bottom", "side"].contains(placement) {
            hostKeysPlacement = placement
        } else {
            hostKeysPlacement = ""
        }

        if let res = dict[HostOverridesStore.keyResolution] as? String,
           ["automatic", "1080p", "1440p", "4k"].contains(res) {
            resolution = res
        } else {
            resolution = ""
        }

        if let audio = dict[HostOverridesStore.keyPlayAudioOnPC] as? NSNumber {
            playAudioOnPC = audio.boolValue ? 1 : 0
        } else {
            playAudioOnPC = -1
        }

        if let swap = dict[HostOverridesStore.keySwapCmdCtrl] as? NSNumber {
            swapCmdCtrl = swap.boolValue ? 1 : 0
        } else {
            swapCmdCtrl = -1
        }

        hasOverrides = HostOverridesStore.hasOverrides(hostUUID: hostUUID)
        loaded = true
    }

    func resetToDefaults() {
        HostOverridesStore.clearOverrides(hostUUID: hostUUID)
        load()
    }

    private func persistString(_ value: String, key: String) {
        guard loaded else { return }
        HostOverridesStore.update(hostUUID: hostUUID) { entry in
            if value.isEmpty {
                entry.removeValue(forKey: key)
            } else {
                entry[key] = value
            }
        }
        hasOverrides = HostOverridesStore.hasOverrides(hostUUID: hostUUID)
    }

    private func persistOnScreenControls() {
        guard loaded else { return }
        HostOverridesStore.update(hostUUID: hostUUID) { entry in
            if onScreenControls < 0 {
                entry.removeValue(forKey: HostOverridesStore.keyOnScreenControls)
            } else {
                entry[HostOverridesStore.keyOnScreenControls] = onScreenControls
            }
        }
        hasOverrides = HostOverridesStore.hasOverrides(hostUUID: hostUUID)
    }

    private func persistBool(_ value: Int, key: String) {
        guard loaded else { return }
        HostOverridesStore.update(hostUUID: hostUUID) { entry in
            if value < 0 {
                entry.removeValue(forKey: key)
            } else {
                entry[key] = (value != 0)
            }
        }
        hasOverrides = HostOverridesStore.hasOverrides(hostUUID: hostUUID)
    }
}

struct HostSettingsView: View {
    let hostUUID: String
    let hostName: String
    let hostPlatform: String?

    @State private var model: HostSettingsModel

    init(hostUUID: String, hostName: String, hostPlatform: String?) {
        self.hostUUID = hostUUID
        self.hostName = hostName
        self.hostPlatform = hostPlatform
        _model = State(initialValue: HostSettingsModel(hostUUID: hostUUID,
                                                       hostName: hostName,
                                                       hostPlatform: hostPlatform))
    }

    private var isExplicitMac: Bool {
        hostPlatform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "macos"
    }

    var body: some View {
        Form {
            Section {
                Picker("Touch Mode", selection: $model.touchMode) {
                    Text("Use Global").tag("")
                    Text("Touchscreen").tag("touchscreen")
                    Text("Touchpad").tag("touchpad")
                }
                .settingsPickerValue()

                Picker("On-Screen Controls", selection: $model.onScreenControls) {
                    Text("Use Global").tag(-1)
                    Text("Off").tag(0)
                    Text("Automatic").tag(1)
                    Text("Simple").tag(2)
                    Text("Full").tag(3)
                }
                .settingsPickerValue()
            } header: {
                Text("Input")
                    .foregroundStyle(Color.settingsSecondaryText)
            } footer: {
                SettingsFooter("Settings chosen here override the global defaults whenever you stream from this computer.")
            }

            Section {
                Picker("Host Keys", selection: $model.hostKeysVisibility) {
                    Text("Use Global").tag("")
                    Text("Show").tag("show")
                    Text("Hide").tag("hide")
                }
                .settingsPickerValue()

                Picker("Host Keys Placement", selection: $model.hostKeysPlacement) {
                    Text("Use Global").tag("")
                    Text("In the Black Bars").tag("bars")
                    Text("Bar Along the Bottom").tag("bottom")
                    Text("Bar Down the Side").tag("side")
                }
                .settingsPickerValue()
                .disabled(model.hostKeysVisibility == "hide")
            }

            Section {
                Picker("Resolution", selection: $model.resolution) {
                    Text("Use Global").tag("")
                    Text("Automatic").tag("automatic")
                    Text("1080p").tag("1080p")
                    Text("1440p").tag("1440p")
                    Text("4K").tag("4k")
                }
                .settingsPickerValue()

                Picker("Play Audio on Computer", selection: $model.playAudioOnPC) {
                    Text("Use Global").tag(-1)
                    Text("On").tag(1)
                    Text("Off").tag(0)
                }
                .settingsPickerValue()
            } header: {
                Text("Video and Audio")
                    .foregroundStyle(Color.settingsSecondaryText)
            }

            Section {
                Picker("Swap Command & Control", selection: $model.swapCmdCtrl) {
                    Text("Use Global").tag(-1)
                    Text("On").tag(1)
                    Text("Off").tag(0)
                }
                .settingsPickerValue()
            } footer: {
                SettingsFooter(isExplicitMac
                               ? "Only applies to Windows and other non-Mac computers. This computer reports macOS, so Command and Control are not swapped."
                               : "Applies to Windows and other non-Mac computers. Swaps Command and Control on hardware keyboards.")
            }

            Section {
                Button("Reset to Global Defaults", role: .destructive) {
                    model.resetToDefaults()
                }
                .disabled(!model.hasOverrides)
            }
        }
        .navigationTitle(hostName.isEmpty ? "Host Settings" : hostName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.load()
        }
    }
}
