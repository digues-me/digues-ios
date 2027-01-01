import Chatmail
import Foundation
import Testing

@testable import Digues

@Suite("Group requests and iCloud privacy sync")
struct GroupRequestsTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "GroupRequestsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("Default policy is askConfirmation and first load baselines existing groups as accepted")
    func defaultPolicyAndBaseline() {
        let defaults = freshDefaults()
        #expect(GroupRequestPreferences.policy(accountId: 1, in: defaults) == .askConfirmation)
        #expect(!GroupRequestPreferences.isBaselineEstablished(accountId: 1, in: defaults))

        let first = GroupRequestPreferences.reconcileActiveGroups(
            accountId: 1, activeGroupIds: [10, 20], in: defaults)
        #expect(first.newlyPending.isEmpty)
        #expect(first.pendingIds.isEmpty)
        #expect(GroupRequestPreferences.isBaselineEstablished(accountId: 1, in: defaults))
        #expect(GroupRequestPreferences.isAccepted(accountId: 1, chatId: 10, in: defaults))
        #expect(GroupRequestPreferences.isAccepted(accountId: 1, chatId: 20, in: defaults))

        // A brand-new group arriving after baseline becomes pending.
        let second = GroupRequestPreferences.reconcileActiveGroups(
            accountId: 1, activeGroupIds: [10, 20, 30], in: defaults)
        #expect(second.newlyPending == [30])
        #expect(second.pendingIds == [30])
        #expect(GroupRequestPreferences.isPending(accountId: 1, chatId: 30, in: defaults))
    }

    @Test("Notifications are suppressed for unseen or pending groups but allowed for accepted groups")
    func notificationSuppression() {
        let defaults = freshDefaults()
        _ = GroupRequestPreferences.reconcileActiveGroups(accountId: 1, activeGroupIds: [10], in: defaults)

        // Accepted baseline group notifies normally.
        #expect(
            !GroupRequestPreferences.shouldSuppressNotification(
                accountId: 1, chatType: "Group", chatId: 10, isContactRequest: false, in: defaults))
        // Brand-new group arriving while app is killed is suppressed immediately.
        #expect(
            GroupRequestPreferences.shouldSuppressNotification(
                accountId: 1, chatType: "Group", chatId: 99, isContactRequest: false, in: defaults))
        // Single chats and core contact requests are unaffected.
        #expect(
            !GroupRequestPreferences.shouldSuppressNotification(
                accountId: 1, chatType: "Single", chatId: 99, isContactRequest: false, in: defaults))
        // Switching policy to `.everyone` allows notifications again.
        GroupRequestPreferences.setPolicy(.everyone, accountId: 1, in: defaults)
        #expect(
            !GroupRequestPreferences.shouldSuppressNotification(
                accountId: 1, chatType: "Group", chatId: 99, isContactRequest: false, in: defaults))
    }

    @Test("Accepting or declining a group transitions state cleanly and isolates accounts")
    func acceptDeclineAndAccountIsolation() {
        let defaults = freshDefaults()
        _ = GroupRequestPreferences.reconcileActiveGroups(accountId: 1, activeGroupIds: [], in: defaults)
        _ = GroupRequestPreferences.reconcileActiveGroups(accountId: 1, activeGroupIds: [42], in: defaults)
        #expect(GroupRequestPreferences.isPending(accountId: 1, chatId: 42, in: defaults))
        #expect(!GroupRequestPreferences.isPending(accountId: 2, chatId: 42, in: defaults))

        GroupRequestPreferences.markAccepted(accountId: 1, chatId: 42, in: defaults)
        #expect(!GroupRequestPreferences.isPending(accountId: 1, chatId: 42, in: defaults))
        #expect(GroupRequestPreferences.isAccepted(accountId: 1, chatId: 42, in: defaults))

        GroupRequestPreferences.markDeclined(accountId: 1, chatId: 42, in: defaults)
        #expect(GroupRequestPreferences.isDeclined(accountId: 1, chatId: 42, in: defaults))
    }

    @Test("iCloud privacy sync merges group invite policy and per-group decisions by timestamp")
    func iCloudPrivacySyncMerge() {
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let local = ChatLockSyncSnapshot(
            updatedAt: t2,
            entries: [:],
            defaultNotificationLevel: .name,
            defaultNotificationUpdatedAt: .distantPast,
            groupInvitePolicy: .everyone,
            groupInvitePolicyUpdatedAt: t1,
            groupRequests: [
                "hash-a": GroupRequestSyncEntry(decision: .accepted, updatedAt: t2),
                "hash-b": GroupRequestSyncEntry(decision: .pending, updatedAt: t1),
            ]
        )
        let remote = ChatLockSyncSnapshot(
            updatedAt: t2,
            entries: [:],
            defaultNotificationLevel: .name,
            defaultNotificationUpdatedAt: .distantPast,
            groupInvitePolicy: .askConfirmation,
            groupInvitePolicyUpdatedAt: t2,
            groupRequests: [
                "hash-a": GroupRequestSyncEntry(decision: .pending, updatedAt: t1),
                "hash-b": GroupRequestSyncEntry(decision: .declined, updatedAt: t2),
            ]
        )
        let result = ChatLockSyncStore.merge(local: local, remote: remote)
        #expect(result.merged.groupInvitePolicy == .askConfirmation)
        #expect(result.merged.groupRequests["hash-a"]?.decision == .accepted)
        #expect(result.merged.groupRequests["hash-b"]?.decision == .declined)
        #expect(result.needsPush)
        #expect(result.remoteHadNewer)
    }

    @Test("ChatBottomBar returns .groupRequest when a group is pending confirmation")
    func bottomBarPendingGroup() throws {
        let json = """
            {"id":55,"name":"Friday Dinner","chatType":"Group","color":"#3b82f6","archived":false,"pinned":false,"isMuted":true,"isSelfTalk":false,"isDeviceChat":false,"isContactRequest":false,"freshMessageCounter":2,"canSend":true}
            """
        let chat = try JSONDecoder().decode(ChatInfo.self, from: Data(json.utf8))
        #expect(
            ChatBottomBar.kind(
                for: chat, hasReadDraft: true, hasDraftError: false, isSearching: false, isPendingGroupRequest: true)
                == .groupRequest)
        #expect(
            ChatBottomBar.kind(
                for: chat, hasReadDraft: true, hasDraftError: false, isSearching: false, isPendingGroupRequest: false)
                == .composer)
    }

    @Test("Hiding archived chats keeps the Requests row visible")
    func archiveFilterKeepsRequestsRow() {
        let rows: [ChatListStore.Row] = [
            .archive(unread: 2, names: ["Old Chat"]),
            .requests(count: 1, names: ["Hiking Club"]),
        ]
        let visible = rows.filter { !$0.isArchive }
        #expect(visible == [.requests(count: 1, names: ["Hiking Club"])])
        #expect(rows[0].isArchive)
        #expect(!rows[1].isArchive)
    }

    @MainActor
    @Test("Requests row VoiceOver label announces pending requests instead of unread messages")
    func requestsRowAccessibilityLabel() {
        let model = ModernChatRowCell.makeModel(
            for: .requests(count: 3, names: ["Anna", "Club"]),
            accountId: 1,
            selfName: "Me",
            mediaPreview: nil
        )
        let label = ModernChatRowCell.makeAccessibilityLabel(for: model)
        #expect(label.contains("3"))
        #expect(!label.localizedCaseInsensitiveContains("unread"))
    }
}
