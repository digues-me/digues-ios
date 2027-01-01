import Chatmail
import Observation
import SwiftUI
import UIKit

/// Pure UIKit inbox grouping pending contact requests (`Blocked::Request`) and unconfirmed group requests.
@MainActor
final class RequestsInboxViewController: UIViewController, UICollectionViewDelegate {
    private let session: CoreSession
    private let store: ChatListStore
    private let model: AppModel
    private let appearance: AppearanceStore
    private let router: TabRouter

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var rowModelsById: [String: ModernChatRowCell.Model] = [:]
    private var rowsById: [String: ChatListStore.Row] = [:]
    private var isObserving = false

    private var currentTheme: DiguesTheme {
        appearance.appTheme(isDark: traitCollection.userInterfaceStyle == .dark)
    }

    init(
        session: CoreSession,
        store: ChatListStore,
        model: AppModel,
        appearance: AppearanceStore,
        router: TabRouter
    ) {
        self.session = session
        self.store = store
        self.model = model
        self.appearance = appearance
        self.router = router
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Requests")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        configureCollectionView()
        applyTheme()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyTheme()
            self.applySnapshot(animated: false)
        }
        applySnapshot(animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isObserving = true
        observeStore()
        applySnapshot(animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isObserving = false
    }

    private func configureCollectionView() {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.showsSeparators = false
        listConfig.backgroundColor = .clear
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self,
                let rowId = self.dataSource.itemIdentifier(for: indexPath),
                let item = self.rowsById[rowId]?.chat
            else { return nil }
            let accept = UIContextualAction(style: .normal, title: String(localized: "Accept")) {
                [weak self] _, _, done in
                guard let self else {
                    done(false)
                    return
                }
                Task { @MainActor in
                    await self.acceptRequest(item)
                    done(true)
                }
            }
            accept.backgroundColor = UIColor(self.currentTheme.accentFill)
            return UISwipeActionsConfiguration(actions: [accept])
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.backgroundColor = .clear
        view.addSubview(collectionView)

        let cellRegistration = UICollectionView.CellRegistration<ModernChatRowCell, String> {
            [weak self] cell, _, rowId in
            guard let self, let cellModel = self.rowModelsById[rowId] else { return }
            cell.configure(cellModel, theme: self.currentTheme)
        }

        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) {
            collectionView, indexPath, rowId in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: rowId)
        }
    }

    private func applyTheme() {
        view.backgroundColor = UIColor(currentTheme.chatList.background)
    }

    private func observeStore() {
        guard isObserving else { return }
        withObservationTracking {
            _ = store.requestRows
            _ = store.mediaPreviews
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving else { return }
                self.applySnapshot(animated: true)
                self.observeStore()
            }
        }
    }

    private func applySnapshot(animated: Bool) {
        let rows = store.requestRows
        let selfName = model.profiles.name(of: store.accountId)
        var newRowsById: [String: ChatListStore.Row] = [:]
        var newModelsById: [String: ModernChatRowCell.Model] = [:]
        var ids: [String] = []
        ids.reserveCapacity(rows.count)
        for row in rows {
            newRowsById[row.id] = row
            let mediaPreview = row.chat.flatMap { store.mediaPreviews[$0.id] }
            newModelsById[row.id] = ModernChatRowCell.makeModel(
                for: row,
                accountId: store.accountId,
                selfName: selfName,
                folderTagColors: [],
                mediaPreview: mediaPreview
            )
            ids.append(row.id)
        }
        rowsById = newRowsById
        rowModelsById = newModelsById

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: animated)

        if ids.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "tray")
            empty.text = String(localized: "No Requests")
            empty.secondaryText = String(localized: "New contact and group requests will appear here.")
            contentUnavailableConfiguration = empty
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let rowId = dataSource.itemIdentifier(for: indexPath),
            let item = rowsById[rowId]?.chat
        else { return }
        Task {
            await router.openChat(item.id, session: session, accountId: store.accountId, seed: item)
        }
    }

    private func acceptRequest(_ item: ChatListItem) async {
        DiguesHaptics.success()
        if item.isContactRequest {
            _ = try? await session.client.request("accept_chat", [store.accountId, item.id], as: Int?.self)
        } else if GroupRequestPreferences.isPending(accountId: store.accountId, chatId: item.id) {
            GroupRequestPreferences.markAccepted(accountId: store.accountId, chatId: item.id)
            _ = try? await session.client.request(
                "set_chat_mute_duration", [store.accountId, item.id, ["kind": "NotMuted"]], as: CoreNull.self)
            model.chatLockSync?.recordLocalChange()
        }
        store.refresh()
    }
}
