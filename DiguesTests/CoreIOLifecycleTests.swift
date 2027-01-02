import Chatmail
import Foundation
import Testing

@testable import Digues

@Suite(.serialized)
@MainActor
struct CoreIOLifecycleTests {
    @Test func coreTimeoutReturnsPromptlyEvenWhenWorkIgnoresCancellation() async {
        var stuck: CheckedContinuation<Int, Never>?
        defer {
            stuck?.resume(returning: 0)
            stuck = nil
        }
        let started = ContinuousClock.now
        let result: Int? = await CoreTimeout.run(timeout: .milliseconds(80)) {
            await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
                stuck = cont
            }
        }
        let elapsed = ContinuousClock.now - started
        #expect(result == nil)
        #expect(elapsed < .seconds(5))
    }

    @Test func coreTimeoutReturnsPromptlyOnTaskCancellation() async {
        var workStarted: CheckedContinuation<Void, Never>?
        var stuck: CheckedContinuation<Int, Never>?
        defer {
            stuck?.resume(returning: 0)
            stuck = nil
        }
        let startedSignal = Task {
            await withCheckedContinuation { workStarted = $0 }
        }
        let started = ContinuousClock.now
        let task = Task<Int?, Never> {
            await CoreTimeout.run(timeout: .seconds(30)) {
                await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
                    stuck = cont
                    workStarted?.resume()
                    workStarted = nil
                }
            }
        }
        await startedSignal.value
        task.cancel()
        let result = await task.value
        let elapsed = ContinuousClock.now - started
        #expect(result == nil)
        #expect(elapsed < .seconds(2))

        // Already-cancelled tasks return nil without invoking work.
        let precancelled = Task<Bool, Never> {
            var ran = false
            withUnsafeCurrentTask { $0?.cancel() }
            let outcome: Int? = await CoreTimeout.run(timeout: .seconds(30)) {
                ran = true
                return 1
            }
            return outcome == nil && !ran
        }
        #expect(await precancelled.value)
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
            private var stalledContinuations: [CheckedContinuation<Void, Never>] = []

            func releaseStalledStops() {
                let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                    defer { stalledContinuations.removeAll() }
                    return stalledContinuations
                }
                for cont in pending { cont.resume() }
            }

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
                        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                            lock.withLock { stalledContinuations.append(cont) }
                        }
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
        defer { core.releaseStalledStops() }
        let started = await CoreIO.startAll(core, timeout: .seconds(2))
        #expect(started == [1, 2])
        #expect(core.calls == ["get_all_account_ids", "start_io:1", "start_io:2"])

        core.calls.removeAll()
        core.stallStopAccount = 1
        let timedOut = await CoreIO.stopAll(core, timeout: .milliseconds(150))
        #expect(timedOut == [1])
        #expect(core.calls == ["get_all_account_ids", "stop_io:1", "stop_io:2"])
    }

    @Test func multiAccountStopTimeoutLateFinishDoesNotLeaveAccountStalled() async throws {
        final class LateFinishCore: CoreClient, @unchecked Sendable {
            private let lock = NSLock()
            private var stop1Continuation: CheckedContinuation<Void, Never>?
            private var stop2Continuation: CheckedContinuation<Void, Never>?
            private var onStop2Started: (@Sendable () -> Void)?

            func setOnStop2Started(_ handler: @escaping @Sendable () -> Void) {
                lock.withLock { onStop2Started = handler }
            }

            func finishStop1() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    defer { stop1Continuation = nil }
                    return stop1Continuation
                }
                cont?.resume()
            }

            func finishStop2() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    defer { stop2Continuation = nil }
                    return stop2Continuation
                }
                cont?.resume()
            }

            func request<R: Decodable & Sendable>(
                _ method: String, _ params: [any Encodable & Sendable], as: R.Type
            ) async throws -> R {
                let id = params.first as? Int
                switch method {
                case "get_all_account_ids":
                    return try JSONDecoder().decode(R.self, from: Data("[1, 2]".utf8))
                case "stop_io" where id == 1:
                    await withCheckedContinuation { cont in
                        lock.withLock { stop1Continuation = cont }
                    }
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "stop_io" where id == 2:
                    let notify = lock.withLock { onStop2Started }
                    notify?()
                    await withCheckedContinuation { cont in
                        lock.withLock { stop2Continuation = cont }
                    }
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                default:
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                }
            }
        }

        let core = LateFinishCore()
        let gate = WebxdcRealtimeGate()
        var stallGenerations: [Int: UInt64] = [:]
        var lateFinishSeen: CheckedContinuation<Void, Never>?
        let lateFinishTask = Task {
            await withCheckedContinuation { lateFinishSeen = $0 }
        }

        // Account 1 times out, then finishes late while account 2 is still stopping.
        core.setOnStop2Started {
            core.finishStop1()
            Task { @MainActor in
                await lateFinishTask.value
                core.finishStop2()
            }
        }

        _ = await CoreIO.stopAll(
            core, timeout: .milliseconds(100),
            onTimeout: { id in
                stallGenerations[id] = gate.markStopStalled(id)
            },
            onLateFinish: { id in
                if let gen = stallGenerations.removeValue(forKey: id) {
                    gate.clearStopStalled(id, generation: gen)
                } else {
                    gate.clearStopStalled(id)
                }
                if id == 1 {
                    lateFinishSeen?.resume()
                    lateFinishSeen = nil
                }
            })

        #expect(!gate.isBlocked(accountId: 1, allowDuringShutdown: true))
        let ran = try await gate.perform(accountId: 1, allowDuringShutdown: true) { 42 }
        #expect(ran == 42)

        // Starting IO clears any account that remained stalled from an earlier stop timeout.
        gate.markStopStalled(2)
        #expect(gate.isBlocked(accountId: 2, allowDuringShutdown: true))
        _ = await CoreIO.startAll(core, accountIds: [2], timeout: .seconds(2)) {
            gate.clearStopStalled($0)
        }
        #expect(!gate.isBlocked(accountId: 2, allowDuringShutdown: true))
    }

    @Test func addingProfileWhileIORunningStartsIOOnNewProfileAndFailedStartStaysStopped() async throws {
        final class ProfileIOCore: CoreClient, @unchecked Sendable {
            private let lock = NSLock()
            var accountIds: [Int] = [1]
            var startedIds: [Int] = []
            var failStartIO = false
            private var nextAccountId = 2

            func request<R: Decodable & Sendable>(
                _ method: String, _ params: [any Encodable & Sendable], as: R.Type
            ) async throws -> R {
                let id = params.first as? Int
                switch method {
                case "get_all_account_ids":
                    let ids = lock.withLock { accountIds }
                    let data = try JSONEncoder().encode(ids)
                    return try JSONDecoder().decode(R.self, from: data)
                case "add_account":
                    let added = lock.withLock { () -> Int in
                        let newId = nextAccountId
                        nextAccountId += 1
                        accountIds.append(newId)
                        return newId
                    }
                    return try JSONDecoder().decode(R.self, from: Data("\(added)".utf8))
                case "is_configured":
                    return try JSONDecoder().decode(R.self, from: Data("true".utf8))
                case "get_account_info":
                    let payload = #"{"kind":"Configured","displayName":"Profile"}"#
                    return try JSONDecoder().decode(R.self, from: Data(payload.utf8))
                case "get_contact":
                    let payload =
                        #"{"id":1,"address":"user@example.invalid","displayName":"Profile","name":"Profile","color":"\#u{0023}123456","isVerified":false,"isBlocked":false,"isKeyContact":false,"wasSeenRecently":false,"isBot":false}"#
                    return try JSONDecoder().decode(R.self, from: Data(payload.utf8))
                case "get_config":
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "get_chatlist_entries":
                    return try JSONDecoder().decode(R.self, from: Data("[]".utf8))
                case "get_chatlist_items_by_entries":
                    return try JSONDecoder().decode(R.self, from: Data("{}".utf8))
                case "get_contacts":
                    return try JSONDecoder().decode(R.self, from: Data("[]".utf8))
                case "start_io":
                    let shouldFail = lock.withLock { failStartIO }
                    if shouldFail { throw CoreError.invalidResponse }
                    if let id { lock.withLock { startedIds.append(id) } }
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "stop_io", "select_account", "import_backup":
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                default:
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                }
            }
        }

        let suite = "CoreIOLifecycleTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let core = ProfileIOCore()
        core.failStartIO = true
        let model = AppModel(client: core, defaults: defaults)
        try await model.switchAccount(to: 1)

        // Failed initial start must not announce `.running` or accept extension handoffs.
        model.scenePhaseChanged(.active)
        await model.waitForIOReconcile()
        #expect(model.ioState == .stopped)
        #expect(!model.canAcceptExtensionHandoff)
        #expect(model.ioStarts == 0)

        // Once start succeeds, IO transitions to `.running` for account 1.
        core.failStartIO = false
        model.reconcileIO()
        await model.waitForIOReconcile()
        #expect(model.ioState == .running)
        #expect(model.canAcceptExtensionHandoff)
        #expect(model.ioStarts == 1)
        #expect(core.startedIds == [1])

        // Adding a backup profile while already `.running` immediately starts IO on account 2.
        try await model.addBackupProfile(from: "/tmp/fake-backup.tar")
        await model.waitForIOReconcile()
        #expect(model.ioState == .running)
        #expect(core.startedIds == [1, 2])
    }

    @Test func initialStartExcludesSettingUpAccountAndRetriesPartialFailuresWithBackoff() async throws {
        final class PartialIOCore: CoreClient, @unchecked Sendable {
            private let lock = NSLock()
            var accountIds: [Int] = [1, 2]
            var startedIds: [Int] = []
            var failStartAccounts: Set<Int> = [2]
            var failGetAllAccountIds = false
            private var nextAccountId = 3
            private var importDidStart = false
            private var importStarted: CheckedContinuation<Void, Never>?
            private var importGate: CheckedContinuation<Void, Never>?

            func waitForImportStart() async {
                await withCheckedContinuation { cont in
                    let alreadyStarted = lock.withLock { () -> Bool in
                        if importDidStart { return true }
                        importStarted = cont
                        return false
                    }
                    if alreadyStarted { cont.resume() }
                }
            }

            func finishImport() {
                let gate = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    defer { importGate = nil }
                    return importGate
                }
                gate?.resume()
            }

            func request<R: Decodable & Sendable>(
                _ method: String, _ params: [any Encodable & Sendable], as: R.Type
            ) async throws -> R {
                let id = params.first as? Int
                switch method {
                case "get_all_account_ids":
                    let shouldFail = lock.withLock { failGetAllAccountIds }
                    if shouldFail { throw CoreError.invalidResponse }
                    let ids = lock.withLock { accountIds }
                    let data = try JSONEncoder().encode(ids)
                    return try JSONDecoder().decode(R.self, from: data)
                case "add_account":
                    let added = lock.withLock { () -> Int in
                        let newId = nextAccountId
                        nextAccountId += 1
                        accountIds.append(newId)
                        return newId
                    }
                    return try JSONDecoder().decode(R.self, from: Data("\(added)".utf8))
                case "import_backup":
                    await withCheckedContinuation { cont in
                        let notify = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                            importDidStart = true
                            importGate = cont
                            defer { importStarted = nil }
                            return importStarted
                        }
                        notify?.resume()
                    }
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "is_configured":
                    return try JSONDecoder().decode(R.self, from: Data("true".utf8))
                case "get_account_info":
                    let payload = #"{"kind":"Configured","displayName":"Profile"}"#
                    return try JSONDecoder().decode(R.self, from: Data(payload.utf8))
                case "get_contact":
                    let payload =
                        #"{"id":1,"address":"user@example.invalid","displayName":"Profile","name":"Profile","color":"\#u{0023}123456","isVerified":false,"isBlocked":false,"isKeyContact":false,"wasSeenRecently":false,"isBot":false}"#
                    return try JSONDecoder().decode(R.self, from: Data(payload.utf8))
                case "get_config":
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "get_chatlist_entries", "get_contacts":
                    return try JSONDecoder().decode(R.self, from: Data("[]".utf8))
                case "get_chatlist_items_by_entries":
                    return try JSONDecoder().decode(R.self, from: Data("{}".utf8))
                case "start_io":
                    if let id {
                        let shouldFail = lock.withLock { failStartAccounts.contains(id) }
                        if shouldFail { throw CoreError.invalidResponse }
                        lock.withLock { startedIds.append(id) }
                    }
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                case "stop_io", "select_account":
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                default:
                    return try JSONDecoder().decode(R.self, from: Data("null".utf8))
                }
            }
        }

        let suite = "CoreIOLifecycleTests-Partial-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let core = PartialIOCore()
        let model = AppModel(client: core, defaults: defaults)
        try await model.switchAccount(to: 1)

        // Start adding profile 3 and hold it mid-setup so `settingUpAccountId == 3`.
        let importWait = Task { await core.waitForImportStart() }
        let addTask = Task { try await model.addBackupProfile(from: "/tmp/fake-backup.tar") }
        defer {
            core.finishImport()
            addTask.cancel()
        }
        await importWait.value

        // Initial start must exclude account 3 (still setting up), start account 1, and schedule a retry for failed account 2.
        model.scenePhaseChanged(.active)
        await model.waitForIOReconcile()
        #expect(model.ioState == .running)
        #expect(core.startedIds == [1])
        #expect(model.hasPendingIORetry)
        #expect(model.ioRetryAttempt == 1)

        // Finishing setup allows account 3 to start; once account 2 also succeeds, retries clear.
        core.failStartAccounts = []
        core.finishImport()
        try await addTask.value
        await model.waitForIOReconcile()
        #expect(Set(core.startedIds) == [1, 2, 3])
        #expect(!model.hasPendingIORetry)
        #expect(model.ioRetryAttempt == 0)

        // Failed account inventory read in `.running` schedules a retry instead of silently dropping it.
        core.failGetAllAccountIds = true
        model.reconcileIO()
        await model.waitForIOReconcile()
        #expect(model.hasPendingIORetry)
        #expect(model.ioRetryAttempt == 1)

        // Exponential backoff schedule is strictly increasing and bounded.
        #expect(AppModel.ioRetryDelay(forAttempt: 0) == .seconds(2))
        #expect(AppModel.ioRetryDelay(forAttempt: 1) == .seconds(4))
        #expect(AppModel.ioRetryDelay(forAttempt: 2) == .seconds(8))
        #expect(AppModel.ioRetryDelay(forAttempt: 3) == .seconds(16))
        #expect(AppModel.ioRetryDelay(forAttempt: AppModel.ioRetryDelays.count) == nil)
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
