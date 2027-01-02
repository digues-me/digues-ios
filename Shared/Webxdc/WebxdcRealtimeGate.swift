import Foundation

/// Serializes all WebXDC realtime RPCs per account across `PresenceStore` and `AssistantTaskStore`, and quiesces
/// in-flight realtime calls before `stop_io` so core's Iroh `RwLock` never sees a writer queued between outer and
/// nested `send_webxdc_realtime_advertisement` reads (nor two concurrent cold-start writers when Iroh is nil).
@MainActor
final class WebxdcRealtimeGate {
    static let shared = WebxdcRealtimeGate()

    private var tailByAccount: [Int: Task<Void, Never>] = [:]
    private var shuttingDown = false
    private var shuttingDownAccounts: Set<Int> = []
    private var stalledStopGenerations: [Int: UInt64] = [:]
    private var nextStallGeneration: UInt64 = 0

    /// Blocks new non-shutdown realtime calls and waits up to `timeout` for every in-flight realtime RPC to finish.
    func beginShutdown(timeout: Duration = .seconds(5)) async {
        shuttingDown = true
        await drain(accounts: nil, timeout: timeout)
    }

    /// Blocks new non-shutdown realtime calls for one account (e.g. before `remove_account`) and drains its queue.
    func beginAccountShutdown(_ accountId: Int, timeout: Duration = .seconds(5)) async {
        shuttingDownAccounts.insert(accountId)
        await drain(accounts: [accountId], timeout: timeout)
    }

    func endAccountShutdown(_ accountId: Int) {
        shuttingDownAccounts.remove(accountId)
    }

    /// Re-enables realtime RPCs once IO has started again.
    func endShutdown() {
        shuttingDown = false
    }

    /// Marks an account whose `stop_io` timed out so realtime calls skip it until that stop finishes or IO restarts.
    @discardableResult
    func markStopStalled(_ accountId: Int) -> UInt64 {
        nextStallGeneration &+= 1
        let generation = nextStallGeneration
        stalledStopGenerations[accountId] = generation
        return generation
    }

    func clearStopStalled(_ accountId: Int, generation: UInt64? = nil) {
        if let generation, stalledStopGenerations[accountId] != generation { return }
        stalledStopGenerations.removeValue(forKey: accountId)
    }

    func isBlocked(accountId: Int, allowDuringShutdown: Bool) -> Bool {
        if stalledStopGenerations[accountId] != nil { return true }
        if !allowDuringShutdown && (shuttingDown || shuttingDownAccounts.contains(accountId)) { return true }
        return false
    }

    /// Runs `operation` serially on `accountId`'s realtime queue. Returns `nil` if skipped due to shutdown/stall.
    @discardableResult
    func perform<T: Sendable>(
        accountId: Int,
        allowDuringShutdown: Bool = false,
        _ operation: @escaping @MainActor () async throws -> T
    ) async throws -> T? {
        guard !isBlocked(accountId: accountId, allowDuringShutdown: allowDuringShutdown) else { return nil }
        let previous = tailByAccount[accountId]
        let box = ResultBox<T>()
        let token = UUID()
        let task = Task { @MainActor in
            await previous?.value
            guard !self.isBlocked(accountId: accountId, allowDuringShutdown: allowDuringShutdown) else {
                box.result = .success(nil)
                return
            }
            do {
                let value = try await operation()
                box.result = .success(value)
            } catch {
                box.result = .failure(error)
            }
        }
        tailByAccount[accountId] = task
        latestTokenByAccount[accountId] = token
        await task.value
        if latestTokenByAccount[accountId] == token {
            tailByAccount.removeValue(forKey: accountId)
            latestTokenByAccount.removeValue(forKey: accountId)
        }
        return try box.result?.get()
    }

    private var latestTokenByAccount: [Int: UUID] = [:]

    /// Waits up to `timeout` for currently queued realtime tasks without blocking on cancelled children.
    func drain(accounts: Set<Int>?, timeout: Duration) async {
        let pending: [Task<Void, Never>]
        if let accounts {
            pending = accounts.compactMap { tailByAccount[$0] }
        } else {
            pending = Array(tailByAccount.values)
        }
        guard !pending.isEmpty else { return }
        _ = await CoreTimeout.run(timeout: timeout) {
            for task in pending {
                await task.value
            }
        }
    }

    func resetForTesting() {
        tailByAccount.removeAll()
        latestTokenByAccount.removeAll()
        shuttingDown = false
        shuttingDownAccounts.removeAll()
        stalledStopGenerations.removeAll()
        nextStallGeneration = 0
    }

    @MainActor
    private final class ResultBox<T> {
        var result: Result<T?, Error>?
    }
}
