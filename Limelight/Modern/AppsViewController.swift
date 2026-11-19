//
//  AppsViewController.swift
//  Moonlight
//
//  A computer's apps, pushed above the Computers screen. MainFrameViewController fetches the
//  list, loads the art, and starts streams; this shows the grid and reports what the user does.
//

import UIKit

@objc protocol AppsViewControllerDelegate: AnyObject {
    @objc(appsViewController:didSelectApp:sourceView:)
    func appsViewController(_ controller: AppsViewController, didSelect app: TemporaryApp, sourceView: UIView)

    /// The context menu for an app, or nil for none.
    @objc(appsViewController:menuForApp:sourceView:)
    func appsViewController(_ controller: AppsViewController, menuFor app: TemporaryApp, sourceView: UIView) -> UIMenu?

    /// The app's box art if it's ready, or nil to show a placeholder until reloadArt(for:).
    @objc(appsViewController:boxArtForApp:)
    func appsViewController(_ controller: AppsViewController, boxArtFor app: TemporaryApp) -> UIImage?

    @objc(appsViewControllerDidPullToRefresh:)
    func appsViewControllerDidPullToRefresh(_ controller: AppsViewController)

    @objc(appsViewControllerWillAppear:)
    func appsViewControllerWillAppear(_ controller: AppsViewController)

    /// The user went back to the Computers screen.
    @objc(appsViewControllerDidClose:)
    func appsViewControllerDidClose(_ controller: AppsViewController)
}

@objc(AppsViewController)
final class AppsViewController: UICollectionViewController {
    @objc let host: TemporaryHost
    @objc private(set) var showsHiddenApps: Bool
    private weak var delegate: AppsViewControllerDelegate?
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var apps: [TemporaryApp] = []
    private var appsByID: [String: TemporaryApp] = [:]
    private var hasList = false
    private var shownRunningID: String?
    private var shownHidden: [String: Bool] = [:]
    private var runningTimer: Timer?

    @objc init(host: TemporaryHost, showsHiddenApps: Bool, delegate: AppsViewControllerDelegate) {
        self.host = host
        self.showsHiddenApps = showsHiddenApps
        self.delegate = delegate
        super.init(collectionViewLayout: Self.makeLayout())
        title = host.name
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .mlBackground
        collectionView.alwaysBounceVertical = true
        collectionView.allowsFocus = true

        let registration = UICollectionView.CellRegistration<AppCell, String> { [weak self] cell, _, id in
            guard let self, let app = self.appsByID[id] else { return }
            cell.configure(name: app.name ?? "", art: self.delegate?.appsViewController(self, boxArtFor: app),
                           isRunning: self.isRunning(app), isHidden: app.hidden)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }

        collectionView.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.appsViewControllerDidPullToRefresh(self)
        })

        applySnapshot(animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The stream screen hides the bar; bring it back when the stream ends.
        navigationController?.setNavigationBarHidden(false, animated: animated)
        delegate?.appsViewControllerWillAppear(self)
        startWatchingRunningApp()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        runningTimer?.invalidate()
        runningTimer = nil
        if isMovingFromParent {
            delegate?.appsViewControllerDidClose(self)
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(title: "Refresh Apps", action: #selector(refreshFromKeyboard), input: "r", modifierFlags: .command)]
    }

    @objc private func refreshFromKeyboard() {
        collectionView.refreshControl?.beginRefreshing()
        delegate?.appsViewControllerDidPullToRefresh(self)
    }

    // MARK: - Updates from MainFrameViewController

    /// Shows these apps. The running one goes first; the rest keep the order given.
    @objc func setApps(_ newApps: [TemporaryApp]) {
        apps = newApps
        hasList = true
        applySnapshot(animated: viewIfLoaded?.window != nil)
    }

    /// The app's art is ready, or the app changed (such as being hidden).
    @objc func reloadApp(_ app: TemporaryApp) {
        guard let dataSource, let id = app.id else { return }
        var snapshot = dataSource.snapshot()
        guard snapshot.indexOfItem(id) != nil else { return }
        snapshot.reconfigureItems([id])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc func endRefreshing() {
        collectionView.refreshControl?.endRefreshing()
    }

    // MARK: - Showing the list

    private func isRunning(_ app: TemporaryApp) -> Bool {
        guard let id = app.id, let current = host.currentGame else { return false }
        return id == current
    }

    private func applySnapshot(animated: Bool) {
        guard let dataSource else { return }
        let running = apps.filter(isRunning)
        let ordered = running + apps.filter { !isRunning($0) }

        var ids: [String] = []
        var byID: [String: TemporaryApp] = [:]
        for app in ordered {
            guard let id = app.id, byID[id] == nil else { continue }
            ids.append(id)
            byID[id] = app
        }

        let runningID = running.first?.id
        let changed = ids.filter { id in
            guard let app = byID[id] else { return false }
            return shownHidden[id] != app.hidden || id == runningID || id == shownRunningID
        }
        appsByID = byID
        shownRunningID = runningID
        shownHidden = byID.mapValues { $0.hidden }

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids)
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        snapshot.reconfigureItems(changed.filter { shown.contains($0) })
        dataSource.apply(snapshot, animatingDifferences: animated)
        updateEmptyState()
    }

    /// The computer reports which app is running when discovery polls it, so look for a change
    /// while this screen shows, the way the old grid did.
    private func startWatchingRunningApp() {
        guard runningTimer == nil else { return }
        runningTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let running = self.apps.first(where: self.isRunning)?.id
            if running != self.shownRunningID {
                self.applySnapshot(animated: true)
            }
        }
    }

    private func updateEmptyState() {
        guard hasList, appsByID.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "square.grid.2x2")
        config.text = "No apps"
        config.secondaryText = showsHiddenApps || host.appList.isEmpty
            ? "\(host.name) isn't sharing any apps. Add some in Sunshine, then pull down to refresh."
            : "Every app on \(host.name) is hidden. Touch and hold the computer and choose View All Apps to see them."
        // The default secondary gray is under 4.5:1 on the light background
        config.secondaryTextProperties.color = .label
        config.imageProperties.tintColor = .label
        contentUnavailableConfiguration = config
    }

    // MARK: - Layout

    static func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let traits = environment.traitCollection
            let spacing = Theme.Space.large
            let sideInset = traits.horizontalSizeClass == .regular ? Theme.Space.xLarge : Theme.Space.large
            let width = environment.container.effectiveContentSize.width - sideInset * 2
            // Let the art grow a little with larger text so the names under it have room.
            let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: Theme.appCardWidth, compatibleWith: traits)
            let target = min(width, min(scaled, Theme.appCardWidth * 1.25))
            // Art may shrink a little below the target to fit another column (three on a phone
            // held upright), but no further.
            let columns = max(1, Int((width + spacing) / (target * 0.85 + spacing)))
            let itemWidth = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let height = AppCell.height(forWidth: itemWidth, traits: traits)

            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)), heightDimension: .absolute(height)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(height)),
                repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = Theme.Space.xLarge
            section.contentInsets = NSDirectionalEdgeInsets(top: Theme.Space.small, leading: sideInset,
                                                            bottom: Theme.Space.xLarge, trailing: sideInset)
            return section
        }
    }

    // MARK: - UICollectionViewDelegate

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath), let app = appsByID[id],
              let cell = collectionView.cellForItem(at: indexPath) else { return }
        delegate?.appsViewController(self, didSelect: app, sourceView: cell)
    }

    override func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                                 point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath), let app = appsByID[id],
              let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return self.delegate?.appsViewController(self, menuFor: app, sourceView: cell)
        }
    }
}
