import Chatmail
import Observation
import SwiftUI
import UIKit

/// Settings → Personalization → Interface: groups the 4 chrome/bar configuration screens.
@MainActor
final class InterfaceSettingsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Row: Int, CaseIterable {
        case chatListButtons
        case chatHeader
        case messageBar
        case attachmentBar

        var title: String {
            switch self {
            case .chatListButtons: String(localized: "Chat List Buttons")
            case .chatHeader: String(localized: "Chat Header")
            case .messageBar: String(localized: "Message Bar")
            case .attachmentBar: String(localized: "Attachment Bar")
            }
        }

        var icon: SettingsSearchIcon {
            switch self {
            case .chatListButtons: .chatListButtons
            case .chatHeader: .chatHeader
            case .messageBar: .messageBar
            case .attachmentBar: .attachmentBar
            }
        }
    }

    private static let cellReuseId = "InterfaceSettingsRowCell"

    private let client: RPCClient
    private let accountId: Int
    private let appearance: AppearanceStore
    private let router: TabRouter

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var isObserving = false
    private var observationGeneration = 0

    private var currentTheme: DiguesTheme {
        appearance.appTheme(isDark: traitCollection.userInterfaceStyle == .dark)
    }

    private var attachmentBarDetail: String {
        AttachmentBar.shared.entries.map(\.displayName)
            .formatted(.list(type: .and, width: .narrow))
    }

    init(client: RPCClient, accountId: Int, model: AppModel, appearance: AppearanceStore) {
        self.client = client
        self.accountId = accountId
        self.appearance = appearance
        self.router = TabRouter(model: model, appearance: appearance)
        super.init(nibName: nil, bundle: nil)
        router.attach(self)
        title = String(localized: "Interface")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellReuseId)
        tableView.sectionHeaderTopPadding = DiguesMetrics.Settings.sectionSpacing
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        applyTheme()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: Self, _) in
            self.applyTheme()
            self.tableView.reloadData()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        deselectSelectedRow(animated: animated)
        isObserving = true
        observationGeneration &+= 1
        observeChanges(generation: observationGeneration)
        applyTheme()
        tableView.reloadData()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isObserving = false
        observationGeneration &+= 1
    }

    private func observeChanges(generation: Int) {
        withObservationTracking {
            _ = appearance.settings
            _ = AttachmentBar.shared.entries
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving, self.observationGeneration == generation else { return }
                self.applyTheme()
                self.tableView.reloadData()
                self.observeChanges(generation: generation)
            }
        }
    }

    private func applyTheme() {
        let theme = currentTheme
        view.backgroundColor = UIColor(theme.list.blocksBackground)
        tableView.backgroundColor = UIColor(theme.list.blocksBackground)
        tableView.separatorColor = UIColor(theme.list.separator)
    }

    private func deselectSelectedRow(animated: Bool) {
        guard let selected = tableView.indexPathForSelectedRow else { return }
        if let coordinator = transitionCoordinator {
            coordinator.animate(
                alongsideTransition: { _ in
                    self.tableView.deselectRow(at: selected, animated: animated)
                },
                completion: { context in
                    if context.isCancelled {
                        self.tableView.selectRow(at: selected, animated: false, scrollPosition: .none)
                    }
                })
        } else {
            tableView.deselectRow(at: selected, animated: animated)
        }
    }

    // MARK: UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Row.allCases.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellReuseId, for: indexPath)
        guard let row = Row(rawValue: indexPath.row) else { return cell }
        let theme = currentTheme

        var config = UIListContentConfiguration.valueCell()
        config.text = row.title
        config.textProperties.font = DiguesSystemFont.uiFont(
            size: DiguesTypography.scaled(17, compatibleWith: traitCollection), weight: .regular)
        config.textProperties.color = UIColor(theme.list.primaryText)

        if row == .attachmentBar {
            config.secondaryText = attachmentBarDetail
            config.secondaryTextProperties.font = DiguesSystemFont.uiFont(
                size: DiguesTypography.scaled(17, compatibleWith: traitCollection), weight: .regular)
            config.secondaryTextProperties.color = UIColor(theme.list.secondaryText)
        }

        let iconSize = DiguesMetrics.List.settingsIconSize
        config.image = SettingsSearchIconCache.image(for: row.icon, scale: traitCollection.displayScale)
        config.imageProperties.maximumSize = CGSize(width: iconSize, height: iconSize)
        config.imageProperties.reservedLayoutSize = CGSize(width: iconSize, height: iconSize)
        config.imageToTextPadding = 12
        config.prefersSideBySideTextAndSecondaryText = !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        cell.contentConfiguration = config

        var background = UIBackgroundConfiguration.listCell()
        background.backgroundColor = UIColor(theme.list.blockCardBackground)
        cell.backgroundConfiguration = background
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let row = Row(rawValue: indexPath.row) else { return }
        switch row {
        case .chatListButtons:
            router.push(HomeButtonsSettingsView())
        case .chatHeader:
            router.push(ChatHeaderSettingsView())
        case .messageBar:
            router.push(ComposerSettingsView())
        case .attachmentBar:
            router.push(AttachmentBarSettingsView(client: client, accountId: accountId))
        }
    }
}
