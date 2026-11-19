//
//  HostsSampleStream.swift
//  Moonlight
//
//  A stand-in stream screen for debug builds with sample data, for checking the way in and out of
//  a stream without a computer.
//

import UIKit

#if DEBUG
/// A stand-in for the stream screen in sample-data builds: black, sized like the stream, with a
/// way out that leaves the way the stream screen does (popping to the root), and a way to start
/// over in place the way it reconnects. It says which orientations it supports only when told
/// to, like the stream screen at Automatic resolution; otherwise it gets the landscape a stream
/// screen without its own answer gets.
@objc(HostsSampleStreamViewController)
class HostsSampleStreamViewController: UIViewController {
    @objc let appName: String
    @objc let streamSize: CGSize
    private let label = UILabel()

    @objc init(appName: String, streamSize: CGSize) {
        self.appName = appName
        self.streamSize = streamSize
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// A sample stream at Automatic resolution, which turns with the device.
    @objc static func make(appName: String, streamSize: CGSize, followsDisplay: Bool) -> HostsSampleStreamViewController {
        followsDisplay
            ? HostsSampleAutomaticStreamViewController(appName: appName, streamSize: streamSize)
            : HostsSampleStreamViewController(appName: appName, streamSize: streamSize)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark

        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center

        var leave = UIButton.Configuration.filled()
        leave.title = "Leave Sample Stream"
        let leaveButton = UIButton(configuration: leave, primaryAction: UIAction { [weak self] _ in
            _ = self?.navigationController?.popToRootViewController(animated: true)
        })
        var again = UIButton.Configuration.gray()
        again.title = "Reconnect in Place"
        let againButton = UIButton(configuration: again, primaryAction: UIAction { [weak self] _ in
            self?.reconnectInPlace()
        })

        let stack = UIStackView(arrangedSubviews: [label, leaveButton, againButton])
        stack.axis = .vertical
        stack.spacing = Theme.Space.large
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Theme.Space.large),
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        label.text = "\(appName)\nStream \(Int(streamSize.width))×\(Int(streamSize.height)) pixels\n"
            + "Screen \(Int(view.bounds.width))×\(Int(view.bounds.height)) points"
    }

    /// Starts over on a fresh screen in this one's place, as the stream screen does to retry or
    /// to reconnect at a new size.
    private func reconnectInPlace() {
        guard let navigation = navigationController,
              let index = navigation.viewControllers.firstIndex(of: self) else { return }
        var stack = navigation.viewControllers
        stack[index] = Self.make(appName: appName, streamSize: streamSize,
                                 followsDisplay: self is HostsSampleAutomaticStreamViewController)
        navigation.setViewControllers(stack, animated: false)
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}

private final class HostsSampleAutomaticStreamViewController: HostsSampleStreamViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
}
#endif
