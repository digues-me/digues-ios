import Foundation
import Testing

@testable import Digues

@Suite("Subbots")
struct SubbotTests {
    @Test("BotProfileIndex persists subbot chats and irreversibly revokes on 3rd member")
    @MainActor func subbotIndexRevocationIsIrreversible() throws {
        let suiteName = "digues.tests.subbot.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let index = BotProfileIndex(defaults: defaults)
        #expect(!index.isKnownSubbotChat(accountId: 1, chatId: 42))

        index.markSubbotChat(accountId: 1, chatId: 42)
        #expect(index.isKnownSubbotChat(accountId: 1, chatId: 42))
        #expect(index.isKnownBotChat(accountId: 1, chatId: 42))
        #expect(index.hasBots(accountId: 1))

        // Reloading from persistence keeps the subbot state synchronously on frame 0.
        let reloaded = BotProfileIndex(defaults: defaults)
        #expect(reloaded.isKnownSubbotChat(accountId: 1, chatId: 42))

        // Revoking on a 3rd member is irreversible even if markSubbotChat is called again later.
        reloaded.revokeSubbotChat(accountId: 1, chatId: 42)
        #expect(!reloaded.isKnownSubbotChat(accountId: 1, chatId: 42))
        #expect(reloaded.isRevokedSubbotChat(accountId: 1, chatId: 42))

        reloaded.markSubbotChat(accountId: 1, chatId: 42)
        #expect(!reloaded.isKnownSubbotChat(accountId: 1, chatId: 42))

        let afterRestart = BotProfileIndex(defaults: defaults)
        #expect(!afterRestart.isKnownSubbotChat(accountId: 1, chatId: 42))
        #expect(afterRestart.isRevokedSubbotChat(accountId: 1, chatId: 42))
    }

    @Test("BotProfileIndex mirrors pre-existing subbot chats to App Group defaults on init")
    @MainActor func subbotIndexMirrorsExistingSubbotsToAppGroup() throws {
        let stdSuite = "digues.tests.subbot.std.\(UUID().uuidString)"
        let groupSuite = "digues.tests.subbot.group.\(UUID().uuidString)"
        let std = try #require(UserDefaults(suiteName: stdSuite))
        let group = try #require(UserDefaults(suiteName: groupSuite))
        defer {
            std.removePersistentDomain(forName: stdSuite)
            group.removePersistentDomain(forName: groupSuite)
        }

        // Simulate an install where standard defaults already had a subbot before App Group mirroring existed.
        std.set(["1:11"], forKey: "digues.bots.subbotChats.v1")
        #expect(group.stringArray(forKey: "digues.bots.subbotChats.v1") == nil)

        let index = BotProfileIndex(defaults: std, appGroupDefaults: group)
        #expect(index.isKnownSubbotChat(accountId: 1, chatId: 11))
        #expect(group.stringArray(forKey: "digues.bots.subbotChats.v1") == ["1:11"])

        // Revoking removes the entry from App Group defaults too.
        index.revokeSubbotChat(accountId: 1, chatId: 11)
        #expect(group.stringArray(forKey: "digues.bots.subbotChats.v1") == [])
    }

    @Test("BotConfigReducer parses explicit subbot flag")
    func parsesSubbotFlagInBotConfig() throws {
        let base: [String: Any] = [
            "v": 1,
            "seq": 1,
            "state": "open",
            "title": "Cuina settings",
            "documents": [],
            "routines": [],
            "settings": [],
        ]
        let normal = try #require(BotConfigReducer.parseSnapshot(base))
        #expect(!normal.isSubbot)

        var withBool = base
        withBool["subbot"] = true
        let subbotBool = try #require(BotConfigReducer.parseSnapshot(withBool))
        #expect(subbotBool.isSubbot)

        var withInvalidDict = base
        withInvalidDict["subbot"] = ["name": "Cuina"]
        #expect(BotConfigReducer.parseSnapshot(withInvalidDict) == nil)
    }
}
