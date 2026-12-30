import Chatmail
import Foundation
import Testing
import UIKit

@testable import Digues

struct ReactionUsageTests {
    private func makeMessage(
        id: Int = 1, fromId: Int = 12, viewType: String = "Text", text: String = "Hello there",
        reactionsJSON: String? = nil, quoteJSON: String? = nil
    ) throws -> ChatMessage {
        let reactionsField = reactionsJSON.map { ",\"reactions\":\($0)" } ?? ""
        let quoteField = quoteJSON.map { ",\"quote\":\($0)" } ?? ""
        let data = Data(
            #"""
            {"id":\#(id),"chatId":10,"fromId":\#(fromId),"text":"\#(text)","state":10,"timestamp":1,"sortTimestamp":1,
             "receivedTimestamp":1,"sender":{"id":\#(fromId),"displayName":"Peer","address":"peer@example.org","color":"#876492"},
             "viewType":"\#(viewType)","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"\#(reactionsField)\#(quoteField)}
            """#.utf8)
        return try JSONDecoder().decode(ChatMessage.self, from: data)
    }

    @Test func mostUsedReactionsComeFirstThenTheDefaults() throws {
        let suite = "ReactionUsageTests-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        #expect(ReactionUsage.top(store) == ReactionUsage.defaults)
        for emoji in ["🙏", "🔥", "🙏", "😂"] { ReactionUsage.noteUsed(emoji, store) }
        // Ties put the most recently sent first.
        #expect(ReactionUsage.top(store) == ["🙏", "😂", "🔥", "👍", "👎", "❤️", "🥰", "👏", "😁"])
    }

    @Test func quickReactionPreferencePersistsEmojiAcrossDisableAndReenable() throws {
        let suite = "QuickReactionPrefTests-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        #expect(ReactionUsage.isQuickReactionEnabled(store))
        #expect(ReactionUsage.quickReactionEmoji(store) == "👍")
        #expect(ReactionUsage.quickReaction(store) == "👍")

        store.set("🔥", forKey: ReactionUsage.quickReactionKey)
        #expect(ReactionUsage.quickReaction(store) == "🔥")

        // Disabling returns nil while keeping the chosen emoji for when it's turned back on.
        store.set(false, forKey: ReactionUsage.quickReactionEnabledKey)
        #expect(!ReactionUsage.isQuickReactionEnabled(store))
        #expect(ReactionUsage.quickReaction(store) == nil)
        #expect(ReactionUsage.quickReactionEmoji(store) == "🔥")

        store.set(true, forKey: ReactionUsage.quickReactionEnabledKey)
        #expect(ReactionUsage.quickReaction(store) == "🔥")

        // An empty stored value falls back to the default thumbs-up.
        store.set("", forKey: ReactionUsage.quickReactionKey)
        #expect(ReactionUsage.quickReaction(store) == "👍")
    }

    @Test func chatStoreCanReactRespectsCanSendBroadcastsAndSpecialChats() throws {
        func makeChat(
            chatType: String = "Group", canSend: Bool = true, isDeviceChat: Bool = false, isContactRequest: Bool = false
        ) throws -> ChatInfo {
            let data = Data(
                #"""
                {"id":10,"name":"Test","color":"#876492","chatType":"\#(chatType)","canSend":\#(canSend),
                 "isContactRequest":\#(isContactRequest),"isDeviceChat":\#(isDeviceChat),"isSelfTalk":false,
                 "isMuted":false,"isProtected":false,"archived":false,"pinned":false,"freshMessageCounter":0,
                 "contactIds":[],"isEncrypted":true,"wasSeenRecently":false,"isUnpromoted":false,"ephemeralTimer":0}
                """#.utf8)
            return try JSONDecoder().decode(ChatInfo.self, from: data)
        }

        let leftGroup = try makeChat(chatType: "Group", canSend: false)
        #expect(!ChatStore.canReact(chat: leftGroup, messageId: 1, emoji: "👍"))
        #expect(!ChatStore.canReact(chat: leftGroup, messageId: 1, emoji: nil))

        let incomingChannel = try makeChat(chatType: "InBroadcast", canSend: false)
        #expect(ChatStore.canReact(chat: incomingChannel, messageId: 1, emoji: "👍"))
        #expect(!ChatStore.canReact(chat: incomingChannel, messageId: 1, emoji: "🔥"))
        #expect(ChatStore.canReact(chat: incomingChannel, messageId: 1, emoji: nil))

        let contactRequest = try makeChat(chatType: "Single", canSend: false, isContactRequest: true)
        #expect(!ChatStore.canReact(chat: contactRequest, messageId: 1, emoji: "👍"))

        let deviceChat = try makeChat(chatType: "Single", canSend: false, isDeviceChat: true)
        #expect(!ChatStore.canReact(chat: deviceChat, messageId: 1, emoji: "👍"))

        let activeGroup = try makeChat(chatType: "Group", canSend: true)
        #expect(ChatStore.canReact(chat: activeGroup, messageId: 1, emoji: "🔥"))
    }

    @Test func quickReactionToggleAddsAndRemovesConfiguredEmoji() throws {
        let plain = try makeMessage()
        #expect(ReactionUsage.quickReactionToggle(for: plain, quick: "👍") == "👍")
        #expect(ReactionUsage.quickReactionToggle(for: plain, quick: "🔥") == "🔥")

        let peerLiked = try makeMessage(
            reactionsJSON: #"{"reactions":[{"emoji":"👍","emojiFromSelf":false,"count":1,"isFromSelf":false}]}"#)
        #expect(ReactionUsage.quickReactionToggle(for: peerLiked, quick: "👍") == "👍")

        let ownLiked = try makeMessage(
            reactionsJSON: #"{"reactions":[{"emoji":"👍","emojiFromSelf":true,"count":1,"isFromSelf":true}]}"#)
        #expect(ReactionUsage.quickReactionToggle(for: ownLiked, quick: "👍") == nil)

        let ownVariant = try makeMessage(
            reactionsJSON: #"{"reactions":[{"emoji":"👍\uFE0F","emojiFromSelf":true,"count":1,"isFromSelf":true}]}"#)
        #expect(ReactionUsage.quickReactionToggle(for: ownVariant, quick: "👍") == nil)

        let ownOther = try makeMessage(
            reactionsJSON: #"{"reactions":[{"emoji":"🔥","emojiFromSelf":true,"count":1,"isFromSelf":true}]}"#)
        #expect(ReactionUsage.quickReactionToggle(for: ownOther, quick: "👍") == "👍")
        #expect(ReactionUsage.quickReactionToggle(for: ownOther, quick: "🔥") == nil)
    }

    @MainActor
    @Test func doubleTappingBubbleTogglesQuickReactionAndRespectsGuards() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = ChatHistoryViewController()
        let actions = ChatActions()
        var recorded: [(Int, String?)] = []
        actions.react = { message, emoji in recorded.append((message.id, emoji)) }
        controller.actions = actions
        window.rootViewController = controller
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.isHidden = false
        defer { window.isHidden = true }

        controller.loadViewIfNeeded()
        controller.view.frame = window.bounds
        controller.setInsets(top: 80, bottom: 60)
        controller.view.layoutIfNeeded()
        let collectionView = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)

        let doubleTap = try #require(
            collectionView.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first {
                $0.numberOfTapsRequired == 2
            })
        #expect(!doubleTap.cancelsTouchesInView)

        let message = try makeMessage(id: 42)
        controller.apply(HistoryItem.build([message], isGroup: false), jumpTarget: .constant(nil))
        collectionView.layoutIfNeeded()
        let cell = try #require(
            collectionView.visibleCells.compactMap { $0 as? HistoryMessageCell }.first { $0.message?.id == 42 })
        for _ in 0..<20 where cell.bubbleFrame == nil {
            cell.layoutIfNeeded()
            cell.contentView.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let bubble = try #require(cell.bubbleFrame)
        let point = collectionView.convert(CGPoint(x: bubble.midX, y: bubble.midY), from: cell.contentView)

        // Custom quick reaction is sent; shouldReceive reflects enabled/disabled state without touching UserDefaults.
        controller.quickReactionProvider = { "🔥" }
        #expect(controller.shouldReceiveDoubleTap(at: point))
        controller.handleDoubleTap(at: point)
        #expect(recorded.count == 1)
        #expect(recorded[0].0 == 42)
        #expect(recorded[0].1 == "🔥")

        // Disabled quick reaction (nil) rejects the touch in shouldReceive and sends nothing.
        controller.quickReactionProvider = { nil }
        #expect(!controller.shouldReceiveDoubleTap(at: point))
        controller.handleDoubleTap(at: point)
        #expect(recorded.count == 1)
        controller.quickReactionProvider = { "🔥" }

        // A disallowed emoji in a channel (canReact == false) sends nothing.
        actions.canReact = { _, emoji in ReactionUsage.isAllowedInBroadcast(emoji) }
        controller.handleDoubleTap(at: point, quick: "🔥")
        #expect(recorded.count == 1)
        actions.canReact = { _, _ in true }

        // A recent tap on a reaction chip or media bubble suppresses double-tap quick reaction.
        actions.lastBubbleActionAt = CACurrentMediaTime()
        controller.handleDoubleTap(at: point, quick: "🔥")
        #expect(recorded.count == 1)
        actions.lastBubbleActionAt = 0

        // Selection mode suppresses double-tap quick reaction.
        controller.setSelection([42], animated: false)
        controller.handleDoubleTap(at: point, quick: "🔥")
        #expect(recorded.count == 1)
        controller.setSelection(nil, animated: false)

        // When the message already has our configured emoji, double-tapping removes it.
        let liked = try makeMessage(
            id: 42,
            reactionsJSON: #"{"reactions":[{"emoji":"🔥","emojiFromSelf":true,"count":1,"isFromSelf":true}]}"#)
        controller.apply(HistoryItem.build([liked], isGroup: false), jumpTarget: .constant(nil))
        collectionView.layoutIfNeeded()
        let updatedCell = try #require(
            collectionView.visibleCells.compactMap { $0 as? HistoryMessageCell }.first { $0.message?.id == 42 })
        updatedCell.layoutIfNeeded()
        updatedCell.contentView.layoutIfNeeded()
        let updatedBubble = try #require(updatedCell.bubbleFrame)
        let updatedPoint = collectionView.convert(
            CGPoint(x: updatedBubble.midX, y: updatedBubble.midY), from: updatedCell.contentView)
        controller.handleDoubleTap(at: updatedPoint, quick: "🔥")
        #expect(recorded.count == 2)
        #expect(recorded[1].0 == 42)
        #expect(recorded[1].1 == nil)

        // Double-tapping a call bubble does not react.
        let call = try makeMessage(id: 43, viewType: "Call")
        controller.apply(HistoryItem.build([call], isGroup: false), jumpTarget: .constant(nil))
        collectionView.layoutIfNeeded()
        let callCell = try #require(
            collectionView.visibleCells.compactMap { $0 as? HistoryMessageCell }.first { $0.message?.id == 43 })
        for _ in 0..<20 where callCell.bubbleFrame == nil {
            callCell.layoutIfNeeded()
            callCell.contentView.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let callBubble = try #require(callCell.bubbleFrame)
        let callPoint = collectionView.convert(
            CGPoint(x: callBubble.midX, y: callBubble.midY), from: callCell.contentView)
        controller.handleDoubleTap(at: callPoint, quick: "👍")
        #expect(recorded.count == 2)
    }

    @MainActor
    @Test func doubleTappingOwnTextMessageShowsOnboardingOnceThenEditsDirectly() async throws {
        let suite = "DoubleTapToEditTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = ChatHistoryViewController()
        let actions = ChatActions()
        var editedIds: [Int] = []
        var reactedIds: [Int] = []
        actions.edit = { editedIds.append($0.id) }
        actions.react = { message, _ in reactedIds.append(message.id) }
        controller.actions = actions
        controller.quickReactionProvider = { nil }
        controller.doubleTapToEditDefaults = defaults
        window.rootViewController = controller
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.isHidden = false
        defer { window.isHidden = true }

        controller.loadViewIfNeeded()
        controller.view.frame = window.bounds
        controller.setInsets(top: 80, bottom: 60)
        controller.view.layoutIfNeeded()
        let collectionView = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)

        // Own outgoing text message (`fromId == 1`, DC_CONTACT_ID_SELF).
        let own = try makeMessage(id: 77, fromId: 1, text: "ggg")
        controller.apply(HistoryItem.build([own], isGroup: false), jumpTarget: .constant(nil))
        collectionView.layoutIfNeeded()
        let cell = try #require(
            collectionView.visibleCells.compactMap { $0 as? HistoryMessageCell }.first { $0.message?.id == 77 })
        cell.layoutIfNeeded()
        cell.contentView.layoutIfNeeded()
        let bubble = try #require(cell.bubbleFrame)
        let point = collectionView.convert(CGPoint(x: bubble.midX, y: bubble.midY), from: cell.contentView)

        // Accepted even when Quick Reaction is disabled.
        #expect(controller.shouldReceiveDoubleTap(at: point))

        // First double-tap presents the onboarding sheet and waits for dismissal before editing.
        controller.handleDoubleTap(at: point)
        let sheet = try #require(controller.presentedViewController as? DoubleTapToEditSheetController)
        #expect(editedIds.isEmpty)
        #expect(reactedIds.isEmpty)

        // Tapping "Got it" marks onboarding seen and enters edit mode.
        sheet.loadViewIfNeeded()
        await withCheckedContinuation { continuation in
            actions.edit = {
                editedIds.append($0.id)
                continuation.resume()
            }
            sheet.acknowledgeButton.sendActions(for: .touchUpInside)
        }
        actions.edit = { editedIds.append($0.id) }
        #expect(DoubleTapToEditSheetController.hasSeen(in: defaults))
        #expect(editedIds == [77])
        #expect(reactedIds.isEmpty)

        // Second double-tap edits directly without presenting the sheet again.
        controller.handleDoubleTap(at: point)
        #expect(controller.presentedViewController == nil)
        #expect(editedIds == [77, 77])

        // An unsaved dirty edit, voice recording, or dictation blocks accidental double-tap from discarding it.
        actions.blocksDoubleTapEdit = true
        #expect(!controller.shouldReceiveDoubleTap(at: point))
        controller.handleDoubleTap(at: point)
        #expect(editedIds == [77, 77])
        actions.blocksDoubleTapEdit = false

        // When the chat cannot edit (e.g. read-only), double-tap falls through to Quick Reaction.
        actions.canEdit = { _ in false }
        controller.quickReactionProvider = { "👍" }
        #expect(controller.shouldReceiveDoubleTap(at: point))
        controller.handleDoubleTap(at: point)
        #expect(editedIds == [77, 77])
        #expect(reactedIds == [77])
        actions.canEdit = { _ in true }

        // Non-editable outgoing messages (e.g. Call or pending id <= 0) do not enter edit mode.
        let pending = try makeMessage(id: -1, fromId: 1, text: "sending")
        #expect(!ChatHistoryViewController.canDoubleTapEdit(pending))
        let ownCall = try makeMessage(id: 78, fromId: 1, viewType: "Call")
        #expect(!ChatHistoryViewController.canDoubleTapEdit(ownCall))
    }

    @Test func editUnchangedMatchesTrimmedOriginalText() throws {
        let message = try makeMessage(id: 99, fromId: 1, text: "ggg")
        #expect(ComposerBar.isEditUnchanged("ggg", mode: .edit(message)))
        #expect(!ComposerBar.isEditUnchanged("gggg", mode: .edit(message)))
        #expect(!ComposerBar.isEditUnchanged("ggg", mode: .reply(message)))
        #expect(!ComposerBar.isEditUnchanged("ggg", mode: nil))
    }

    @Test func voiceRecordingAndDictationBlockDoubleTapEdit() {
        #expect(
            !ComposerBar.blocksDoubleTapEdit(
                isEditing: false, isEditUnchanged: false, recordingPhase: .idle, dictationPhase: .idle))
        #expect(
            !ComposerBar.blocksDoubleTapEdit(
                isEditing: true, isEditUnchanged: true, recordingPhase: .idle, dictationPhase: .idle))
        #expect(
            ComposerBar.blocksDoubleTapEdit(
                isEditing: true, isEditUnchanged: false, recordingPhase: .idle, dictationPhase: .idle))
        #expect(
            ComposerBar.blocksDoubleTapEdit(
                isEditing: false, isEditUnchanged: false, recordingPhase: .preview, dictationPhase: .idle))
        #expect(
            ComposerBar.blocksDoubleTapEdit(
                isEditing: false, isEditUnchanged: false, recordingPhase: .locked, dictationPhase: .idle))
        #expect(
            ComposerBar.blocksDoubleTapEdit(
                isEditing: false, isEditUnchanged: false, recordingPhase: .sending, dictationPhase: .idle))
        #expect(
            ComposerBar.blocksDoubleTapEdit(
                isEditing: false, isEditUnchanged: false, recordingPhase: .idle, dictationPhase: .recording))
    }

    @Test @MainActor func quoteAreaSupportsBothDoubleTapEditAndSingleTapJump() throws {
        let suite = "dev.ondori.Digues.tests.quoteDoubleTap.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: DoubleTapToEditSheetController.seenKey)
        defer { defaults.removePersistentDomain(forName: suite) }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = ChatHistoryViewController()
        let actions = ChatActions()
        var editedIds: [Int] = []
        var jumpedIds: [Int] = []
        actions.edit = { editedIds.append($0.id) }
        actions.jumpToQuote = { if let id = $0.messageId { jumpedIds.append(id) } }
        controller.actions = actions
        controller.doubleTapToEditDefaults = defaults
        window.rootViewController = controller
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.isHidden = false
        defer { window.isHidden = true }

        controller.loadViewIfNeeded()
        controller.view.frame = window.bounds
        controller.setInsets(top: 80, bottom: 60)
        controller.view.layoutIfNeeded()
        let collectionView = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        let replied = try makeMessage(
            id: 88, fromId: 1, text: "ldlle",
            quoteJSON: """
                {"kind":"WithMessage","messageId":70,"text":"previous message","authorDisplayName":"Me",\
                "authorDisplayColor":"#876492","isForwarded":false}
                """)
        controller.apply(HistoryItem.build([replied], isGroup: false), jumpTarget: .constant(nil))
        collectionView.layoutIfNeeded()

        let cell = try #require(
            collectionView.visibleCells.compactMap { $0 as? HistoryMessageCell }.first { $0.message?.id == 88 })
        cell.layoutIfNeeded()
        cell.contentView.layoutIfNeeded()
        let quoteFrame = try #require(cell.quoteFrame)
        let quotePoint = collectionView.convert(CGPoint(x: quoteFrame.midX, y: quoteFrame.midY), from: cell.contentView)

        // Double-tap directly on the reply quote opens Edit instead of being swallowed by a first-tap quote jump.
        #expect(controller.shouldReceiveDoubleTap(at: quotePoint))
        controller.handleDoubleTap(at: quotePoint)
        #expect(editedIds == [88])
        #expect(jumpedIds.isEmpty)

        // A single tap on the reply quote (after doubleTap fails) still jumps to the quoted message.
        controller.handleHistoryTap(at: quotePoint)
        #expect(jumpedIds == [70])
    }

    @Test(arguments: [("heart", "❤️"), ("thumbs up", "👍"), ("fir", "🔥"), ("love", "😘")])
    func emojiSearchFindsByNameAndMood(query: String, emoji: String) {
        #expect(EmojiCatalog.search(query).contains(emoji))
    }

    @Test func emojiSearchWithoutAMatchIsEmpty() {
        #expect(EmojiCatalog.search("qzx").isEmpty)
        #expect(EmojiCatalog.search("  ").isEmpty)
    }
}
