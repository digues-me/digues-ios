import Chatmail
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit

@testable import Digues

@MainActor @Suite(.timeLimit(.minutes(1)))
struct MediaSpoilerTests {
    @Test func detectionMatchesOnlySupportedMediaWithExactPrefix() {
        #expect(MediaSpoiler.concealment(viewType: "Image", fileName: "SPOILER_image.jpg") == .spoiler)
        #expect(MediaSpoiler.concealment(viewType: "Gif", fileName: "SPOILER_animation.gif") == .spoiler)
        #expect(MediaSpoiler.concealment(viewType: "Video", fileName: "SPOILER_video.mp4") == .spoiler)
        #expect(MediaSpoiler.concealment(viewType: "Image", fileName: "VIEWONCE_image.jpg") == .viewOnce)
        #expect(MediaSpoiler.concealment(viewType: "Video", fileName: "VIEWONCE_video.mp4") == .viewOnce)

        #expect(MediaSpoiler.concealment(viewType: "Image", fileName: "spoiler_image.jpg") == .none)
        #expect(MediaSpoiler.concealment(viewType: "Image", fileName: "viewonce_image.jpg") == .none)
        #expect(!MediaSpoiler.isSpoiler(viewType: "Image", fileName: "IMG_0001.jpg"))
        #expect(!MediaSpoiler.isSpoiler(viewType: "Image", fileName: nil))
        #expect(!MediaSpoiler.isSpoiler(viewType: "File", fileName: "SPOILER_doc.pdf"))
        #expect(!MediaSpoiler.isSpoiler(viewType: "File", fileName: "VIEWONCE_doc.pdf"))
        #expect(!MediaSpoiler.isSpoiler(viewType: "Sticker", fileName: "SPOILER_sticker.webp"))
        #expect(!MediaSpoiler.isSpoiler(viewType: "Audio", fileName: "SPOILER_track.mp3"))
        #expect(!MediaSpoiler.isSpoiler(viewType: "Text", fileName: "SPOILER_note.txt"))
    }

    @Test func wireMappingTranslatesHiddenMediaAndPreservesAttachmentId() {
        let url = URL(fileURLWithPath: "/tmp/IMG_1234.JPG")
        let plain = OutgoingAttachment(url: url, viewtype: "Image", filename: "IMG_1234.JPG")
        let spoiler = plain.withConcealment(.spoiler)
        let viewOnce = plain.withConcealment(.viewOnce)

        #expect(plain.id == spoiler.id)
        #expect(plain.id == viewOnce.id)
        #expect(MediaSpoiler.wireViewtype(for: plain) == "Image")
        #expect(MediaSpoiler.wireViewtype(for: spoiler) == "File")
        #expect(MediaSpoiler.wireViewtype(for: viewOnce) == "File")
        #expect(
            MediaSpoiler.wireFilename(for: "Image", sourceFilename: "IMG_1234.JPG", concealment: .spoiler) == "SPOILER_image.jpg")
        #expect(
            MediaSpoiler.wireFilename(for: "Image", sourceFilename: "IMG_1234.JPG", concealment: .viewOnce)
                == "VIEWONCE_image.jpg")
        #expect(MediaSpoiler.wireFilename(for: "Image", sourceFilename: "shot.png", concealment: .spoiler) == "SPOILER_image.png")
        #expect(
            MediaSpoiler.wireFilename(for: "Image", sourceFilename: "shot.png", concealment: .spoiler, recodedToJPEG: true)
                == "SPOILER_image.jpg")
        #expect(
            MediaSpoiler.wireFilename(for: "Gif", sourceFilename: "funny.gif", concealment: .spoiler) == "SPOILER_animation.gif")
        #expect(
            MediaSpoiler.wireFilename(for: "Video", sourceFilename: "clip.mp4", concealment: .viewOnce) == "VIEWONCE_video.mp4")
    }

    @Test func prepareForSendDownscalesOversizedSpoilerImages() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Noisy 1200x1200 image exceeds the 130 KB "worse" quality limit so downscaling runs.
        let noisy = try makeNoisyJPEG(width: 1200, height: 1200, in: dir)
        let originalSize = try #require(noisy.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(originalSize > 130_000)

        let resized = try #require(await MediaSpoiler.prepareForSend(of: noisy, viewtype: "Image", mediaQuality: 1))
        defer { ImageMetadata.discard(resized) }

        let source = try #require(CGImageSourceCreateWithURL(resized as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try #require(props[kCGImagePropertyPixelWidth] as? Double)
        let height = try #require(props[kCGImagePropertyPixelHeight] as? Double)
        #expect((width * height).squareRoot() <= 641)
    }

    @Test func spoilerCoverBlurProducesCompactOpaqueImage() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200))
        let image = renderer.image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        let cg = try #require(image.cgImage)
        let blurred = try #require(SpoilerCoverCache.blur(cg))
        #expect(max(blurred.width, blurred.height) <= 64)
        #expect(blurred.width > 0 && blurred.height > 0)
    }

    @Test func viewerFilterAllowsRevealedSpoilersAndAlwaysExcludesViewOnce() throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = MediaSpoilerState(defaults: defaults)
        let plain = try makeMessage(id: 1, viewType: "Image", fileName: "IMG_1.jpg")
        let hiddenSpoiler = try makeMessage(id: 2, viewType: "Image", fileName: "SPOILER_image.jpg")
        let revealedSpoiler = try makeMessage(id: 3, viewType: "Image", fileName: "SPOILER_image.jpg")
        let viewOnce = try makeMessage(id: 4, viewType: "Image", fileName: "VIEWONCE_image.jpg")

        state.reveal(accountId: 10, messageId: 3)
        state.markViewed(accountId: 10, messageId: 4)

        let account10 = state.visibleViewerMessages(from: [plain, hiddenSpoiler, revealedSpoiler, viewOnce], accountId: 10)
        #expect(account10.map(\.id) == [1, 3])
    }

    @Test func viewOnceRequiresAuthenticationAndPersistsConsumedState() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let spoiler = try makeMessage(id: 42, viewType: "Image", fileName: "SPOILER_image.jpg")
        let state = MediaSpoilerState(defaults: defaults)

        struct AuthCancelled: Error {}
        let failed = await state.requestReveal(spoiler, accountId: 7) { _ in throw AuthCancelled() }
        #expect(!failed)
        #expect(!state.isViewed(accountId: 7, messageId: 42))

        let allowed = await state.requestReveal(spoiler, accountId: 7) { _ in }
        #expect(allowed)

        state.markViewed(accountId: 7, messageId: 42)
        #expect(state.isViewed(accountId: 7, messageId: 42))
        #expect(!state.isViewed(accountId: 8, messageId: 42))

        // Persists across instances and never prompts again once viewed.
        let reloaded = MediaSpoilerState(defaults: defaults)
        #expect(reloaded.isViewed(accountId: 7, messageId: 42))
        var authCalled = false
        let secondTry = await reloaded.requestReveal(spoiler, accountId: 7) { _ in
            await MainActor.run { authCalled = true }
        }
        #expect(!secondTry)
        #expect(!authCalled)
    }

    @Test func sendWarningPersistsPerAccountAndChat() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = MediaSpoilerState(defaults: defaults)
        #expect(!state.hasWarnedSend(accountId: 1, chatId: 10))

        state.markSendWarned(accountId: 1, chatId: 10)
        #expect(state.hasWarnedSend(accountId: 1, chatId: 10))
        #expect(!state.hasWarnedSend(accountId: 1, chatId: 11))
        #expect(!state.hasWarnedSend(accountId: 2, chatId: 10))

        let reloaded = MediaSpoilerState(defaults: defaults)
        #expect(reloaded.hasWarnedSend(accountId: 1, chatId: 10))

        let prompt = SpoilerPromptState()
        let confirmation = SpoilerSendConfirmation(
            chat: nil, seed: nil,
            summary: HiddenMediaSendSummary(totalCount: 1, spoilerCount: 1),
            isFirstHiddenSend: true)
        let task = Task { await prompt.confirmSendWarning(confirmation) }
        await Task.yield()
        #expect(prompt.showsSendWarning)
        prompt.sendConfirmation = nil
        prompt.resolveSendWarning(true)
        #expect(await task.value)
        #expect(!prompt.showsSendWarning)
    }

    @Test func hiddenMediaSendSummaryClassifiesModesAndMediaTypes() {
        let singlePhotoSpoiler = HiddenMediaSendSummary(totalCount: 1, spoilerCount: 1)
        #expect(singlePhotoSpoiler.hasHidden)
        #expect(!singlePhotoSpoiler.hasUnhidden)
        #expect(!singlePhotoSpoiler.isSingleVideo)
        #expect(singlePhotoSpoiler.badgeMode == .spoiler)

        let singleVideoViewOnce = HiddenMediaSendSummary(totalCount: 1, videoCount: 1, viewOnceCount: 1)
        #expect(singleVideoViewOnce.isSingleVideo)
        #expect(singleVideoViewOnce.isAllViewOnce)
        #expect(singleVideoViewOnce.badgeMode == .viewOnce)

        let mixedHidden = HiddenMediaSendSummary(totalCount: 3, spoilerCount: 2, viewOnceCount: 1)
        #expect(mixedHidden.hasMixedHiddenModes)
        #expect(!mixedHidden.hasUnhidden)
        #expect(mixedHidden.badgeMode == .spoiler)

        let partialHidden = HiddenMediaSendSummary(totalCount: 3, viewOnceCount: 1)
        #expect(partialHidden.hasUnhidden)
        #expect(partialHidden.badgeMode == .viewOnce)

        let fallbackVideo = HiddenMediaSendSummary(itemCount: 1, videoCount: 1, concealment: .spoiler)
        #expect(fallbackVideo.isSingleVideo)
        #expect(fallbackVideo.badgeMode == .spoiler)
    }

    @Test func overlappingSendConfirmationRejectsSecondRequest() async {
        let prompt = SpoilerPromptState()
        let first = SpoilerSendConfirmation(
            chat: nil, seed: nil,
            summary: HiddenMediaSendSummary(totalCount: 1, spoilerCount: 1),
            isFirstHiddenSend: false)
        let second = SpoilerSendConfirmation(
            chat: nil, seed: nil,
            summary: HiddenMediaSendSummary(totalCount: 1, viewOnceCount: 1),
            isFirstHiddenSend: false)

        #expect(!first.title.isEmpty)
        let firstTask = Task { await prompt.confirmSendWarning(first) }
        await Task.yield()
        let secondConfirmed = await prompt.confirmSendWarning(second)
        #expect(!secondConfirmed)
        #expect(prompt.sendConfirmation?.id == first.id)

        // Resolving with the rejected ID must not resolve the active alert.
        prompt.resolveSendWarning(true, for: second.id)
        #expect(prompt.showsSendWarning)

        prompt.resolveSendWarning(true, for: first.id)
        #expect(await firstTask.value)
        #expect(!prompt.showsSendWarning)
    }

    @Test func chatListPreviewSkipsSpoilerMedia() throws {
        let spoiler = try makeMessage(id: 1, viewType: "Image", fileName: "SPOILER_image.jpg", file: "/tmp/blob.jpg")
        #expect(ChatListMediaSummary.preview(for: spoiler, coreSummary: "📷 Image") == nil)
    }

    @Test func realCoreSendPreservesSpoilerFilenameAndInfersImageType() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let client = try CoreSession(directory: directory).client
        let account = try await client.addAccount()
        _ = try await client.request("add_pseudo_transport", [account, "demo@example.invalid"], as: CoreNull.self)
        let selfChat = try await client.request("create_chat_by_contact_id", [account, 1], as: Int.self)

        let imageURL = try makeNoisyJPEG(width: 200, height: 150, in: directory)
        let attachment = OutgoingAttachment(url: imageURL, viewtype: "Image", filename: "IMG_9999.jpg", concealment: .viewOnce)

        let store = ChatStore(
            client: client, accountId: account, chatId: selfChat, draftDirectory: directory.appending(path: "drafts"))
        let unsent = await store.send([attachment], caption: "Surprise")
        #expect(unsent.isEmpty)

        await store.loadNow()
        let sent = try #require(store.messages.last)
        #expect(sent.viewType == "Image")
        #expect(sent.fileName == "VIEWONCE_image.jpg")
        #expect(sent.isViewOnce)
        #expect(sent.text == "Surprise")
    }

    @Test func outgoingViewOnceIsLockedExceptInSavedMessages() throws {
        let outgoingViewOnce = try makeMessage(id: 1, fromId: 1, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        let incomingViewOnce = try makeMessage(id: 2, fromId: 12, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        let outgoingSpoiler = try makeMessage(id: 3, fromId: 1, viewType: "Image", fileName: "SPOILER_image.jpg")

        #expect(MediaSpoiler.isLockedOutgoing(outgoingViewOnce, isSelfTalk: false))
        #expect(!MediaSpoiler.isLockedOutgoing(outgoingViewOnce, isSelfTalk: true))
        #expect(!MediaSpoiler.isLockedOutgoing(incomingViewOnce, isSelfTalk: false))
        #expect(!MediaSpoiler.isLockedOutgoing(outgoingSpoiler, isSelfTalk: false))
    }

    @Test func consumeViewOnceSendsViewedReactionBeforeLocalDeleteForIncomingOnly() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = RecordingViewOnceClient()
        let reaper = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })

        let incoming = try makeMessage(id: 50, fromId: 12, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        await reaper.consumeViewOnce(accountId: 1, message: incoming, client: client)
        #expect(await client.recordedMethods == ["send_reaction", "delete_messages"])

        await client.reset()
        let outgoing = try makeMessage(id: 51, fromId: 1, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        await reaper.consumeViewOnce(accountId: 1, message: outgoing, client: client)
        #expect(await client.recordedMethods == ["delete_messages"])
    }

    @Test func reaperDeletesOutgoingSingleViewOnceForAllOnViewedReaction() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = RecordingViewOnceClient()
        let reaper = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })
        let chat = try makeChat(id: 10, chatType: "Single", contactIds: [1, 12])
        let viewed = try makeMessage(
            id: 60, fromId: 1, viewType: "Image", fileName: "VIEWONCE_image.jpg",
            reactions: [(emoji: MediaSpoiler.viewedReaction, count: 1, isFromSelf: false)])

        await reaper.reconcile(message: viewed, chat: chat, accountId: 1, client: client)
        #expect(await client.recordedMethods == ["delete_messages_for_all"])

        // Falls back to local delete when delete_messages_for_all fails (e.g. unencrypted message).
        await client.reset()
        await client.setFailDeleteForAll(true)
        await reaper.reconcile(message: viewed, chat: chat, accountId: 1, client: client)
        #expect(await client.recordedMethods == ["delete_messages_for_all", "delete_messages"])
    }

    @Test func reaperWaitsForEveryGroupMemberByIdEvenAfterMembershipChanges() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = RecordingViewOnceClient()
        let reaper = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })
        // Sent when group had members B (12) and C (13); C views and leaves, leaving only B in chat.contactIds.
        reaper.trackOutgoing(accountId: 1, messageId: 70, recipientIds: [12, 13])
        let groupAfterLeave = try makeChat(id: 20, chatType: "Group", contactIds: [1, 12])

        await client.setReactionsByContact([13: [MediaSpoiler.viewedReaction]])
        let onlyCViewed = try makeMessage(
            id: 70, fromId: 1, viewType: "Image", fileName: "VIEWONCE_image.jpg",
            reactions: [(emoji: MediaSpoiler.viewedReaction, count: 1, isFromSelf: false)])
        await reaper.reconcile(message: onlyCViewed, chat: groupAfterLeave, accountId: 1, client: client)
        #expect(await client.recordedMethods == ["get_message_reactions"])

        // Once B also views it, every snapshotted recipient has viewed it -> delete for all.
        await client.reset()
        await client.setReactionsByContact([
            12: [MediaSpoiler.viewedReaction],
            13: [MediaSpoiler.viewedReaction],
        ])
        let allViewed = try makeMessage(
            id: 70, fromId: 1, viewType: "Image", fileName: "VIEWONCE_image.jpg",
            reactions: [(emoji: MediaSpoiler.viewedReaction, count: 2, isFromSelf: false)])
        await reaper.reconcile(message: allViewed, chat: groupAfterLeave, accountId: 1, client: client)
        #expect(await client.recordedMethods == ["get_message_reactions", "delete_messages_for_all"])
    }

    @Test func reaperExpiresOnlyDeliveredOutgoingLocallyAfter24HoursAndBeatsLateReaction() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sentAt: Int64 = 1_700_000_000
        var clock = Date(timeIntervalSince1970: TimeInterval(sentAt + 60))
        let client = RecordingViewOnceClient()
        let reaper = ViewOnceReaper(defaults: defaults, maxSenderLifetime: 24 * 60 * 60, now: { clock })
        let chat = try makeChat(id: 10, chatType: "Single", contactIds: [1, 12])
        let delivered = try makeMessage(
            id: 80, fromId: 1, state: 26, timestamp: sentAt, viewType: "Image", fileName: "VIEWONCE_image.jpg")

        await reaper.reconcile(message: delivered, chat: chat, accountId: 1, client: client)
        #expect(await client.recordedMethods.isEmpty)

        // Past 24 h, unsent/failed messages (state < 26) are never cancelled.
        clock = Date(timeIntervalSince1970: TimeInterval(sentAt + 24 * 60 * 60 + 1))
        let failed = try makeMessage(
            id: 81, fromId: 1, state: 24, timestamp: sentAt, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        await reaper.reconcile(message: failed, chat: chat, accountId: 1, client: client)
        #expect(await client.recordedMethods.isEmpty)

        // Past 24 h, even with a late 👁️ reaction, deletes locally only (never delete_messages_for_all).
        let lateViewed = try makeMessage(
            id: 80, fromId: 1, state: 28, timestamp: sentAt, viewType: "Image", fileName: "VIEWONCE_image.jpg",
            reactions: [(emoji: MediaSpoiler.viewedReaction, count: 1, isFromSelf: false)])
        await reaper.reconcile(message: lateViewed, chat: chat, accountId: 1, client: client)
        #expect(await client.recordedMethods == ["delete_messages"])
    }

    @Test func reaperSweepRecoversMissedReactionsAndInterruptedViewersAcrossRelaunch() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Session 1: user sends outgoing 90 and opens incoming 91 (then crashes before onClose).
        let session1 = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })
        session1.trackOutgoing(accountId: 1, messageId: 90, recipientIds: nil)
        session1.beginViewing(accountId: 1, messageId: 91)

        // Session 2 (fresh instance after relaunch): sweep recovers both.
        let client = RecordingViewOnceClient()
        let outgoingViewed = try makeMessage(
            id: 90, fromId: 1, viewType: "Image", fileName: "VIEWONCE_image.jpg",
            reactions: [(emoji: MediaSpoiler.viewedReaction, count: 1, isFromSelf: false)])
        let incomingStuck = try makeMessage(id: 91, fromId: 12, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        let chat = try makeChat(id: 10, chatType: "Single", contactIds: [1, 12])
        await client.setMessages([90: outgoingViewed, 91: incomingStuck])
        await client.setChats([10: chat])

        let session2 = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })
        await session2.sweepAll(client: client)

        let methods = await client.recordedMethods
        #expect(methods.contains("send_reaction"))
        #expect(methods.contains("delete_messages"))
        #expect(methods.contains("delete_messages_for_all"))
    }

    @Test func reaperKeepsPendingOnTransientRpcErrorAndRetriesFailedReaction() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = RecordingViewOnceClient()
        let session1 = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })
        session1.beginViewing(accountId: 1, messageId: 95)

        // Fresh reaper simulates relaunch after an interrupted viewer.
        let reaper = ViewOnceReaper(defaults: defaults, now: { Date(timeIntervalSince1970: 1_700_000_060) })

        // Transient get_message error while message still exists: must NOT prune pendingIncoming.
        await client.setExistingMsgIds([95])
        await reaper.sweepAll(client: client)
        #expect(await client.recordedMethods == ["get_message", "get_existing_msg_ids"])

        // Failed send_reaction: must NOT delete locally yet so the acknowledgement can retry.
        await client.reset()
        let incoming = try makeMessage(id: 95, fromId: 12, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        await client.setMessages([95: incoming])
        await client.setFailSendReaction(true)
        await reaper.sweepAll(client: client)
        #expect(await client.recordedMethods == ["get_message", "send_reaction"])

        // Next sweep succeeds: sends reaction and deletes locally.
        await client.reset()
        await client.setFailSendReaction(false)
        await reaper.sweepAll(client: client)
        #expect(await client.recordedMethods == ["get_message", "send_reaction", "delete_messages"])
    }

    @Test func selectionExcludesViewOnceFromShareAndForward() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeNoisyJPEG(width: 64, height: 64, in: dir)

        let plain = try makeMessage(id: 1, viewType: "Text", fileName: nil, text: "Hello")
        let viewOnce = try makeMessage(
            id: 2, viewType: "Image", fileName: "VIEWONCE_image.jpg", file: file.path, text: "Secret caption")
        #expect(MessageSelection.forwardableIds(for: [plain, viewOnce]) == [1])
        #expect(MessageSelection.shareItems(for: [viewOnce], cleansReceivedLinks: false).isEmpty)
    }

    @Test func manualReactionsAreBlockedOnViewOnceMessages() async throws {
        let client = RecordingViewOnceClient()
        let chat = try makeChat(id: 10, chatType: "Single", contactIds: [1, 12])
        await client.setChats([10: chat])
        let store = ChatStore(client: client, accountId: 1, chatId: 10)
        let viewOnce = try makeMessage(id: 99, fromId: 12, viewType: "Image", fileName: "VIEWONCE_image.jpg")

        #expect(!store.canReact(viewOnce, MediaSpoiler.viewedReaction))
        await store.react(viewOnce, MediaSpoiler.viewedReaction)
        #expect(await client.recordedMethods.isEmpty)
    }

    @Test func reaperRecordsMarkerWhenOutgoingViewOnceIsDeletedRemotelyByAnotherDevice() async throws {
        let suite = "MediaSpoilerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory.appending(
            path: "ViewOnceSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sentAt: Int64 = 1_700_000_000
        let nowDate = Date(timeIntervalSince1970: TimeInterval(sentAt + 45))
        let markerStore = DisappearedMarkerStore(directory: dir, now: { nowDate })
        let client = RecordingViewOnceClient()

        let singleSnapshot = ViewOnceReaper.OutgoingSnapshot(
            chatId: 10, isGroup: false, sortTimestamp: sentAt, sentTimestamp: sentAt, kind: .photo, deliveryState: 22)
        let groupSnapshot = ViewOnceReaper.OutgoingSnapshot(
            chatId: 20, isGroup: true, sortTimestamp: sentAt + 5, sentTimestamp: sentAt + 5, kind: .video, deliveryState: 26)
        let manualSnapshot = ViewOnceReaper.OutgoingSnapshot(
            chatId: 10, isGroup: false, sortTimestamp: sentAt + 10, sentTimestamp: sentAt + 10, kind: .photo, deliveryState: 26)

        let reaper = ViewOnceReaper(defaults: defaults, now: { nowDate }, markerStore: markerStore)
        reaper.trackOutgoing(accountId: 1, messageId: 101, recipientIds: nil, snapshot: singleSnapshot)
        reaper.trackOutgoing(accountId: 1, messageId: 102, recipientIds: [12, 13], snapshot: groupSnapshot)
        reaper.trackOutgoing(accountId: 1, messageId: 103, recipientIds: nil, snapshot: manualSnapshot)
        // Manual local delete must not produce a marker.
        reaper.forgetOutgoing(accountId: 1, messageIds: [103])

        // All messages are absent from core (simulating another device having already called delete_messages_for_all).
        await client.setExistingMsgIds([])
        await reaper.sweepAll(client: client)

        let singleMarkers = markerStore.markers(accountId: 1, chatId: 10)
        #expect(singleMarkers.count == 1)
        let single = try #require(singleMarkers.first)
        #expect(single.messageId == 101)
        #expect(single.isOutgoing)
        #expect(single.kind == .photo)
        #expect(single.cause == .viewOnceOpened)
        #expect(single.deliveryState == 28)

        let groupMarkers = markerStore.markers(accountId: 1, chatId: 20)
        #expect(groupMarkers.count == 1)
        let group = try #require(groupMarkers.first)
        #expect(group.messageId == 102)
        #expect(group.isOutgoing)
        #expect(group.kind == .video)
        #expect(group.cause == .viewOnceOpenedByAll)
        #expect(group.deliveryState == 28)

        // A follow-up sweep after local reap must not duplicate markers.
        await reaper.sweepAll(client: client)
        #expect(markerStore.markers(accountId: 1, chatId: 10).count == 1)
        #expect(markerStore.markers(accountId: 1, chatId: 20).count == 1)
    }

    // MARK: - Helpers

    private actor RecordingViewOnceClient: CoreClient {
        var recordedMethods: [String] = []
        var failDeleteForAll = false
        var failSendReaction = false
        var reactionsByContact: [Int: [String]] = [:]
        var messagesById: [Int: ChatMessage] = [:]
        var chatsById: [Int: ChatInfo] = [:]
        var existingMsgIds: Set<Int> = []

        func reset() {
            recordedMethods = []
            failDeleteForAll = false
        }

        func setFailDeleteForAll(_ fail: Bool) {
            failDeleteForAll = fail
        }

        func setFailSendReaction(_ fail: Bool) {
            failSendReaction = fail
        }

        func setReactionsByContact(_ map: [Int: [String]]) {
            reactionsByContact = map
        }

        func setMessages(_ map: [Int: ChatMessage]) {
            messagesById = map
            existingMsgIds.formUnion(map.keys)
        }

        func setChats(_ map: [Int: ChatInfo]) {
            chatsById = map
        }

        func setExistingMsgIds(_ ids: Set<Int>) {
            existingMsgIds = ids
        }

        func request<R: Decodable & Sendable>(
            _ method: String, _ params: [any Encodable & Sendable], as: R.Type
        ) async throws -> R {
            recordedMethods.append(method)
            if method == "delete_messages_for_all", failDeleteForAll {
                throw CoreError.rpc(code: -1, message: "Unencrypted")
            }
            if method == "send_reaction", failSendReaction {
                throw CoreError.rpc(code: -1, message: "Transient failure")
            }
            let encoder = JSONEncoder()
            switch method {
            case "send_reaction":
                return try JSONDecoder().decode(R.self, from: Data("999".utf8))
            case "delete_messages", "delete_messages_for_all":
                return try JSONDecoder().decode(R.self, from: Data("null".utf8))
            case "get_existing_msg_ids":
                let requested = (params.count > 1 ? params[1] as? [Int] : nil) ?? []
                let present = requested.filter { existingMsgIds.contains($0) }
                return try JSONDecoder().decode(R.self, from: encoder.encode(present))
            case "get_message_reactions":
                let payload = [
                    "reactionsByContact": Dictionary(uniqueKeysWithValues: reactionsByContact.map { (String($0.key), $0.value) })
                ]
                let data = try JSONSerialization.data(withJSONObject: payload)
                return try JSONDecoder().decode(R.self, from: data)
            case "get_message":
                let id = (params.count > 1 ? params[1] as? Int : nil) ?? 0
                guard let msg = messagesById[id] else { throw CoreError.rpc(code: -1, message: "Not found") }
                return try JSONDecoder().decode(R.self, from: encoder.encode(msg))
            case "get_basic_chat_info", "get_full_chat_by_id":
                let id = (params.count > 1 ? params[1] as? Int : nil) ?? 0
                guard let chat = chatsById[id] else { throw CoreError.rpc(code: -1, message: "Not found") }
                return try JSONDecoder().decode(R.self, from: encoder.encode(chat))
            default:
                throw CoreError.rpc(code: -32601, message: "Unhandled " + method)
            }
        }
    }

    private func makeChat(id: Int, chatType: String, contactIds: [Int], isSelfTalk: Bool = false) throws -> ChatInfo {
        let dict: [String: Any] = [
            "id": id,
            "name": "Chat",
            "color": "#0088cc",
            "chatType": chatType,
            "archived": false,
            "pinned": false,
            "isMuted": false,
            "isSelfTalk": isSelfTalk,
            "isDeviceChat": false,
            "isContactRequest": false,
            "contactIds": contactIds,
            "canSend": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: dict)
        return try JSONDecoder().decode(ChatInfo.self, from: data)
    }

    private func makeNoisyJPEG(width: Int, height: Int, in directory: URL) throws -> URL {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            bytes[i] = UInt8(truncatingIfNeeded: state >> 32)
            bytes[i + 1] = UInt8(truncatingIfNeeded: state >> 40)
            bytes[i + 2] = UInt8(truncatingIfNeeded: state >> 48)
            bytes[i + 3] = 255
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let cg = try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = try #require(UIImage(cgImage: cg).jpegData(compressionQuality: 0.95))
        let url = directory.appending(path: "test_\(UUID().uuidString).jpg")
        try data.write(to: url)
        return url
    }

    private func makeMessage(
        id: Int, fromId: Int = 1, state: Int = 26, timestamp: Int64 = 1_700_000_000, viewType: String, fileName: String?,
        file: String? = nil, text: String = "", reactions: [(emoji: String, count: Int, isFromSelf: Bool)] = []
    ) throws -> ChatMessage {
        var dict: [String: Any] = [
            "id": id,
            "chatId": 10,
            "fromId": fromId,
            "text": text,
            "timestamp": timestamp,
            "sortTimestamp": timestamp,
            "receivedTimestamp": timestamp,
            "state": state,
            "isInfo": false,
            "systemMessageType": "Unknown",
            "viewType": viewType,
            "dimensionsWidth": 200,
            "dimensionsHeight": 200,
            "sender": [
                "id": fromId,
                "address": "me@example.invalid",
                "displayName": "Me",
                "color": "#0088cc",
            ],
        ]
        if let fileName { dict["fileName"] = fileName }
        if let file { dict["file"] = file }
        if !reactions.isEmpty {
            dict["reactions"] = [
                "reactions": reactions.map { ["emoji": $0.emoji, "count": $0.count, "isFromSelf": $0.isFromSelf] }
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: dict)
        return try JSONDecoder().decode(ChatMessage.self, from: data)
    }

    @Test func chatStoreBlocksPinningAndUnloadedForwardingOfViewOnce() async throws {
        let viewOnce = try makeMessage(id: 50, fromId: 2, viewType: "Image", fileName: "VIEWONCE_image.jpg")
        let normal = try makeMessage(id: 51, fromId: 2, viewType: "Text", fileName: nil, text: "hello")
        let core = ViewOncePinForwardCore(messages: [50: viewOnce, 51: normal])
        let store = ChatStore(client: core, accountId: 1, chatId: 10)

        await store.setPinned(viewOnce, true)
        #expect(core.pinnedCalls.isEmpty)

        await store.setPinned(viewOnce, false)
        #expect(core.pinnedCalls == [ViewOncePinForwardCore.PinCall(id: 50, isPinned: false)])

        let forwarded = await store.forward([50, 51], to: 20)
        #expect(forwarded)
        #expect(core.forwardedIds == [[51]])
    }
}

private final class ViewOncePinForwardCore: CoreClient, @unchecked Sendable {
    struct PinCall: Equatable {
        let id: Int
        let isPinned: Bool
    }

    let messages: [Int: ChatMessage]
    var pinnedCalls: [PinCall] = []
    var forwardedIds: [[Int]] = []

    init(messages: [Int: ChatMessage]) {
        self.messages = messages
    }

    func request<R: Decodable & Sendable>(_ method: String, _ params: [any Encodable & Sendable], as: R.Type) async throws -> R {
        switch method {
        case "get_messages":
            let ids = try #require(params[1] as? [Int])
            var result: [Int: MessageResult] = [:]
            for id in ids {
                if let msg = messages[id] { result[id] = .message(msg) }
            }
            return try #require(result as? R)
        case "set_pinned_message_state":
            let id = try #require(params[1] as? Int)
            let state = try #require(params[2] as? Bool)
            pinnedCalls.append(PinCall(id: id, isPinned: state))
            return try JSONDecoder().decode(R.self, from: Data("null".utf8))
        case "forward_messages":
            let ids = try #require(params[1] as? [Int])
            forwardedIds.append(ids)
            return try JSONDecoder().decode(R.self, from: Data("null".utf8))
        default:
            return try JSONDecoder().decode(R.self, from: Data("null".utf8))
        }
    }
}
