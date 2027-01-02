import Chatmail
import Foundation
import Testing

@testable import Digues

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatFolderHideFromAllTests {
    private func makeChat(
        id: Int,
        name: String,
        chatType: String = "Single",
        freshMessageCounter: Int = 0
    ) throws -> ChatListItem {
        let json = """
            {
              "kind": "ChatListItem",
              "id": \(id),
              "name": "\(name)",
              "avatarPath": null,
              "color": "#5A8DEE",
              "lastUpdated": 1700000000000,
              "summaryText1": "",
              "summaryText2": "Hello",
              "summaryStatus": 0,
              "isProtected": false,
              "isGroup": \(chatType == "Group"),
              "isPinned": false,
              "isSelfTalk": false,
              "isDeviceTalk": false,
              "isSendingLocation": false,
              "isSelfInGroup": true,
              "isArchived": false,
              "isMuted": false,
              "isContactRequest": false,
              "freshMessageCounter": \(freshMessageCounter),
              "chatType": "\(chatType)",
              "wasSeenRecently": false
            }
            """
        return try JSONDecoder().decode(ChatListItem.self, from: Data(json.utf8))
    }

    @Test func hideFromAllChatsExcludesMatchingChatsFromAllTabAndBadgeAndDecodesLegacyFalse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("digues-hide-all-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = try #require(UserDefaults(suiteName: "test-hide-all-\(UUID().uuidString)"))
        let store = ChatFolderStore(accountId: 12, defaults: defaults, localDirectory: dir, cloudDirectoryProvider: { nil })

        let bot = try makeChat(id: 11, name: "Cabreta Comptable", chatType: "Group", freshMessageCounter: 2)
        let friend = try makeChat(id: 20, name: "Marta", chatType: "Single", freshMessageCounter: 1)
        var folder = ChatFolder(title: "Llop", color: .green, hideFromAllChats: true)
        folder.include(bot)
        store.create(folder)

        let rows: [ChatListStore.Row] = [.archive(unread: 0, names: []), .chat(bot), .chat(friend)]
        let allRows = store.filteredRows(from: rows, for: .allChats)
        #expect(allRows.count == 2)
        #expect(allRows[0].isArchive)
        #expect(allRows[1].chat?.id == 20)

        let folderRows = store.filteredRows(from: rows, for: .folder(folder.id))
        #expect(folderRows.compactMap(\.chat?.id) == [11])

        let allBadge = store.unreadBadge(in: rows, for: .allChats)
        #expect(allBadge.count == 1)
        let folderBadge = store.unreadBadge(in: rows, for: .folder(folder.id))
        #expect(folderBadge.count == 1)

        // Legacy snapshots without `hideFromAllChats` decode cleanly as false.
        let encoded = try JSONEncoder().encode(folder)
        let jsonString = try #require(String(data: encoded, encoding: .utf8))
            .replacingOccurrences(of: ",\"hideFromAllChats\":true", with: "")
            .replacingOccurrences(of: "\"hideFromAllChats\":true,", with: "")
        let decoded = try JSONDecoder().decode(ChatFolder.self, from: Data(jsonString.utf8))
        #expect(!decoded.hideFromAllChats)
    }
}
