import Foundation
import Testing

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
}
