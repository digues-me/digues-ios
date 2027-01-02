// Adapted from Telegram for iOS (GPL-2.0-or-later), see NOTICE

import SwiftUI
import UIKit

/// Pure UIKit Settings Search overlay view: Liquid Glass search pill with close button, recent searches with
/// `RECENT` / `Clear` header and swipe-to-delete, and grouped category-icon search results with breadcrumb trails.
final class SettingsSearchOverlayView: UIView, UITableViewDataSource, UITableViewDelegate {
    private var theme: DiguesTheme
    private var accountId: Int
    private var allItems: [SettingsSearchItem]
    private var itemsById: [String: SettingsSearchItem]
    private let recentStore: SettingsSearchRecentStore
    private let onSelectItem: (SettingsSearchItem) -> Void
    private let onDismiss: () -> Void

    private var query = ""
    private var recentItems: [SettingsSearchItem] = []
    private var results: [SettingsSearchItem] = []
    private var resultShowIcon: [Bool] = []
    private var keyboardHeight: CGFloat = 0
    private var isDismissing = false

    private let backdropView = UIView()
    private let recentTableView = UITableView(frame: .zero, style: .insetGrouped)
    private let resultsTableView = UITableView(frame: .zero, style: .insetGrouped)
    private let headerFadeView = HeaderEdgeEffectView()
    private let searchBarView = SettingsSearchBarView()
    private let emptyLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.numberOfLines = 0
        label.isHidden = true
        return label
    }()

    init(
        theme: DiguesTheme,
        accountId: Int,
        allItems: [SettingsSearchItem],
        recentStore: SettingsSearchRecentStore = SettingsSearchRecentStore(),
        onSelectItem: @escaping (SettingsSearchItem) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.theme = theme
        self.accountId = accountId
        self.allItems = allItems
        self.itemsById = Dictionary(allItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.recentStore = recentStore
        self.onSelectItem = onSelectItem
        self.onDismiss = onDismiss
        super.init(frame: .zero)
        setUpView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(theme:accountId:allItems:recentStore:onSelectItem:onDismiss:)") }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))]
    }

    override func accessibilityPerformEscape() -> Bool {
        onDismiss()
        return true
    }

    private func setUpView() {
        backgroundColor = .clear
        accessibilityViewIsModal = true

        addSubview(backdropView)
        configureTable(recentTableView)
        configureTable(resultsTableView)
        resultsTableView.isHidden = true

        recentTableView.register(SettingsSearchRowCell.self, forCellReuseIdentifier: SettingsSearchRowCell.reuseId)
        recentTableView.register(
            SettingsSearchRecentHeaderView.self,
            forHeaderFooterViewReuseIdentifier: SettingsSearchRecentHeaderView.reuseId
        )
        recentTableView.tableHeaderView = UIView(
            frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNonzeroMagnitude))

        resultsTableView.register(SettingsSearchRowCell.self, forCellReuseIdentifier: SettingsSearchRowCell.reuseId)
        resultsTableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 12))

        addSubview(recentTableView)
        addSubview(resultsTableView)
        addSubview(emptyLabel)
        addSubview(headerFadeView)
        addSubview(searchBarView)

        searchBarView.onTextChanged = { [weak self] text in
            self?.updateQuery(text)
        }
        searchBarView.onCancel = { [weak self] in
            self?.onDismiss()
        }

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
            (self: Self, _: UITraitCollection) in
            self.applyTheme()
            self.recentTableView.reloadData()
            self.resultsTableView.reloadData()
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)

        applyTheme()
        reloadRecents()
    }

    private func configureTable(_ table: UITableView) {
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .singleLine
        table.keyboardDismissMode = .onDrag
        table.contentInsetAdjustmentBehavior = .never
        table.insetsContentViewsToSafeArea = true
        table.sectionHeaderTopPadding = 0
        table.sectionFooterHeight = 0
        table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNonzeroMagnitude))
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 52
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 44
    }

    func update(theme: DiguesTheme, accountId: Int, allItems: [SettingsSearchItem]) {
        guard !isDismissing else { return }
        let themeChanged = self.theme != theme
        let accountChanged = self.accountId != accountId
        let itemsChanged = self.allItems != allItems
        self.theme = theme
        self.accountId = accountId
        self.allItems = allItems
        if itemsChanged {
            self.itemsById = Dictionary(allItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        if themeChanged { applyTheme() }
        if accountChanged || itemsChanged {
            reloadRecents()
            if !query.isEmpty { updateQuery(query) }
        } else if themeChanged {
            recentTableView.reloadData()
            resultsTableView.reloadData()
        }
    }

    private func applyTheme() {
        let groupedBackground = UIColor(theme.list.blocksBackground)
        let separatorColor = UIColor(theme.list.separator)
        backdropView.backgroundColor = groupedBackground
        recentTableView.backgroundColor = groupedBackground
        resultsTableView.backgroundColor = groupedBackground
        recentTableView.separatorColor = separatorColor
        resultsTableView.separatorColor = separatorColor
        headerFadeView.backgroundColor = groupedBackground
        searchBarView.apply(theme: theme)

        emptyLabel.font = DiguesSystemFont.uiFont(
            size: DiguesTypography.scaled(16, compatibleWith: traitCollection), weight: .regular)
        emptyLabel.textColor = UIColor(theme.list.secondaryText)
        emptyLabel.text = String(localized: "No Results")
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = safeAreaInsets
        let topSafe = max(safe.top, window?.safeAreaInsets.top ?? 0)
        let topBarHeight = topSafe + SettingsSearchBarView.fieldHeight + SettingsSearchBarView.barVerticalPadding * 2

        backdropView.frame = bounds
        searchBarView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: topBarHeight)
        headerFadeView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: topBarHeight + 10)

        recentTableView.frame = bounds
        resultsTableView.frame = bounds

        let bottomInset = max(safe.bottom, keyboardHeight)
        let insets = UIEdgeInsets(top: topBarHeight, left: 0, bottom: bottomInset, right: 0)
        if recentTableView.contentInset != insets {
            let wasAtTop = recentTableView.contentOffset.y <= -recentTableView.contentInset.top + 1
            recentTableView.contentInset = insets
            recentTableView.verticalScrollIndicatorInsets = insets
            if wasAtTop { recentTableView.contentOffset = CGPoint(x: 0, y: -topBarHeight) }
        }
        if resultsTableView.contentInset != insets {
            let wasAtTop = resultsTableView.contentOffset.y <= -resultsTableView.contentInset.top + 1
            resultsTableView.contentInset = insets
            resultsTableView.verticalScrollIndicatorInsets = insets
            if wasAtTop { resultsTableView.contentOffset = CGPoint(x: 0, y: -topBarHeight) }
        }

        let visibleHeight = max(0, bounds.height - topBarHeight - bottomInset)
        let labelSize = emptyLabel.sizeThatFits(CGSize(width: max(0, bounds.width - 48), height: visibleHeight))
        emptyLabel.frame = CGRect(
            x: floor((bounds.width - labelSize.width) / 2),
            y: topBarHeight + floor((visibleHeight - labelSize.height) / 2),
            width: labelSize.width,
            height: labelSize.height
        )
    }

    // MARK: Presentation

    func animatePresentation() {
        layoutIfNeeded()
        if UIAccessibility.isReduceMotionEnabled {
            backdropView.alpha = 1
            recentTableView.alpha = 1
            headerFadeView.alpha = HeaderEdgeEffectView.tintAlpha
            searchBarView.animateEntrance()
            searchBarView.focusField()
            UIAccessibility.post(notification: .screenChanged, argument: searchBarView.textField)
            return
        }
        backdropView.alpha = 0
        recentTableView.alpha = 0
        headerFadeView.alpha = 0
        searchBarView.prepareForEntrance()
        searchBarView.focusField()

        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.backdropView.alpha = 1
            self.recentTableView.alpha = 1
            self.headerFadeView.alpha = HeaderEdgeEffectView.tintAlpha
        } completion: { _ in
            UIAccessibility.post(notification: .screenChanged, argument: self.searchBarView.textField)
        }
        UIView.animate(
            withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0,
            options: [.allowUserInteraction]
        ) {
            self.searchBarView.animateEntrance()
        }
    }

    func animateDismissal(completion: @escaping () -> Void) {
        guard !isDismissing else { return }
        isDismissing = true
        isUserInteractionEnabled = false
        searchBarView.dismissKeyboard()
        if UIAccessibility.isReduceMotionEnabled {
            completion()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
            return
        }
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut]) {
            self.backdropView.alpha = 0
            self.recentTableView.alpha = 0
            self.resultsTableView.alpha = 0
            self.emptyLabel.alpha = 0
            self.headerFadeView.alpha = 0
            self.searchBarView.animateExit()
        } completion: { _ in
            completion()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    // MARK: Search & Recents

    private func reloadRecents() {
        let ids = recentStore.recentIds(accountId: accountId)
        recentItems = ids.compactMap { itemsById[$0] }
        recentTableView.reloadData()
    }

    private func updateQuery(_ text: String) {
        query = text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            results = []
            resultShowIcon = []
            resultsTableView.isHidden = true
            emptyLabel.isHidden = true
            recentTableView.isHidden = false
            resultsTableView.reloadData()
            return
        }

        let found = SettingsSearchEngine.search(items: allItems, query: trimmed)
        results = found
        resultShowIcon = SettingsSearchEngine.iconVisibility(for: found)

        recentTableView.isHidden = true
        resultsTableView.isHidden = found.isEmpty
        emptyLabel.isHidden = !found.isEmpty
        resultsTableView.reloadData()
        if !found.isEmpty {
            resultsTableView.setContentOffset(CGPoint(x: 0, y: -resultsTableView.contentInset.top), animated: false)
        }
    }

    @objc private func handleEscape() {
        onDismiss()
    }

    // MARK: Keyboard

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard window != nil,
            let frameValue = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        let localFrame =
            if let screenSpace = window?.screen.coordinateSpace {
                convert(frameValue, from: screenSpace)
            } else {
                convert(frameValue, from: nil)
            }
        let overlap = max(0, bounds.maxY - localFrame.minY)
        updateKeyboardHeight(overlap, notification: notification)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        updateKeyboardHeight(0, notification: notification)
    }

    private func updateKeyboardHeight(_ height: CGFloat, notification: Notification) {
        guard abs(keyboardHeight - height) > 0.5 else { return }
        keyboardHeight = height
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
        UIView.animate(withDuration: duration, delay: 0, options: options) {
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
    }

    // MARK: UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int {
        if tableView === recentTableView {
            return recentItems.isEmpty ? 0 : 1
        }
        return 1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tableView === recentTableView ? recentItems.count : results.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell =
            tableView.dequeueReusableCell(
                withIdentifier: SettingsSearchRowCell.reuseId, for: indexPath) as! SettingsSearchRowCell
        if tableView === recentTableView {
            cell.configure(item: recentItems[indexPath.row], showIcon: true, theme: theme)
        } else {
            cell.configure(item: results[indexPath.row], showIcon: resultShowIcon[indexPath.row], theme: theme)
        }
        return cell
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard tableView === recentTableView, !recentItems.isEmpty else { return nil }
        let header =
            tableView.dequeueReusableHeaderFooterView(
                withIdentifier: SettingsSearchRecentHeaderView.reuseId) as! SettingsSearchRecentHeaderView
        header.configure(theme: theme) { [weak self] in
            guard let self else { return }
            self.recentStore.clear(accountId: self.accountId)
            guard !self.recentItems.isEmpty else { return }
            self.recentItems = []
            self.recentTableView.deleteSections(IndexSet(integer: 0), with: .fade)
        }
        return header
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        guard tableView === recentTableView, !recentItems.isEmpty else { return CGFloat.leastNonzeroMagnitude }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        CGFloat.leastNonzeroMagnitude
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = tableView === recentTableView ? recentItems[indexPath.row] : results[indexPath.row]
        recentStore.add(item.id, accountId: accountId)
        searchBarView.dismissKeyboard()
        onSelectItem(item)
        DispatchQueue.main.async { [weak self] in
            self?.reloadRecents()
        }
    }

    func tableView(
        _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard tableView === recentTableView else { return nil }
        let item = recentItems[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, done in
            guard let self else {
                done(false)
                return
            }
            self.recentStore.remove(item.id, accountId: self.accountId)
            let updated = self.recentStore.recentIds(accountId: self.accountId).compactMap { self.itemsById[$0] }
            if let row = self.recentItems.firstIndex(of: item), updated.count == self.recentItems.count - 1 {
                self.recentItems = updated
                if updated.isEmpty {
                    tableView.deleteSections(IndexSet(integer: 0), with: .automatic)
                } else {
                    tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .automatic)
                }
            } else {
                self.recentItems = updated
                tableView.reloadData()
            }
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}

/// Bridges `SettingsSearchOverlayView` onto the Settings `UINavigationController` view so the pure UIKit search UI
/// covers the Settings list and navigation bar without mutating `viewControllers` or shifting safe area insets,
/// keeping `TabRouter.push` working on both pushed and split-view layouts.
struct SettingsSearchHost: UIViewControllerRepresentable {
    let isPresented: Bool
    let theme: DiguesTheme
    let accountId: Int
    let allItems: [SettingsSearchItem]
    let onSelectItem: (SettingsSearchItem) -> Void
    let onDismiss: () -> Void

    @MainActor final class Coordinator {
        weak var navigation: UINavigationController?
        var overlay: SettingsSearchOverlayView?
        var dismissingOverlay: SettingsSearchOverlayView?
        var desiredPresented = false
        var latestTheme: DiguesTheme
        var latestAccountId: Int
        var latestItems: [SettingsSearchItem]
        private let recentStore: SettingsSearchRecentStore
        private var savedInteractivePopEnabled: Bool?
        private var savedInteractiveContentPopEnabled: Bool?
        var onSelectItem: (SettingsSearchItem) -> Void
        var onDismiss: () -> Void

        init(
            theme: DiguesTheme,
            accountId: Int,
            allItems: [SettingsSearchItem],
            recentStore: SettingsSearchRecentStore = SettingsSearchRecentStore(),
            onSelectItem: @escaping (SettingsSearchItem) -> Void,
            onDismiss: @escaping () -> Void
        ) {
            self.latestTheme = theme
            self.latestAccountId = accountId
            self.latestItems = allItems
            self.recentStore = recentStore
            self.onSelectItem = onSelectItem
            self.onDismiss = onDismiss
        }

        func present(in navigation: UINavigationController) {
            if let old = dismissingOverlay {
                detach(old)
                dismissingOverlay = nil
            }
            guard overlay == nil else { return }
            self.navigation = navigation
            navigation.navigationBar.isUserInteractionEnabled = false
            savedInteractivePopEnabled = navigation.interactivePopGestureRecognizer?.isEnabled
            savedInteractiveContentPopEnabled = navigation.interactiveContentPopGestureRecognizer?.isEnabled
            navigation.interactivePopGestureRecognizer?.isEnabled = false
            navigation.interactiveContentPopGestureRecognizer?.isEnabled = false

            let overlayView = SettingsSearchOverlayView(
                theme: latestTheme,
                accountId: latestAccountId,
                allItems: latestItems,
                recentStore: recentStore,
                onSelectItem: { [weak self] item in
                    guard let self else { return }
                    self.dismiss(animated: true)
                    self.onSelectItem(item)
                },
                onDismiss: { [weak self] in self?.onDismiss() }
            )
            overlayView.frame = navigation.view.bounds
            overlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            navigation.view.addSubview(overlayView)
            navigation.view.layoutIfNeeded()
            overlay = overlayView
            overlayView.animatePresentation()
        }

        func dismiss(animated: Bool) {
            if !animated, let old = dismissingOverlay {
                detach(old)
                dismissingOverlay = nil
            }
            guard let overlayView = overlay else {
                if !animated { restoreNavigationBar() }
                return
            }
            overlay = nil
            restoreNavigationBar()
            if animated {
                dismissingOverlay = overlayView
                overlayView.animateDismissal(
                    completion: { [weak self] in
                        guard let self else { return }
                        if self.dismissingOverlay === overlayView {
                            self.dismissingOverlay = nil
                        }
                        self.detach(overlayView)
                    }
                )
            } else {
                detach(overlayView)
            }
        }

        private func detach(_ overlayView: SettingsSearchOverlayView) {
            overlayView.removeFromSuperview()
        }

        private func restoreNavigationBar() {
            navigation?.navigationBar.isUserInteractionEnabled = true
            if let savedInteractivePopEnabled {
                navigation?.interactivePopGestureRecognizer?.isEnabled = savedInteractivePopEnabled
                self.savedInteractivePopEnabled = nil
            }
            if let savedInteractiveContentPopEnabled {
                navigation?.interactiveContentPopGestureRecognizer?.isEnabled = savedInteractiveContentPopEnabled
                self.savedInteractiveContentPopEnabled = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            theme: theme,
            accountId: accountId,
            allItems: allItems,
            onSelectItem: onSelectItem,
            onDismiss: onDismiss
        )
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isHidden = true
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelectItem = onSelectItem
        coordinator.onDismiss = onDismiss
        coordinator.latestTheme = theme
        coordinator.latestAccountId = accountId
        coordinator.desiredPresented = isPresented

        if isPresented {
            coordinator.latestItems = allItems
            if let existing = coordinator.overlay {
                existing.update(theme: theme, accountId: accountId, allItems: allItems)
            }
        }

        let needsPresent = isPresented && coordinator.overlay == nil
        let needsDismiss = !isPresented && coordinator.overlay != nil
        guard needsPresent || needsDismiss else { return }

        DispatchQueue.main.async {
            if coordinator.desiredPresented {
                guard coordinator.overlay == nil, let navigation = controller.navigationController else { return }
                coordinator.present(in: navigation)
            } else if coordinator.overlay != nil {
                coordinator.dismiss(animated: true)
            }
        }
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.desiredPresented = false
        coordinator.dismiss(animated: false)
    }
}
