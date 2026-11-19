//
//  SettingsView.swift
//  Moonlight
//
//  The Settings form: Video, Touch and Pointer, Controllers, Audio, and Advanced. Every change
//  is saved as it is made (see SettingsModel).
//

import SwiftUI

/// Sections the debug launch argument -MLModernSettingsSection can scroll to.
enum SettingsSection: String, CaseIterable {
    case video, touch, controllers, audio, advanced
}

struct SettingsView: View {
    @State private var model = SettingsModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// A section to scroll to when the screen opens (used by debug screenshots).
    var initialSection: SettingsSection?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    videoSection
                    touchSection
                    controllersSection
                    audioSection
                    advancedSection
                }
                .onAppear {
                    if let initialSection {
                        proxy.scrollTo(initialSection, anchor: .top)
                    }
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
                }
            }
            .accessibilityValue("\(model.resolution.title), \(model.chosenSize.spokenText)")

            Picker("Frame rate", selection: $model.frameRate) {
                ForEach(model.frameRateChoices, id: \.self) { fps in
                    Text("\(fps) FPS").tag(fps)
                }
            }

            BitrateSlider(model: model)
        } header: {
            Text("Video").id(SettingsSection.video)
        } footer: {
            Text(model.canShow120
                 ? "Set the game to this resolution for the sharpest picture. Changing the resolution or frame rate resets the bitrate to the suggested one."
                 : "Set the game to this resolution for the sharpest picture. Changing the resolution or frame rate resets the bitrate to the suggested one. 120 FPS needs a display faster than 60 Hz.")
        }

        Section {
            Picker("Codec", selection: $model.codec) {
                ForEach(model.codecChoices) { codec in
                    Text(codec.title).tag(codec)
                }
            }

            Toggle("HDR", isOn: $model.hdr)
                .disabled(!model.canShowHDR)
        } footer: {
            Text(codecFooter)
        }

        Section {
            Picker("Frame pacing", selection: $model.smoothestVideo) {
                Text("Lowest latency").tag(false)
                Text("Smoothest video").tag(true)
            }
        } footer: {
            Text("Smoothest video waits for the display to be ready for each frame, which adds a little delay.")
        }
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

            Toggle("Use Apple Pencil as a pen", isOn: $model.pencilAsPen)
                .disabled(!model.isPad)
        } header: {
            Text("Touch and pointer").id(SettingsSection.touch)
        } footer: {
            Text(model.isPad
                 ? "Touchpad moves the pointer like a trackpad; Touchscreen clicks where you touch. As a pen, Apple Pencil sends pressure and tilt to computers that support it."
                 : "Touchpad moves the pointer like a trackpad; Touchscreen clicks where you touch. Apple Pencil works only on iPad.")
        }

        Section {
            Picker("Three-finger swipe", selection: $model.swipeGestures) {
                ForEach(SwipeGesturesChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
        } footer: {
            Text("In Touchscreen mode, swiping with three fingers switches spaces or desktops and opens Mission Control or Task View.")
        }

        Section {
            Picker("Host keys placement", selection: $model.hostKeysPlacement) {
                ForEach(HostKeysPlacement.allCases) { placement in
                    Text(placement.title).tag(placement)
                }
            }
        } footer: {
            Text("Host keys are shortcuts for the computer, such as Dock and Mission Control, shown beside the picture when Touch mode is Touchscreen.")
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
            .disabled(model.touchscreen)
        } header: {
            Text("Controllers").id(SettingsSection.controllers)
        } footer: {
            Text(model.touchscreen
                 ? "On-screen controls aren't available when Touch mode is Touchscreen."
                 : "Automatic shows the buttons a connected controller lacks, and hides them when a keyboard or mouse is connected.")
        }

        Section {
            Picker("Multiple controllers", selection: $model.multiController) {
                Text("Automatic").tag(true)
                Text("Single").tag(false)
            }

            Toggle("Swap A/B and X/Y buttons", isOn: $model.swapButtons)
        } footer: {
            Text("Automatic gives each controller its own player; Single sends every controller as player 1. Swapping suits Nintendo-style layouts.")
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

            Toggle("Play audio on the computer", isOn: $model.playAudioOnComputer)
        } header: {
            Text("Audio").id(SettingsSection.audio)
        } footer: {
            Text("Surround sound uses as many channels as your speakers or headphones have.")
        }
    }

    // MARK: Advanced

    @ViewBuilder private var advancedSection: some View {
        Section {
            Toggle("Optimize game settings", isOn: $model.optimizeGames)
        } header: {
            Text("Advanced").id(SettingsSection.advanced)
        } footer: {
            Text("Lets the computer change a game's settings to suit the stream, where it supports that.")
        }

        Section {
            Toggle("Statistics overlay", isOn: $model.statsOverlay)
        } footer: {
            Text("Shows the stream's frame rate, latency, and dropped frames over the picture.")
        }

        Section {
            Toggle("Citrix X1 mouse", isOn: $model.x1Mouse)
        } footer: {
            Text("Connects a Citrix X1 Bluetooth mouse to the stream.")
        }
    }
}

// MARK: - Bitrate

private struct BitrateSlider: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            LabeledContent("Bitrate") {
                Text(Bitrate.text(model.bitrate))
                    .monospacedDigit()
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
            .accessibilityValue(Bitrate.spokenText(model.bitrate))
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
                Text(footer)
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
        var text = "Safe area leaves out the edges that the camera housing and rounded corners cover. Full screen uses the whole display."
        if !model.canStream4K {
            text += " 4K needs a device that can decode HEVC in hardware."
        }
        return text
    }

    private func detail(_ choice: ResolutionChoice, size: PixelSize, available: Bool) -> String {
        if choice == .custom && size == .zero {
            return "Enter a size"
        }
        return available ? size.text : "\(size.text), needs HEVC decoding"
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
                        .foregroundStyle(Color(uiColor: available ? .label : .secondaryLabel))
                    Text(detail(choice, size: size, available: available))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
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
        .accessibilityValue(available
            ? (choice == .custom && size == .zero ? "Not set" : size.spokenText)
            : "\(size.spokenText), needs HEVC decoding")
        .accessibilityHint(choice == .custom ? "Enter a width and height" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
