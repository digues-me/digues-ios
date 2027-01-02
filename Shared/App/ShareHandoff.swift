import Chatmail
import Foundation
import UniformTypeIdentifiers

/// The app and the share extension run core on the same profiles. While the app's network runs it sends what the
/// extension queued, so the extension starts its own only when the app doesn't answer: one message never goes twice.
@MainActor
enum ShareHandoff {
    private static let ping = "dev.ondori.Digues.share.ping" as CFString
    private static let pong = "dev.ondori.Digues.share.pong" as CFString
    private static let center = CFNotificationCenterGetDarwinNotifyCenter()
    /// The Darwin center needs an observer token; the app and the extension each use this one.
    private static let token = UnsafeRawPointer(bitPattern: 0xD16)

    private static var takeOver: (@MainActor () -> Bool)?
    /// The question out now; callers that ask meanwhile share its answer.
    private static var check: Task<Bool, Never>?
    private static var waiting: CheckedContinuation<Bool, Never>?

    /// App side, once at launch: answers the extension when `takeOver` sends its queue and returns true.
    static func answer(_ takeOver: @escaping @MainActor () -> Bool) {
        guard Self.takeOver == nil else { return }
        Self.takeOver = takeOver
        CFNotificationCenterAddObserver(
            center, token,
            { _, _, _, _, _ in
                Task { @MainActor in
                    if ShareHandoff.takeOver?() == true { ShareHandoff.post(ShareHandoff.pong) }
                }
            }, ping, nil, .deliverImmediately)
    }

    /// Extension side, after queueing: whether the running app took the sending over. A suspended app can't answer.
    static func appIsSending() async -> Bool {
        if let check { return await check.value }
        let task = Task {
            defer { check = nil }
            return await ask()
        }
        check = task
        return await task.value
    }

    private static func ask() async -> Bool {
        CFNotificationCenterAddObserver(
            center, token,
            { _, _, _, _, _ in Task { @MainActor in ShareHandoff.finish(true) } }, pong, nil, .deliverImmediately)
        defer { CFNotificationCenterRemoveObserver(center, token, CFNotificationName(pong), nil) }
        var timer: Task<Void, Never>?
        defer { timer?.cancel() }
        return await withCheckedContinuation { continuation in
            waiting = continuation
            post(ping)
            timer = Task {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                finish(false)
            }
        }
    }

    /// Resumes once: a late answer finds nothing waiting.
    private static func finish(_ answer: Bool) {
        waiting?.resume(returning: answer)
        waiting = nil
    }

    private static func post(_ name: CFString) {
        CFNotificationCenterPostNotification(center, CFNotificationName(name), nil, nil, true)
    }

    /// Sends what the Share Extension queued now, since the app may not run again for a while. Returns true when
    /// sending finished or was handed off to the running app, and false when left queued for the app's next run.
    static func deliver(
        _ client: any CoreClient,
        accountId: Int,
        messageIds: [Int],
        lockFile: URL? = CoreIOLock.sharedFile,
        lockTimeout: Duration = .seconds(10),
        sendTimeout: Duration = .seconds(20),
        appIsSending: @MainActor () async -> Bool = { await ShareHandoff.appIsSending() },
        onProgress: @MainActor (Double) -> Void
    ) async -> Bool {
        // A notification fetch runs core's network for a few seconds at most. Taken before asking the app: an app that
        // starts its network meanwhile waits for it and already answers yes.
        guard !Task.isCancelled else { return false }
        guard let lock = await CoreIOLock.acquire(within: lockTimeout, file: lockFile) else { return false }
        defer { CoreIOLock.release(lock) }
        guard !Task.isCancelled else { return false }
        if await appIsSending() {
            onProgress(1.0)
            return true
        }
        guard !Task.isCancelled else { return false }
        var startedIO = false
        let startOutcome = await CoreTimeout.run(timeout: .seconds(8)) {
            do {
                _ = try await client.request("start_io", [accountId], as: CoreIO.Ignored.self)
                return true
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        startedIO = startOutcome ?? true
        var finished = false
        if startedIO {
            let started = ContinuousClock.now
            let deadline = started + sendTimeout
            while ContinuousClock.now < deadline {
                if Task.isCancelled { break }
                let pollBudget = min(.seconds(3), max(.milliseconds(200), deadline - .now))
                let done =
                    await CoreTimeout.run(timeout: pollBudget) {
                        (try? await client.request("is_sending_finished", [], as: Bool.self)) == true
                    } == true
                if done {
                    onProgress(1.0)
                    finished = true
                    break
                }
                let elapsed = ContinuousClock.now - started
                let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                var fraction = 0.85 * (1.0 - exp(-elapsedSeconds / 4.0))
                if !messageIds.isEmpty,
                    let messages = await CoreTimeout.run(
                        timeout: .seconds(2),
                        { try? await client.getMessages(accountId: accountId, messageIds: messageIds) }) ?? nil
                {
                    let deliveredCount = messageIds.filter { id in
                        // 26: DC_STATE_OUT_DELIVERED
                        if case .message(let message) = messages[id] { return message.state >= 26 }
                        return false
                    }.count
                    fraction = max(fraction, Double(deliveredCount) / Double(messageIds.count))
                }
                onProgress(min(0.95, fraction))
                do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
            }
            // Run uncancelled and bounded so `RPCClient.request` never skips stopping IO on cancel and never hangs the lock.
            await Task { @MainActor in
                _ = await CoreTimeout.run(timeout: .seconds(8)) {
                    _ = try? await client.request("stop_io", [accountId], as: CoreIO.Ignored.self)
                }
            }.value
        }
        return finished
    }

    /// The provider type to copy as an attachment, or nil when the provider only carries link previews or metadata.
    nonisolated static func fileType(in types: [UTType], suggestedName: String?) -> UTType? {
        let candidates = types.filter {
            if $0.identifier == "com.apple.pkpass" { return true }
            return $0.conforms(to: .data) && !$0.conforms(to: .plainText) && !$0.conforms(to: .url)
                && !$0.conforms(to: .propertyList) && !$0.isDynamic
        }
        // Previews and link metadata have no file extension; prefer a concrete type over bare `public.data`.
        if let concrete = candidates.first(where: { $0.preferredFilenameExtension != nil || $0.identifier == "com.apple.pkpass" })
        {
            return concrete
        }
        let named = !((suggestedName ?? "") as NSString).pathExtension.isEmpty
        return named ? candidates.first { $0 == .data } : nil
    }

    /// Safe filename for a copied attachment, adding the type's extension when the source gave none.
    nonisolated static func fileName(source: URL, suggestedName: String?, type: UTType?) -> String {
        var name = source.lastPathComponent
        if let suggestedName, !suggestedName.isEmpty, (name as NSString).pathExtension.isEmpty || name.hasPrefix(".") {
            name = suggestedName
        }
        // The source app picks the name: only its last component stays, so the copy can't leave its folder.
        name = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        if [".", "..", "", "/"].contains(name) { name = "file" }
        let ext = type?.preferredFilenameExtension ?? (type?.identifier == "com.apple.pkpass" ? "pkpass" : nil)
        if (name as NSString).pathExtension.isEmpty || name.hasPrefix("."), let ext {
            name += "." + ext
        }
        return name
    }
}
