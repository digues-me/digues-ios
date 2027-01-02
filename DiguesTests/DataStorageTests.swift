import Chatmail
import Foundation
import Synchronization
import Testing

@testable import Digues

/// Core config for one profile: a read of a key in `failingReads` throws, and so does every write once `failWrites` is on.
private final class ConfigCore: CoreClient {
    private let state: Mutex<(config: [String: String], writes: [String], failWrites: Bool)>
    private let failingReads: Set<String>

    init(_ config: [String: String] = [:], failingReads: Set<String> = [], failWrites: Bool = false) {
        state = Mutex((config, [], failWrites))
        self.failingReads = failingReads
    }

    var writes: [String] { state.withLock { $0.writes } }

    func request<R: Decodable & Sendable>(_ method: String, _ params: [any Encodable & Sendable], as: R.Type) async throws -> R {
        let key = params.count > 1 ? params[1] as? String ?? "" : ""
        let value: String?
        switch method {
        case "get_config":
            if failingReads.contains(key) { throw CocoaError(.fileReadUnknown) }
            value = state.withLock { $0.config[key] }
        case "set_config":
            try state.withLock {
                if $0.failWrites { throw CocoaError(.fileWriteUnknown) }
                $0.writes.append(key)
            }
            value = nil
        default:
            throw CocoaError(.featureUnsupported)
        }
        return try JSONDecoder().decode(R.self, from: JSONEncoder().encode(value))
    }
}

/// One profile's media for the Storage list: two chats, a file forwarded to both (messages 1 and 2) and one file
/// only in chat 10 (message 3). `failDeletes` makes `delete_messages` throw.
private final class MediaCore: CoreClient {
    private let state: Mutex<(deleted: [Int], failDeletes: Bool)>

    init(failDeletes: Bool = false) { state = Mutex(([], failDeletes)) }

    var deleted: [Int] { state.withLock { $0.deleted } }

    private static func message(_ id: Int, chat: Int, file: String, bytes: Int) -> String {
        """
        "\(id)":{"kind":"message","id":\(id),"chatId":\(chat),"fromId":1,"text":"","state":26,"timestamp":1,"sortTimestamp":1,
         "receivedTimestamp":1,"sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#876492"},
         "viewType":"Image","file":"\(file)","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,
         "systemMessageType":"Unknown","fileBytes":\(bytes)}
        """
    }

    private static func chat(_ id: Int) -> String {
        """
        "\(id)":{"kind":"ChatListItem","id":\(id),"name":"Chat \(id)","color":"#5A8DEE","chatType":"Single","summaryText1":"",
         "summaryText2":"","summaryStatus":0,"freshMessageCounter":0,"lastUpdated":0,"isGroup":false,"isDeviceTalk":false,
         "isSelfTalk":false,"isArchived":false,"isPinned":false,"isMuted":false,"isContactRequest":false}
        """
    }

    func request<R: Decodable & Sendable>(_ method: String, _ params: [any Encodable & Sendable], as: R.Type) async throws -> R {
        let json: String
        switch method {
        case "get_chat_media":
            json = "[1,2,3]"
        case "get_messages":
            json =
                "{"
                + [
                    Self.message(1, chat: 10, file: "/b/a", bytes: 900), Self.message(2, chat: 11, file: "/b/a", bytes: 900),
                    Self.message(3, chat: 10, file: "/b/b", bytes: 100),
                ].joined(separator: ",") + "}"
        case "get_chatlist_items_by_entries":
            json = "{" + Self.chat(10) + "," + Self.chat(11) + "}"
        case "delete_messages":
            let ids = params.count > 1 ? params[1] as? [Int] ?? [] : []
            try state.withLock {
                if $0.failDeletes { throw CocoaError(.fileWriteUnknown) }
                $0.deleted += ids
            }
            json = "null"
        default:
            throw CocoaError(.featureUnsupported)
        }
        return try JSONDecoder().decode(R.self, from: Data(json.utf8))
    }
}

@MainActor
struct DataStorageTests {
    @Test func sortsProfileFilesByKindAndCountsTheDatabaseWithItsLog() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "DataStorageTests-\(UUID().uuidString)")
        let blobs = root.appending(path: "dc.db-blobs"), cache = root.appending(path: "Caches")
        defer { try? FileManager.default.removeItem(at: root) }
        for dir in [blobs, cache] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let files: [(URL, Int)] = [
            (blobs.appending(path: "photo.jpg"), 100), (blobs.appending(path: "clip.mp4"), 200),
            (blobs.appending(path: "voice.m4a"), 300), (blobs.appending(path: "game.xdc"), 400),
            (blobs.appending(path: "notes.pdf"), 500), (root.appending(path: "dc.db"), 4096),
            (root.appending(path: "dc.db-wal"), 60_000), (cache.appending(path: "preview"), 700),
        ]
        for (url, size) in files { try Data(count: size).write(to: url) }

        let usage = await StorageUsage.measure(blobs: blobs, cacheDirectory: cache)

        #expect(usage == StorageUsage(media: 300, voice: 300, files: 500, apps: 400, messages: 64_096, cache: 700))
    }

    @Test func aFailedReadStaysEmptyAndIsNeverWritten() async {
        let core = ConfigCore(["download_limit": "655360"], failingReads: ["media_quality"])
        let settings = DataStorageSettings(client: core, accountId: 1)

        await settings.load()

        #expect(settings.downloadLimit == 655_360)
        #expect(settings.deleteAfter == 0)  // unset reads as core's default
        #expect(settings.mediaQuality == nil)
        #expect(settings.error != nil)
        #expect(core.writes.isEmpty)
    }

    @Test func aFailedWriteRestoresThePreviousValue() async {
        let settings = DataStorageSettings(client: ConfigCore(["media_quality": "0"], failWrites: true), accountId: 1)
        await settings.load()

        await settings.setMediaQuality(1)

        #expect(settings.mediaQuality == 0)
        #expect(settings.error != nil)
        #expect(!settings.writing)
    }

    @Test func settingDownloadLimitUpdatesPerAccountCacheOnlyOnSuccess() async {
        let accountId = 9201
        let cache = DownloadLimitCache()

        let okSettings = DataStorageSettings(
            client: ConfigCore(["download_limit": "0"]), accountId: accountId, downloadLimitCache: cache)
        await okSettings.load()
        await okSettings.setDownloadLimit(655_360)
        #expect(cache.limit(for: accountId) == 655_360)

        let failingSettings = DataStorageSettings(
            client: ConfigCore(["download_limit": "655360"], failWrites: true), accountId: accountId,
            downloadLimitCache: cache)
        await failingSettings.load()
        await failingSettings.setDownloadLimit(0)
        #expect(cache.limit(for: accountId) == 655_360)
    }

    @Test(arguments: [(0, 3600, true), (604_800, 3600, true), (3600, 604_800, false), (3600, 0, false), (0, 0, false)])
    func warnsOnlyWhenMessagesGoAtOnce(current: Int, new: Int, warns: Bool) {
        #expect(DataStorageSettings.needsWarning(from: current, to: new) == warns)
    }

    @Test(arguments: [(nil, [0, 60]), (60, [0, 60]), (30, [0, 30, 60])] as [(Int?, [Int])])
    func keepsAValueSetElsewhereSelectable(current: Int?, expected: [Int]) {
        #expect(DataStorageSettings.choices([0, 60], current: current) == expected)
    }

    @Test func listsEachFileOnceLargestFirstAndLeavesOutSavedMessagesAndTheDeviceChat() throws {
        func message(_ id: Int, chat: Int, bytes: Int, file: Int? = nil, hasFile: Bool = true) throws -> ChatMessage {
            let json = """
                {"id":\(id),"chatId":\(chat),"fromId":1,"text":"","state":26,"timestamp":1,"sortTimestamp":1,
                 "receivedTimestamp":1,"sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#876492"},
                 "viewType":"File",\(hasFile ? "\"file\":\"/blobs/\(file ?? id)\"," : "")"dimensionsWidth":0,"dimensionsHeight":0,
                 "isInfo":false,"systemMessageType":"Unknown","fileBytes":\(bytes)}
                """
            return try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        }
        func chat(_ id: Int, selfTalk: Bool = false, device: Bool = false) throws -> ChatListItem {
            let json = """
                {"id":\(id),"name":"Chat \(id)","color":"#5A8DEE","chatType":"Single","summaryText1":"","summaryText2":"",
                 "summaryStatus":0,"freshMessageCounter":0,"lastUpdated":0,"isGroup":false,"isDeviceTalk":\(device),
                 "isSelfTalk":\(selfTalk),"isArchived":false,"isPinned":false,"isMuted":false,"isContactRequest":false}
                """
            return try JSONDecoder().decode(ChatListItem.self, from: Data(json.utf8))
        }
        let messages = [
            try message(1, chat: 10, bytes: 100), try message(2, chat: 10, bytes: 900), try message(3, chat: 11, bytes: 5000),
            try message(4, chat: 12, bytes: 5000), try message(5, chat: 10, bytes: 300, hasFile: false),
            try message(6, chat: 13, bytes: 700), try message(7, chat: 10, bytes: 0),
            // Forwarded copies share one file: 9 joins 2, and 8 stays out with 3 in Saved Messages.
            try message(8, chat: 10, bytes: 5000, file: 3), try message(9, chat: 13, bytes: 900, file: 2),
            try message(10, chat: 14, bytes: 9000),  // its chat didn't load
        ]
        let chats = [10: try chat(10), 13: try chat(13), 11: try chat(11, selfTalk: true), 12: try chat(12, device: true)]

        let items = StorageItems.reviewable(messages, chats: chats)

        #expect(items.map(\.id) == [9, 6, 1])
        #expect(items.first?.messageIds == [2, 9])
        #expect(items.first?.chatName == "Chat 13")
    }

    @Test func deletingAFileDeletesEveryMessageThatSharesItAndOnlyThose() async throws {
        let core = MediaCore()
        let store = StorageItems(client: core, accountId: 1, kind: .media)
        await store.load()
        let shared = try #require(store.items?.first)

        #expect(await store.delete([shared.id]))

        #expect(core.deleted == [1, 2])
        #expect(store.items?.map(\.id) == [3])
        #expect(store.error == nil)
    }

    @Test func aFailedDeleteKeepsTheItemsAndSaysWhy() async {
        let store = StorageItems(client: MediaCore(failDeletes: true), accountId: 1, kind: .media)
        await store.load()

        #expect(await store.delete([2]) == false)

        #expect(store.items?.map(\.id) == [2, 3])
        #expect(store.error != nil)
    }

    @Test func reviewableDropsProtectedFileGroupsAndKeepsUnprotectedOnes() throws {
        func webxdc(
            _ id: Int, chat: Int, file: String, fileName: String, fromId: Int = 5, bytes: Int64 = 120_000
        ) throws -> ChatMessage {
            let json = """
                {"kind":"message","id":\(id),"chatId":\(chat),"fromId":\(fromId),"text":"","state":10,
                 "timestamp":1,"sortTimestamp":1,"receivedTimestamp":1,"downloadState":"Done",
                 "file":"\(file)","fileName":"\(fileName)","fileBytes":\(bytes),
                 "sender":{"id":\(fromId),"displayName":"Bot","address":"bot@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """
            return try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        }
        func chat(_ id: Int) throws -> ChatListItem {
            let json = """
                {"id":\(id),"name":"Chat \(id)","color":"#5A8DEE","chatType":"Single","summaryText1":"","summaryText2":"",
                 "summaryStatus":0,"freshMessageCounter":0,"lastUpdated":0,"isGroup":false,"isDeviceTalk":false,
                 "isSelfTalk":false,"isArchived":false,"isPinned":false,"isMuted":false,"isContactRequest":false}
                """
            return try JSONDecoder().decode(ChatListItem.self, from: Data(json.utf8))
        }
        let messages = [
            // Protected anchor (1) shared with a forwarded copy (2) -> entire file group excluded.
            try webxdc(1, chat: 10, file: "/tmp/a.xdc", fileName: "mascot.avatar.xdc"),
            try webxdc(2, chat: 11, file: "/tmp/a.xdc", fileName: "forwarded.xdc", fromId: 1),
            // Unprotected .avatar.xdc (e.g. from a human) -> stays reviewable.
            try webxdc(3, chat: 11, file: "/tmp/b.xdc", fileName: "mascot.avatar.xdc", fromId: 6),
            // Ordinary Mini App -> stays reviewable.
            try webxdc(4, chat: 10, file: "/tmp/c.xdc", fileName: "game.xdc"),
        ]
        let chats = [10: try chat(10), 11: try chat(11)]

        let items = StorageItems.reviewable(messages, chats: chats, protectedIds: [1])

        #expect(items.map(\.id) == [4, 3])
    }

    @Test func appsLoadProtectsOnlyVerifiedBotSingleAnchors() async {
        let store = StorageItems(client: BotAppsStorageCore(), accountId: 1, kind: .apps)
        await store.load()

        // 1 (bot 1:1 .avatar.xdc) + 2 (forwarded copy sharing /tmp/bot.xdc) are excluded;
        // 3 (human 1:1 .avatar.xdc) and 4 (group .avatar.xdc from bot) stay reviewable.
        #expect(store.items?.map(\.id) == [4, 3])
    }
}

private final class BotAppsStorageCore: CoreClient, @unchecked Sendable {
    func request<R: Decodable & Sendable>(
        _ method: String, _ params: [any Encodable & Sendable], as: R.Type
    ) async throws -> R {
        let json: String
        switch method {
        case "get_chat_media":
            json = "[1,2,3,4]"
        case "get_messages":
            json = """
                {
                  "1":{"kind":"message","id":1,"chatId":10,"fromId":5,"text":"","state":10,"timestamp":1,
                       "sortTimestamp":1,"receivedTimestamp":1,"downloadState":"Done","file":"/tmp/bot.xdc",
                       "fileName":"mascot.avatar.xdc","fileBytes":200000,
                       "sender":{"id":5,"displayName":"Bot","address":"bot@example.org","color":"#5A8DEE"},
                       "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"},
                  "2":{"kind":"message","id":2,"chatId":11,"fromId":1,"text":"","state":26,"timestamp":2,
                       "sortTimestamp":2,"receivedTimestamp":2,"downloadState":"Done","file":"/tmp/bot.xdc",
                       "fileName":"forwarded.xdc","fileBytes":200000,
                       "sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#5A8DEE"},
                       "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"},
                  "3":{"kind":"message","id":3,"chatId":11,"fromId":6,"text":"","state":10,"timestamp":3,
                       "sortTimestamp":3,"receivedTimestamp":3,"downloadState":"Done","file":"/tmp/human.xdc",
                       "fileName":"mascot.avatar.xdc","fileBytes":150000,
                       "sender":{"id":6,"displayName":"Human","address":"human@example.org","color":"#5A8DEE"},
                       "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"},
                  "4":{"kind":"message","id":4,"chatId":12,"fromId":5,"text":"","state":10,"timestamp":4,
                       "sortTimestamp":4,"receivedTimestamp":4,"downloadState":"Done","file":"/tmp/group.xdc",
                       "fileName":"mascot.avatar.xdc","fileBytes":180000,
                       "sender":{"id":5,"displayName":"Bot","address":"bot@example.org","color":"#5A8DEE"},
                       "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                }
                """
        case "get_chatlist_items_by_entries":
            json = """
                {
                  "10":{"kind":"ChatListItem","id":10,"name":"Minai","color":"#5A8DEE","chatType":"Single",
                        "summaryText1":"","summaryText2":"","summaryStatus":0,"freshMessageCounter":0,"lastUpdated":1,
                        "isGroup":false,"isDeviceTalk":false,"isSelfTalk":false,"isArchived":false,"isPinned":false,
                        "isMuted":false,"isContactRequest":false},
                  "11":{"kind":"ChatListItem","id":11,"name":"Alice","color":"#5A8DEE","chatType":"Single",
                        "summaryText1":"","summaryText2":"","summaryStatus":0,"freshMessageCounter":0,"lastUpdated":1,
                        "isGroup":false,"isDeviceTalk":false,"isSelfTalk":false,"isArchived":false,"isPinned":false,
                        "isMuted":false,"isContactRequest":false},
                  "12":{"kind":"ChatListItem","id":12,"name":"Team","color":"#5A8DEE","chatType":"Group",
                        "summaryText1":"","summaryText2":"","summaryStatus":0,"freshMessageCounter":0,"lastUpdated":1,
                        "isGroup":true,"isDeviceTalk":false,"isSelfTalk":false,"isArchived":false,"isPinned":false,
                        "isMuted":false,"isContactRequest":false}
                }
                """
        case "get_contact":
            let id = params[1] as? Int ?? 0
            json = """
                {"id":\(id),"displayName":"Peer","address":"peer@example.org","color":"#5A8DEE",
                 "status":"","isBlocked":false,"isBot":\(id == 5),"lastSeen":0}
                """
        default:
            json = "null"
        }
        return try JSONDecoder().decode(R.self, from: Data(json.utf8))
    }
}
