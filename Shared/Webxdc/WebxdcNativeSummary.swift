import Chatmail
import Foundation

/// Human-readable preview for a visible native WebXDC card, poll, or sticker pack.
struct WebxdcNativePreview: Equatable, Sendable {
    /// Live bot activity surfaced in the chat list row for active tasks and open prompts.
    enum Activity: Equatable, Sendable {
        case running
        case waiting
    }

    /// Monochrome SF Symbol shown before `rowText` in the chat list row.
    let symbol: String
    /// Concise preview text for the chat list row (paired with `symbol`).
    let rowText: String
    /// Self-contained preview text for surfaces without an icon (notifications, quotes, pinned bar).
    let plainText: String
    /// Localized semantic type read by VoiceOver when `symbol` is shown.
    let accessibilityType: String
    /// Live bot activity state (`running` for active tasks, `waiting` for tasks or cards awaiting user input).
    let activity: Activity?
    /// Unix timestamp (seconds) after which an open preview expires and loses its `.waiting` activity.
    let expiresAt: Int?

    nonisolated init(
        symbol: String,
        rowText: String,
        plainText: String,
        accessibilityType: String,
        activity: Activity? = nil,
        expiresAt: Int? = nil
    ) {
        self.symbol = symbol
        self.rowText = rowText
        self.plainText = plainText
        self.accessibilityType = accessibilityType
        self.activity = activity
        self.expiresAt = expiresAt
    }

    nonisolated func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return Int(now.timeIntervalSince1970) >= expiresAt
    }

    nonisolated func resolved(now: Date = Date(), bundle: Bundle = .main) -> WebxdcNativePreview {
        guard isExpired(at: now) else { return self }
        let expired = String(localized: "Expired", bundle: bundle)
        let text = String(localized: "\(rowText) · \(expired)", bundle: bundle)
        return WebxdcNativePreview(
            symbol: symbol,
            rowText: text,
            plainText: text,
            accessibilityType: accessibilityType,
            activity: nil,
            expiresAt: nil
        )
    }
}

/// Resolves localized, trust-gated summaries for visible native WebXDC cards, polls, and sticker packs.
enum WebxdcNativeSummary {
    private nonisolated static let genericHtmlNames: Set<String> = ["html", "card", "html card"]

    /// Whether `coreSummary` (or `lastMessageType`) may be a WebXDC message needing native summary resolution.
    nonisolated static func isCandidate(_ summaryText: String, lastMessageType: String? = nil) -> Bool {
        if lastMessageType == "Webxdc" { return true }
        return matchesDirectWebxdcSummary(summaryText) || forwardedPrefix(in: summaryText) != nil
    }

    /// True when `summary` is core's raw `"📱 <app>"` summary (not a reaction overlay like `"Alice reacted 👍 to …"`).
    nonisolated static func matchesDirectWebxdcSummary(_ summary: String) -> Bool {
        summary.hasPrefix("📱 ")
    }

    /// Forwarded prefix (`"Forwarded: "` in any locale) when `summary` wraps a raw `"📱 <app>"` summary.
    nonisolated static func forwardedPrefix(in summary: String) -> String? {
        guard let separator = summary.range(of: ": ") else { return nil }
        let prefix = summary[..<separator.lowerBound]
        guard !prefix.isEmpty, !prefix.contains("\"") else { return nil }
        let remainder = String(summary[separator.upperBound...])
        guard matchesDirectWebxdcSummary(remainder) else { return nil }
        return String(summary[..<separator.upperBound])
    }

    /// Resolves a chat-list/message preview for a downloaded WebXDC message, respecting `WebxdcNativeTrust`.
    /// Returns `nil` for ordinary WebXDC apps, untrusted cards, silent packs, pending downloads, or reaction overlays.
    @MainActor static func resolve(
        message: ChatMessage,
        coreSummary: String,
        accountId: Int,
        isOneToOneChat: Bool,
        isAcceptedChat: Bool,
        client: any CoreClient,
        now: Date = Date(),
        bundle: Bundle = .main
    ) async -> WebxdcNativePreview? {
        guard message.viewType == "Webxdc",
            (message.downloadState ?? "Done") == "Done",
            let file = message.file, !file.isEmpty
        else { return nil }

        // Preserve reaction overlays ("Alice reacted 👍 to …"); only rewrite direct or forwarded WebXDC summaries.
        let forwardPrefix: String
        if !coreSummary.isEmpty {
            if message.isForwarded ?? false {
                guard let prefix = forwardedPrefix(in: coreSummary) else { return nil }
                forwardPrefix = prefix
            } else {
                guard matchesDirectWebxdcSummary(coreSummary) else { return nil }
                forwardPrefix = ""
            }
        } else {
            forwardPrefix = ""
        }

        let resolved = await resolveUnwrapped(
            message: message,
            file: file,
            accountId: accountId,
            isOneToOneChat: isOneToOneChat,
            isAcceptedChat: isAcceptedChat,
            client: client,
            now: now,
            bundle: bundle
        )
        guard let resolved else { return nil }
        guard !forwardPrefix.isEmpty else { return resolved }
        return WebxdcNativePreview(
            symbol: resolved.symbol,
            rowText: forwardPrefix + resolved.rowText,
            plainText: forwardPrefix + resolved.plainText,
            accessibilityType: resolved.accessibilityType
        )
    }

    /// Synchronous lookup from already-warm caches (for pinned bar and quoted replies).
    @MainActor static func cachedPlainText(
        for message: ChatMessage,
        accountId: Int,
        trustContext: WebxdcNativeTrust.Context,
        bundle: Bundle = .main
    ) -> String? {
        guard message.viewType == "Webxdc" else { return nil }
        let info = WebxdcStore.shared.info(accountId: accountId, messageId: message.id)

        if let nativeType = WebxdcNativeStore.shared.nativeType(accountId: accountId, messageId: message.id),
            !nativeType.isSilent,
            WebxdcNativeTrust.allows(nativeType, in: trustContext)
        {
            switch nativeType {
            case .askV1:
                if let snap = AskStore.shared.state(accountId: accountId, messageId: message.id)?.snapshot {
                    return preview(for: snap, bundle: bundle).plainText
                }
                return fallbackPreview(for: .askV1, info: info, bundle: bundle).plainText
            case .assistantTaskV1:
                if let snap = AssistantTaskStore.shared.state(accountId: accountId, messageId: message.id)?.snapshot {
                    return preview(for: snap, bundle: bundle).plainText
                }
                return fallbackPreview(for: .assistantTaskV1, info: info, bundle: bundle).plainText
            case .formV1:
                if let snap = FormStore.shared.state(accountId: accountId, messageId: message.id)?.snapshot {
                    return preview(for: snap, bundle: bundle).plainText
                }
                return fallbackPreview(for: .formV1, info: info, bundle: bundle).plainText
            case .secretV1:
                if let snap = SecretStore.shared.state(accountId: accountId, messageId: message.id)?.snapshot {
                    return preview(for: snap, bundle: bundle).plainText
                }
                return fallbackPreview(for: .secretV1, info: info, bundle: bundle).plainText
            case .htmlV1:
                return htmlPreview(infoName: info?.name, spokenText: nil, bundle: bundle).plainText
            case .presenceV1, .botAvatarV1, .botConfigV1:
                return nil
            }
        }

        if PollSchema.isDiguesPoll(info) {
            let state = PollStore.shared.state(accountId: accountId, messageId: message.id)
            return pollPreview(state: state, infoDocument: info?.document, bundle: bundle).plainText
        }

        if isStickerPackOrCatalog(fileName: message.fileName, infoName: info?.name) {
            return stickerWebxdcPreview(fileName: message.fileName, infoName: info?.name, bundle: bundle).plainText
        }

        return nil
    }

    @MainActor private static func resolveUnwrapped(
        message: ChatMessage,
        file: String,
        accountId: Int,
        isOneToOneChat: Bool,
        isAcceptedChat: Bool,
        client: any CoreClient,
        now: Date,
        bundle: Bundle
    ) async -> WebxdcNativePreview? {
        // 1. Check `native.json` first (cached on disk / in `WebxdcNativeStore`).
        if let nativeType = await WebxdcNativeStore.shared.load(accountId: accountId, messageId: message.id, file: file) {
            guard !nativeType.isSilent else { return nil }
            let isPeerBot: Bool
            if !message.isOutgoing && isOneToOneChat && nativeType.trustRule == .singleAuthorityBot {
                isPeerBot = (try? await client.peerContact(accountId: accountId, contactId: message.fromId))?.isBot == true
            } else {
                isPeerBot = false
            }
            let trust = WebxdcNativeTrust.Context(
                isOutgoing: message.isOutgoing,
                isOneToOneChat: isOneToOneChat,
                isPeerBot: isPeerBot,
                isAcceptedChat: isAcceptedChat
            )
            guard WebxdcNativeTrust.allows(nativeType, in: trust) else { return nil }

            switch nativeType {
            case .askV1:
                if let json = await fetchStatusUpdates(accountId: accountId, messageId: message.id, client: client),
                    let snap = await decodeAskSnapshot(json)
                {
                    return preview(for: snap, bundle: bundle)
                }
                let info = await fetchInfo(accountId: accountId, messageId: message.id, client: client)
                return fallbackPreview(for: .askV1, info: info, bundle: bundle)

            case .assistantTaskV1:
                if let json = await fetchStatusUpdates(accountId: accountId, messageId: message.id, client: client),
                    let snap = await decodeTaskSnapshot(json)
                {
                    return preview(for: snap, bundle: bundle)
                }
                let info = await fetchInfo(accountId: accountId, messageId: message.id, client: client)
                return fallbackPreview(for: .assistantTaskV1, info: info, bundle: bundle)

            case .formV1:
                if let json = await fetchStatusUpdates(accountId: accountId, messageId: message.id, client: client),
                    let snap = await decodeFormSnapshot(json)
                {
                    return preview(for: snap, now: now, bundle: bundle)
                }
                let info = await fetchInfo(accountId: accountId, messageId: message.id, client: client)
                return fallbackPreview(for: .formV1, info: info, bundle: bundle)

            case .secretV1:
                if let json = await fetchStatusUpdates(accountId: accountId, messageId: message.id, client: client),
                    let snap = await decodeSecretSnapshot(json)
                {
                    return preview(for: snap, now: now, bundle: bundle)
                }
                let info = await fetchInfo(accountId: accountId, messageId: message.id, client: client)
                return fallbackPreview(for: .secretV1, info: info, bundle: bundle)

            case .htmlV1(let aspectRatio):
                let info = await fetchInfo(accountId: accountId, messageId: message.id, client: client)
                if let descriptive = descriptiveHtmlName(info?.name) {
                    return htmlPreview(infoName: descriptive, spokenText: nil, bundle: bundle)
                }
                let spoken = await extractHtmlFirstLine(file: file, aspectRatio: aspectRatio)
                return htmlPreview(infoName: info?.name, spokenText: spoken, bundle: bundle)

            case .presenceV1, .botAvatarV1, .botConfigV1:
                return nil
            }
        }

        // 2. Polls and sticker packs/catalogs (use `get_webxdc_info`).
        let info = await fetchInfo(accountId: accountId, messageId: message.id, client: client)
        if PollSchema.isDiguesPoll(info) {
            if let json = await fetchStatusUpdates(accountId: accountId, messageId: message.id, client: client),
                let state = await decodePollState(json)
            {
                return pollPreview(state: state, infoDocument: info?.document, bundle: bundle)
            }
            return pollPreview(state: nil, infoDocument: info?.document, bundle: bundle)
        }

        if isStickerPackOrCatalog(fileName: message.fileName, infoName: info?.name) {
            return stickerWebxdcPreview(fileName: message.fileName, infoName: info?.name, bundle: bundle)
        }

        return nil
    }

    // MARK: - Pure formatters

    nonisolated static func preview(for snapshot: AskSnapshot, bundle: Bundle = .main) -> WebxdcNativePreview {
        let fallbackLabel =
            snapshot.kind == .approval
            ? String(localized: "webxdc.type.approval", defaultValue: "Approval", bundle: bundle)
            : String(localized: "Question", bundle: bundle)
        let title =
            firstLine(snapshot.title)
            ?? firstLine(snapshot.questions?.first?.prompt)
            ?? firstLine(snapshot.prompt)
            ?? fallbackLabel
        let symbol = snapshot.kind == .approval ? "checkmark.shield" : "questionmark.bubble"

        if snapshot.state == .open {
            if snapshot.isBatch, let count = snapshot.questions?.count, count > 1 {
                let text = String(localized: "\(title) (\(count) questions)", bundle: bundle)
                return WebxdcNativePreview(
                    symbol: symbol, rowText: text, plainText: text, accessibilityType: fallbackLabel,
                    activity: .waiting)
            }
            let plain =
                snapshot.kind == .approval
                ? String(localized: "Approval: \(title)", bundle: bundle)
                : title
            return WebxdcNativePreview(
                symbol: symbol, rowText: title, plainText: plain, accessibilityType: fallbackLabel,
                activity: .waiting)
        }

        let status: String =
            switch snapshot.state {
            case .open: ""
            case .answered: String(localized: "Answered", bundle: bundle)
            case .cancelled: String(localized: "Cancelled", bundle: bundle)
            case .expired: String(localized: "Expired", bundle: bundle)
            }
        let text = withState(title, status: status, bundle: bundle)
        return WebxdcNativePreview(symbol: symbol, rowText: text, plainText: text, accessibilityType: fallbackLabel)
    }

    nonisolated static func preview(for snapshot: AssistantTaskSnapshot, bundle: Bundle = .main) -> WebxdcNativePreview {
        let typeLabel = String(localized: "Task", bundle: bundle)
        let title = firstLine(snapshot.title) ?? typeLabel
        switch snapshot.state {
        case .running:
            return WebxdcNativePreview(
                symbol: "sparkles", rowText: title, plainText: title, accessibilityType: typeLabel,
                activity: .running)
        case .waiting:
            return WebxdcNativePreview(
                symbol: "sparkles", rowText: title, plainText: title, accessibilityType: typeLabel,
                activity: .waiting)
        case .done:
            let text = withState(
                title, status: String(localized: "webxdc.state.done", defaultValue: "Done", bundle: bundle), bundle: bundle)
            return WebxdcNativePreview(
                symbol: "checkmark.circle", rowText: text, plainText: text, accessibilityType: typeLabel)
        case .failed:
            let text = withState(title, status: String(localized: "Failed", bundle: bundle), bundle: bundle)
            return WebxdcNativePreview(
                symbol: "exclamationmark.circle", rowText: text, plainText: text, accessibilityType: typeLabel)
        case .stopped:
            let text = withState(title, status: String(localized: "Cancelled", bundle: bundle), bundle: bundle)
            return WebxdcNativePreview(
                symbol: "xmark.circle", rowText: text, plainText: text, accessibilityType: typeLabel)
        }
    }

    nonisolated static func preview(
        for snapshot: FormSnapshot, now: Date = Date(), bundle: Bundle = .main
    ) -> WebxdcNativePreview {
        let typeLabel = String(localized: "Form", bundle: bundle)
        let title = firstLine(snapshot.title) ?? firstLine(snapshot.prompt) ?? typeLabel
        let symbol = "list.bullet.clipboard"
        let isExpiredNow =
            snapshot.state == .open && (snapshot.expiresAt.map { Int(now.timeIntervalSince1970) >= $0 } ?? false)
        if snapshot.state == .open, !isExpiredNow {
            let plain = title == typeLabel ? typeLabel : String(localized: "Form: \(title)", bundle: bundle)
            return WebxdcNativePreview(
                symbol: symbol, rowText: title, plainText: plain, accessibilityType: typeLabel,
                activity: .waiting, expiresAt: snapshot.expiresAt)
        }
        let status: String =
            switch isExpiredNow ? .expired : snapshot.state {
            case .open: ""
            case .submitted: String(localized: "Submitted", bundle: bundle)
            case .cancelled: String(localized: "Cancelled", bundle: bundle)
            case .expired: String(localized: "Expired", bundle: bundle)
            }
        let text = withState(title, status: status, bundle: bundle)
        return WebxdcNativePreview(symbol: symbol, rowText: text, plainText: text, accessibilityType: typeLabel)
    }

    nonisolated static func preview(
        for snapshot: SecretSnapshot, now: Date = Date(), bundle: Bundle = .main
    ) -> WebxdcNativePreview {
        let typeLabel = String(localized: "Secret request", bundle: bundle)
        let label = firstLine(snapshot.title) ?? firstLine(snapshot.prompt) ?? typeLabel
        let symbol = "lock.shield"
        let isExpiredNow = snapshot.state == .open && Int(now.timeIntervalSince1970) >= snapshot.expiresAt
        if snapshot.state == .open, !isExpiredNow {
            let plain = label == typeLabel ? typeLabel : String(localized: "Secret request: \(label)", bundle: bundle)
            return WebxdcNativePreview(
                symbol: symbol, rowText: label, plainText: plain, accessibilityType: typeLabel,
                activity: .waiting, expiresAt: snapshot.expiresAt)
        }
        let status: String =
            switch isExpiredNow ? .expired : snapshot.state {
            case .open: ""
            case .received: String(localized: "webxdc.state.saved", defaultValue: "Saved", bundle: bundle)
            case .cancelled: String(localized: "webxdc.state.declined", defaultValue: "Declined", bundle: bundle)
            case .expired: String(localized: "Expired", bundle: bundle)
            }
        let text = withState(label, status: status, bundle: bundle)
        return WebxdcNativePreview(symbol: symbol, rowText: text, plainText: text, accessibilityType: typeLabel)
    }

    nonisolated static func pollPreview(
        state: PollState?, infoDocument: String?, bundle: Bundle = .main
    ) -> WebxdcNativePreview {
        let isQuiz = state?.isQuiz == true
        let typeLabel = isQuiz ? String(localized: "Quiz", bundle: bundle) : String(localized: "Poll", bundle: bundle)
        let question = firstLine(state?.question) ?? firstLine(infoDocument)
        guard let question else {
            return WebxdcNativePreview(
                symbol: "chart.bar", rowText: typeLabel, plainText: typeLabel, accessibilityType: typeLabel)
        }
        if state?.isClosed == true {
            let text = withState(question, status: String(localized: "Closed", bundle: bundle), bundle: bundle)
            let plain =
                isQuiz
                ? String(localized: "Quiz: \(text)", bundle: bundle)
                : String(localized: "Poll: \(text)", bundle: bundle)
            return WebxdcNativePreview(symbol: "chart.bar", rowText: text, plainText: plain, accessibilityType: typeLabel)
        }
        let plain =
            isQuiz
            ? String(localized: "Quiz: \(question)", bundle: bundle)
            : String(localized: "Poll: \(question)", bundle: bundle)
        return WebxdcNativePreview(symbol: "chart.bar", rowText: question, plainText: plain, accessibilityType: typeLabel)
    }

    nonisolated static func htmlPreview(
        infoName: String?, spokenText: String?, bundle: Bundle = .main
    ) -> WebxdcNativePreview {
        let typeLabel = String(localized: "Card", bundle: bundle)
        let title = descriptiveHtmlName(infoName) ?? firstLine(spokenText) ?? typeLabel
        return WebxdcNativePreview(
            symbol: "rectangle.on.rectangle", rowText: title, plainText: title, accessibilityType: typeLabel)
    }

    nonisolated static func fallbackPreview(
        for nativeType: WebxdcNativeType, info: WebxdcInfo?, bundle: Bundle = .main
    ) -> WebxdcNativePreview {
        let doc = firstLine(info?.document)
        switch nativeType {
        case .askV1:
            let typeLabel = String(localized: "Question", bundle: bundle)
            let text = doc ?? typeLabel
            return WebxdcNativePreview(
                symbol: "questionmark.bubble", rowText: text, plainText: text, accessibilityType: typeLabel)
        case .assistantTaskV1:
            let typeLabel = String(localized: "Task", bundle: bundle)
            let text = doc ?? typeLabel
            return WebxdcNativePreview(symbol: "sparkles", rowText: text, plainText: text, accessibilityType: typeLabel)
        case .formV1:
            let typeLabel = String(localized: "Form", bundle: bundle)
            let text = doc ?? typeLabel
            let plain = doc.map { String(localized: "Form: \($0)", bundle: bundle) } ?? typeLabel
            return WebxdcNativePreview(
                symbol: "list.bullet.clipboard", rowText: text, plainText: plain, accessibilityType: typeLabel)
        case .secretV1:
            let typeLabel = String(localized: "Secret request", bundle: bundle)
            let text = doc ?? typeLabel
            let plain = doc.map { String(localized: "Secret request: \($0)", bundle: bundle) } ?? typeLabel
            return WebxdcNativePreview(
                symbol: "lock.shield", rowText: text, plainText: plain, accessibilityType: typeLabel)
        case .htmlV1:
            return htmlPreview(infoName: info?.name, spokenText: nil, bundle: bundle)
        case .presenceV1, .botAvatarV1, .botConfigV1:
            let typeLabel = String(localized: "App", bundle: bundle)
            return WebxdcNativePreview(symbol: "app", rowText: typeLabel, plainText: typeLabel, accessibilityType: typeLabel)
        }
    }

    nonisolated static func isStickerPackOrCatalog(fileName: String?, infoName: String?) -> Bool {
        let lowerFile = fileName?.lowercased() ?? ""
        if lowerFile == "catalog.xdc" || lowerFile.hasSuffix(".catalog.xdc") || lowerFile.hasSuffix(".stickers.xdc")
            || (lowerFile.contains("sticker") && lowerFile.hasSuffix(".xdc"))
        {
            return true
        }
        let lowerName = infoName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return lowerName == "stickers" || lowerName == "sticker pack" || lowerName == "sticker catalog"
    }

    nonisolated static func stickerWebxdcPreview(
        fileName: String?, infoName: String?, bundle: Bundle = .main
    ) -> WebxdcNativePreview {
        let lowerFile = fileName?.lowercased() ?? ""
        let lowerName = infoName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isCatalog =
            lowerFile == "catalog.xdc" || lowerFile.hasSuffix(".catalog.xdc")
            || lowerFile.contains("catalog") || lowerFile.contains("shelf")
            || lowerName == "stickers" || lowerName == "sticker catalog"
        if isCatalog {
            let label = String(localized: "Stickers", bundle: bundle)
            return WebxdcNativePreview(
                symbol: "face.smiling", rowText: label, plainText: label, accessibilityType: label)
        }
        let typeLabel = String(localized: "Sticker pack", bundle: bundle)
        let packName = firstLine(infoName).flatMap { name in
            name.lowercased() == "sticker pack" ? nil : name
        }
        guard let packName else {
            return WebxdcNativePreview(
                symbol: "face.smiling", rowText: typeLabel, plainText: typeLabel, accessibilityType: typeLabel)
        }
        let plain = String(localized: "Sticker pack: \(packName)", bundle: bundle)
        return WebxdcNativePreview(
            symbol: "face.smiling", rowText: packName, plainText: plain, accessibilityType: typeLabel)
    }

    // MARK: - Helpers

    private nonisolated static func withState(_ title: String, status: String, bundle: Bundle) -> String {
        String(localized: "\(title) · \(status)", bundle: bundle)
    }

    private nonisolated static func descriptiveHtmlName(_ raw: String?) -> String? {
        guard let name = firstLine(raw) else { return nil }
        return genericHtmlNames.contains(name.lowercased()) ? nil : name
    }

    nonisolated static func firstLine(_ raw: String?, limit: Int = 120) -> String? {
        guard let raw else { return nil }
        for line in raw.split(whereSeparator: \.isNewline) {
            let collapsed = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !collapsed.isEmpty {
                return collapsed.count <= limit ? collapsed : String(collapsed.prefix(limit - 1)) + "…"
            }
        }
        return nil
    }

    private static func fetchInfo(accountId: Int, messageId: Int, client: any CoreClient) async -> WebxdcInfo? {
        if let cached = await MainActor.run(body: { WebxdcStore.shared.info(accountId: accountId, messageId: messageId) }) {
            return cached
        }
        return try? await client.request("get_webxdc_info", [accountId, messageId], as: WebxdcInfo.self)
    }

    private static func fetchStatusUpdates(accountId: Int, messageId: Int, client: any CoreClient) async -> String? {
        try? await client.request("get_webxdc_status_updates", [accountId, messageId, 0], as: String.self)
    }

    @concurrent private nonisolated static func decodeAskSnapshot(_ json: String) async -> AskSnapshot? {
        AskReducer.decodeAndReduce(json: json).snapshot
    }

    @concurrent private nonisolated static func decodeTaskSnapshot(_ json: String) async -> AssistantTaskSnapshot? {
        guard let data = json.data(using: .utf8),
            let updates = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        return AssistantTaskModel.reduce(updates).snapshot
    }

    @concurrent private nonisolated static func decodeFormSnapshot(_ json: String) async -> FormSnapshot? {
        guard let data = json.data(using: .utf8),
            let updates = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        return FormModel.reduce(updates).snapshot
    }

    @concurrent private nonisolated static func decodeSecretSnapshot(_ json: String) async -> SecretSnapshot? {
        SecretReducer.decodeAndReduceIncremental(json: json, initial: .empty, lastSerial: 0).state.snapshot
    }

    @concurrent private nonisolated static func decodePollState(_ json: String) async -> PollState? {
        PollReducer.reduce(PollReducer.decodeUpdates(from: json))
    }

    @concurrent private nonisolated static func extractHtmlFirstLine(file: String, aspectRatio: Double) async -> String? {
        guard let pkg = HtmlCardModel.loadPackage(fromFile: file, aspectRatio: aspectRatio) else { return nil }
        return firstLine(pkg.spokenText)
    }
}
