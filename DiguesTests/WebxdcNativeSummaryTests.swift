import Chatmail
import Foundation
import Testing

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

        let answered = AskSnapshot(
            v: 1, seq: 2, state: .answered, kind: .question, title: "Deploy target",
            prompt: "Choose environment",
            selection: .single, options: [AskOption(id: "prod", label: "SecretProdCluster", description: nil, style: .default)],
            answer: AskAnswer(options: ["prod"], text: "private note"))
        let answeredPreview = WebxdcNativeSummary.preview(for: answered)
        #expect(answeredPreview.rowText == "Deploy target · Answered")
        #expect(!answeredPreview.rowText.contains("SecretProdCluster"))
        #expect(!answeredPreview.rowText.contains("private note"))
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

        let done = AssistantTaskSnapshot(
            seq: 4, state: .done, title: "Indexing repository",
            statusLine: nil, phrases: nil, progress: 1,
            canStop: false, steps: nil, resultSummary: "Internal summary text")
        let donePreview = WebxdcNativeSummary.preview(for: done)
        #expect(donePreview.symbol == "checkmark.circle")
        #expect(donePreview.rowText == "Indexing repository · Done")
        #expect(!donePreview.rowText.contains("Internal summary"))

        let failed = AssistantTaskSnapshot(
            seq: 5, state: .failed, title: "Indexing repository",
            statusLine: nil, phrases: nil, progress: nil,
            canStop: false, steps: nil, resultSummary: nil)
        #expect(WebxdcNativeSummary.preview(for: failed).symbol == "exclamationmark.circle")
        #expect(WebxdcNativeSummary.preview(for: failed).rowText == "Indexing repository · Failed")
    }

    @Test func secretAndFormFormatOpenAndTerminalStates() {
        let secretOpen = SecretSnapshot(
            seq: 1, state: .open, title: "CI token", prompt: "Paste token",
            url: nil, retention: .ephemeral, allowedHosts: [], error: nil,
            handoffPk: String(repeating: "A", count: 44), fields: [], expiresAt: 0)
        let secretPreview = WebxdcNativeSummary.preview(for: secretOpen)
        #expect(secretPreview.symbol == "lock.shield")
        #expect(secretPreview.rowText == "CI token")
        #expect(secretPreview.plainText == "Secret request: CI token")

        let secretSaved = SecretSnapshot(
            seq: 2, state: .received, title: "CI token", prompt: "Paste token",
            url: nil, retention: .ephemeral, allowedHosts: [], error: nil,
            handoffPk: String(repeating: "A", count: 44), fields: [], expiresAt: 0)
        #expect(WebxdcNativeSummary.preview(for: secretSaved).rowText == "CI token · Saved")

        let formOpen = FormSnapshot(
            seq: 1, state: .open, title: "Bug report", prompt: nil,
            fields: [], submitLabel: nil, error: nil, values: nil, expiresAt: nil)
        let formPreview = WebxdcNativeSummary.preview(for: formOpen)
        #expect(formPreview.symbol == "list.bullet.clipboard")
        #expect(formPreview.rowText == "Bug report")
        #expect(formPreview.plainText == "Form: Bug report")
    }

    @Test func htmlPollAndStickerWebxdcFormatting() {
        let htmlDescriptive = WebxdcNativeSummary.htmlPreview(infoName: "Daily Weather", spokenText: "22C sunny")
        #expect(htmlDescriptive.symbol == "rectangle.on.rectangle")
        #expect(htmlDescriptive.rowText == "Daily Weather")

        let htmlGeneric = WebxdcNativeSummary.htmlPreview(infoName: "HTML", spokenText: "Flight BCN -> ZRH\nGate A12")
        #expect(htmlGeneric.rowText == "Flight BCN -> ZRH")

        let poll = WebxdcNativeSummary.pollPreview(state: nil, infoDocument: "Lunch spot?")
        #expect(poll.symbol == "chart.bar")
        #expect(poll.rowText == "Lunch spot?")
        #expect(poll.plainText == "Poll: Lunch spot?")

        let pack = WebxdcNativeSummary.stickerWebxdcPreview(fileName: "cats.stickers.xdc", infoName: "Cozy Cats")
        #expect(pack.symbol == "face.smiling")
        #expect(pack.rowText == "Cozy Cats")
        #expect(pack.plainText == "Sticker pack: Cozy Cats")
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
}
