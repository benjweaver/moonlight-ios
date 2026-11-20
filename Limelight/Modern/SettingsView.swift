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
            SettingsFooter("In Touchscreen mode, swiping with three fingers switches spaces or desktops and opens Mission Control or Task View.")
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
            .disabled(model.touchscreen)
        } header: {
            Text("Controllers").id(SettingsSection.controllers)
                .foregroundStyle(Color.settingsSecondaryText)
        } footer: {
            SettingsFooter(model.touchscreen
                 ? "On-screen controls aren't available when Touch mode is Touchscreen."
                 : "Automatic shows the buttons a connected controller lacks, and hides them when a keyboard or mouse is connected.")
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
