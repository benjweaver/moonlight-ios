//
//  HostsGrid.swift
//  Moonlight
//
//  The grid of computers on the Computers screen. MainFrameViewController keeps the list of
//  computers and does the networking; this draws the list and reports what the user does with it.
//

import UIKit

@objc protocol HostsGridDelegate: AnyObject {
    @objc(hostsGrid:didSelectHost:sourceView:)
    func hostsGrid(_ grid: HostsGrid, didSelect host: TemporaryHost, sourceView: UIView)

    /// The context menu for a computer, or nil for none.
    @objc(hostsGrid:menuForHost:sourceView:)
    func hostsGrid(_ grid: HostsGrid, menuFor host: TemporaryHost, sourceView: UIView) -> UIMenu?

    /// The card's button: the one of Show Apps and Connect to Desktop that a tap doesn't do.
    @objc(hostsGrid:didChooseAction:forHost:sourceView:)
    func hostsGrid(_ grid: HostsGrid, didChoose action: HostCardAction, for host: TemporaryHost, sourceView: UIView)

    /// The card's Quit button: quit what the computer is running.
    @objc(hostsGrid:didChooseQuitForHost:sourceView:)
    func hostsGrid(_ grid: HostsGrid, didChooseQuitFor host: TemporaryHost, sourceView: UIView)

    @objc(hostsGridDidPullToRefresh:)
    func hostsGridDidPullToRefresh(_ grid: HostsGrid)

    @objc(hostsGridDidTapAddComputer:)
    func hostsGridDidTapAddComputer(_ grid: HostsGrid)
}

@objc(HostsGrid)
final class HostsGrid: NSObject, UICollectionViewDelegate {
    private weak var viewController: UICollectionViewController?
    private weak var delegate: HostsGridDelegate?
    private let collectionView: UICollectionView
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var hostsByID: [String: TemporaryHost] = [:]
    private var shownStatus: [String: (name: String, status: HostCardStatus, running: String?)] = [:]
    private var stateTimer: Timer?
    /// What a tap on an online, paired card does, as last shown
    private var tapAction = HostCardAction.tapAction
    /// Whether any card has a button, which makes every card taller so rows line up
    private var showsButtons = false
    private var defaultsObserver: NSObjectProtocol?

    @objc init(viewController: UICollectionViewController, delegate: HostsGridDelegate) {
        self.viewController = viewController
        self.delegate = delegate
        collectionView = viewController.collectionView
        super.init()

        collectionView.collectionViewLayout = makeLayout()
        collectionView.backgroundColor = .mlBackground
        collectionView.alwaysBounceVertical = true
        collectionView.allowsFocus = true
        collectionView.delegate = self

        let registration = UICollectionView.CellRegistration<HostCell, String> { [weak self] cell, _, id in
            guard let self, let host = self.hostsByID[id] else { return }
            cell.configure(with: host, tapAction: self.tapAction)
            cell.onAction = { [weak self, weak host] action, view in
                guard let self, let host else { return }
                self.delegate?.hostsGrid(self, didChoose: action, for: host, sourceView: view)
            }
            cell.onQuit = { [weak self, weak host] view in
                guard let self, let host else { return }
                self.delegate?.hostsGrid(self, didChooseQuitFor: host, sourceView: view)
            }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }

        let refresh = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] action in
            guard let self else { return }
            self.delegate?.hostsGridDidPullToRefresh(self)
            // Discovery keeps running on its own, so there's no moment it "finishes"; show the
            // spinner long enough to read as a fresh look.
            let control = action.sender as? UIRefreshControl
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                control?.endRefreshing()
            }
        })
        collectionView.refreshControl = refresh

        updateEmptyState()

        // Settings can change what a tap does while this screen is underneath it
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tapActionMayHaveChanged()
            }
        }
    }

    deinit {
        stateTimer?.invalidate()
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    private func tapActionMayHaveChanged() {
        let action = HostCardAction.tapAction
        guard action != tapAction else { return }
        tapAction = action
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    /// Cards grow to fit a button when any computer is online and paired.
    private func updateShowsButtons() {
        let shows = hostsByID.values.contains { HostCardStatus(host: $0) == .online }
        guard shows != showsButtons else { return }
        showsButtons = shows
        collectionView.collectionViewLayout.invalidateLayout()
    }

    /// The computer's state in the words its card uses, such as "Online" or "Not paired".
    @objc(statusTextForHost:)
    static func statusText(for host: TemporaryHost) -> String {
        HostCardStatus(host: host).title
    }

    /// Shows these computers, in this order.
    @objc func setHosts(_ hosts: [TemporaryHost]) {
        var ids: [String] = []
        var byID: [String: TemporaryHost] = [:]
        for host in hosts where byID[host.uuid] == nil {
            ids.append(host.uuid)
            byID[host.uuid] = host
        }
        hostsByID = byID

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids)
        let changed = ids.filter { id in
            guard let shown = shownStatus[id], let host = byID[id] else { return false }
            return shown.name != host.name || shown.status != HostCardStatus(host: host)
                || shown.running != HostRunningApp.name(on: host)
        }
        snapshot.reconfigureItems(changed)
        rememberShownStatus()
        updateShowsButtons()

        let animate = collectionView.window != nil
        dataSource.apply(snapshot, animatingDifferences: animate)
        updateEmptyState()
    }

    /// Discovery changes a computer's state without saying so, so look for changes while the grid
    /// is showing, the way the old screen did.
    @objc func startWatchingStates() {
        guard stateTimer == nil else { return }
        stateTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.reconfigureChangedHosts()
        }
    }

    /// Lays the grid out afresh. A grid resized while hidden under the Apps screen (such as when
    /// the device turns there) keeps cards and the large title laid out for the old size.
    @objc func relayOutAfterResize() {
        var snapshot = dataSource.snapshot()
        snapshot.reloadItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.collectionViewLayout.invalidateLayout()
        scrollToTop()
        // The header's height isn't settled while this screen is on its way back (it is shorter
        // on a phone held sideways), and a top worked out too early leaves the cards tucked under
        // it. Do it again once the screen is laid out, and once it has finished appearing.
        for delay in [0.0, 0.5, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.scrollToTop()
            }
        }
    }

    /// Has the navigation stack place its bar again. Coming back sideways from the stream (which
    /// hides the status bar) leaves the bar drawn lower than the safe area says, so the first row
    /// rests under it; showing the bar afresh puts the two back in step.
    private func refreshHeader() {
        guard let nav = viewController?.navigationController, !nav.isNavigationBarHidden,
              nav.topViewController === viewController else { return }
        nav.setNavigationBarHidden(true, animated: false)
        nav.setNavigationBarHidden(false, animated: false)
        nav.view.setNeedsLayout()
        nav.view.layoutIfNeeded()
    }

    /// Puts the first row just under the header, unless the user is scrolling.
    private func scrollToTop() {
        guard !collectionView.isDragging, !collectionView.isDecelerating else { return }
        collectionView.layoutIfNeeded()
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
    }

    /// After the screen turns: a grid that was at the top stays at the top, under the new header.
    @objc func settleAfterTurn() {
        refreshHeader()
        let rest = -collectionView.adjustedContentInset.top
        let fits = collectionView.contentSize.height + collectionView.adjustedContentInset.bottom <= collectionView.bounds.height + rest
        // Within a header's height of the top counts as at the top
        if fits || collectionView.contentOffset.y < rest + 120 {
            scrollToTop()
        }
    }

    @objc func stopWatchingStates() {
        stateTimer?.invalidate()
        stateTimer = nil
    }

    private func reconfigureChangedHosts() {
        var snapshot = dataSource.snapshot()
        let changed = snapshot.itemIdentifiers.filter { id in
            guard let host = hostsByID[id], let shown = shownStatus[id] else { return false }
            return shown.name != host.name || shown.status != HostCardStatus(host: host)
                || shown.running != HostRunningApp.name(on: host)
        }
        guard !changed.isEmpty else { return }
        snapshot.reconfigureItems(changed)
        rememberShownStatus()
        updateShowsButtons()
        dataSource.apply(snapshot, animatingDifferences: true)
    }

    private func rememberShownStatus() {
        shownStatus = hostsByID.mapValues {
            (name: $0.name, status: HostCardStatus(host: $0), running: HostRunningApp.name(on: $0))
        }
    }

    private func updateEmptyState() {
        guard let viewController else { return }
        if hostsByID.isEmpty {
            // A small spinner says Moonlight is still looking; the words say what to do meanwhile.
            var config = UIContentUnavailableConfiguration.loading()
            config.text = "Looking for computers"
            config.textProperties.font = .preferredFont(forTextStyle: .title3)
            config.textProperties.color = .label
            config.secondaryText = "Moonlight finds computers running Sunshine on this network. "
                + "If yours doesn't appear, add it by its address."
            // The system's secondary gray and white-on-blue both measured under 4.5:1 here, so the
            // words use the label color and the button inverts it.
            config.secondaryTextProperties.color = .label
            var button = UIButton.Configuration.filled()
            button.baseBackgroundColor = .label
            button.baseForegroundColor = .systemBackground
            button.title = "Add Computer"
            button.image = UIImage(systemName: "plus")
            button.imagePadding = Theme.Space.small
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let self else { return }
                self.delegate?.hostsGridDidTapAddComputer(self)
            }
            viewController.contentUnavailableConfiguration = config
        } else {
            viewController.contentUnavailableConfiguration = nil
        }
    }

    // MARK: - Layout

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            let traits = environment.traitCollection
            let spacing = Theme.Space.medium
            let sideInset = traits.horizontalSizeClass == .regular ? Theme.Space.xLarge : Theme.Space.large
            let width = environment.container.effectiveContentSize.width - sideInset * 2
            // A phone on its side is wide and short: fewer, wider cards, so a card's status and its
            // Quit button have room and the row isn't mostly empty
            let cardWidth = traits.verticalSizeClass == .compact ? Theme.hostCardWidth * 1.4 : Theme.hostCardWidth
            let target = min(width, UIFontMetrics(forTextStyle: .body).scaledValue(for: cardWidth,
                                                                                    compatibleWith: traits))
            let columns = max(1, Int((width + spacing) / (target + spacing)))
            let height = HostCell.height(for: traits, withButton: self?.showsButtons ?? false)

            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)), heightDimension: .absolute(height)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(height)),
                repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = NSDirectionalEdgeInsets(top: Theme.Space.small, leading: sideInset,
                                                            bottom: Theme.Space.xLarge, trailing: sideInset)
            return section
        }
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath), let host = hostsByID[id],
              let cell = collectionView.cellForItem(at: indexPath) else { return }
        delegate?.hostsGrid(self, didSelect: host, sourceView: cell)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath), let host = hostsByID[id],
              let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return self.delegate?.hostsGrid(self, menuFor: host, sourceView: cell)
        }
    }
}
