import Foundation
import Testing
import UIKit

@testable import Digues

struct SettingsSearchTests {
    @Test func prefixAndDiacriticInsensitiveSearchMatchesTitlesAlternatesAndBreadcrumbs() {
        let items = [
            SettingsSearchItem(
                id: "appearance/accent",
                title: "Accent Color",
                alternate: ["colors"],
                icon: .appearance,
                breadcrumbs: ["Appearance"],
                action: .appearance
            ),
            SettingsSearchItem(
                id: "appearance/wallpaper",
                title: "Chat Wallpaper",
                icon: .appearance,
                breadcrumbs: ["Appearance"],
                action: .chatWallpaper
            ),
            SettingsSearchItem(
                id: "language/ca",
                title: "Català",
                alternate: ["ca", "Catalan"],
                icon: .language,
                breadcrumbs: ["Language"],
                action: .selectLanguage("ca")
            ),
        ]

        let colorMatches = SettingsSearchEngine.search(items: items, query: "ac")
        #expect(colorMatches.map(\.id) == ["appearance/accent"])

        let multiToken = SettingsSearchEngine.search(items: items, query: "chat wall")
        #expect(multiToken.map(\.id) == ["appearance/wallpaper"])

        let diacriticMatches = SettingsSearchEngine.search(items: items, query: "catala")
        #expect(diacriticMatches.map(\.id) == ["language/ca"])

        let empty = SettingsSearchEngine.search(items: items, query: "   ")
        #expect(empty.isEmpty)

        let all = SettingsSearchEngine.search(items: items, query: "#all")
        #expect(all.count == items.count)
    }

    @Test func recentStoreIsolatesProfilesMovesToFrontAndCapsAtLimit() throws {
        let suiteName = "digues.tests.settingsSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsSearchRecentStore(defaults: defaults)
        store.add("appearance/themes", accountId: 1)
        store.add("language/ca", accountId: 1)
        store.add("appearance/themes", accountId: 1)
        store.add("privacy", accountId: 2)

        #expect(store.recentIds(accountId: 1) == ["appearance/themes", "language/ca"])
        #expect(store.recentIds(accountId: 2) == ["privacy"])

        store.remove("language/ca", accountId: 1)
        #expect(store.recentIds(accountId: 1) == ["appearance/themes"])

        store.clear(accountId: 1)
        #expect(store.recentIds(accountId: 1).isEmpty)
        #expect(store.recentIds(accountId: 2) == ["privacy"])

        for index in 0..<(SettingsSearchRecentStore.maxCount + 10) {
            store.add("item-\(index)", accountId: 3)
        }
        let capped = store.recentIds(accountId: 3)
        #expect(capped.count == SettingsSearchRecentStore.maxCount)
        #expect(capped.first == "item-\(SettingsSearchRecentStore.maxCount + 9)")
    }

    @Test func catalogHasUniqueIdsAndIncludesSystemLanguage() {
        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let uniqueIds = Set(items.map(\.id))
        #expect(uniqueIds.count == items.count)
        #expect(items.contains { $0.id == "language/system" })
        #expect(!items.contains { $0.id == "account/bcc-self" })
        #expect(items.contains { $0.id == "account/add-profile" })
        #expect(!items.contains { $0.id == "notifications/show-profile-name" })

        let multiProfile = SettingsSearchEngine.catalog(
            hasAvatar: true, canLinkDevice: true, hasMultipleProfiles: true)
        #expect(multiProfile.contains { $0.id == "notifications/show-profile-name" })
    }

    @Test func formattedBreadcrumbsRespectsLayoutDirection() {
        let item = SettingsSearchItem(
            id: "appearance/accent",
            title: "Accent Color",
            icon: .appearance,
            breadcrumbs: ["Appearance", "Chat Wallpaper"],
            action: .appearance
        )
        #expect(item.formattedBreadcrumbs(isRTL: false) == "Appearance → Chat Wallpaper")
        #expect(item.formattedBreadcrumbs(isRTL: true) == "Appearance ← Chat Wallpaper")
    }

    @Test func distinctIconsAndBreadcrumbAwareDeduplication() throws {
        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        let appCatalog = try #require(byId["app-catalog"])
        #expect(appCatalog.icon == .appCatalog)
        #expect(appCatalog.icon.symbolName == "square.grid.2x2.fill")
        #expect(appCatalog.icon.badgeColor == .teal)

        let interface = try #require(byId["interface"])
        #expect(interface.icon == .interface)
        #expect(interface.icon.symbolName == "slider.horizontal.3")
        #expect(interface.icon.badgeColor == .purple)

        let blocked = try #require(byId["privacy/blocked"])
        #expect(blocked.icon == .blockedContacts)
        #expect(blocked.icon.symbolName == "hand.raised.slash.fill")
        #expect(blocked.icon.badgeColor == .red)

        let storage = try #require(byId["data/storage"])
        #expect(storage.icon == .storage)
        #expect(storage.icon.symbolName == "internaldrive.fill")
        #expect(storage.icon.badgeColor == .slate)

        let sample = [
            SettingsSearchItem(id: "parent", title: "Privacy", icon: .privacy, breadcrumbs: [], action: .privacy),
            SettingsSearchItem(
                id: "child-1", title: "Read Receipts", icon: .privacy, breadcrumbs: ["Privacy"], action: .privacy),
            SettingsSearchItem(
                id: "child-2", title: "Remove Tracking", icon: .privacy, breadcrumbs: ["Privacy"], action: .privacy),
            SettingsSearchItem(
                id: "subscreen", title: "Nested", icon: .privacy, breadcrumbs: ["Privacy", "Other"], action: .privacy),
        ]
        #expect(SettingsSearchEngine.iconVisibility(for: sample) == [true, true, false, true])
    }

    @Test func settingsBadgePaletteAndSymbolsStayInSync() throws {
        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        let expected: [(id: String, symbol: String, color: SettingsIconColor)] = [
            ("account/add-profile", "plus", .blue),
            ("account/link-device", "laptopcomputer.and.iphone", .green),
            ("account/backup", "externaldrive.fill", .sky),
            ("connection/offline-mode", "airplane", .orange),
            ("connection/relays", "server.rack", .teal),
            ("connection/proxy", "network", .slate),
            ("notifications", "bell.badge.fill", .red),
            ("privacy", "hand.raised.fill", .indigo),
            ("privacy/blocked", "hand.raised.slash.fill", .red),
            ("data", "chart.pie.fill", .green),
            ("data/storage", "internaldrive.fill", .slate),
            ("chat-folders", "folder.fill", .sand),
            ("appearance", "paintbrush.fill", .sky),
            ("interface", "slider.horizontal.3", .purple),
            ("chat-list-buttons", "list.bullet.rectangle.portrait.fill", .purple),
            ("chat-header", "rectangle.topthird.inset.filled", .sky),
            ("message-bar", "ellipsis.message.fill", .green),
            ("attachment-bar", "paperclip", .orange),
            ("app-catalog", "square.grid.2x2.fill", .teal),
            ("stickers", "face.smiling.inverse", .amber),
            ("general/haptics", "hand.tap.fill", .rose),
            ("general/power-saving", "bolt.fill", .green),
            ("language", "globe", .blue),
            ("voice-transcription", "waveform", .purple),
            ("about/report-problem", "ladybug.fill", .red),
            ("about/privacy-policy", "hand.raised.fill", .gray),
            ("about/github", "star.fill", .amber),
            ("about/rate", "star.bubble.fill", .indigo),
            ("about/share", "square.and.arrow.up", .sky),
        ]

        for entry in expected {
            let item = try #require(byId[entry.id])
            #expect(item.icon.symbolName == entry.symbol)
            #expect(item.icon.badgeColor == entry.color)
        }
    }

    @Test func interfaceBarsAppCatalogDeleteOldMessagesAndInviteBreadcrumbsAndTitles() throws {
        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        let interface = try #require(byId["interface"])
        #expect(interface.breadcrumbs.isEmpty)
        #expect(interface.action == .interface)

        for barId in ["chat-list-buttons", "chat-header", "message-bar", "attachment-bar"] {
            let bar = try #require(byId[barId])
            #expect(bar.breadcrumbs == [interface.title])
        }

        let appCatalog = try #require(byId["app-catalog"])
        #expect(appCatalog.breadcrumbs.isEmpty)
        #expect(appCatalog.action == .appCatalog)

        let data = try #require(byId["data"])
        let storage = try #require(byId["data/storage"])
        let deleteOld = try #require(byId["data/delete-old-messages"])
        #expect(deleteOld.icon == .storage)
        #expect(deleteOld.breadcrumbs == [data.title, storage.title])

        let invite = try #require(byId["profile/qr"])
        #expect(invite.title == String(localized: "Invite Someone"))
    }

    @Test func newlyIndexedControlsAreSearchableInCatalog() {
        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let ids = Set(items.map(\.id))
        let expectedIds = [
            "notifications/muted-group-mentions",
            "privacy/who-can-add-to-groups",
            "privacy/load-missing-previews",
            "privacy/open-in-apps",
            "data/auto-download-open-chats",
            "data/media-quality",
            "stickers/large-emoji",
            "stickers/animated-emoji",
            "stickers/gif-search",
            "voice-transcription/dictation",
        ]
        for id in expectedIds {
            #expect(ids.contains(id))
        }
        #expect(!ids.contains("voice-transcription/read-aloud"))

        let withServer = SettingsSearchEngine.catalog(
            hasAvatar: true, canLinkDevice: true, hasCustomTranscriptionServer: true)
        #expect(withServer.contains { $0.id == "voice-transcription/read-aloud" })
    }

    @Test @MainActor func dismissingSearchRestoresNavigationBarImmediatelyAndPreservesResults() throws {
        let suiteName = "digues.tests.settingsSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let recentStore = SettingsSearchRecentStore(defaults: defaults)

        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        nav.loadViewIfNeeded()
        nav.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        nav.view.layoutIfNeeded()
        let initialPopEnabled = nav.interactivePopGestureRecognizer?.isEnabled
        let initialContentPopEnabled = nav.interactiveContentPopGestureRecognizer?.isEnabled

        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        var dismissCount = 0
        let coordinator = SettingsSearchHost.Coordinator(
            theme: .classic,
            accountId: 1,
            allItems: items,
            recentStore: recentStore,
            onSelectItem: { _ in },
            onDismiss: { dismissCount += 1 }
        )

        coordinator.present(in: nav)
        #expect(nav.navigationBar.isUserInteractionEnabled == false)
        if initialPopEnabled != nil {
            #expect(nav.interactivePopGestureRecognizer?.isEnabled == false)
        }
        if initialContentPopEnabled != nil {
            #expect(nav.interactiveContentPopGestureRecognizer?.isEnabled == false)
        }
        #expect(nav.topViewController === root)
        #expect(nav.viewControllers == [root])
        let overlay = try #require(coordinator.overlay)

        #expect(overlay.accessibilityPerformEscape() == true)
        #expect(dismissCount == 1)

        coordinator.dismiss(animated: true)
        #expect(nav.navigationBar.isUserInteractionEnabled == true)
        #expect(nav.interactivePopGestureRecognizer?.isEnabled == initialPopEnabled)
        #expect(nav.interactiveContentPopGestureRecognizer?.isEnabled == initialContentPopEnabled)
        #expect(overlay.isUserInteractionEnabled == false)

        // Updating with empty items while dismissing must not clear the table or trigger "No Results".
        overlay.update(theme: .classic, accountId: 1, allItems: [])
        coordinator.dismiss(animated: false)
        #expect(coordinator.overlay == nil)
        #expect(coordinator.dismissingOverlay == nil)
    }

    @Test @MainActor func selectingSearchResultPreservesNavigationStackAndPushesDestination() async throws {
        try await KeyWindowTestLock.withLock {
            let suiteName = "digues.tests.settingsSearch.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let recentStore = SettingsSearchRecentStore(defaults: defaults)

            let photoDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("digues.tests.settingsSearch.\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: photoDir) }

            let model = AppModel(defaults: defaults)
            let appearance = AppearanceStore(defaults: defaults, photoDirectory: photoDir)
            let contacts = UINavigationController(rootViewController: UIViewController())
            let chats = UINavigationController(rootViewController: UIViewController())
            let settings = UINavigationController(rootViewController: UIViewController())
            let nav = TabNavigationController(
                contacts: contacts, chats: chats, settings: settings, emptyDetail: UIViewController())

            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = nav
            window.isHidden = false
            window.layoutIfNeeded()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }

            let settingsVC = UIViewController()
            let router = TabRouter(model: model, appearance: appearance)
            router.attach(settingsVC)
            nav.pushViewController(settingsVC, animated: false)
            nav.view.layoutIfNeeded()
            #expect(nav.isShowing(settingsVC) == true)

            let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
            let targetItem = try #require(items.first { $0.id == "attachment-bar" })
            var didPush = false
            let destination = UIViewController()

            let coordinator = SettingsSearchHost.Coordinator(
                theme: .classic,
                accountId: 1,
                allItems: items,
                recentStore: recentStore,
                onSelectItem: { _ in
                    didPush = router.push(destination)
                },
                onDismiss: {}
            )

            coordinator.present(in: nav)
            #expect(nav.topViewController === settingsVC)
            #expect(nav.isShowing(settingsVC) == true)

            let overlay = try #require(coordinator.overlay)
            let resultsTable = try #require(overlay.subviews.compactMap { $0 as? UITableView }.last)
            let searchBar = try #require(overlay.subviews.compactMap { $0 as? SettingsSearchBarView }.first)
            searchBar.textField.text = targetItem.title
            searchBar.textField.sendActions(for: .editingChanged)
            overlay.tableView(resultsTable, didSelectRowAt: IndexPath(row: 0, section: 0))

            #expect(didPush == true)
            #expect(nav.topViewController === destination)
            #expect(nav.navigationBar.isUserInteractionEnabled == true)
            #expect(coordinator.overlay == nil)
            #expect(recentStore.recentIds(accountId: 1) == [targetItem.id])
            coordinator.dismiss(animated: false)
        }
    }

    @Test @MainActor func overlayUsesInsetGroupedTablesWithIconsChevronsAndAccentClearHeader() throws {
        let suiteName = "digues.tests.settingsSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let recentStore = SettingsSearchRecentStore(defaults: defaults)
        recentStore.add("app-catalog", accountId: 1)
        recentStore.add("attachment-bar", accountId: 1)

        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let theme = DiguesTheme.classic
        let overlay = SettingsSearchOverlayView(
            theme: theme,
            accountId: 1,
            allItems: items,
            recentStore: recentStore,
            onSelectItem: { _ in },
            onDismiss: {}
        )
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        overlay.layoutIfNeeded()

        let tables = overlay.subviews.compactMap { $0 as? UITableView }
        #expect(tables.count == 2)
        for table in tables {
            #expect(table.style == .insetGrouped)
            #expect(table.separatorStyle == .singleLine)
        }

        let recentTable = try #require(tables.first)
        #expect(overlay.tableView(recentTable, numberOfRowsInSection: 0) == 2)

        let recentCell = overlay.tableView(recentTable, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(recentCell.accessoryType == .disclosureIndicator)
        let config = try #require(recentCell.contentConfiguration as? UIListContentConfiguration)
        #expect(config.image != nil)
        #expect(config.text == String(localized: "Attachment Bar"))
        #expect(config.secondaryText == String(localized: "Interface"))

        let header = try #require(
            overlay.tableView(recentTable, viewForHeaderInSection: 0) as? SettingsSearchRecentHeaderView)
        let clearButton = try #require(header.contentView.subviews.compactMap { $0 as? UIButton }.first)
        #expect(clearButton.tintColor == UIColor(theme.accent))

        let swipe = try #require(
            overlay.tableView(recentTable, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0)))
        #expect(swipe.actions.count == 1)
        #expect(swipe.actions.first?.style == .destructive)
    }

    @Test @MainActor func swipeToDeleteAndClearRecentsUpdateTableAndStore() throws {
        let suiteName = "digues.tests.settingsSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let recentStore = SettingsSearchRecentStore(defaults: defaults)
        recentStore.add("app-catalog", accountId: 1)
        recentStore.add("interface", accountId: 1)
        recentStore.add("attachment-bar", accountId: 1)

        let items = SettingsSearchEngine.catalog(hasAvatar: true, canLinkDevice: true)
        let overlay = SettingsSearchOverlayView(
            theme: .classic,
            accountId: 1,
            allItems: items,
            recentStore: recentStore,
            onSelectItem: { _ in },
            onDismiss: {}
        )
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        overlay.layoutIfNeeded()

        let recentTable = try #require(overlay.subviews.compactMap { $0 as? UITableView }.first)
        #expect(recentTable.numberOfSections == 1)
        #expect(recentTable.numberOfRows(inSection: 0) == 3)

        // Swipe-to-delete on the middle row ("interface").
        let middleSwipe = try #require(
            overlay.tableView(recentTable, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 1, section: 0)))
        let middleDelete = try #require(middleSwipe.actions.first)
        var middleDone = false
        middleDelete.handler(middleDelete, recentTable) { middleDone = $0 }
        #expect(middleDone == true)
        #expect(recentStore.recentIds(accountId: 1) == ["attachment-bar", "app-catalog"])
        #expect(overlay.numberOfSections(in: recentTable) == 1)
        #expect(recentTable.numberOfRows(inSection: 0) == 2)

        // Delete remaining rows down to and including the last row, which removes the section.
        for remaining in [1, 0] {
            let swipe = try #require(
                overlay.tableView(recentTable, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0)))
            let delete = try #require(swipe.actions.first)
            var done = false
            delete.handler(delete, recentTable) { done = $0 }
            #expect(done == true)
            if remaining > 0 {
                #expect(recentTable.numberOfSections == 1)
                #expect(recentTable.numberOfRows(inSection: 0) == remaining)
            } else {
                #expect(recentStore.recentIds(accountId: 1).isEmpty)
                #expect(overlay.numberOfSections(in: recentTable) == 0)
                #expect(recentTable.numberOfSections == 0)
                #expect(overlay.tableView(recentTable, viewForHeaderInSection: 0) == nil)
            }
        }

        // Populate recents again and exercise the header's Clear button.
        recentStore.add("app-catalog", accountId: 1)
        recentStore.add("attachment-bar", accountId: 1)
        let clearOverlay = SettingsSearchOverlayView(
            theme: .classic,
            accountId: 1,
            allItems: items,
            recentStore: recentStore,
            onSelectItem: { _ in },
            onDismiss: {}
        )
        clearOverlay.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        clearOverlay.layoutIfNeeded()

        let clearTable = try #require(clearOverlay.subviews.compactMap { $0 as? UITableView }.first)
        #expect(clearTable.numberOfSections == 1)
        #expect(clearTable.numberOfRows(inSection: 0) == 2)

        let header = try #require(
            clearOverlay.tableView(clearTable, viewForHeaderInSection: 0) as? SettingsSearchRecentHeaderView)
        let clearButton = try #require(header.contentView.subviews.compactMap { $0 as? UIButton }.first)
        clearButton.sendActions(for: .touchUpInside)

        #expect(recentStore.recentIds(accountId: 1).isEmpty)
        #expect(clearOverlay.numberOfSections(in: clearTable) == 0)
        #expect(clearTable.numberOfSections == 0)
        #expect(clearOverlay.tableView(clearTable, viewForHeaderInSection: 0) == nil)
    }
}
