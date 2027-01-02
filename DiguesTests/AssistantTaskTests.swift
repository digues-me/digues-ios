import Chatmail
import Foundation
import Synchronization
import Testing
import UIKit

@testable import Digues

@Suite("AssistantTask v1")
struct AssistantTaskTests {
    @Test func resolvesAssistantTaskManifest() throws {
        let raw = Data(#"{"schema":1,"type":"assistant-task","version":1}"#.utf8)
        let manifest = try #require(WebxdcNativeManifest.parse(raw))
        #expect(WebxdcNativeType.resolve(manifest) == .assistantTaskV1)
        #expect(WebxdcNativeType.assistantTaskV1.isSilent == false)
        #expect(WebxdcNativeType.assistantTaskV1.trustRule == .singleAuthorityBot)
    }

    @Test func reducesRunningToDoneAndIgnoresPostTerminalUpdates() throws {
        let updates: [[String: Any]] = [
            [
                "payload": [
                    "v": 1,
                    "seq": 1,
                    "state": "running",
                    "title": "Review webclient login",
                    "statusLine": "Opening T3 Code thread",
                    "phrases": ["Opening T3 Code thread", "Checking auth cookies"],
                    "canStop": true,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 2,
                    "state": "done",
                    "title": "Review webclient login",
                    "statusLine": "Completed",
                    "canStop": false,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 3,
                    "state": "running",
                    "title": "Should be ignored",
                    "canStop": true,
                ]
            ],
        ]
        let reduced = AssistantTaskModel.reduce(updates)
        let snap = try #require(reduced.snapshot)
        #expect(snap.seq == 2)
        #expect(snap.state == .done)
        #expect(snap.title == "Review webclient login")
        #expect(reduced.stopRequested == false)
    }

    @Test func setsOptimisticStopRequestedAndAppliesValidTick() throws {
        let updates: [[String: Any]] = [
            [
                "payload": [
                    "v": 1,
                    "seq": 2,
                    "state": "running",
                    "title": "Generate image",
                    "statusLine": "Starting",
                    "canStop": true,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "action": "stop",
                ]
            ],
        ]
        let reduced = AssistantTaskModel.reduce(updates)
        #expect(reduced.stopRequested == true)

        let staleTick = try #require(
            AssistantTaskModel.parseTick(["v": 1, "t": "task_tick", "seq": 1, "statusLine": "Stale"]))
        let afterStale = AssistantTaskModel.applyTick(reduced, tick: staleTick)
        #expect(afterStale.effectiveStatusLine == "Starting")

        let freshTick = try #require(
            AssistantTaskModel.parseTick([
                "v": 1, "t": "task_tick", "seq": 2,
                "phrases": ["Mixing pixels", "Almost done"],
            ]))
        let afterFresh = AssistantTaskModel.applyTick(reduced, tick: freshTick)
        #expect(afterFresh.effectivePhrases == ["Mixing pixels", "Almost done"])
    }

    @Test func phraseSchedulerEnforcesDwellQueuesNewBatchesAndNeverLoops() {
        var scheduler = TaskPhraseScheduler()
        let first = scheduler.setBatch(["remenant dades", "lligant caps"], now: 100)
        #expect(first.newPhrase == "remenant dades")
        #expect(first.nextFireIn == TaskPhraseScheduler.dwellDuration(for: "remenant dades"))

        // A new batch arriving 1 s later must be queued instead of interrupting the visible phrase.
        let early = scheduler.setBatch(["buscant a internet", "filtrant resultats"], now: 101)
        #expect(early.newPhrase == nil)
        #expect(scheduler.displayedPhrase == "remenant dades")
        #expect(scheduler.queuedBatch == ["buscant a internet", "filtrant resultats"])

        // When the timer fires after minimum dwell, the queued batch takes over cleanly.
        let switched = scheduler.tick(now: 105.1)
        #expect(switched.newPhrase == "buscant a internet")
        #expect(scheduler.queuedBatch == nil)

        // Advancing to the last phrase stops calmly without looping back to index 0.
        let last = scheduler.tick(now: 112)
        #expect(last.newPhrase == "filtrant resultats")
        #expect(last.nextFireIn == nil)

        let afterEnd = scheduler.tick(now: 120)
        #expect(afterEnd.newPhrase == nil)
        #expect(scheduler.displayedPhrase == "filtrant resultats")
    }

    private final class StubTaskCore: CoreClient, Sendable {
        struct State: Sendable {
            var updatesJSON: String = "[]"
            var failGetUpdates = false
            var holdGetUpdates = false
            var holdAdvertise = false
            var getEnteredCont: CheckedContinuation<Void, Never>?
            var getHeldCont: CheckedContinuation<Void, Never>?
            var advertiseHeldCont: CheckedContinuation<Void, Never>?
        }

        private let state = Mutex(State())

        func configure(
            updatesJSON: String = "[]", failGetUpdates: Bool = false, holdGetUpdates: Bool = false, holdAdvertise: Bool = false
        ) {
            state.withLock {
                $0.updatesJSON = updatesJSON
                $0.failGetUpdates = failGetUpdates
                $0.holdGetUpdates = holdGetUpdates
                $0.holdAdvertise = holdAdvertise
            }
        }

        func waitUntilGetUpdatesEntered() async {
            await withCheckedContinuation { cont in
                state.withLock {
                    if $0.getHeldCont != nil {
                        cont.resume()
                    } else {
                        $0.getEnteredCont = cont
                    }
                }
            }
        }

        func releaseGetUpdates() {
            let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
                s.holdGetUpdates = false
                let c = s.getHeldCont
                s.getHeldCont = nil
                return c
            }
            cont?.resume()
        }

        func releaseAdvertise() {
            let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
                s.holdAdvertise = false
                let c = s.advertiseHeldCont
                s.advertiseHeldCont = nil
                return c
            }
            cont?.resume()
        }

        func request<T: Decodable & Sendable>(_ method: String, _ params: [any Encodable & Sendable], as type: T.Type)
            async throws -> T
        {
            switch method {
            case "get_webxdc_status_updates":
                await withCheckedContinuation { cont in
                    let (shouldResume, entered) = state.withLock { s -> (Bool, CheckedContinuation<Void, Never>?) in
                        guard s.holdGetUpdates else { return (true, nil) }
                        s.getHeldCont = cont
                        let e = s.getEnteredCont
                        s.getEnteredCont = nil
                        return (false, e)
                    }
                    entered?.resume()
                    if shouldResume { cont.resume() }
                }
                let (fail, json) = state.withLock { ($0.failGetUpdates, $0.updatesJSON) }
                if fail { throw CoreError.invalidResponse }
                return json as! T
            case "send_webxdc_realtime_advertisement":
                await withCheckedContinuation { cont in
                    let shouldResume = state.withLock { s -> Bool in
                        guard s.holdAdvertise else { return true }
                        s.advertiseHeldCont = cont
                        return false
                    }
                    if shouldResume { cont.resume() }
                }
                return try JSONDecoder().decode(T.self, from: Data("null".utf8))
            default:
                throw CoreError.invalidResponse
            }
        }
    }

    @MainActor
    @Test func loadAwaitsStatusUpdatesAndDoesNotBlockOnRealtimeAdvertisement() async throws {
        let accountId = 99_201
        let chatId = 42
        let messageId = 7001
        defer { AssistantTaskStore.shared.forget(accountId: accountId) }

        let core = StubTaskCore()
        let updates = """
            [{"payload":{"v":1,"seq":1,"state":"running","title":"Bingo manual a Amazon","statusLine":"Searching","canStop":true}}]
            """
        core.configure(updatesJSON: updates, holdGetUpdates: true, holdAdvertise: true)
        defer { core.releaseAdvertise() }

        let loadTask = Task {
            await AssistantTaskStore.shared.load(
                accountId: accountId, chatId: chatId, messageId: messageId, client: core)
        }

        await core.waitUntilGetUpdatesEntered()
        // Must not finish or populate state while get_webxdc_status_updates is still in flight.
        #expect(AssistantTaskStore.shared.state(accountId: accountId, messageId: messageId) == nil)
        #expect(!AssistantTaskStore.shared.hasCompletedLoad(accountId: accountId, messageId: messageId))

        // Releasing status updates lets load() complete even while realtime advertisement is still held.
        core.releaseGetUpdates()
        await loadTask.value

        let state = try #require(AssistantTaskStore.shared.state(accountId: accountId, messageId: messageId))
        #expect(state.snapshot?.title == "Bingo manual a Amazon")
        #expect(AssistantTaskStore.shared.hasCompletedLoad(accountId: accountId, messageId: messageId))
    }

    @MainActor
    @Test func loadMarksCompletedOnStatusUpdateError() async {
        let accountId = 99_202
        defer {
            AssistantTaskStore.shared.forget(accountId: accountId)
            AskStore.shared.forget(accountId: accountId)
        }

        let core = StubTaskCore()
        core.configure(failGetUpdates: true)

        await AssistantTaskStore.shared.load(accountId: accountId, chatId: 10, messageId: 7002, client: core)
        #expect(AssistantTaskStore.shared.hasCompletedLoad(accountId: accountId, messageId: 7002))

        await AskStore.shared.load(accountId: accountId, messageId: 7003, client: core)
        #expect(AskStore.shared.hasCompletedLoad(accountId: accountId, messageId: 7003))
    }

    @MainActor
    @Test func terminalCheckmarkAlignsToFirstLineWithoutDeadTrailingOrBottomSlack() throws {
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        let palette = NativeCardPalette.incoming(theme: .night)
        let titleFont = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .regular), compatibleWith: traits)
        let lineHeight = ceil(titleFont.lineHeight)

        let singleTitle = "Avatar animat Cabreta Comptable"
        let measuredSingleWidth = ceil(
            (singleTitle as NSString).boundingRect(
                with: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: titleFont],
                context: nil
            ).width
        )

        // Single-line terminal done pill: icon is vertically centered on the single line and no dead bottom/trailing slack.
        let singleSnap = AssistantTaskSnapshot(
            seq: 2, state: .done, title: singleTitle,
            statusLine: nil, phrases: nil, progress: nil, canStop: false, steps: nil, resultSummary: nil
        )
        let singleSize = AssistantTaskCardUIView.preferredSize(
            snapshot: singleSnap, isStopPending: false, showsStop: false, maxWidth: 300, traits: traits)
        #expect(singleSize.height == lineHeight)

        // Start from an active state first to verify active-to-terminal reuse switches constraints cleanly.
        let activeSnap = AssistantTaskSnapshot(
            seq: 1, state: .running, title: singleTitle,
            statusLine: nil, phrases: nil, progress: nil, canStop: true, steps: nil, resultSummary: nil
        )
        let card = AssistantTaskCardUIView(frame: CGRect(origin: .zero, size: singleSize))
        card.configure(snapshot: activeSnap, isStopPending: false, showsStop: true, palette: palette, traits: traits) {}
        card.setNeedsLayout()
        card.layoutIfNeeded()
        card.configure(snapshot: singleSnap, isStopPending: false, showsStop: false, palette: palette, traits: traits) {}
        card.setNeedsLayout()
        card.layoutIfNeeded()

        let stack = try #require(card.subviews.first as? UIStackView)
        let iconView = try #require(stack.arrangedSubviews.first as? UIImageView)
        let textStack = try #require(stack.arrangedSubviews.dropFirst().first as? UIStackView)
        stack.layoutIfNeeded()
        let iconFrame = iconView.convert(iconView.bounds, to: card)
        let textFrame = textStack.convert(textStack.bounds, to: card)

        #expect(!iconView.isHidden)
        #expect(abs(iconFrame.midY - textFrame.midY) <= 0.5)
        #expect(abs(iconFrame.midY - card.bounds.midY) <= 0.5)
        #expect(abs(textFrame.width - measuredSingleWidth) <= 2.0)

        // Multi-line terminal done pill: icon stays centered on the first line, not the whole block.
        let multiSnap = AssistantTaskSnapshot(
            seq: 2, state: .done,
            title: "Avatar animat Cabreta Comptable amb una descripció llarga que salta a dues línies",
            statusLine: nil, phrases: nil, progress: nil, canStop: false, steps: nil, resultSummary: nil
        )
        let multiSize = AssistantTaskCardUIView.preferredSize(
            snapshot: multiSnap, isStopPending: false, showsStop: false, maxWidth: 260, traits: traits)
        #expect(multiSize.height >= lineHeight * 2 - 2)

        card.frame = CGRect(origin: .zero, size: multiSize)
        card.configure(snapshot: multiSnap, isStopPending: false, showsStop: false, palette: palette, traits: traits) {}
        card.setNeedsLayout()
        card.layoutIfNeeded()
        stack.layoutIfNeeded()

        let multiIconFrame = iconView.convert(iconView.bounds, to: card)
        let multiTextFrame = textStack.convert(textStack.bounds, to: card)
        #expect(abs(multiIconFrame.midY - (multiTextFrame.minY + lineHeight / 2)) <= 0.5)

        // Accessibility Dynamic Type: icon slot scales with the larger lineHeight and stays centered on line 1.
        let axTraits = UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)
        let axFont = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .regular), compatibleWith: axTraits)
        let axLineHeight = ceil(axFont.lineHeight)
        let axSize = AssistantTaskCardUIView.preferredSize(
            snapshot: singleSnap, isStopPending: false, showsStop: false, maxWidth: 320, traits: axTraits)
        card.frame = CGRect(origin: .zero, size: axSize)
        card.configure(snapshot: singleSnap, isStopPending: false, showsStop: false, palette: palette, traits: axTraits) {}
        card.setNeedsLayout()
        card.layoutIfNeeded()
        stack.layoutIfNeeded()

        let axIconFrame = iconView.convert(iconView.bounds, to: card)
        let axTextFrame = textStack.convert(textStack.bounds, to: card)
        #expect(axIconFrame.height > lineHeight)
        #expect(abs(axIconFrame.midY - (axTextFrame.minY + axLineHeight / 2)) <= 0.5)
    }
}
