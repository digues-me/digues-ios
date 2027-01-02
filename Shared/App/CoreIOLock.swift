import Chatmail
import Darwin
import Foundation

/// Shared app-group identifiers and extension helpers used by the app, Share Extension, and Notification Service Extension.
enum AppGroup {
    nonisolated static let identifier = "group.dev.ondori.Digues"

    nonisolated static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    nonisolated static var defaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }

    /// Opens the existing profiles in the shared app-group container without creating an empty store.
    @concurrent nonisolated static func openCore(missingProfileError: any Error = CocoaError(.fileNoSuchFile)) async throws
        -> CoreSession
    {
        guard let group = containerURL else { throw missingProfileError }
        let directory = group.appending(path: "accounts", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: directory.appending(path: "accounts.toml").path) else {
            throw missingProfileError
        }
        return try CoreSession(directory: directory)
    }
}

/// Core skips its inventory lock on iOS, so the app, the share extension and the notification service extension take
/// turns running its network. Held only while one fetches or sends: iOS kills a suspended process that holds a lock
/// in the shared container.
enum CoreIOLock {
    static var sharedFile: URL? {
        AppGroup.containerURL?.appending(path: "core-io.lock")
    }

    /// The descriptor that holds the lock, or nil if another process kept it past `timeout` or the file couldn't open.
    @concurrent static func acquire(within timeout: Duration, file: URL? = sharedFile) async -> Int32? {
        // No shared container: no other process to take turns with.
        guard let url = file else { return -1 }
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        // Fail closed when the lock file exists in a shared container but can't be opened.
        guard fd >= 0 else { return nil }
        let deadline = ContinuousClock.now + timeout
        // Polls instead of blocking, so a suspended waiter never ends up holding it.
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
            guard ContinuousClock.now < deadline else { break }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
        }
        close(fd)
        return nil
    }

    static func release(_ fd: Int32) {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
    }

    /// Runs `body` holding the lock, so no extension opens core while it rewrites its accounts file.
    static func holding<T>(_ body: () async throws -> T) async rethrows -> T {
        #if os(iOS)
            // An extension holds it for a fetch of about 15 s at most; past that the change goes ahead.
            let fd = await acquire(within: .seconds(15))
            defer { if let fd { release(fd) } }
        #endif
        return try await body()
    }
}

/// One-shot deadline race for operations that may hang inside native code (where cancelling the Swift task
/// cannot interrupt the underlying call). Always returns when the deadline elapses without waiting for the work.
enum CoreTimeout {
    struct TimedOut: LocalizedError, Sendable {
        var errorDescription: String? { URLError(.timedOut).localizedDescription }
    }

    @MainActor
    private final class Race<T: Sendable> {
        var continuation: CheckedContinuation<T?, Never>?
        var timer: Task<Void, Never>?
        var worker: Task<Void, Never>?

        func finish(_ value: T?) {
            guard let cont = continuation else { return }
            continuation = nil
            timer?.cancel()
            timer = nil
            if value == nil { worker?.cancel() }
            worker = nil
            cont.resume(returning: value)
        }
    }

    @concurrent private nonisolated static func sleepOffMain(_ duration: Duration) async {
        try? await Task.sleep(for: duration)
    }

    @MainActor
    static func run<T: Sendable>(
        timeout: Duration,
        _ work: @escaping @MainActor () async -> T
    ) async -> T? {
        guard !Task.isCancelled else { return nil }
        let race = Race<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                race.continuation = continuation
                race.timer = Task {
                    await sleepOffMain(timeout)
                    guard !Task.isCancelled else { return }
                    race.finish(nil)
                }
                race.worker = Task { @MainActor in
                    let result = await work()
                    race.finish(result)
                }
            }
        } onCancel: {
            Task { @MainActor in
                race.finish(nil)
            }
        }
    }

    @MainActor
    static func runThrowing<T: Sendable>(
        timeout: Duration,
        _ work: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let outcome = await run(timeout: timeout) { () -> Result<T, Error> in
            do { return .success(try await work()) } catch { return .failure(error) }
        }
        guard let outcome else {
            try Task.checkCancellation()
            throw TimedOut()
        }
        return try outcome.get()
    }
}

/// Per-account IO helpers. Core's `start_io_for_all_accounts` / `stop_io_for_all_accounts` hold `accounts.write()`
/// for the entire IO transition, blocking every read RPC across the app if any account stalls. Per-account
/// `start_io` / `stop_io` clone the `Context` under a short read lock and drop it before awaiting IO.
enum CoreIO {
    struct Ignored: Decodable, Sendable {
        init(from _: any Decoder) {}
    }

    /// Starts IO per account with a bounded timeout. Returns account ids whose start completed.
    @MainActor
    @discardableResult
    static func startAll(
        _ client: any CoreClient,
        accountIds: [Int]? = nil,
        timeout: Duration = .seconds(20),
        onAccountStarted: (@MainActor (Int) -> Void)? = nil
    ) async -> Set<Int> {
        let ids: [Int]
        if let accountIds {
            ids = accountIds
        } else if let fetched = await CoreTimeout.run(timeout: .seconds(5), { try? await client.getAllAccountIds() }) ?? nil {
            ids = fetched
        } else {
            return []
        }
        guard !ids.isEmpty else { return [] }
        var started: Set<Int> = []
        for id in ids {
            guard !Task.isCancelled else { break }
            let ok = await CoreTimeout.run(timeout: timeout) {
                (try? await client.request("start_io", [id], as: Ignored.self)) != nil
            }
            if ok == true {
                started.insert(id)
                onAccountStarted?(id)
            }
        }
        return started
    }

    /// Stops IO per account with a bounded timeout. Returns account ids whose stop timed out (still in flight).
    @MainActor
    @discardableResult
    static func stopAll(
        _ client: any CoreClient,
        accountIds: [Int]? = nil,
        timeout: Duration = .seconds(35),
        onTimeout: (@MainActor (Int) -> Void)? = nil,
        onLateFinish: (@MainActor (Int) -> Void)? = nil
    ) async -> Set<Int> {
        let ids: [Int]
        if let accountIds {
            ids = accountIds
        } else if let fetched = await CoreTimeout.run(timeout: .seconds(5), { try? await client.getAllAccountIds() }) ?? nil {
            ids = fetched
        } else {
            return []
        }
        guard !ids.isEmpty else { return [] }
        @MainActor final class StopAttempt {
            var finished = false
        }
        var timedOut: Set<Int> = []
        for id in ids {
            guard !Task.isCancelled else { break }
            let attempt = StopAttempt()
            let completed = await CoreTimeout.run(timeout: timeout) {
                // Run uncancelled so `RPCClient.request` never skips `stop_io` on task cancellation.
                await Task {
                    _ = try? await client.request("stop_io", [id], as: Ignored.self)
                    await MainActor.run {
                        attempt.finished = true
                        onLateFinish?(id)
                    }
                }.value
                return true
            }
            if completed != true && !attempt.finished {
                timedOut.insert(id)
                onTimeout?(id)
            }
        }
        return timedOut
    }
}
