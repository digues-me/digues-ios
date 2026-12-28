import Chatmail
import Foundation
import Observation

/// Parsed `native.json` manifest from the root of a `webxdc-native` `.xdc` archive.
struct WebxdcNativeManifest: Sendable, Equatable {
    nonisolated static let filePath = "native.json"
    nonisolated static let maxBytes = 1_024
    nonisolated static let supportedSchema = 1

    let schema: Int
    let type: String
    let version: Int

    private struct RawManifest: Decodable {
        let schema: Int
        let type: String
        let version: Int
    }

    nonisolated static func parse(_ data: Data) -> WebxdcNativeManifest? {
        guard data.count <= maxBytes,
            String(data: data, encoding: .utf8) != nil,
            let raw = try? JSONDecoder().decode(RawManifest.self, from: data),
            raw.schema == supportedSchema,
            isValidType(raw.type),
            raw.version >= 1
        else { return nil }
        return WebxdcNativeManifest(schema: raw.schema, type: raw.type, version: raw.version)
    }

    nonisolated static func read(from archive: StickerPackArchive) -> WebxdcNativeManifest? {
        guard let data = archive.read(filePath, limit: maxBytes) else { return nil }
        return parse(data)
    }

    @concurrent nonisolated static func read(fromFile file: String) async throws -> WebxdcNativeManifest? {
        let data = try Data(contentsOf: URL(fileURLWithPath: file), options: .alwaysMapped)
        guard let archive = StickerPackArchive(data) else { return nil }
        return read(from: archive)
    }

    /// Lowercase ASCII matching `^[a-z][a-z0-9-]{0,31}$`.
    nonisolated static func isValidType(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (1...32).contains(bytes.count), (97...122).contains(bytes[0]) else { return false }
        return bytes.dropFirst().allSatisfy { b in
            (97...122).contains(b) || (48...57).contains(b) || b == 45
        }
    }
}

/// Supported `webxdc-native` types.
enum WebxdcNativeType: Sendable, Equatable, Hashable {
    case askV1
    case presenceV1
    case botAvatarV1
    case botConfigV1

    enum TrustRule: Sendable, Equatable {
        /// Incoming message in a 1:1 chat with a bot (`isBot == true`).
        case singleAuthorityBot
        /// Ephemeral presence channel attached to a 1:1 chat (bot-only kinds/labels still gated by `isPeerBot`).
        case presenceChannel
    }

    nonisolated var trustRule: TrustRule {
        switch self {
        case .askV1, .botAvatarV1, .botConfigV1: .singleAuthorityBot
        case .presenceV1: .presenceChannel
        }
    }

    /// Silent bot packs run in the background (header, settings, presence) and never render as chat bubbles or WebViews.
    nonisolated var isSilent: Bool {
        switch self {
        case .presenceV1, .botAvatarV1, .botConfigV1: true
        case .askV1: false
        }
    }

    nonisolated static func resolve(_ manifest: WebxdcNativeManifest) -> WebxdcNativeType? {
        guard manifest.schema == WebxdcNativeManifest.supportedSchema else { return nil }
        switch (manifest.type, manifest.version) {
        case ("ask", 1): return .askV1
        case ("presence", 1): return .presenceV1
        case ("bot-avatar", 1): return .botAvatarV1
        case ("bot-config", 1): return .botConfigV1
        default: return nil
        }
    }
}

/// Evaluates whether a resolved `webxdc-native` type may render natively in a given chat context.
enum WebxdcNativeTrust {
    struct Context: Sendable, Equatable {
        let isOutgoing: Bool
        let isOneToOneChat: Bool
        let isPeerBot: Bool
    }

    nonisolated static func allows(_ type: WebxdcNativeType, in context: Context) -> Bool {
        switch type.trustRule {
        case .singleAuthorityBot:
            return !context.isOutgoing && context.isOneToOneChat && context.isPeerBot
        case .presenceChannel:
            return context.isOneToOneChat
        }
    }
}

/// Caches the parsed `native.json` type per `(accountId, messageId)` so bubbles avoid re-reading `.xdc` zips.
@MainActor @Observable final class WebxdcNativeStore {
    static let shared = WebxdcNativeStore()

    enum Resolution: Sendable, Equatable {
        case supported(WebxdcNativeType)
        case unsupported
    }

    private var resolutions: [WebxdcStore.Key: Resolution] = [:]
    private(set) var revision = 0
    @ObservationIgnored private var inFlight: [WebxdcStore.Key: (id: UUID, task: Task<WebxdcNativeType?, Never>)] = [:]

    private init() {}

    func resolution(accountId: Int, messageId: Int) -> Resolution? {
        resolutions[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func nativeType(accountId: Int, messageId: Int) -> WebxdcNativeType? {
        if case .supported(let type) = resolution(accountId: accountId, messageId: messageId) {
            return type
        }
        return nil
    }

    func forget(accountId: Int) {
        let before = resolutions.count
        resolutions = resolutions.filter { $0.key.accountId != accountId }
        if resolutions.count != before { revision += 1 }
        for (key, entry) in inFlight where key.accountId == accountId {
            entry.task.cancel()
        }
        inFlight = inFlight.filter { $0.key.accountId != accountId }
    }

    /// Reads `native.json` from the downloaded `.xdc` zip once and caches the result.
    /// If the file cannot be read yet, leaves no cached resolution so the next appearance retries.
    @discardableResult
    func load(accountId: Int, messageId: Int, file: String?) async -> WebxdcNativeType? {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        if let cached = resolutions[key] {
            if case .supported(let type) = cached { return type }
            return nil
        }
        if let existing = inFlight[key] {
            return await existing.task.value
        }
        guard let file else { return nil }
        let token = UUID()
        let task = Task<WebxdcNativeType?, Never> { [weak self] in
            defer {
                if self?.inFlight[key]?.id == token { self?.inFlight[key] = nil }
            }
            do {
                let manifest = try await WebxdcNativeManifest.read(fromFile: file)
                guard let self, !Task.isCancelled else { return nil }
                let resolved = manifest.flatMap(WebxdcNativeType.resolve)
                let next: Resolution = resolved.map(Resolution.supported) ?? .unsupported
                if self.resolutions[key] != next {
                    self.resolutions[key] = next
                    self.revision += 1
                }
                return resolved
            } catch {
                // File may not be readable yet; leave uncached so the next appearance retries.
                return nil
            }
        }
        inFlight[key] = (token, task)
        return await task.value
    }
}

/// Where opening a `Webxdc` message from a notification or service pill should land.
enum WebxdcOpenDestination: Sendable, Equatable {
    /// Hidden silent bot pack (`presence`, `bot-avatar`, `bot-config`): never open HTML or scroll to it.
    case ignore
    /// Native inline card (`ask` v1, Digues Poll, sticker pack/catalog): scroll to the bubble in the chat.
    case scrollToMessage(Int)
    /// Ordinary WebXDC app: open in the WebView runner.
    case webApp(messageId: Int, href: String?)
}

/// Profile-aware destination resolver shared by notification taps and `WebxdcInfoMessage` service pills.
@MainActor enum WebxdcRouting {
    static func destination(
        for target: ChatMessage,
        accountId: Int,
        href: String?,
        isOneToOneBotChat: Bool,
        client: any CoreClient,
        isStickerCatalog: (String?, String?) -> Bool = { _, _ in false }
    ) async -> WebxdcOpenDestination {
        if !target.isOutgoing, isOneToOneBotChat {
            if target.isSilentNativeWebxdcCandidate { return .ignore }
            if (target.downloadState ?? "Done") == "Done",
                let nativeType = await WebxdcNativeStore.shared.load(
                    accountId: accountId, messageId: target.id, file: target.file)
            {
                if nativeType.isSilent { return .ignore }
                if nativeType == .askV1 { return .scrollToMessage(target.id) }
            }
        }
        if StickerPackInstall.isPack(target.fileName) {
            return .scrollToMessage(target.id)
        }
        if (target.downloadState ?? "Done") == "Done" {
            let info: WebxdcInfo?
            if let cached = WebxdcStore.shared.info(accountId: accountId, messageId: target.id) {
                info = cached
            } else {
                info = try? await client.request("get_webxdc_info", [accountId, target.id], as: WebxdcInfo.self)
            }
            if PollSchema.isDiguesPoll(info) || isStickerCatalog(target.fileName, info?.name) {
                return .scrollToMessage(target.id)
            }
        }
        return .webApp(messageId: target.id, href: href)
    }
}
