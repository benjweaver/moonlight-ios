//
//  StreamStatusCard.swift
//  Moonlight
//
//  The card the stream screen shows while a stream starts, and in place of an alert when
//  starting or streaming fails. The stream screen is always dark (the picture sits on black),
//  so the card uses the dark appearance whatever the rest of the app uses.
//

import SwiftUI
import UIKit

/// What the card shows. The stream screen changes it; the card follows.
@Observable
final class StreamStatusModel {
    enum Phase {
        case starting
        case failed
    }

    var appName: String
    var phase: Phase = .starting
    var stage: String
    var failureTitle = ""
    var failureMessage = ""
    var canRetry = false
    var canGetHelp = false

    var retry: () -> Void = {}
    var close: () -> Void = {}
    var help: () -> Void = {}

    init(appName: String) {
        self.appName = appName
        stage = String(localized: "Starting…")
    }
}

/// The way in from Objective-C: owns the card's view controller and the model it shows.
@objc(StreamStatusController)
final class StreamStatusController: NSObject {
    private let model: StreamStatusModel

    /// Add this as a child of the stream screen, filling its view.
    @objc let viewController: UIViewController

    @objc var onRetry: (() -> Void)? {
        didSet { model.retry = { [weak self] in self?.onRetry?() } }
    }
    @objc var onClose: (() -> Void)? {
        didSet { model.close = { [weak self] in self?.onClose?() } }
    }
    /// Shown as a "Troubleshooting" button on failures when set.
    @objc var onHelp: (() -> Void)? {
        didSet {
            model.help = { [weak self] in self?.onHelp?() }
            model.canGetHelp = onHelp != nil
        }
    }

    @objc init(appName: String) {
        model = StreamStatusModel(appName: appName)
        let host = UIHostingController(rootView: StreamStatusCard(model: model))
        host.view.backgroundColor = .clear
        host.overrideUserInterfaceStyle = .dark
        viewController = host
        super.init()
    }

    /// Shows a stage of starting, in the words `StreamStatusController.describeStage` gives it.
    @objc func showStage(_ stage: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            model.phase = .starting
            model.stage = stage
        }
    }

    /// Replaces the progress with what went wrong.
    @objc func showFailure(title: String, message: String, canRetry: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) {
            model.failureTitle = title
            model.failureMessage = message
            model.canRetry = canRetry
            model.phase = .failed
        }
        // Move VoiceOver to the card so the failure is read out
        UIAccessibility.post(notification: .screenChanged, argument: viewController.view)
    }

    @objc var isShowingFailure: Bool {
        model.phase == .failed
    }

    /// The stage names the streaming library reports ("RTSP handshake", "video stream
    /// establishment", and so on), in plain words. Unknown names are shown as they come.
    @objc static func describeStage(_ name: String) -> String {
        switch name {
        case "platform initialization":
            return String(localized: "Getting ready…")
        case "name resolution":
            return String(localized: "Finding the computer…")
        case "RTSP handshake":
            return String(localized: "Agreeing on stream settings…")
        case "audio stream initialization", "audio stream establishment":
            return String(localized: "Setting up sound…")
        case "video stream initialization", "video stream establishment":
            return String(localized: "Setting up the picture…")
        case "input stream initialization", "input stream establishment":
            return String(localized: "Setting up input…")
        case "control stream initialization", "control stream establishment":
            return String(localized: "Opening the connection…")
        default:
            let words = "\(name) in progress…"
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }
}

struct StreamStatusCard: View {
    let model: StreamStatusModel

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// A phone on its side has little height, so the card packs tighter there
    private var compact: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            // Dims the last picture behind a failure; while starting there's only black behind it
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            // Centered when it fits; scrolls when a long message or large text makes it taller
            GeometryReader { geometry in
                ScrollView {
                    card
                        .frame(maxWidth: compact ? 560 : 440)
                        .padding(Theme.Space.large)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .tint(.white)
    }

    private var card: some View {
        VStack(spacing: compact ? Theme.Space.medium : Theme.Space.large) {
            switch model.phase {
            case .starting:
                starting
            case .failed:
                failed
            }
        }
        .multilineTextAlignment(.center)
        .padding(compact ? Theme.Space.large : Theme.Space.xLarge)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var starting: some View {
        ProgressView()
            .controlSize(.large)
            .accessibilityHidden(true)
        VStack(spacing: Theme.Space.xSmall) {
            Text(model.appName)
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(model.stage)
                .font(.body)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
        }
        Button(String(localized: "Cancel"), role: .cancel, action: model.close)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder
    private var failed: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(compact ? .title : .largeTitle)
            .symbolRenderingMode(.multicolor)
            .accessibilityHidden(true)
        VStack(spacing: Theme.Space.small) {
            Text(model.failureTitle)
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(model.appName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        Text(model.failureMessage)
            .font(.body)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)

        actions

        if model.canGetHelp {
            Button(action: model.help) {
                Label(String(localized: "Troubleshooting"), systemImage: "questionmark.circle")
            }
            .buttonStyle(.borderless)
            .font(.body)
            .frame(minHeight: Theme.minimumTarget)
        }
    }

    /// Close and Retry side by side, or stacked when the text is too large to fit them in a row
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.medium) {
                closeButton
                retryButton
            }
            VStack(spacing: Theme.Space.medium) {
                retryButton
                closeButton
            }
        }
    }

    private var closeButton: some View {
        Button(action: model.close) {
            Text(String(localized: "Close"))
                .frame(maxWidth: .infinity, minHeight: Theme.minimumTarget - Theme.Space.medium)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .keyboardShortcut(model.canRetry ? .cancelAction : .defaultAction)
    }

    @ViewBuilder
    private var retryButton: some View {
        if model.canRetry {
            Button(action: model.retry) {
                Text(String(localized: "Retry"))
                    .frame(maxWidth: .infinity, minHeight: Theme.minimumTarget - Theme.Space.medium)
                    // Black on the white button: 21:1, where white on the system blue is under 4.5:1
                    .foregroundStyle(.black)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
    }
}
