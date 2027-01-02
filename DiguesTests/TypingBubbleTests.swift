import Chatmail
import Foundation
import Testing

@testable import Digues

private final class SleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [(id: UUID, duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = []
    private var onWait: (@Sendable () -> Void)?

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append((id, duration, continuation))
                let notify = onWait
                onWait = nil
                lock.unlock()
                notify?()
            }
        } onCancel: {
            lock.lock()
            let removed = waiters.firstIndex { $0.id == id }.map { waiters.remove(at: $0) }
            lock.unlock()
            removed?.continuation.resume(throwing: CancellationError())
        }
    }

    func waitUntilScheduled() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if !waiters.isEmpty {
                lock.unlock()
                continuation.resume()
                return
            }
            onWait = { continuation.resume() }
            lock.unlock()
        }
    }

    @discardableResult
    func fireNext() -> Duration? {
        lock.lock()
        let next = waiters.isEmpty ? nil : waiters.removeFirst()
        lock.unlock()
        next?.continuation.resume()
        return next?.duration
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TypingBubbleTests {
    private static func makePresence(_ kind: PresenceKind, receivedAt: Date = .now) -> PresenceStore.ActivePresence {
        PresenceStore.ActivePresence(kind: kind, label: nil, actor: nil, ttlMs: 6_000, receivedAt: receivedAt)
    }

    private static func makeMessage(id: Int, viewtype: String = "Text", isOutgoing: Bool = false) throws -> ChatMessage {
        let fromId = isOutgoing ? 1 : 2
        let state = isOutgoing ? 26 : 10
        let text = viewtype == "Text" ? "Hello \(id)" : ""
        let json = """
            {"kind":"message","id":\(id),"chatId":10,"fromId":\(fromId),"text":"\(text)","state":\(state),
             "timestamp":\(1_700_000_000 + id),"sortTimestamp":\(1_700_000_000 + id),"receivedTimestamp":\(1_700_000_000 + id),
             "downloadState":"Done",
             "sender":{"id":\(fromId),"displayName":"\(isOutgoing ? "Me" : "Alice")","address":"a@example.com","color":"#5A8DEE"},
             "viewType":"\(viewtype)","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
            """
        return try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
    }

    @Test func humanTypingShowsBubbleAfterHysteresisAndHidesSynchronouslyOnIncomingMessage() async {
        let gate = SleepGate()
        let controller = TypingBubbleController(sleep: { try await gate.sleep($0) })
        let t1 = Date(timeIntervalSince1970: 1_000)

        controller.update(presence: nil, latestIncomingMessageId: 100, isHistoryLoaded: true)
        #expect(!controller.shouldDisplay(latestIncomingMessageId: 100))

        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: 100, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        #expect(!controller.shouldDisplay(latestIncomingMessageId: 100))

        let fired = gate.fireNext()
        #expect(fired == .milliseconds(TypingBubbleController.showHysteresisMs))
        await controller.awaitPendingTaskForTesting()
        #expect(controller.shouldDisplay(latestIncomingMessageId: 100))

        // Synchronous check hides on the exact frame a newer visible incoming message arrives.
        #expect(!controller.shouldDisplay(latestIncomingMessageId: 101))

        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: 101, isHistoryLoaded: true)
        #expect(!controller.isVisible)
        #expect(controller.baselineIncomingId == 101)
    }

    @Test func freshTypingAfterIncomingMessageReshowsBubbleEvenWithoutIdleGap() async {
        let gate = SleepGate()
        let controller = TypingBubbleController(sleep: { try await gate.sleep($0) })
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 1_002)

        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: 100, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(controller.shouldDisplay(latestIncomingMessageId: 100))

        // Message 101 arrives while stale `.typing` (t1) is still active -> hides and suppresses t1.
        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: 101, isHistoryLoaded: true)
        #expect(!controller.isVisible)

        // Re-delivering the same stale frame stays hidden.
        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: 101, isHistoryLoaded: true)
        #expect(!controller.isVisible)

        // A newer `.typing` frame (t2 > t1) for the next message shows the bubble again.
        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t2), latestIncomingMessageId: 101, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(controller.shouldDisplay(latestIncomingMessageId: 101))
    }

    @Test func presenceArrivingBeforeInitialHistoryLoadSurvivesHistoryLoad() async {
        let gate = SleepGate()
        let controller = TypingBubbleController(sleep: { try await gate.sleep($0) })

        // Presence arrives before chat history finishes loading.
        controller.update(presence: Self.makePresence(.typing), latestIncomingMessageId: nil, isHistoryLoaded: false)
        await gate.waitUntilScheduled()

        // History finishes loading during the 350 ms hysteresis window.
        controller.update(presence: Self.makePresence(.typing), latestIncomingMessageId: 42, isHistoryLoaded: true)
        #expect(controller.baselineIncomingId == 42)

        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(controller.shouldDisplay(latestIncomingMessageId: 42))
    }

    @Test func firstIncomingMessageInLoadedEmptyChatDismissesTypingBubble() async {
        let gate = SleepGate()
        let controller = TypingBubbleController(sleep: { try await gate.sleep($0) })
        let t1 = Date(timeIntervalSince1970: 1_000)

        controller.update(
            presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: nil, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(controller.shouldDisplay(latestIncomingMessageId: nil))

        // First real incoming message arrives in that empty chat.
        #expect(!controller.shouldDisplay(latestIncomingMessageId: 1))
        controller.update(presence: Self.makePresence(.typing, receivedAt: t1), latestIncomingMessageId: 1, isHistoryLoaded: true)
        #expect(!controller.isVisible)
        #expect(controller.baselineIncomingId == 1)
    }

    @Test func postIdleHoldKeepsBubbleBrieflyThenHides() async {
        let gate = SleepGate()
        let controller = TypingBubbleController(sleep: { try await gate.sleep($0) })

        controller.update(presence: Self.makePresence(.typing), latestIncomingMessageId: 10, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(controller.shouldDisplay(latestIncomingMessageId: 10))

        controller.update(presence: nil, latestIncomingMessageId: 10, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        #expect(controller.shouldDisplay(latestIncomingMessageId: 10))

        let fired = gate.fireNext()
        #expect(fired == .milliseconds(TypingBubbleController.postIdleHoldMs))
        await controller.awaitPendingTaskForTesting()
        #expect(!controller.shouldDisplay(latestIncomingMessageId: 10))
    }

    @Test func latestIncomingMessageIdSkipsNewerLiveStatusAnchorServiceRow() throws {
        let textMsg = try Self.makeMessage(id: 499, viewtype: "Text", isOutgoing: false)
        let anchorMsg = try Self.makeMessage(id: 500, viewtype: "Webxdc", isOutgoing: false)
        let items = HistoryItem.build(
            [textMsg, anchorMsg],
            isGroup: false,
            liveStatusAnchorIds: [500],
            liveStatusPeerName: "Alice"
        )

        #expect(TypingBubbleController.latestIncomingMessageId(in: items) == 499)
    }

    @Test(arguments: [false, true])
    func typingBubbleAlignsLeadingEdgeWithIncomingMessages(reservesAvatarColumn: Bool) {
        let view = TypingBubbleUIView(frame: CGRect(x: 0, y: 0, width: 390, height: TypingBubbleUIView.rowHeight))
        view.apply(
            fill: .secondarySystemBackground,
            stroke: nil,
            dotColor: .secondaryLabel,
            reservesAvatarColumn: reservesAvatarColumn)
        view.layoutIfNeeded()

        let expectedLeading = DiguesMetrics.Bubble.incomingLeadingInset(reservesAvatarColumn: reservesAvatarColumn)
        #expect(view.bubbleFrame.minX == expectedLeading)
        #expect(view.bubbleFrame.width == 68)
        #expect(view.statusTextForTesting == nil)
    }

    @Test func typingBubbleShowsStatusCaptionAndFiresTapHandler() {
        let view = TypingBubbleUIView(frame: CGRect(x: 0, y: 0, width: 390, height: TypingBubbleUIView.rowHeight))
        var tapped = false

        view.apply(
            fill: .secondarySystemBackground,
            stroke: nil,
            dotColor: .secondaryLabel,
            statusText: "Aprovant moviments a YNAB...",
            onTap: { tapped = true })
        view.layoutIfNeeded()

        #expect(view.statusTextForTesting == "Aprovant moviments a YNAB...")
        #expect(view.bubbleFrame.width > 68)
        #expect(view.bubbleFrame.maxX <= 390 - 24)
        #expect(view.bubbleFrame.height == TypingBubbleUIView.bubbleHeight)
        #expect(view.accessibilityTraits.contains(.button))
        #expect(view.accessibilityLabel == "Aprovant moviments a YNAB...")

        view.simulateTapForTesting()
        #expect(tapped)

        tapped = false
        #expect(view.accessibilityActivate())
        #expect(tapped)

        // Very long status truncates within the trailing margin instead of overflowing the row.
        view.apply(
            fill: .secondarySystemBackground,
            stroke: nil,
            dotColor: .secondaryLabel,
            statusText: String(repeating: "Aprovant moviments a YNAB ", count: 6),
            onTap: nil)
        view.layoutIfNeeded()
        #expect(view.bubbleFrame.maxX <= 390 - 24)
        #expect(!view.accessibilityActivate())

        // Clearing statusText returns to the compact 68pt 3-dot pill.
        view.apply(
            fill: .secondarySystemBackground,
            stroke: nil,
            dotColor: .secondaryLabel,
            statusText: nil,
            onTap: nil)
        view.layoutIfNeeded()

        #expect(view.statusTextForTesting == nil)
        #expect(view.bubbleFrame.width == 68)
        #expect(!view.accessibilityTraits.contains(.button))
    }

    @Test func statusTextFreezesThroughPostIdleHoldAndClearsOnHide() async {
        let gate = SleepGate()
        let controller = TypingBubbleController(sleep: { try await gate.sleep($0) })
        let working = PresenceStore.ActivePresence(
            kind: .working, label: "Aprovant moviments...", actor: nil, ttlMs: 15_000, receivedAt: .now)
        let waiting = PresenceStore.ActivePresence(
            kind: .waitingForUser, label: "Esperant resposta", actor: nil, ttlMs: 15_000, receivedAt: .now)

        controller.update(presence: working, latestIncomingMessageId: 10, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(controller.isVisible)
        #expect(controller.statusText == "Aprovant moviments...")

        // Switching to waitingForUser starts the post-idle hold without overwriting the caption.
        controller.update(presence: waiting, latestIncomingMessageId: 10, isHistoryLoaded: true)
        await gate.waitUntilScheduled()
        #expect(controller.isVisible)
        #expect(controller.statusText == "Aprovant moviments...")

        _ = gate.fireNext()
        await controller.awaitPendingTaskForTesting()
        #expect(!controller.isVisible)
        #expect(controller.statusText == nil)
    }
}
