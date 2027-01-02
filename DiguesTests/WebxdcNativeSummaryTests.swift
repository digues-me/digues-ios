import Chatmail
import Foundation
import Testing
import UIKit

@testable import Digues

struct WebxdcNativeSummaryTests {
    @Test func askQuestionOpenAndTerminalUseTitleAndHideChosenAnswer() {
        let open = AskSnapshot(
            v: 1, seq: 1, state: .open, kind: .question, title: nil,
            prompt: "Deploy to production?\nSecond line should be ignored",
            selection: .single, options: [AskOption(id: "yes", label: "Yes", description: nil, style: .default)])
        let openPreview = WebxdcNativeSummary.preview(for: open)
        #expect(openPreview.symbol == "questionmark.bubble")
        #expect(openPreview.rowText == "Deploy to production?")
        #expect(openPreview.plainText == "Deploy to production?")
        #expect(openPreview.activity == .waiting)

        let answered = AskSnapshot(
            v: 1, seq: 2, state: .answered, kind: .question, title: "Deploy target",
            prompt: "Choose environment",
            selection: .single, options: [AskOption(id: "prod", label: "SecretProdCluster", description: nil, style: .default)],
            answer: AskAnswer(options: ["prod"], text: "private note"))
        let answeredPreview = WebxdcNativeSummary.preview(for: answered)
        #expect(answeredPreview.rowText == "Deploy target · Answered")
        #expect(!answeredPreview.rowText.contains("SecretProdCluster"))
        #expect(!answeredPreview.rowText.contains("private note"))
        #expect(answeredPreview.activity == nil)
    }

    @Test func askApprovalUsesShieldSymbolAndExplicitPlainPrefix() {
        let approval = AskSnapshot(
            v: 1, seq: 1, state: .open, kind: .approval, title: "Restart production",
            prompt: "Confirm restart",
            selection: .single, options: [AskOption(id: "ok", label: "Approve", description: nil, style: .primary)])
        let preview = WebxdcNativeSummary.preview(for: approval)
        #expect(preview.symbol == "checkmark.shield")
        #expect(preview.rowText == "Restart production")
        #expect(preview.plainText == "Approval: Restart production")
        #expect(preview.activity == .waiting)
    }

    @Test func assistantTaskStaysCalmWhileRunningAndShowsTerminalState() {
        let running = AssistantTaskSnapshot(
            seq: 3, state: .running, title: "Indexing repository",
            statusLine: "Step 42 of 100", phrases: ["Working…"], progress: 0.42,
            canStop: true, steps: nil, resultSummary: nil)
        let runningPreview = WebxdcNativeSummary.preview(for: running)
        #expect(runningPreview.symbol == "sparkles")
        #expect(runningPreview.rowText == "Indexing repository")
        #expect(!runningPreview.rowText.contains("Step 42"))
        #expect(runningPreview.activity == .running)

        let waiting = AssistantTaskSnapshot(
            seq: 4, state: .waiting, title: "Indexing repository",
            statusLine: "Need confirmation", phrases: nil, progress: nil,
            canStop: true, steps: nil, resultSummary: nil)
        let waitingPreview = WebxdcNativeSummary.preview(for: waiting)
        #expect(waitingPreview.symbol == "sparkles")
        #expect(waitingPreview.rowText == "Indexing repository")
        #expect(waitingPreview.activity == .waiting)

        let done = AssistantTaskSnapshot(
            seq: 5, state: .done, title: "Indexing repository",
            statusLine: nil, phrases: nil, progress: 1,
            canStop: false, steps: nil, resultSummary: "Internal summary text")
        let donePreview = WebxdcNativeSummary.preview(for: done)
        #expect(donePreview.symbol == "checkmark.circle")
        #expect(donePreview.rowText == "Indexing repository · Done")
        #expect(!donePreview.rowText.contains("Internal summary"))
        #expect(donePreview.activity == nil)

        let failed = AssistantTaskSnapshot(
            seq: 6, state: .failed, title: "Indexing repository",
            statusLine: nil, phrases: nil, progress: nil,
            canStop: false, steps: nil, resultSummary: nil)
        #expect(WebxdcNativeSummary.preview(for: failed).symbol == "exclamationmark.circle")
        #expect(WebxdcNativeSummary.preview(for: failed).rowText == "Indexing repository · Failed")
        #expect(WebxdcNativeSummary.preview(for: failed).activity == nil)

        let stopped = AssistantTaskSnapshot(
            seq: 7, state: .stopped, title: "Indexing repository",
            statusLine: nil, phrases: nil, progress: nil,
            canStop: false, steps: nil, resultSummary: nil)
        #expect(WebxdcNativeSummary.preview(for: stopped).activity == nil)
    }

    @Test func secretAndFormFormatOpenAndTerminalStates() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let futureExpiry = Int(now.timeIntervalSince1970) + 3600
        let pastExpiry = Int(now.timeIntervalSince1970)

        let secretExpired = SecretSnapshot(
            seq: 1, state: .open, title: "CI token", prompt: "Paste token",
            url: nil, retention: .ephemeral, allowedHosts: [], error: nil,
            handoffPk: String(repeating: "A", count: 44), fields: [], expiresAt: 0)
        let secretExpiredPreview = WebxdcNativeSummary.preview(for: secretExpired, now: now)
        #expect(secretExpiredPreview.symbol == "lock.shield")
        #expect(secretExpiredPreview.rowText == "CI token · Expired")
        #expect(secretExpiredPreview.activity == nil)

        let secretOpen = SecretSnapshot(
            seq: 1, state: .open, title: "CI token", prompt: "Paste token",
            url: nil, retention: .ephemeral, allowedHosts: [], error: nil,
            handoffPk: String(repeating: "A", count: 44), fields: [], expiresAt: futureExpiry)
        let secretPreview = WebxdcNativeSummary.preview(for: secretOpen, now: now)
        #expect(secretPreview.symbol == "lock.shield")
        #expect(secretPreview.rowText == "CI token")
        #expect(secretPreview.plainText == "Secret request: CI token")
        #expect(secretPreview.activity == .waiting)
        #expect(secretPreview.expiresAt == futureExpiry)
        #expect(secretPreview.resolved(now: now) == secretPreview)
        let secretResolvedAfterExpiry = secretPreview.resolved(now: Date(timeIntervalSince1970: TimeInterval(futureExpiry)))
        #expect(secretResolvedAfterExpiry == secretExpiredPreview)
        #expect(secretResolvedAfterExpiry.activity == nil)
        #expect(secretResolvedAfterExpiry.expiresAt == nil)

        let secretSaved = SecretSnapshot(
            seq: 2, state: .received, title: "CI token", prompt: "Paste token",
            url: nil, retention: .ephemeral, allowedHosts: [], error: nil,
            handoffPk: String(repeating: "A", count: 44), fields: [], expiresAt: futureExpiry)
        let secretSavedPreview = WebxdcNativeSummary.preview(for: secretSaved, now: now)
        #expect(secretSavedPreview.rowText == "CI token · Saved")
        #expect(secretSavedPreview.activity == nil)
        #expect(secretSavedPreview.expiresAt == nil)

        let formOpenNoExpiry = FormSnapshot(
            seq: 1, state: .open, title: "Bug report", prompt: nil,
            fields: [], submitLabel: nil, error: nil, values: nil, expiresAt: nil)
        let formPreview = WebxdcNativeSummary.preview(for: formOpenNoExpiry, now: now)
        #expect(formPreview.symbol == "list.bullet.clipboard")
        #expect(formPreview.rowText == "Bug report")
        #expect(formPreview.plainText == "Form: Bug report")
        #expect(formPreview.activity == .waiting)
        #expect(formPreview.expiresAt == nil)

        let formOpenFutureExpiry = FormSnapshot(
            seq: 1, state: .open, title: "Bug report", prompt: nil,
            fields: [], submitLabel: nil, error: nil, values: nil, expiresAt: futureExpiry)
        let formFuturePreview = WebxdcNativeSummary.preview(for: formOpenFutureExpiry, now: now)
        #expect(formFuturePreview.activity == .waiting)
        #expect(formFuturePreview.expiresAt == futureExpiry)

        let formExpired = FormSnapshot(
            seq: 1, state: .open, title: "Bug report", prompt: nil,
            fields: [], submitLabel: nil, error: nil, values: nil, expiresAt: pastExpiry)
        let formExpiredPreview = WebxdcNativeSummary.preview(for: formExpired, now: now)
        #expect(formExpiredPreview.rowText == "Bug report · Expired")
        #expect(formExpiredPreview.activity == nil)
        #expect(formExpiredPreview.expiresAt == nil)
        #expect(formFuturePreview.resolved(now: Date(timeIntervalSince1970: TimeInterval(futureExpiry))) == formExpiredPreview)

        let formSubmitted = FormSnapshot(
            seq: 2, state: .submitted, title: "Bug report", prompt: nil,
            fields: [], submitLabel: nil, error: nil, values: nil, expiresAt: nil)
        #expect(WebxdcNativeSummary.preview(for: formSubmitted, now: now).activity == nil)
    }

    @Test func htmlPollAndStickerWebxdcFormatting() {
        let htmlDescriptive = WebxdcNativeSummary.htmlPreview(infoName: "Daily Weather", spokenText: "22C sunny")
        #expect(htmlDescriptive.symbol == "rectangle.on.rectangle")
        #expect(htmlDescriptive.rowText == "Daily Weather")
        #expect(htmlDescriptive.activity == nil)

        let htmlGeneric = WebxdcNativeSummary.htmlPreview(infoName: "HTML", spokenText: "Flight BCN -> ZRH\nGate A12")
        #expect(htmlGeneric.rowText == "Flight BCN -> ZRH")
        #expect(htmlGeneric.activity == nil)

        let poll = WebxdcNativeSummary.pollPreview(state: nil, infoDocument: "Lunch spot?")
        #expect(poll.symbol == "chart.bar")
        #expect(poll.rowText == "Lunch spot?")
        #expect(poll.plainText == "Poll: Lunch spot?")
        #expect(poll.activity == nil)

        let pack = WebxdcNativeSummary.stickerWebxdcPreview(fileName: "cats.stickers.xdc", infoName: "Cozy Cats")
        #expect(pack.symbol == "face.smiling")
        #expect(pack.rowText == "Cozy Cats")
        #expect(pack.plainText == "Sticker pack: Cozy Cats")
        #expect(pack.activity == nil)
    }

    @Test func candidateDetectionSkipsReactionOverlaysAndSupportsForwarded() {
        #expect(WebxdcNativeSummary.matchesDirectWebxdcSummary("📱 Ask"))
        #expect(!WebxdcNativeSummary.matchesDirectWebxdcSummary("Alice reacted 👍 to \"📱 Ask\""))
        #expect(WebxdcNativeSummary.forwardedPrefix(in: "Forwarded: 📱 Ask") == "Forwarded: ")
        #expect(WebxdcNativeSummary.forwardedPrefix(in: "Alice reacted 👍 to \"📱 Ask\"") == nil)
    }

    @Test func webxdcNotifyStripsGenericNativePackNamesOnlyWhenVerified() {
        let verifiedNative = MessageNotification.webxdcNotify(
            appName: "Ask", chatName: "El Llop", text: "Deploy to production?",
            accountId: 1, chatId: 10, msgId: 20, webxdcMsgId: 20, href: nil, profile: nil, preview: true,
            isVerifiedNativeApp: true)
        #expect(verifiedNative.body == "Deploy to production?")

        let unverifiedThirdParty = MessageNotification.webxdcNotify(
            appName: "Ask", chatName: "Anna", text: "Your turn",
            accountId: 1, chatId: 10, msgId: 21, webxdcMsgId: 21, href: nil, profile: nil, preview: true,
            isVerifiedNativeApp: false)
        #expect(unverifiedThirdParty.body == "Ask: Your turn")

        let regularContent = MessageNotification.webxdcNotify(
            appName: "Chess", chatName: "Anna", text: "Your turn",
            accountId: 1, chatId: 10, msgId: 22, webxdcMsgId: 22, href: nil, profile: nil, preview: true)
        #expect(regularContent.body == "Chess: Your turn")
    }

    @MainActor
    @Test func modernChatRowAccessibilityIncludesSemanticTypeForNativePreview() throws {
        let json = """
            {"id":42,"name":"El Llop","color":"#4A90D9","chatType":"Single","summaryText1":"","summaryText2":"Deploy to production?",
             "summaryStatus":0,"freshMessageCounter":1,"lastUpdated":1700000000000,"isGroup":false,"isDeviceTalk":false,"isSelfTalk":false,
             "isArchived":false,"isPinned":false,"isMuted":false,"isContactRequest":false}
            """
        let item = try JSONDecoder().decode(ChatListItem.self, from: Data(json.utf8))
        let native = WebxdcNativePreview(
            symbol: "questionmark.bubble", rowText: "Deploy to production?",
            plainText: "Deploy to production?", accessibilityType: "Question")
        let model = ModernChatRowCell.makeModel(
            for: .chat(item), accountId: 1, selfName: "Marc",
            mediaPreview: nil, nativePreview: native)
        let label = ModernChatRowCell.makeAccessibilityLabel(for: model)
        #expect(label.contains("Question: Deploy to production?"))
    }

    @MainActor
    @Test func modernChatRowShowsHybridRunningShimmerAndWaitingPillAndResetsOnReuse() async throws {
        func makeItem(id: Int, name: String, preview: String, muted: Bool = false, unread: Int = 0) throws -> ChatListItem {
            let json = """
                {"id":\(id),"name":"\(name)","color":"#4A90D9","chatType":"Single","summaryText1":"","summaryText2":"\(preview)",
                 "summaryStatus":0,"freshMessageCounter":\(unread),"lastUpdated":1700000000000,"isGroup":false,"isDeviceTalk":false,
                 "isSelfTalk":false,"isArchived":false,"isPinned":false,"isMuted":\(muted ? "true" : "false"),"isContactRequest":false}
                """
            return try JSONDecoder().decode(ChatListItem.self, from: Data(json.utf8))
        }

        try await KeyWindowTestLock.withLock {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 200)
            let cell = ModernChatRowCell(frame: CGRect(x: 0, y: 0, width: 393, height: 82))
            window.addSubview(cell)
            window.makeKeyAndVisible()
            defer {
                cell.removeFromSuperview()
                window.isHidden = true
                window.rootViewController = nil
            }

            // 1. Running task: shimmer preview visible, no waiting pill, respects playback suspension.
            let runningPreview = WebxdcNativePreview(
                symbol: "sparkles", rowText: "Indexing repository", plainText: "Indexing repository",
                accessibilityType: "Task", activity: .running)
            let runningModel = ModernChatRowCell.makeModel(
                for: .chat(try makeItem(id: 1, name: "El Llop™", preview: "Indexing repository")),
                accountId: 1, selfName: "Marc", mediaPreview: nil, nativePreview: runningPreview)
            cell.configure(runningModel, theme: .classic, isBotAvatarPlaybackSuspended: false)
            cell.layoutIfNeeded()
            #expect(cell.isShimmerPreviewVisibleForTesting)
            #expect(!cell.isWaitingBadgeVisibleForTesting)
            if !UIAccessibility.isReduceMotionEnabled {
                #expect(cell.isShimmerAnimatingForTesting)
            }
            #expect(ModernChatRowCell.makeAccessibilityLabel(for: runningModel).contains(String(localized: "Working…")))

            // Suspending playback (off-screen folder page) stops the CoreAnimation shimmer sweep.
            cell.setBotAvatarPlaybackSuspended(true)
            #expect(cell.isShimmerSuspendedForTesting)
            #expect(!cell.isShimmerAnimatingForTesting)
            cell.setBotAvatarPlaybackSuspended(false)
            if !UIAccessibility.isReduceMotionEnabled {
                #expect(cell.isShimmerAnimatingForTesting)
            }
            cell.endDisplayingBotAvatarPlayback()
            #expect(!cell.isShimmerAnimatingForTesting)

            // 2. Waiting state: compact purple pill visible, shimmer stopped and hidden.
            let waitingPreview = WebxdcNativePreview(
                symbol: "checkmark.shield", rowText: "Approve January entry", plainText: "Approval: Approve January entry",
                accessibilityType: "Approval", activity: .waiting)
            let waitingModel = ModernChatRowCell.makeModel(
                for: .chat(
                    try makeItem(id: 2, name: "Cabreta Comptable", preview: "Approve January entry", muted: true, unread: 1)),
                accountId: 1, selfName: "Marc", mediaPreview: nil, nativePreview: waitingPreview)
            cell.configure(waitingModel, theme: .classic, isBotAvatarPlaybackSuspended: false)
            cell.layoutIfNeeded()
            #expect(cell.isWaitingBadgeVisibleForTesting)
            #expect(!cell.isShimmerPreviewVisibleForTesting)
            #expect(!cell.isShimmerAnimatingForTesting)
            let waitingLabel = ModernChatRowCell.makeAccessibilityLabel(for: waitingModel)
            #expect(waitingLabel.contains(cell.waitingBadgeTextForTesting ?? "Waiting"))

            // 3. prepareForReuse() resets both shimmer and waiting pill cleanly and applyTheme does not revive shimmer.
            cell.configure(runningModel, theme: .classic, isBotAvatarPlaybackSuspended: false)
            cell.prepareForReuse()
            cell.applyTheme(.classic)
            #expect(!cell.isWaitingBadgeVisibleForTesting)
            #expect(!cell.isShimmerPreviewVisibleForTesting)
            #expect(!cell.isShimmerAnimatingForTesting)

            // 4. Terminal/settled state (activity == nil): neither shimmer nor pill.
            let donePreview = WebxdcNativePreview(
                symbol: "checkmark.circle", rowText: "Indexing repository · Done",
                plainText: "Indexing repository · Done", accessibilityType: "Task", activity: nil)
            let doneModel = ModernChatRowCell.makeModel(
                for: .chat(try makeItem(id: 3, name: "El Llop™", preview: "Indexing repository · Done")),
                accountId: 1, selfName: "Marc", mediaPreview: nil, nativePreview: donePreview)
            cell.configure(doneModel, theme: .classic, isBotAvatarPlaybackSuspended: false)
            #expect(!cell.isWaitingBadgeVisibleForTesting)
            #expect(!cell.isShimmerPreviewVisibleForTesting)
            #expect(!cell.isShimmerAnimatingForTesting)
        }
    }

    @MainActor
    @Test func shimmerTitleLabelFlipsSweepDirectionInRTL() {
        let label = ShimmerTitleLabel(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
        label.semanticContentAttribute = .forceLeftToRight
        label.layoutIfNeeded()
        #expect(!label.isShimmerRTLSweepForTesting)

        label.semanticContentAttribute = .forceRightToLeft
        label.setNeedsLayout()
        label.layoutIfNeeded()
        #expect(label.isShimmerRTLSweepForTesting)
    }
}
