import Chatmail
import Foundation
import Testing

@testable import Digues

@Suite(.serialized)
@MainActor
struct CoreIOLifecycleTests {
    @Test func coreTimeoutReturnsPromptlyEvenWhenWorkIgnoresCancellation() async {
        let started = ContinuousClock.now
        let result: Int? = await CoreTimeout.run(timeout: .milliseconds(80)) {
            await withCheckedContinuation { (_: CheckedContinuation<Int, Never>) in
                // Intentionally never resumes, mimicking a stuck native RPC call.
            }
        }
        let elapsed = ContinuousClock.now - started
        #expect(result == nil)
        #expect(elapsed < .seconds(5))
    }

    @Test func coreIOLockFailsClosedWhenLockFileCannotBeOpened() async {
        let badFile = URL(filePath: "/nonexistent-digues-dir-\(UUID().uuidString)/core-io.lock")
        let fd = await CoreIOLock.acquire(within: .milliseconds(100), file: badFile)
        #expect(fd == nil)
    }

    @Test func coreIOUsesPerAccountRPCsAndIsolatesStalledStop() async {
        final class FakeIOCore: CoreClient, @unchecked Sendable {
            private let lock = NSLock()
            var calls: [String] = []
            var stallStopAccount: Int?

            func request<R: Decodable & Sendable>(
                _ method: String, _ params: [any Encodable & Sendable], as: R.Type
            ) async throws -> R {
                let id = params.first as? Int
                lock.withLock {
                    if let id { calls.append("\(method):\(id)") } else { calls.append(method) }
                }
                switch method {
                case "get_all_account_ids":
                    return try JSONDecoder().decode(R.self, from: Data("[1, 2]".utf8))
                case "stop_io":
                    if id == stallStopAccount {
                        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                    }
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "start_io":
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                default:
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                }
            }
        }

        let core = FakeIOCore()
        let started = await CoreIO.startAll(core, timeout: .seconds(2))
        #expect(started == [1, 2])
        #expect(core.calls == ["get_all_account_ids", "start_io:1", "start_io:2"])

        core.calls.removeAll()
        core.stallStopAccount = 1
        let timedOut = await CoreIO.stopAll(core, timeout: .milliseconds(150))
        #expect(timedOut == [1])
        #expect(core.calls == ["get_all_account_ids", "stop_io:1", "stop_io:2"])
    }

    @Test func realtimeGateSerializesPerAccountAndBlocksDuringShutdown() async throws {
        let gate = WebxdcRealtimeGate()
        var order: [String] = []
        var firstContinuation: CheckedContinuation<Void, Never>?

        let first = Task {
            try await gate.perform(accountId: 1) {
                order.append("start-1")
                await withCheckedContinuation { firstContinuation = $0 }
                order.append("end-1")
                return 1
            }
        }

        // Wait until first enters the gate.
        while firstContinuation == nil { await Task.yield() }

        let second = Task {
            try await gate.perform(accountId: 1) {
                order.append("start-2")
                return 2
            }
        }

        // Let second enqueue behind first, then verify it hasn't started yet.
        await Task.yield()
        #expect(order == ["start-1"])

        firstContinuation?.resume()
        let r1 = try await first.value
        let r2 = try await second.value
        #expect(r1 == 1)
        #expect(r2 == 2)
        #expect(order == ["start-1", "end-1", "start-2"])

        await gate.beginShutdown(timeout: .milliseconds(50))
        let blocked = try await gate.perform(accountId: 1) {
            order.append("should-not-run")
            return 3
        }
        #expect(blocked == nil)
        #expect(!order.contains("should-not-run"))

        gate.endShutdown()
        let resumed = try await gate.perform(accountId: 1) { 4 }
        #expect(resumed == 4)
    }

    @Test func assistantTaskStoreRefreshesTrackedCardsOnNetworkStarted() async throws {
        final class TaskRefreshCore: CoreClient, @unchecked Sendable {
            private let lock = NSLock()
            var payload: String =
                #"[{"serial":1,"payload":{"type":"assistant-task","v":1,"seq":1,"title":"Build","state":"running"}}]"#
            var fetchCount = 0

            func request<R: Decodable & Sendable>(
                _ method: String, _ params: [any Encodable & Sendable], as: R.Type
            ) async throws -> R {
                if method == "get_webxdc_status_updates" {
                    let current = lock.withLock { () -> String in
                        fetchCount += 1
                        return payload
                    }
                    let encoded = try JSONEncoder().encode(current)
                    return try JSONDecoder().decode(R.self, from: encoded)
                }
                return try JSONDecoder().decode(R.self, from: Data("null".utf8))
            }

            func setDone() {
                lock.withLock {
                    payload =
                        #"[{"serial":2,"payload":{"type":"assistant-task","v":1,"seq":2,"title":"Build","state":"done"}}]"#
                }
            }
        }

        let core = TaskRefreshCore()
        let events = EventDispatcher(client: core)
        let store = AssistantTaskStore()
        store.attach(client: core, events: events)

        await store.load(accountId: 1, chatId: 10, messageId: 100)
        #expect(store.activeTaskCount(accountId: 1, chatId: 10) == 1)

        core.setDone()
        NotificationCenter.default.post(name: AppModel.networkStarted, object: events)

        let deadline = ContinuousClock.now + .seconds(2)
        while store.activeTaskCount(accountId: 1, chatId: 10) != 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.activeTaskCount(accountId: 1, chatId: 10) == 0)
    }
}
