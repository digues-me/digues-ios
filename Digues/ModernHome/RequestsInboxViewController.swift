import Chatmail
import Observation
import SwiftUI
import UIKit

/// Pure UIKit inbox grouping pending group invitations and contact requests (`Blocked::Request`).
@MainActor
final class RequestsInboxViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Int, Hashable {
        case groups
        case contacts

        var title: String {
            switch self {
            case .groups: String(localized: "Groups")
            case .contacts: String(localized: "Contacts")
            }
        }
    }

    private let session: CoreSession
    private let store: ChatListStore
    private let model: AppModel
    private let appearance: AppearanceStore
    private let router: TabRouter

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, String>!
    private var rowModelsById: [String: ModernChatRowCell.Model] = [:]
    private var rowsById: [String: ChatListStore.Row] = [:]
    private var isObserving = false
    private var observationGeneration = 0
    private var hadRequests = false
    private var didAutoPop = false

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
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: Self, _) in
            self.applyTheme()
            self.applySnapshot(animated: false, reconfigureAll: true)
        }
        applySnapshot(animated: false, reconfigureAll: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        deselectRowsWithTransition(animated: animated)
        isObserving = true
        observationGeneration &+= 1
        observeStore(generation: observationGeneration)
        applySnapshot(animated: false, reconfigureAll: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isObserving = false
        observationGeneration &+= 1
    }

    private func deselectRowsWithTransition(animated: Bool) {
        guard let selected = collectionView.indexPathsForSelectedItems, !selected.isEmpty else { return }
        if let coordinator = transitionCoordinator {
            coordinator.animate(
                alongsideTransition: { _ in
                    for indexPath in selected {
                        self.collectionView.deselectItem(at: indexPath, animated: animated)
                    }
                },
                completion: { context in
                    if context.isCancelled {
                        for indexPath in selected {
                            self.collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
                        }
                    }
                }
            )
        } else {
            for indexPath in selected {
                collectionView.deselectItem(at: indexPath, animated: animated)
            }
        }
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
            listConfig.backgroundColor = .clear
            listConfig.showsSeparators = true
            listConfig.headerMode = .supplementary
            let sectionCount = self?.dataSource.snapshot().numberOfSections ?? 0
            listConfig.footerMode = sectionIndex == max(0, sectionCount - 1) ? .supplementary : .none
            listConfig.itemSeparatorHandler = { [weak self] indexPath, configuration in
                var config = configuration
                if let theme = self?.currentTheme {
                    config.color = UIColor(theme.list.separator)
                }
                config.topSeparatorVisibility = .hidden
                let section = self?.dataSource.sectionIdentifier(for: indexPath.section)
                let count = section.map { self?.dataSource.snapshot().numberOfItems(inSection: $0) ?? 0 } ?? 0
                let isLast = indexPath.item == max(0, count - 1)
                config.bottomSeparatorVisibility = isLast ? .hidden : .visible
                config.bottomSeparatorInsets = NSDirectionalEdgeInsets(
                    top: 0, leading: DiguesMetrics.ChatList.separatorLeadingInset, bottom: 0, trailing: 16)
                return config
            }
            listConfig.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.leadingSwipeActions(for: indexPath)
            }
            listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.trailingSwipeActions(for: indexPath)
            }
            return NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: layoutEnvironment)
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.alwaysBounceVertical = true
        collectionView.backgroundColor = .clear
        view.addSubview(collectionView)

        let cellRegistration = UICollectionView.CellRegistration<ModernChatRowCell, String> {
            [weak self] cell, _, rowId in
            guard let self, let cellModel = self.rowModelsById[rowId], let item = self.rowsById[rowId]?.chat else {
                return
            }
            let theme = self.currentTheme
            cell.configure(cellModel, theme: theme)
            cell.configurationUpdateHandler = { [weak self] cell, state in
                guard let self else { return }
                let fill = UIColor(self.currentTheme.chatList.background)
                let highlighted = UIColor(self.currentTheme.chatList.highlightedBackground)
                var background = UIBackgroundConfiguration.listCell().updated(for: state)
                background.backgroundColor = (state.isSwiped || state.isHighlighted || state.isSelected) ? highlighted : fill
                cell.backgroundConfiguration = background
            }
            cell.accessibilityCustomActions = self.accessibilityActions(for: item)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let self, let section = self.dataSource.sectionIdentifier(for: indexPath.section) else { return }
            var content = UIListContentConfiguration.header()
            content.text = section.title
            content.textProperties.font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: self.traitCollection)
                .withWeight(.semibold)
            content.textProperties.color = UIColor(self.currentTheme.list.secondaryText)
            content.textProperties.transform = .none
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 6, trailing: 16)
            header.contentConfiguration = content
            var background = UIBackgroundConfiguration.clear()
            background.backgroundColor = UIColor(self.currentTheme.chatList.background)
            header.backgroundConfiguration = background
        }

        let footerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionFooter
        ) { [weak self] footer, _, _ in
            guard let self else { return }
            var content = UIListContentConfiguration.footer()
            content.text = String(
                localized:
                    "Senders won't know you've seen these until you accept. Group requests stay muted until you accept."
            )
            content.textProperties.font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: self.traitCollection)
            content.textProperties.color = UIColor(self.currentTheme.list.secondaryText)
            content.textProperties.numberOfLines = 0
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 20, trailing: 16)
            footer.contentConfiguration = content
            footer.backgroundConfiguration = .clear()
        }

        dataSource = UICollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) {
            collectionView, indexPath, rowId in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: rowId)
        }
        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == UICollectionView.elementKindSectionHeader {
                return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
            }
            return collectionView.dequeueConfiguredReusableSupplementary(using: footerRegistration, for: indexPath)
        }
    }

    private func applyTheme() {
        view.backgroundColor = UIColor(currentTheme.chatList.background)
    }

    private func observeStore(generation: Int) {
        guard isObserving, generation == observationGeneration else { return }
        withObservationTracking {
            _ = store.requestRows
            _ = store.mediaPreviews
            _ = store.nativePreviews
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving, self.observationGeneration == generation else { return }
                self.applySnapshot(animated: true, reconfigureAll: false)
                self.observeStore(generation: generation)
            }
        }
    }

    private func applySnapshot(animated: Bool, reconfigureAll: Bool) {
        let rows = store.requestRows
        let selfName = model.profiles.name(of: store.accountId)
        let previousModels = rowModelsById

        var newRowsById: [String: ChatListStore.Row] = [:]
        var newModelsById: [String: ModernChatRowCell.Model] = [:]
        var groupIds: [String] = []
        var contactIds: [String] = []
        var changedIds: [String] = []

        for row in rows {
            guard let item = row.chat else { continue }
            newRowsById[row.id] = row
            let mediaPreview = store.mediaPreviews[item.id]
            let nativePreview = store.nativePreviews[item.id]
            let cellModel = ModernChatRowCell.makeModel(
                for: row,
                accountId: store.accountId,
                selfName: selfName,
                folderTagColors: [],
                mediaPreview: mediaPreview,
                nativePreview: nativePreview,
                isInboxItem: true
            )
            newModelsById[row.id] = cellModel
            if item.chatType == "Group" && !item.isContactRequest {
                groupIds.append(row.id)
            } else {
                contactIds.append(row.id)
            }
            if reconfigureAll || (previousModels[row.id] != nil && previousModels[row.id] != cellModel) {
                changedIds.append(row.id)
            }
        }

        rowsById = newRowsById
        rowModelsById = newModelsById

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        if !groupIds.isEmpty {
            snapshot.appendSections([.groups])
            snapshot.appendItems(groupIds, toSection: .groups)
        }
        if !contactIds.isEmpty {
            snapshot.appendSections([.contacts])
            snapshot.appendItems(contactIds, toSection: .contacts)
        }
        if !changedIds.isEmpty {
            snapshot.reconfigureItems(changedIds)
        }
        dataSource.apply(snapshot, animatingDifferences: animated)

        let total = groupIds.count + contactIds.count
        if total > 0 {
            hadRequests = true
            contentUnavailableConfiguration = nil
        } else {
            if hadRequests, !didAutoPop, isObserving {
                didAutoPop = true
                router.pop()
                return
            }
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "tray")
            empty.text = String(localized: "No Requests")
            empty.secondaryText = String(localized: "New contact and group requests will appear here.")
            contentUnavailableConfiguration = empty
        }
    }

    // MARK: - Selection & Context Menu

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let rowId = dataSource.itemIdentifier(for: indexPath),
            let item = rowsById[rowId]?.chat
        else {
            collectionView.deselectItem(at: indexPath, animated: true)
            return
        }
        DiguesHaptics.impact(.light)
        Task {
            let pushed = await router.openChat(item.id, session: session, accountId: store.accountId, seed: item)
            if !pushed {
                collectionView.deselectItem(at: indexPath, animated: true)
            }
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
            let rowId = dataSource.itemIdentifier(for: indexPath),
            let item = rowsById[rowId]?.chat
        else { return nil }

        return UIContextMenuConfiguration(
            identifier: rowId as NSString,
            previewProvider: { [session, store, model, appearance] in
                if ChatLockPreferences.isLocked(accountId: store.accountId, chatId: item.id) {
                    let card = LockedChatPreviewCard(item: item)
                    let controller = UIHostingController(rootView: card.appEnvironment(model, appearance: appearance))
                    controller.view.backgroundColor = .clear
                    controller.preferredContentSize = CGSize(width: 0, height: LockedChatPreviewCard.preferredHeight)
                    return controller
                }
                let card = ChatPreviewCard(
                    session: session,
                    accountId: store.accountId,
                    chatId: item.id,
                    title: item.displayName,
                    onReady: {}
                )
                let controller = UIHostingController(rootView: card.appEnvironment(model, appearance: appearance))
                controller.view.backgroundColor = .clear
                return controller
            },
            actionProvider: { [weak self] _ in
                guard let self else { return nil }
                let accept = UIAction(
                    title: String(localized: "Accept"),
                    image: UIImage(systemName: "checkmark.circle")
                ) { [weak self] _ in
                    guard let self else { return }
                    Task { await self.acceptRequest(item) }
                }
                let decline: UIAction
                if item.isContactRequest {
                    decline = UIAction(
                        title: String(localized: "Block"),
                        image: UIImage(systemName: "hand.raised"),
                        attributes: .destructive
                    ) { [weak self] _ in
                        self?.confirmDecline(item)
                    }
                } else {
                    decline = UIAction(
                        title: String(localized: "Leave Group"),
                        image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
                        attributes: .destructive
                    ) { [weak self] _ in
                        self?.confirmDecline(item)
                    }
                }
                return UIMenu(children: [accept, decline])
            }
        )
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating
    ) {
        guard let rowId = configuration.identifier as? String,
            let item = rowsById[rowId]?.chat
        else { return }
        animator.addCompletion { [weak self] in
            guard let self else { return }
            Task {
                await self.router.openChat(item.id, session: self.session, accountId: self.store.accountId, seed: item)
            }
        }
    }

    // MARK: - Swipes & Accessibility

    private func leadingSwipeActions(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let rowId = dataSource.itemIdentifier(for: indexPath),
            let item = rowsById[rowId]?.chat
        else { return nil }

        let accept = UIContextualAction(style: .normal, title: String(localized: "Accept")) { [weak self] _, _, done in
            guard let self else {
                done(false)
                return
            }
            Task { @MainActor in
                let ok = await self.acceptRequest(item)
                done(ok)
            }
        }
        accept.image = UIImage(systemName: "checkmark.circle.fill")
        accept.backgroundColor = UIColor(currentTheme.accentFill)
        let config = UISwipeActionsConfiguration(actions: [accept])
        config.performsFirstActionWithFullSwipe = true
        return config
    }

    private func trailingSwipeActions(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let rowId = dataSource.itemIdentifier(for: indexPath),
            let item = rowsById[rowId]?.chat
        else { return nil }

        let title = item.isContactRequest ? String(localized: "Block") : String(localized: "Leave")
        let symbol = item.isContactRequest ? "hand.raised.fill" : "rectangle.portrait.and.arrow.right"
        let decline = UIContextualAction(style: .destructive, title: title) { [weak self] _, _, done in
            guard let self else {
                done(false)
                return
            }
            done(false)
            self.confirmDecline(item)
        }
        decline.image = UIImage(systemName: symbol)
        decline.backgroundColor = UIColor(currentTheme.list.destructive)
        let config = UISwipeActionsConfiguration(actions: [decline])
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    private func accessibilityActions(for item: ChatListItem) -> [UIAccessibilityCustomAction] {
        let accept = UIAccessibilityCustomAction(name: String(localized: "Accept")) { [weak self] _ in
            guard let self else { return false }
            Task { await self.acceptRequest(item) }
            return true
        }
        let declineTitle = item.isContactRequest ? String(localized: "Block") : String(localized: "Leave Group")
        let decline = UIAccessibilityCustomAction(name: declineTitle) { [weak self] _ in
            self?.confirmDecline(item)
            return true
        }
        return [accept, decline]
    }

    // MARK: - Request Actions

    @discardableResult
    private func acceptRequest(_ item: ChatListItem) async -> Bool {
        do {
            if item.isContactRequest {
                _ = try await session.client.request("accept_chat", [store.accountId, item.id], as: Int?.self)
            } else if GroupRequestPreferences.isPending(accountId: store.accountId, chatId: item.id) {
                _ = try await session.client.request(
                    "set_chat_mute_duration", [store.accountId, item.id, ["kind": "NotMuted"]], as: CoreNull.self)
                GroupRequestPreferences.markAccepted(accountId: store.accountId, chatId: item.id)
                model.chatLockSync?.recordLocalChange()
            }
            DiguesHaptics.success()
            store.refresh()
            return true
        } catch {
            presentError(error)
            return false
        }
    }

    private func confirmDecline(_ item: ChatListItem) {
        if item.isContactRequest {
            let alert = UIAlertController(
                title: String(localized: "Block \(item.displayName)?"),
                message: String(localized: "You won't receive messages from this contact."),
                preferredStyle: .actionSheet
            )
            alert.addAction(
                UIAlertAction(title: String(localized: "Block"), style: .destructive) { [weak self] _ in
                    guard let self else { return }
                    Task { await self.declineRequest(item) }
                }
            )
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            presentActionSheet(alert)
        } else {
            let alert = UIAlertController(
                title: String(localized: "Leave \"\(item.displayName)\"?"),
                message: String(localized: "If you leave, other members will see that you left the group."),
                preferredStyle: .actionSheet
            )
            alert.addAction(
                UIAlertAction(title: String(localized: "Leave Group"), style: .destructive) { [weak self] _ in
                    guard let self else { return }
                    Task { await self.declineRequest(item) }
                }
            )
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            presentActionSheet(alert)
        }
    }

    private func declineRequest(_ item: ChatListItem) async {
        do {
            if item.isContactRequest {
                _ = try await session.client.request("block_chat", [store.accountId, item.id], as: Int?.self)
            } else {
                // 1 is ContactId.SELF in Delta Chat core; sends the member-removed message so other devices drop us too.
                _ = try await session.client.request(
                    "remove_contact_from_chat", [store.accountId, item.id, 1], as: CoreNull.self)
                _ = try await session.client.request("delete_chat", [store.accountId, item.id], as: CoreNull.self)
                GroupRequestPreferences.markDeclined(accountId: store.accountId, chatId: item.id)
                model.chatLockSync?.recordLocalChange()
            }
            ChatSnapshotCache.shared.invalidate(accountId: store.accountId, chatId: item.id)
            DiguesHaptics.success()
            store.refresh()
        } catch {
            presentError(error)
        }
    }

    private func presentActionSheet(_ alert: UIAlertController) {
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(alert, animated: true)
    }

    private func presentError(_ error: any Error) {
        let alert = UIAlertController(
            title: String(localized: "Requests"),
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }
}

extension UIFont {
    fileprivate func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let traits = [UIFontDescriptor.TraitKey.weight: weight]
        let descriptor = fontDescriptor.addingAttributes([.traits: traits])
        return UIFont(descriptor: descriptor, size: 0)
    }
}
