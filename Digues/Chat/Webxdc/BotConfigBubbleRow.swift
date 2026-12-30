import Chatmail
import SwiftUI

/// Native inline bubble for `webxdc-native` `bot-config` v1 cards, opening the native bot settings sheet.
struct BotConfigBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: BotConfigReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions
    @State private var showingSheet = false

    private var snapshot: BotConfigSnapshot? { state.snapshot }

    var body: some View {
        if let snapshot {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    BotHeaderAvatarView(
                        chat: actions.chatInfo(),
                        seed: actions.chatSeed(),
                        size: 28,
                        avatar: BotAvatarStore.shared.avatar(accountId: actions.accountId, chatId: message.chatId),
                        presence: nil
                    )

                    Text(snapshot.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.bubbles.incomingText)
                        .lineLimit(2)

                    Spacer(minLength: 0)
                }

                if let notice = snapshot.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(theme.bubbles.incomingSecondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if snapshot.state == .closed {
                    Text(String(localized: "Closed"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.bubbles.incomingSecondaryText)
                } else {
                    Button {
                        showingSheet = true
                    } label: {
                        Text(String(localized: "Open settings"))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.bubbles.incomingAccentText)
                    .controlSize(.small)
                }

                if showsMeta {
                    HStack {
                        Spacer(minLength: 0)
                        meta
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: min(maxWidth, 320), alignment: .leading)
            .sheet(isPresented: $showingSheet) {
                BotConfigSheet(
                    chat: actions.chatInfo(),
                    seed: actions.chatSeed(),
                    accountId: actions.accountId,
                    chatId: message.chatId,
                    messageId: message.id,
                    messages: { [] },
                    onRequestConfig: actions.requestBotConfig
                )
            }
        }
    }
}

/// Top-bar button that opens the bot's native settings sheet (discovering existing cards or requesting `/config`).
struct BotConfigHeaderButton: View {
    let chat: ChatInfo?
    let seed: ChatListItem?
    let accountId: Int
    let chatId: Int
    let tint: Color
    let messages: () -> [ChatMessage]
    let onRequestConfig: () async -> Bool
    @Binding var showingSheet: Bool

    var body: some View {
        Button {
            showingSheet = true
        } label: {
            Image(systemName: "gearshape")
                .foregroundStyle(tint)
        }
        .accessibilityLabel(String(localized: "Bot settings"))
        .sheet(isPresented: $showingSheet) {
            BotConfigSheet(
                chat: chat,
                seed: seed,
                accountId: accountId,
                chatId: chatId,
                messageId: nil,
                messages: messages,
                onRequestConfig: onRequestConfig
            )
        }
    }
}

// MARK: - Root Settings Sheet (Muse Profile Tabs + Grok Bot Routines)

enum BotConfigTab: String, CaseIterable, Identifiable {
    case identity
    case computer
    case routines
    case permissions
    case settings

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .identity: "sparkles"
        case .computer: "desktopcomputer"
        case .routines: "clock.arrow.circlepath"
        case .permissions: "checkmark.shield"
        case .settings: "gearshape"
        }
    }

    var title: String {
        switch self {
        case .identity: String(localized: "Identity")
        case .computer: String(localized: "Computer")
        case .routines: String(localized: "Routines")
        case .permissions: String(localized: "Permissions")
        case .settings: String(localized: "Settings")
        }
    }
}

struct BotConfigSheet: View {
    let chat: ChatInfo?
    let seed: ChatListItem?
    let accountId: Int
    let chatId: Int
    let messageId: Int?
    let store: BotConfigStore
    let messages: () -> [ChatMessage]
    let onRequestConfig: () async -> Bool

    private struct PendingRevokePermission: Identifiable {
        let id: String
        let label: String
        let isLegacySetting: Bool
        let messageId: Int
    }

    private enum ConfigRequestState: Equatable {
        case idle
        case requesting
        case timedOut
        case failed
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.diguesTheme) private var theme
    @State private var isDiscovering = true
    @State private var requestState: ConfigRequestState = .idle
    @State private var requestTimeoutTask: Task<Void, Never>?
    @State private var cachedSnapshot: BotConfigSnapshot?
    @State private var cachedMessageId: Int?
    @State private var overrideMessageId: Int?
    @State private var selectedTab: BotConfigTab
    @State private var pendingRevoke: PendingRevokePermission?
    @State private var copiedCommandId: String?
    @State private var copyClearTask: Task<Void, Never>?
    @State private var launchingTarget: ScreenTargetKind?
    @State private var launchedScreenMsgId: Int?
    @State private var launchingTerminal = false
    @State private var launchedTerminalMsgId: Int?
    @State private var launchError: String?

    init(
        chat: ChatInfo?,
        seed: ChatListItem?,
        accountId: Int,
        chatId: Int,
        messageId: Int?,
        initialTab: BotConfigTab = .identity,
        store: BotConfigStore = .shared,
        messages: @escaping () -> [ChatMessage],
        onRequestConfig: @escaping () async -> Bool
    ) {
        self.chat = chat
        self.seed = seed
        self.accountId = accountId
        self.chatId = chatId
        self.messageId = messageId
        self.store = store
        self.messages = messages
        self.onRequestConfig = onRequestConfig
        _selectedTab = State(initialValue: initialTab)
    }

    private var activeMessageId: Int? {
        overrideMessageId ?? messageId ?? store.latestMessageId(accountId: accountId, chatId: chatId)
    }

    private var liveReduced: BotConfigReducedState? {
        guard let activeMessageId else { return nil }
        return store.state(accountId: accountId, messageId: activeMessageId)
    }

    private var displayMessageId: Int? {
        activeMessageId ?? cachedMessageId
    }

    private var displaySnapshot: BotConfigSnapshot? {
        if let live = liveReduced?.snapshot { return live }
        if let cachedMessageId, let cachedLive = store.state(accountId: accountId, messageId: cachedMessageId)?.snapshot {
            return cachedLive
        }
        return cachedSnapshot
    }

    private var botDisplayName: String {
        if let name = chat?.name, !name.isEmpty { return name }
        if let name = seed?.name, !name.isEmpty { return name }
        if let title = displaySnapshot?.title {
            return fallbackDisplayName(from: title)
        }
        return String(localized: "Bot settings")
    }

    private func fallbackDisplayName(from title: String) -> String {
        let suffixes = [" settings", " Settings", " configuració", " Configuració"]
        for suffix in suffixes where title.hasSuffix(suffix) {
            let trimmed = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return title
    }

    private func activeModelLabel(in snapshot: BotConfigSnapshot) -> String? {
        for setting in snapshot.settings where setting.id == "model" {
            if case .select(let value, _, let optionLabels) = setting.value {
                return optionLabels[value] ?? value
            }
        }
        return nil
    }

    private func routineEnabled(_ routine: BotConfigRoutine, messageId: Int) -> Bool {
        if case .toggleRoutine(_, let id, let enabled) = store.pendingAction(
            accountId: accountId, messageId: messageId, target: "routine:\(routine.id)"),
            id == routine.id
        {
            return enabled
        }
        return routine.enabled
    }

    private func settingBool(_ setting: BotConfigSetting, fallback: Bool, messageId: Int) -> Bool {
        if case .setSettingBool(_, let id, let value) = store.pendingAction(
            accountId: accountId, messageId: messageId, target: "setting:\(setting.id)"),
            id == setting.id
        {
            return value
        }
        return fallback
    }

    private func settingString(_ setting: BotConfigSetting, fallback: String, messageId: Int) -> String {
        if case .setSettingString(_, let id, let value) = store.pendingAction(
            accountId: accountId, messageId: messageId, target: "setting:\(setting.id)"),
            id == setting.id
        {
            return value
        }
        return fallback
    }

    private func regularSettings(in snapshot: BotConfigSnapshot) -> [BotConfigSetting] {
        snapshot.settings.filter { !$0.id.hasPrefix("allow_") }
    }

    private func allPermissions(in snapshot: BotConfigSnapshot) -> [(
        id: String, label: String, grantedAt: String?, isLegacy: Bool
    )] {
        var result: [(id: String, label: String, grantedAt: String?, isLegacy: Bool)] = snapshot.permissions.map {
            ($0.id, $0.label, $0.grantedAt, false)
        }
        var seen = Set(result.map(\.id))
        for setting in snapshot.settings where setting.id.hasPrefix("allow_") {
            guard case .toggle(true) = setting.value, seen.insert(setting.id).inserted else { continue }
            let cleanLabel =
                setting.label.hasPrefix("Allow: ")
                ? String(setting.label.dropFirst("Allow: ".count))
                : setting.label
            result.append((setting.id, cleanLabel, nil, true))
        }
        return result
    }

    var body: some View {
        NavigationStack {
            Group {
                if let msgId = displayMessageId, let snapshot = displaySnapshot {
                    if snapshot.state == .closed {
                        closedCardView
                    } else {
                        settingsList(snapshot: snapshot, messageId: msgId)
                    }
                } else if isDiscovering {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.list.blocksBackground)
                } else {
                    requestConfigView
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close"), systemImage: "xmark", role: .close) {
                        dismiss()
                    }
                }
                if let msgId = displayMessageId, displaySnapshot?.state == .open {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task {
                                await store.forceReload(accountId: accountId, chatId: chatId, messageId: msgId)
                                if messageId == nil {
                                    _ = await store.discoverLatest(
                                        in: messages(), accountId: accountId, chatId: chatId)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel(String(localized: "Refresh"))
                    }
                }
            }
            .task {
                if let messageId {
                    isDiscovering = false
                    await store.load(accountId: accountId, chatId: chatId, messageId: messageId)
                    return
                }
                isDiscovering = true
                _ = await store.discoverLatest(in: messages(), accountId: accountId, chatId: chatId)
                guard !Task.isCancelled else { return }
                isDiscovering = false
            }
            .onChange(of: liveReduced?.snapshot, initial: true) { _, next in
                if let next, let activeMessageId {
                    cachedSnapshot = next
                    cachedMessageId = activeMessageId
                    if next.state == .open {
                        requestTimeoutTask?.cancel()
                        requestState = .idle
                    }
                }
            }
            .onDisappear {
                requestTimeoutTask?.cancel()
                copyClearTask?.cancel()
            }
        }
    }

    // MARK: - Muse Profile & Tabbed Content

    @ViewBuilder
    private func settingsList(snapshot: BotConfigSnapshot, messageId: Int) -> some View {
        let revokePresentedBinding = Binding<Bool>(
            get: { pendingRevoke != nil },
            set: { if !$0 { pendingRevoke = nil } }
        )

        ScrollView {
            VStack(spacing: 20) {
                profileHeader(snapshot: snapshot)
                iconTabBar

                VStack(alignment: .leading, spacing: 14) {
                    Text(selectedTab.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(theme.list.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    switch selectedTab {
                    case .identity:
                        identitySection(snapshot: snapshot, messageId: messageId)
                    case .computer:
                        computerSection()
                    case .routines:
                        routinesSection(snapshot: snapshot, messageId: messageId)
                    case .permissions:
                        permissionsSection(snapshot: snapshot, messageId: messageId)
                    case .settings:
                        settingsSection(snapshot: snapshot, messageId: messageId)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
        .background(theme.list.blocksBackground)
        .refreshable {
            await store.forceReload(accountId: accountId, chatId: chatId, messageId: messageId)
            if self.messageId == nil {
                _ = await store.discoverLatest(in: messages(), accountId: accountId, chatId: chatId)
            }
        }
        .confirmationDialog(
            pendingRevoke.map { String(localized: "Revoke \($0.label)?") } ?? "",
            isPresented: revokePresentedBinding,
            titleVisibility: .visible,
            presenting: pendingRevoke
        ) { item in
            Button(String(localized: "Revoke"), role: .destructive) {
                confirmRevoke(item)
            }
        } message: { _ in
            Text(String(localized: "Next time, the bot will ask for approval again."))
        }
        #if os(iOS)
            .fullScreenCover(
                isPresented: Binding(
                    get: { launchedScreenMsgId != nil },
                    set: { if !$0 { launchedScreenMsgId = nil } }
                )
            ) {
                if let msgId = launchedScreenMsgId {
                    ScreenViewerPresenter(
                        accountId: accountId,
                        messageId: msgId,
                        initialMode: .control,
                        onDismiss: { launchedScreenMsgId = nil }
                    )
                    .ignoresSafeArea()
                }
            }
            .fullScreenCover(
                isPresented: Binding(
                    get: { launchedTerminalMsgId != nil },
                    set: { if !$0 { launchedTerminalMsgId = nil } }
                )
            ) {
                if let msgId = launchedTerminalMsgId {
                    TerminalViewerPresenter(
                        accountId: accountId,
                        messageId: msgId,
                        initialMode: .control,
                        onDismiss: { launchedTerminalMsgId = nil }
                    )
                    .ignoresSafeArea()
                }
            }
        #endif
    }

    @ViewBuilder
    private func computerSection() -> some View {
        VStack(spacing: 12) {
            computerActionCard(
                icon: "desktopcomputer",
                title: String(localized: "Bot desktop"),
                subtitle: String(localized: "View or control the bot's virtual desktop"),
                buttonTitle: launchingTarget == .desktop
                    ? String(localized: "Opening desktop…")
                    : String(localized: "Open desktop"),
                targetKind: .desktop,
                command: "/desktop"
            )
            computerActionCard(
                icon: "globe",
                title: String(localized: "Live browser"),
                subtitle: String(localized: "Watch or take control of the bot's browser"),
                buttonTitle: launchingTarget == .browserTab
                    ? String(localized: "Opening browser…")
                    : String(localized: "Open browser"),
                targetKind: .browserTab,
                command: "/browser"
            )
            terminalActionCard()
            if let launchError {
                Text(launchError)
                    .font(DiguesTypography.listSectionFooter)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func computerActionCard(
        icon: String,
        title: String,
        subtitle: String,
        buttonTitle: String,
        targetKind: ScreenTargetKind,
        command: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(theme.list.primaryText)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(theme.list.secondaryText)
                }
                Spacer(minLength: 0)
            }
            Button {
                guard launchingTarget == nil else { return }
                launchingTarget = targetKind
                launchError = nil
                Task {
                    let msgId = await ScreenStore.shared.requestSession(
                        command: command,
                        targetKind: targetKind,
                        accountId: accountId,
                        chatId: chatId
                    )
                    launchingTarget = nil
                    if let msgId {
                        launchedScreenMsgId = msgId
                    } else {
                        launchError = String(localized: "The bot did not respond with a screen session.")
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if launchingTarget == targetKind {
                        ProgressView().tint(.white)
                    }
                    Text(buttonTitle)
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(.white)
                .background(theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(launchingTarget != nil || launchingTerminal)
        }
        .padding(16)
        .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func launchTerminal() {
        guard launchingTarget == nil, !launchingTerminal else { return }
        launchingTerminal = true
        launchError = nil
        let targetAccountId = accountId
        let targetChatId = chatId
        Task {
            let msgId = await TerminalStore.shared.requestSession(
                command: "/terminal",
                accountId: targetAccountId,
                chatId: targetChatId
            )
            launchingTerminal = false
            if let msgId {
                launchedTerminalMsgId = msgId
            } else {
                launchError = String(localized: "The bot did not respond with a terminal session.")
            }
        }
    }

    private func terminalActionCard() -> some View {
        let buttonTitle =
            launchingTerminal
            ? String(localized: "Opening terminal…")
            : String(localized: "Open terminal")
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "apple.terminal")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Terminal"))
                        .font(.headline)
                        .foregroundStyle(theme.list.primaryText)
                    Text(String(localized: "Open an interactive shell in the bot's workspace"))
                        .font(.subheadline)
                        .foregroundStyle(theme.list.secondaryText)
                }
                Spacer(minLength: 0)
            }
            Button(action: launchTerminal) {
                HStack(spacing: 8) {
                    if launchingTerminal {
                        ProgressView().tint(.white)
                    }
                    Text(buttonTitle)
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(.white)
                .background(theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(launchingTarget != nil || launchingTerminal)
        }
        .padding(16)
        .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func profileHeader(snapshot: BotConfigSnapshot) -> some View {
        VStack(spacing: 8) {
            BotHeaderAvatarView(
                chat: chat,
                seed: seed,
                size: 88,
                avatar: BotAvatarStore.shared.avatar(accountId: accountId, chatId: chatId),
                presence: PresenceStore.shared.active(accountId: accountId, chatId: chatId),
                elevated: true
            )

            Text(verbatim: botDisplayName)
                .font(.title.weight(.bold))
                .foregroundStyle(theme.list.primaryText)
                .multilineTextAlignment(.center)

            if let model = activeModelLabel(in: snapshot) {
                Text(verbatim: model)
                    .font(DiguesTypography.listSectionFooter)
                    .foregroundStyle(theme.list.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var iconTabBar: some View {
        HStack(spacing: 4) {
            ForEach(BotConfigTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    if reduceMotion {
                        selectedTab = tab
                    } else {
                        withAnimation(.snappy(duration: 0.22)) {
                            selectedTab = tab
                        }
                    }
                } label: {
                    Image(systemName: tab.symbolName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isSelected ? theme.list.primaryText : theme.list.secondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(
                                        colorScheme == .dark
                                            ? Color.white.opacity(0.14)
                                            : Color.black.opacity(0.08)
                                    )
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(theme.list.blockCardBackground, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), lineWidth: 1)
        }
    }

    // MARK: - Tab 1: Identity (Muse Cards)

    @ViewBuilder
    private func identitySection(snapshot: BotConfigSnapshot, messageId: Int) -> some View {
        if snapshot.documents.isEmpty {
            emptyStateCard(
                icon: "sparkles",
                title: String(localized: "No documents shared"),
                subtitle: String(localized: "This bot has not shared personality or memory files.")
            )
        } else {
            let soulDoc = snapshot.documents.first(where: { $0.id == "soul" })
            let memoryDoc = snapshot.documents.first(where: { $0.id == "memory" })
            let otherDocs = snapshot.documents.filter { $0.id != "soul" && $0.id != "memory" }

            VStack(spacing: 12) {
                if soulDoc != nil || memoryDoc != nil {
                    HStack(spacing: 12) {
                        if let soulDoc {
                            documentCardLink(
                                doc: soulDoc,
                                messageId: messageId,
                                title: "SOUL",
                                subtitle: String(localized: "Personality"),
                                symbol: "heart.fill",
                                colors: [
                                    Color(red: 0.39, green: 0.21, blue: 0.67),
                                    Color(red: 0.57, green: 0.36, blue: 0.78),
                                ],
                                minHeight: 132
                            )
                        }
                        if let memoryDoc {
                            documentCardLink(
                                doc: memoryDoc,
                                messageId: messageId,
                                title: "MEMORY",
                                subtitle: String(localized: "What it remembers"),
                                symbol: "bubble.left.fill",
                                colors: [
                                    Color(red: 0.29, green: 0.44, blue: 0.16),
                                    Color(red: 0.48, green: 0.53, blue: 0.15),
                                ],
                                minHeight: 132
                            )
                        }
                    }
                }
                ForEach(otherDocs) { doc in
                    let isRules = doc.id == "rules"
                    documentCardLink(
                        doc: doc,
                        messageId: messageId,
                        title: isRules ? "RULES" : doc.name.replacingOccurrences(of: ".md", with: "").uppercased(),
                        subtitle: isRules ? String(localized: "Limits & behavior") : doc.name,
                        symbol: isRules ? "list.bullet.rectangle.fill" : "doc.text.fill",
                        colors: [
                            Color(red: 0.14, green: 0.34, blue: 0.70),
                            Color(red: 0.23, green: 0.52, blue: 0.78),
                        ],
                        minHeight: 96
                    )
                }
            }
        }
    }

    private func documentCardLink(
        doc: BotConfigDocument,
        messageId: Int,
        title: String,
        subtitle: String,
        symbol: String,
        colors: [Color],
        minHeight: CGFloat
    ) -> some View {
        let target = "doc:\(doc.id)"
        let pending = store.isPending(accountId: accountId, messageId: messageId, target: target)
        let preview = BotConfigFormatting.documentPreview(doc.content)

        return NavigationLink {
            BotConfigDocumentView(
                accountId: accountId,
                messageId: messageId,
                documentId: doc.id
            )
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(.title3.weight(.heavy))
                        .fontDesign(.rounded)
                        .foregroundStyle(.white)
                    if !doc.editable {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .accessibilityLabel(String(localized: "Read only"))
                    }
                    Spacer(minLength: 0)
                    if pending {
                        ProgressView().tint(.white).controlSize(.small)
                    }
                }
                Text(subtitle)
                    .font(.caption2.monospaced().weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(alignment: .bottom, spacing: 8) {
                    if let preview {
                        Text(verbatim: preview)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 20)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Routines (Grok Bot Row + Inline Toggle)

    @ViewBuilder
    private func routinesSection(snapshot: BotConfigSnapshot, messageId: Int) -> some View {
        if snapshot.routines.isEmpty {
            emptyStateCard(
                icon: "clock",
                title: String(localized: "No routines yet"),
                subtitle: String(localized: "Ask the bot in chat to create a routine.")
            )
        } else {
            VStack(spacing: 0) {
                ForEach(Array(snapshot.routines.enumerated()), id: \.element.id) { idx, routine in
                    if idx > 0 {
                        Divider().padding(.leading, 16)
                    }
                    let target = "routine:\(routine.id)"
                    let pending = store.isPending(accountId: accountId, messageId: messageId, target: target)
                    let rowError = store.error(accountId: accountId, messageId: messageId, target: target)
                    let enabled = routineEnabled(routine, messageId: messageId)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            NavigationLink {
                                BotConfigRoutineDetailView(
                                    accountId: accountId,
                                    messageId: messageId,
                                    routineId: routine.id
                                )
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(routine.label)
                                            .font(DiguesTypography.listRowTitle)
                                            .foregroundStyle(theme.list.primaryText)
                                            .lineLimit(2)
                                        if let summary = routine.summary {
                                            Text(summary)
                                                .font(DiguesTypography.listSectionFooter)
                                                .foregroundStyle(theme.list.secondaryText)
                                                .lineLimit(1)
                                        }
                                        routineSubtitle(routine: routine, enabled: enabled)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(theme.list.secondaryText.opacity(0.6))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if pending {
                                ProgressView().controlSize(.small)
                            }
                            Toggle(
                                routine.label,
                                isOn: Binding(
                                    get: { enabled },
                                    set: { nextValue in
                                        toggleRoutine(
                                            routine, enabled: nextValue, seq: snapshot.seq, messageId: messageId)
                                    }
                                )
                            )
                            .labelsHidden()
                            .tint(theme.list.switchOn)
                            .disabled(pending)
                        }

                        if let rowError {
                            Text(rowError)
                                .font(.caption)
                                .foregroundStyle(theme.list.destructive)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    // MARK: - Tab 3: Permissions (Muse Approvals)

    @ViewBuilder
    private func permissionsSection(snapshot: BotConfigSnapshot, messageId: Int) -> some View {
        let perms = allPermissions(in: snapshot)
        if perms.isEmpty {
            emptyStateCard(
                icon: "checkmark.shield",
                title: String(localized: "No permanent permissions"),
                subtitle: String(localized: "Permissions appear here when you tap Always allow on an approval card.")
            )
        } else {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 0) {
                    ForEach(Array(perms.enumerated()), id: \.element.id) { idx, perm in
                        if idx > 0 {
                            Divider().padding(.leading, 16)
                        }
                        let target = perm.isLegacy ? "setting:\(perm.id)" : "perm:\(perm.id)"
                        let pending = store.isPending(accountId: accountId, messageId: messageId, target: target)
                        let rowError = store.error(accountId: accountId, messageId: messageId, target: target)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(perm.label)
                                        .font(DiguesTypography.listRowTitle)
                                        .foregroundStyle(theme.list.primaryText)
                                        .lineLimit(2)
                                    if let grantedAt = perm.grantedAt, let date = BotConfigFormatting.parseISO(grantedAt) {
                                        Text(BotConfigFormatting.shortDate(date))
                                            .font(.caption)
                                            .foregroundStyle(theme.list.secondaryText)
                                    }
                                }
                                Spacer(minLength: 8)
                                if pending {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button(String(localized: "Revoke"), role: .destructive) {
                                        pendingRevoke = PendingRevokePermission(
                                            id: perm.id, label: perm.label, isLegacySetting: perm.isLegacy,
                                            messageId: messageId)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            if let rowError {
                                Text(rowError)
                                    .font(.caption)
                                    .foregroundStyle(theme.list.destructive)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
                .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16))

                Text(String(localized: "Actions this bot can run without asking for approval each time."))
                    .font(.footnote)
                    .foregroundStyle(theme.list.secondaryText)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Tab 4: Settings & Commands

    @ViewBuilder
    private func settingsSection(snapshot: BotConfigSnapshot, messageId: Int) -> some View {
        let items = regularSettings(in: snapshot)
        VStack(alignment: .leading, spacing: 16) {
            if items.isEmpty && snapshot.commands.isEmpty {
                emptyStateCard(
                    icon: "gearshape",
                    title: String(localized: "No settings available"),
                    subtitle: String(localized: "This bot has no configurable settings.")
                )
            } else {
                if !items.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, setting in
                            if idx > 0 {
                                Divider().padding(.leading, 16)
                            }
                            settingRow(setting: setting, seq: snapshot.seq, messageId: messageId)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                        }
                    }
                    .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16))
                }

                if !snapshot.commands.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "Commands"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.list.secondaryText)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(snapshot.commands.enumerated()), id: \.element.id) { idx, cmd in
                                if idx > 0 {
                                    Divider().padding(.leading, 16)
                                }
                                commandRow(cmd: cmd)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                            }
                        }
                        .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
        }
    }

    private func emptyStateCard(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(theme.list.secondaryText)
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.list.primaryText)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(theme.list.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .background(theme.list.blockCardBackground, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func routineSubtitle(routine: BotConfigRoutine, enabled: Bool) -> some View {
        if !enabled && (routine.failStreak ?? 0) >= 5 {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(String(localized: "Paused after repeated errors"))
            }
            .font(DiguesTypography.listSectionFooter)
            .foregroundStyle(theme.list.destructive)
        } else if !enabled {
            HStack(spacing: 4) {
                Image(systemName: "pause.circle")
                Text(String(localized: "Paused"))
            }
            .font(DiguesTypography.listSectionFooter)
            .foregroundStyle(theme.list.secondaryText)
        } else if let text = BotConfigFormatting.scheduleLabel(for: routine) {
            Text(text)
                .font(DiguesTypography.listSectionFooter)
                .foregroundStyle(theme.list.secondaryText)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func settingRow(setting: BotConfigSetting, seq: Int, messageId: Int) -> some View {
        let target = "setting:\(setting.id)"
        let pending = store.isPending(accountId: accountId, messageId: messageId, target: target)
        let rowError = store.error(accountId: accountId, messageId: messageId, target: target)

        VStack(alignment: .leading, spacing: 6) {
            switch setting.value {
            case .toggle(let current):
                HStack {
                    Toggle(
                        isOn: Binding(
                            get: { settingBool(setting, fallback: current, messageId: messageId) },
                            set: { nextValue in
                                Task {
                                    await store.sendAction(
                                        .setSettingBool(seq: seq, id: setting.id, value: nextValue),
                                        summary: String(localized: "Updated \(setting.label)"),
                                        accountId: accountId,
                                        messageId: messageId
                                    )
                                }
                            }
                        )
                    ) {
                        Text(setting.label)
                            .font(DiguesTypography.listRowTitle)
                            .foregroundStyle(theme.list.primaryText)
                    }
                    .tint(theme.list.switchOn)
                    .disabled(pending)

                    if pending {
                        ProgressView().controlSize(.small)
                    }
                }

            case .select(let current, let options, let optionLabels):
                let selectedValue = settingString(setting, fallback: current, messageId: messageId)
                let selectedLabel = optionLabels[selectedValue] ?? selectedValue
                Menu {
                    Picker(
                        setting.label,
                        selection: Binding(
                            get: { selectedValue },
                            set: { nextValue in
                                Task {
                                    await store.sendAction(
                                        .setSettingString(seq: seq, id: setting.id, value: nextValue),
                                        summary: String(localized: "Updated \(setting.label)"),
                                        accountId: accountId,
                                        messageId: messageId
                                    )
                                }
                            }
                        )
                    ) {
                        ForEach(options, id: \.self) { opt in
                            Text(verbatim: optionLabels[opt] ?? opt).tag(opt)
                        }
                    }
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Text(setting.label)
                            .font(DiguesTypography.listRowTitle)
                            .foregroundStyle(theme.list.primaryText)
                            .lineLimit(1)
                            .layoutPriority(1)
                        Spacer(minLength: 8)
                        if pending {
                            ProgressView().controlSize(.small)
                        }
                        HStack(spacing: 5) {
                            Text(verbatim: selectedLabel)
                                .font(DiguesTypography.listRowTitle)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(theme.accent)
                    }
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(pending)
                .accessibilityLabel(setting.label)
                .accessibilityValue(selectedLabel)
            }

            if let rowError {
                HStack {
                    Text(rowError)
                        .font(.caption)
                        .foregroundStyle(theme.list.destructive)
                    Spacer()
                    Button(String(localized: "Dismiss")) {
                        store.clearError(accountId: accountId, messageId: messageId, target: target)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accent)
                }
            }
        }
    }

    @ViewBuilder
    private func commandRow(cmd: BotConfigCommand) -> some View {
        let isCopied = copiedCommandId == cmd.id
        Button {
            let textToCopy = cmd.args != nil ? "/\(cmd.name) " : "/\(cmd.name)"
            UIPasteboard.general.string = textToCopy
            DiguesHaptics.tap()
            copiedCommandId = cmd.id
            copyClearTask?.cancel()
            copyClearTask = Task {
                do {
                    try await Task.sleep(for: .seconds(1.5))
                } catch {
                    return
                }
                if copiedCommandId == cmd.id {
                    copiedCommandId = nil
                }
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: "/\(cmd.name)")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(theme.list.primaryText)
                        if let args = cmd.args {
                            Text(verbatim: args)
                                .font(.caption.monospaced())
                                .foregroundStyle(theme.list.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    if !cmd.description.isEmpty {
                        Text(cmd.description)
                            .font(DiguesTypography.listSectionFooter)
                            .foregroundStyle(theme.list.secondaryText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if isCopied {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                        Text(String(localized: "Copied"))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.accent)
                } else {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(theme.list.secondaryText)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(String(localized: "Copies command"))
    }

    // MARK: - Empty & Closed States

    private var closedCardView: some View {
        ContentUnavailableView {
            Label(String(localized: "These settings are out of date"), systemImage: "clock.arrow.circlepath")
        } description: {
            Text(String(localized: "Request the latest settings from this bot."))
        } actions: {
            requestConfigActionButton(title: String(localized: "Get latest settings"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.list.blocksBackground)
    }

    private var requestConfigView: some View {
        ContentUnavailableView {
            switch requestState {
            case .requesting:
                ProgressView()
                    .controlSize(.large)
            case .timedOut, .failed:
                Label(String(localized: "The bot didn't respond"), systemImage: "exclamationmark.triangle")
            case .idle:
                Label(String(localized: "No settings loaded yet"), systemImage: "gearshape")
            }
        } description: {
            switch requestState {
            case .requesting:
                Text(String(localized: "Asking the bot for its settings…"))
            case .timedOut:
                Text(String(localized: "Check that the bot is online and try again."))
            case .failed:
                Text(String(localized: "Couldn't send the request to this chat."))
            case .idle:
                Text(String(localized: "Request the bot's current settings to view or edit them here."))
            }
        } actions: {
            if requestState != .requesting {
                requestConfigActionButton(
                    title: requestState == .idle
                        ? String(localized: "Get settings")
                        : String(localized: "Try again")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.list.blocksBackground)
    }

    @ViewBuilder
    private func requestConfigActionButton(title: String) -> some View {
        Button(title) {
            requestFreshSettings()
        }
        .buttonStyle(.borderedProminent)
        .disabled(requestState == .requesting)
    }

    private func requestFreshSettings() {
        guard requestState != .requesting else { return }
        requestTimeoutTask?.cancel()
        requestState = .requesting
        requestTimeoutTask = Task {
            let sent = await onRequestConfig()
            guard !Task.isCancelled else { return }
            if !sent {
                requestState = .failed
                return
            }
            do {
                try await Task.sleep(for: .seconds(20))
            } catch {
                return
            }
            if requestState == .requesting {
                if let discovered = await store.discoverLatest(
                    in: messages(), accountId: accountId, chatId: chatId)
                {
                    overrideMessageId = discovered
                }
                if displaySnapshot?.state != .open {
                    requestState = .timedOut
                } else {
                    requestState = .idle
                }
            }
        }
    }

    // MARK: - Actions

    private func toggleRoutine(_ routine: BotConfigRoutine, enabled: Bool, seq: Int, messageId: Int) {
        Task {
            await store.sendAction(
                .toggleRoutine(seq: seq, id: routine.id, enabled: enabled),
                summary: enabled
                    ? String(localized: "Enabled \(routine.label)")
                    : String(localized: "Paused \(routine.label)"),
                accountId: accountId,
                messageId: messageId
            )
        }
    }

    private func confirmRevoke(_ item: PendingRevokePermission) {
        guard let snap = store.state(accountId: accountId, messageId: item.messageId)?.snapshot,
            snap.state == .open
        else { return }
        Task {
            if item.isLegacySetting {
                await store.sendAction(
                    .setSettingBool(seq: snap.seq, id: item.id, value: false),
                    summary: String(localized: "Revoked \(item.label)"),
                    accountId: accountId,
                    messageId: item.messageId
                )
            } else {
                await store.sendAction(
                    .revokePermission(seq: snap.seq, id: item.id),
                    summary: String(localized: "Revoked \(item.label)"),
                    accountId: accountId,
                    messageId: item.messageId
                )
            }
        }
    }
}

// MARK: - Document Reader & Editor (Pushed)

private struct BotConfigDocumentView: View {
    let accountId: Int
    let messageId: Int
    let documentId: String

    private struct SaveAttempt: Equatable {
        let sentSeq: Int
        let baseRev: String
        let submittedContent: String
    }

    @Environment(\.diguesTheme) private var theme
    @State private var isEditing = false
    @State private var draft = ""
    @State private var baseRev = ""
    @State private var initialContent = ""
    @State private var saveAttempt: SaveAttempt?
    @State private var saveError: String?
    @State private var showingDiscardConfirm = false
    @State private var showingUseBotVersionConfirm = false

    private var store: BotConfigStore { BotConfigStore.shared }
    private var targetKey: String { "doc:\(documentId)" }

    private var snapshot: BotConfigSnapshot? {
        store.state(accountId: accountId, messageId: messageId)?.snapshot
    }

    private var document: BotConfigDocument? {
        snapshot?.documents.first(where: { $0.id == documentId })
    }

    private var isSaving: Bool { saveAttempt != nil }
    private var isDirty: Bool { isEditing && draft != initialContent }

    private var normalizedDraft: String {
        draft.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private var scalarCount: Int { normalizedDraft.unicodeScalars.count }

    private var encodedByteCount: Int {
        guard let snapshot else { return normalizedDraft.utf8.count }
        let title = document?.name ?? documentId
        return BotConfigReducer.encodedActionByteCount(
            .updateDocument(seq: snapshot.seq, id: documentId, baseRev: baseRev, content: normalizedDraft),
            summary: String(localized: "Updated \(title)"),
            snapshot: snapshot
        ) ?? normalizedDraft.utf8.count
    }

    private var isOverLimit: Bool {
        scalarCount > BotConfigReducer.maxDocContentCodePoints || encodedByteCount > BotConfigReducer.maxUpdateBytes
    }

    private var showLimitCounter: Bool {
        scalarCount >= Int(Double(BotConfigReducer.maxDocContentCodePoints) * 0.8)
            || encodedByteCount >= Int(Double(BotConfigReducer.maxUpdateBytes) * 0.8)
    }

    private var canSave: Bool {
        guard isEditing, !isSaving, let snapshot, snapshot.state == .open, !isOverLimit else { return false }
        return draft != initialContent
    }

    var body: some View {
        Group {
            if let doc = document, let snapshot {
                if isEditing {
                    editorContent(doc: doc, snapshot: snapshot)
                } else {
                    readerContent(doc: doc)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.list.blocksBackground)
            }
        }
        .navigationTitle(document.map { BotConfigFormatting.documentTitle(for: $0) } ?? String(localized: "Document"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isEditing)
        .interactiveDismissDisabled(isDirty || isSaving)
        .toolbar {
            if isEditing {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        if isDirty {
                            showingDiscardConfirm = true
                        } else {
                            exitEditing()
                        }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(String(localized: "Save")) {
                            submitSave(doc: document, snapshot: snapshot)
                        }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                    }
                }
            } else if let doc = document, doc.editable, snapshot?.state == .open {
                ToolbarItem(placement: .primaryAction) {
                    Button(String(localized: "Edit")) {
                        draft = doc.content
                        initialContent = doc.content
                        baseRev = doc.rev
                        saveError = nil
                        isEditing = true
                    }
                }
            }
        }
        .onChange(of: snapshot?.seq ?? 0) { _, newSeq in
            guard let attempt = saveAttempt, newSeq > attempt.sentSeq, let doc = document, let snapshot else { return }
            saveAttempt = nil
            let normalizedReturned = doc.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let notice = snapshot.notice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let looksLikeFailure = BotConfigFormatting.noticeIndicatesError(notice)
            let contentMatches = normalizedReturned == attempt.submittedContent
            let revAdvancedAsSaved =
                doc.rev != attempt.baseRev && notice.lowercased().hasPrefix("saved ") && !looksLikeFailure

            if contentMatches || revAdvancedAsSaved {
                DiguesHaptics.tap()
                exitEditing()
            } else {
                saveError = notice.isEmpty ? String(localized: "Could not save document.") : notice
            }
        }
        .onChange(of: store.error(accountId: accountId, messageId: messageId, target: targetKey)) { _, nextError in
            guard let nextError, saveAttempt != nil else { return }
            saveAttempt = nil
            saveError = nextError
        }
        .confirmationDialog(
            String(localized: "Discard changes?"),
            isPresented: $showingDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Discard changes"), role: .destructive) {
                exitEditing()
            }
        }
        .confirmationDialog(
            String(localized: "Replace your edits with the bot's version?"),
            isPresented: $showingUseBotVersionConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Use bot's version"), role: .destructive) {
                if let doc = document {
                    draft = doc.content
                    initialContent = doc.content
                    baseRev = doc.rev
                    saveError = nil
                }
            }
        }
    }

    @ViewBuilder
    private func readerContent(doc: BotConfigDocument) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(BotConfigFormatting.documentDescription(for: doc))
                    .font(DiguesTypography.listSectionFooter)
                    .foregroundStyle(theme.list.secondaryText)

                if doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(String(localized: "Empty document."))
                        .font(.body)
                        .foregroundStyle(theme.list.secondaryText)
                } else {
                    Text(BotConfigFormatting.renderedMarkdown(doc.content))
                        .font(.body)
                        .foregroundStyle(theme.list.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(20)
        }
        .background(theme.list.blocksBackground)
    }

    @ViewBuilder
    private func editorContent(doc: BotConfigDocument, snapshot: BotConfigSnapshot) -> some View {
        VStack(spacing: 0) {
            if let saveError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(saveError)
                        .font(.footnote)
                        .foregroundStyle(theme.list.destructive)
                    HStack(spacing: 12) {
                        Button(String(localized: "Keep my version")) {
                            baseRev = doc.rev
                            submitSave(doc: doc, snapshot: snapshot)
                        }
                        .font(.footnote.weight(.semibold))
                        .disabled(isSaving || isOverLimit)

                        Button(String(localized: "Use bot's version")) {
                            showingUseBotVersionConfirm = true
                        }
                        .font(.footnote)
                        .foregroundStyle(theme.list.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(theme.list.destructive.opacity(0.1))
            }

            TextEditor(text: $draft)
                .font(.body)
                .scrollContentBackground(.hidden)
                .background(theme.list.blocksBackground)
                .disabled(isSaving)
                .padding(.horizontal, 12)

            if showLimitCounter {
                HStack {
                    if encodedByteCount > BotConfigReducer.maxUpdateBytes {
                        Text(String(localized: "Text is too large to send."))
                            .font(.caption)
                            .foregroundStyle(theme.list.destructive)
                    } else {
                        Text(String(localized: "\(scalarCount) of \(BotConfigReducer.maxDocContentCodePoints) characters"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isOverLimit ? theme.list.destructive : theme.list.secondaryText)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.list.blockCardBackground)
            }
        }
        .background(theme.list.blocksBackground)
    }

    private func submitSave(doc: BotConfigDocument?, snapshot: BotConfigSnapshot?) {
        guard let doc, let snapshot else { return }
        saveError = nil
        store.clearError(accountId: accountId, messageId: messageId, target: targetKey)
        let contentToSend = normalizedDraft
        let revToSend = baseRev
        let seq = snapshot.seq
        saveAttempt = SaveAttempt(sentSeq: seq, baseRev: revToSend, submittedContent: contentToSend)

        Task {
            let ok = await store.sendAction(
                .updateDocument(seq: seq, id: doc.id, baseRev: revToSend, content: contentToSend),
                summary: String(localized: "Updated \(doc.name)"),
                accountId: accountId,
                messageId: messageId
            )
            if !ok {
                saveAttempt = nil
                saveError =
                    store.error(accountId: accountId, messageId: messageId, target: targetKey)
                    ?? String(localized: "Could not save document.")
            }
        }
    }

    private func exitEditing() {
        saveAttempt = nil
        saveError = nil
        isEditing = false
    }
}

// MARK: - Routine Detail (Pushed)

private struct BotConfigRoutineDetailView: View {
    let accountId: Int
    let messageId: Int
    let routineId: String

    private enum DetailLoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.diguesTheme) private var theme
    @State private var showingDeleteConfirm = false
    @State private var waitingDelete = false
    @State private var deleteError: String?
    @State private var didDismiss = false
    @State private var showingEditor = false
    @State private var detailLoadState: DetailLoadState = .idle
    @State private var cachedDetail: BotConfigRoutineDetail?
    @State private var runFeedback: String?

    private var store: BotConfigStore { BotConfigStore.shared }
    private var routineTarget: String { "routine:\(routineId)" }
    private var runTarget: String { "routine-run:\(routineId)" }
    private var detailTarget: String { "routine-detail:\(routineId)" }

    private var snapshot: BotConfigSnapshot? {
        store.state(accountId: accountId, messageId: messageId)?.snapshot
    }

    private var routine: BotConfigRoutine? {
        snapshot?.routines.first(where: { $0.id == routineId })
    }

    private var liveDetail: BotConfigRoutineDetail? {
        guard let d = snapshot?.routineDetail, d.id == routineId else { return nil }
        return d
    }

    private var detail: BotConfigRoutineDetail? {
        if let liveDetail { return liveDetail }
        if let cachedDetail, let rev = routine?.rev, cachedDetail.rev == rev {
            return cachedDetail
        }
        return nil
    }

    private func supportsDetail(_ routine: BotConfigRoutine) -> Bool {
        routine.canEdit || routine.rev != nil
    }

    private func routineEnabled(_ routine: BotConfigRoutine) -> Bool {
        if case .toggleRoutine(_, let id, let enabled) = store.pendingAction(
            accountId: accountId, messageId: messageId, target: routineTarget),
            id == routine.id
        {
            return enabled
        }
        return routine.enabled
    }

    var body: some View {
        Group {
            if let snapshot, let routine {
                let isTogglePending = store.isPending(accountId: accountId, messageId: messageId, target: routineTarget)
                let isRunPending = store.isPending(accountId: accountId, messageId: messageId, target: runTarget)
                let routineError = store.error(accountId: accountId, messageId: messageId, target: routineTarget)
                let runError = store.error(accountId: accountId, messageId: messageId, target: runTarget)
                let enabled = routineEnabled(routine)

                List {
                    Section {
                        HStack {
                            Toggle(
                                isOn: Binding(
                                    get: { enabled },
                                    set: { nextValue in
                                        Task {
                                            await store.sendAction(
                                                .toggleRoutine(seq: snapshot.seq, id: routine.id, enabled: nextValue),
                                                summary: nextValue
                                                    ? String(localized: "Enabled \(routine.label)")
                                                    : String(localized: "Paused \(routine.label)"),
                                                accountId: accountId,
                                                messageId: messageId
                                            )
                                        }
                                    }
                                )
                            ) {
                                Text(String(localized: "Enabled"))
                                    .font(DiguesTypography.listRowTitle)
                                    .foregroundStyle(theme.list.primaryText)
                            }
                            .tint(theme.list.switchOn)
                            .disabled(isTogglePending || snapshot.state == .closed)

                            if isTogglePending && !waitingDelete {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .listRowBackground(theme.list.blockCardBackground)

                        if let routineError, !waitingDelete {
                            Text(routineError)
                                .font(.caption)
                                .foregroundStyle(theme.list.destructive)
                                .listRowBackground(theme.list.blockCardBackground)
                        }
                    }

                    Section(String(localized: "Instruction")) {
                        if let detail {
                            Text(detail.prompt)
                                .font(.body)
                                .foregroundStyle(theme.list.primaryText)
                                .textSelection(.enabled)
                                .listRowBackground(theme.list.blockCardBackground)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                if let summary = routine.summary {
                                    Text(summary)
                                        .font(.body)
                                        .foregroundStyle(theme.list.primaryText)
                                }
                                if detailLoadState == .loading {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text(String(localized: "Loading full instruction…"))
                                            .font(.caption)
                                            .foregroundStyle(theme.list.secondaryText)
                                    }
                                } else if supportsDetail(routine) {
                                    Button(String(localized: "Load full instruction")) {
                                        requestDetail(snapshot: snapshot, routine: routine)
                                    }
                                    .font(.subheadline)
                                    .disabled(snapshot.state == .closed)
                                } else if routine.summary == nil {
                                    Text(String(localized: "Instruction details are not shared by this bot."))
                                        .font(.footnote)
                                        .foregroundStyle(theme.list.secondaryText)
                                }
                            }
                            .listRowBackground(theme.list.blockCardBackground)
                        }
                    }

                    Section(String(localized: "Schedule")) {
                        if let scheduleText = BotConfigFormatting.scheduleLabel(for: routine) {
                            LabeledContent(String(localized: "Repeats"), value: scheduleText)
                                .listRowBackground(theme.list.blockCardBackground)
                        }
                        if case .daily(_, _, _, let tz) = routine.spec {
                            LabeledContent(
                                String(localized: "Time zone"),
                                value: BotConfigFormatting.localizedTimeZoneName(tz)
                            )
                            .listRowBackground(theme.list.blockCardBackground)
                        }
                        if enabled,
                            let nextRunAt = routine.nextRunAt,
                            let date = BotConfigFormatting.parseISO(nextRunAt)
                        {
                            LabeledContent(
                                String(localized: "Next run"),
                                value: BotConfigFormatting.relativeOrDate(date)
                            )
                            .listRowBackground(theme.list.blockCardBackground)
                        }
                    }

                    if routine.lastRunAt != nil || (routine.runs ?? 0) > 0 || routine.lastError != nil {
                        Section(String(localized: "Last run")) {
                            if let lastRunAt = routine.lastRunAt,
                                let date = BotConfigFormatting.parseISO(lastRunAt)
                            {
                                HStack {
                                    Text(BotConfigFormatting.relativeOrDate(date))
                                        .foregroundStyle(theme.list.primaryText)
                                    Spacer()
                                    statusLabel(routine.lastStatus)
                                }
                                .listRowBackground(theme.list.blockCardBackground)
                            }
                            if let runs = routine.runs, runs > 0 {
                                LabeledContent(String(localized: "Total runs"), value: "\(runs)")
                                    .listRowBackground(theme.list.blockCardBackground)
                            }
                            if let lastError = routine.lastError {
                                Text(lastError)
                                    .font(.footnote)
                                    .foregroundStyle(theme.list.destructive)
                                    .listRowBackground(theme.list.blockCardBackground)
                            }
                        }
                    }

                    if routine.canRunNow {
                        Section {
                            Button {
                                runFeedback = nil
                                Task {
                                    let ok = await store.sendAction(
                                        .runRoutine(seq: snapshot.seq, id: routine.id),
                                        summary: String(localized: "Ran \(routine.label)"),
                                        accountId: accountId,
                                        messageId: messageId
                                    )
                                    if ok {
                                        DiguesHaptics.tap()
                                        runFeedback = String(localized: "Run requested")
                                    }
                                }
                            } label: {
                                HStack {
                                    Label(String(localized: "Run now"), systemImage: "play.fill")
                                    Spacer()
                                    if isRunPending {
                                        ProgressView().controlSize(.small)
                                    } else if let runFeedback {
                                        Text(runFeedback)
                                            .font(.caption)
                                            .foregroundStyle(theme.list.secondaryText)
                                    }
                                }
                            }
                            .disabled(isRunPending || snapshot.state == .closed)
                            .listRowBackground(theme.list.blockCardBackground)

                            if let runError {
                                Text(runError)
                                    .font(.caption)
                                    .foregroundStyle(theme.list.destructive)
                                    .listRowBackground(theme.list.blockCardBackground)
                            }
                        }
                    }

                    if routine.canDelete {
                        Section {
                            Button(role: .destructive) {
                                deleteError = nil
                                showingDeleteConfirm = true
                            } label: {
                                HStack {
                                    Spacer()
                                    if waitingDelete {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(String(localized: "Delete routine"))
                                    }
                                    Spacer()
                                }
                            }
                            .disabled(waitingDelete || snapshot.state == .closed)
                            .listRowBackground(theme.list.blockCardBackground)

                            if let deleteError {
                                Text(deleteError)
                                    .font(.caption)
                                    .foregroundStyle(theme.list.destructive)
                                    .listRowBackground(theme.list.blockCardBackground)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(theme.list.blocksBackground)
                .navigationTitle(routine.label)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if routine.canEdit, snapshot.state == .open {
                        ToolbarItem(placement: .primaryAction) {
                            Button(String(localized: "Edit")) {
                                showingEditor = true
                            }
                            .disabled(detail == nil && routine.spec == nil)
                        }
                    }
                }
                .onChange(of: liveDetail) { _, newDetail in
                    if let newDetail {
                        cachedDetail = newDetail
                        detailLoadState = .loaded
                    }
                }
                .onChange(of: store.error(accountId: accountId, messageId: messageId, target: detailTarget)) { _, err in
                    if err != nil, detailLoadState == .loading {
                        detailLoadState = .failed
                    }
                }
                .onChange(of: store.error(accountId: accountId, messageId: messageId, target: routineTarget)) {
                    _, err in
                    if let err, waitingDelete {
                        waitingDelete = false
                        deleteError = err
                    }
                }
                .task(id: routineId) {
                    if let liveDetail {
                        cachedDetail = liveDetail
                        detailLoadState = .loaded
                        return
                    }
                    guard supportsDetail(routine), detail == nil, detailLoadState == .idle else { return }
                    requestDetail(snapshot: snapshot, routine: routine)
                }
                .sheet(isPresented: $showingEditor) {
                    BotConfigRoutineEditorSheet(
                        accountId: accountId,
                        messageId: messageId,
                        routine: routine,
                        detail: detail
                    )
                }
                .confirmationDialog(
                    String(localized: "Delete \(routine.label)?"),
                    isPresented: $showingDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    Button(String(localized: "Delete"), role: .destructive) {
                        guard let currentSnap = store.state(accountId: accountId, messageId: messageId)?.snapshot,
                            currentSnap.state == .open
                        else { return }
                        waitingDelete = true
                        deleteError = nil
                        Task {
                            let ok = await store.sendAction(
                                .deleteRoutine(seq: currentSnap.seq, id: routine.id),
                                summary: String(localized: "Deleted \(routine.label)"),
                                accountId: accountId,
                                messageId: messageId
                            )
                            if !ok {
                                waitingDelete = false
                                deleteError =
                                    store.error(accountId: accountId, messageId: messageId, target: routineTarget)
                                    ?? String(localized: "Could not delete routine.")
                            }
                        }
                    }
                } message: {
                    Text(String(localized: "This removes the routine from the bot."))
                }
            } else {
                Color.clear
            }
        }
        .onChange(of: routine == nil, initial: true) { _, gone in
            if gone, !didDismiss {
                didDismiss = true
                dismiss()
            }
        }
    }

    private func requestDetail(snapshot: BotConfigSnapshot, routine: BotConfigRoutine) {
        guard detailLoadState != .loading else { return }
        detailLoadState = .loading
        store.clearError(accountId: accountId, messageId: messageId, target: detailTarget)
        Task {
            let ok = await store.sendAction(
                .openRoutine(seq: snapshot.seq, id: routine.id),
                summary: nil,
                accountId: accountId,
                messageId: messageId
            )
            if !ok {
                detailLoadState = .failed
            }
        }
    }

    @ViewBuilder
    private func statusLabel(_ status: String?) -> some View {
        switch status {
        case "ok":
            Label(String(localized: "OK"), systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case "no_reply":
            Label(String(localized: "No reply"), systemImage: "minus.circle")
                .font(.caption)
                .foregroundStyle(theme.list.secondaryText)
        case "error":
            Label(String(localized: "Error"), systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(theme.list.destructive)
        case "skipped_budget":
            Label(String(localized: "Skipped"), systemImage: "clock.badge.exclamationmark")
                .font(.caption)
                .foregroundStyle(.orange)
        default:
            EmptyView()
        }
    }
}

// MARK: - Routine Editor Sheet

private struct BotConfigRoutineEditorSheet: View {
    enum ScheduleKind: String, CaseIterable, Identifiable {
        case every
        case daily
        case weekdays

        var id: String { rawValue }

        var title: String {
            switch self {
            case .every: String(localized: "Interval")
            case .daily: String(localized: "Daily")
            case .weekdays: String(localized: "Weekdays")
            }
        }
    }

    private struct SaveAttempt: Equatable {
        let sentSeq: Int
        let baseRev: String
        let submittedPrompt: String?
        let submittedSpec: BotConfigRoutineScheduleSpec?
    }

    private static let intervalPresets: [Int] = [
        15, 30, 60, 120, 240, 360, 720, 1_440, 4_320, 10_080, 20_160, 43_200,
    ]

    let accountId: Int
    let messageId: Int
    let routineId: String
    let routineLabel: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.diguesTheme) private var theme

    @State private var baseRev: String?
    @State private var initialPrompt: String
    @State private var initialSpec: BotConfigRoutineScheduleSpec?
    @State private var canEditPrompt: Bool

    @State private var promptDraft: String
    @State private var scheduleKind: ScheduleKind
    @State private var intervalMinutes: Int
    @State private var dailyTime: Date
    @State private var timeZoneId: String
    @State private var scheduleTouched = false
    @State private var saveAttempt: SaveAttempt?
    @State private var saveError: String?
    @State private var showingDiscardConfirm = false

    private var store: BotConfigStore { BotConfigStore.shared }
    private var targetKey: String { "routine:\(routineId)" }

    init(accountId: Int, messageId: Int, routine: BotConfigRoutine, detail: BotConfigRoutineDetail?) {
        self.accountId = accountId
        self.messageId = messageId
        self.routineId = routine.id
        self.routineLabel = routine.label

        let editablePrompt = detail?.editable == true
        let loadedPrompt = detail?.prompt ?? routine.summary ?? ""
        _baseRev = State(initialValue: detail?.rev ?? routine.rev)
        _initialPrompt = State(initialValue: loadedPrompt)
        _initialSpec = State(initialValue: routine.spec)
        _canEditPrompt = State(initialValue: editablePrompt)
        _promptDraft = State(initialValue: loadedPrompt)

        let defaultTz = TimeZone.current.identifier
        switch routine.spec {
        case .every(let minutes):
            _scheduleKind = State(initialValue: .every)
            _intervalMinutes = State(initialValue: min(43_200, max(15, minutes)))
            _dailyTime = State(initialValue: Self.wallClockDate(hour: 8, minute: 0))
            _timeZoneId = State(initialValue: defaultTz)
        case .daily(let days, let hour, let minute, let tz):
            _scheduleKind = State(initialValue: days == "weekdays" ? .weekdays : .daily)
            _intervalMinutes = State(initialValue: 60)
            _dailyTime = State(initialValue: Self.wallClockDate(hour: hour, minute: minute))
            _timeZoneId = State(initialValue: tz)
        case nil:
            _scheduleKind = State(initialValue: .every)
            _intervalMinutes = State(initialValue: 60)
            _dailyTime = State(initialValue: Self.wallClockDate(hour: 8, minute: 0))
            _timeZoneId = State(initialValue: defaultTz)
        }
    }

    /// Fixed non-DST date so hour/minute conversions never jump across daylight-saving transitions.
    private static func wallClockDate(hour: Int, minute: Int) -> Date {
        var comps = DateComponents()
        comps.year = 2025
        comps.month = 1
        comps.day = 15
        comps.hour = hour
        comps.minute = minute
        return Calendar.current.date(from: comps) ?? Date()
    }

    private var currentSpec: BotConfigRoutineScheduleSpec {
        switch scheduleKind {
        case .every:
            return .every(minutes: min(43_200, max(15, intervalMinutes)))
        case .daily, .weekdays:
            let comps = Calendar.current.dateComponents([.hour, .minute], from: dailyTime)
            return .daily(
                days: scheduleKind == .weekdays ? "weekdays" : "all",
                hour: comps.hour ?? 8,
                minute: comps.minute ?? 0,
                tz: timeZoneId
            )
        }
    }

    private var promptToSend: String? {
        guard canEditPrompt else { return nil }
        let trimmed = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return trimmed
    }

    private var specToSend: BotConfigRoutineScheduleSpec? {
        if let initialSpec {
            return currentSpec != initialSpec ? currentSpec : nil
        }
        return scheduleTouched ? currentSpec : nil
    }

    private var isSaving: Bool { saveAttempt != nil }
    private var isDirty: Bool { promptToSend != nil || specToSend != nil }

    private var liveSnapshot: BotConfigSnapshot? {
        store.state(accountId: accountId, messageId: messageId)?.snapshot
    }

    private var intervalOptions: [Int] {
        var list = Self.intervalPresets
        if !list.contains(intervalMinutes) {
            list.append(intervalMinutes)
            list.sort()
        }
        return list
    }

    private var trimmedPromptCount: Int {
        promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    }

    private var showPromptCounter: Bool {
        trimmedPromptCount >= Int(Double(BotConfigReducer.maxRoutinePromptCodePoints) * 0.8)
    }

    private var canSave: Bool {
        guard !isSaving,
            let snap = liveSnapshot,
            snap.state == .open,
            let baseRev
        else { return false }
        let p = promptToSend
        let s = specToSend
        guard p != nil || s != nil else { return false }
        if let p {
            let count = p.unicodeScalars.count
            guard count >= 1 && count <= BotConfigReducer.maxRoutinePromptCodePoints else { return false }
        }
        return BotConfigReducer.encodeAction(
            .updateRoutine(seq: snap.seq, id: routineId, baseRev: baseRev, prompt: p, spec: s),
            summary: String(localized: "Updated \(routineLabel)"),
            snapshot: snap
        ) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let saveError {
                    Section {
                        Text(saveError)
                            .font(.footnote)
                            .foregroundStyle(theme.list.destructive)
                    }
                    .listRowBackground(theme.list.blockCardBackground)
                }

                Section(String(localized: "Schedule")) {
                    Picker(String(localized: "Repeats"), selection: $scheduleKind) {
                        ForEach(ScheduleKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .onChange(of: scheduleKind) { _, _ in scheduleTouched = true }
                    .listRowBackground(theme.list.blockCardBackground)

                    if scheduleKind == .every {
                        Picker(String(localized: "Every"), selection: $intervalMinutes) {
                            ForEach(intervalOptions, id: \.self) { minutes in
                                Text(BotConfigFormatting.formatInterval(minutes)).tag(minutes)
                            }
                        }
                        .onChange(of: intervalMinutes) { _, _ in scheduleTouched = true }
                        .listRowBackground(theme.list.blockCardBackground)
                    } else {
                        DatePicker(
                            String(localized: "Time"),
                            selection: $dailyTime,
                            displayedComponents: .hourAndMinute
                        )
                        .onChange(of: dailyTime) { _, _ in scheduleTouched = true }
                        .listRowBackground(theme.list.blockCardBackground)

                        NavigationLink {
                            BotConfigTimeZonePicker(selection: $timeZoneId) {
                                scheduleTouched = true
                            }
                        } label: {
                            LabeledContent(
                                String(localized: "Time zone"),
                                value: BotConfigFormatting.localizedTimeZoneName(timeZoneId)
                            )
                        }
                        .listRowBackground(theme.list.blockCardBackground)
                    }
                }

                Section {
                    if canEditPrompt {
                        TextField(
                            String(localized: "Instruction"),
                            text: $promptDraft,
                            axis: .vertical
                        )
                        .font(.body)
                        .lineLimit(5...)
                        .disabled(isSaving)
                        .listRowBackground(theme.list.blockCardBackground)
                    } else {
                        Text(promptDraft)
                            .font(.body)
                            .foregroundStyle(theme.list.secondaryText)
                            .listRowBackground(theme.list.blockCardBackground)
                    }
                } header: {
                    Text(String(localized: "Instruction"))
                } footer: {
                    if !canEditPrompt {
                        Text(
                            String(
                                localized:
                                    "The full instruction wasn't loaded, so only the schedule can be changed right now."
                            )
                        )
                    } else if showPromptCounter {
                        Text(
                            String(
                                localized:
                                    "\(trimmedPromptCount) of \(BotConfigReducer.maxRoutinePromptCodePoints) characters"
                            )
                        )
                        .foregroundStyle(
                            trimmedPromptCount > BotConfigReducer.maxRoutinePromptCodePoints
                                ? theme.list.destructive : theme.list.secondaryText
                        )
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.list.blocksBackground)
            .disabled(isSaving)
            .interactiveDismissDisabled(isDirty || isSaving)
            .onChange(of: liveSnapshot?.seq ?? 0) { _, newSeq in
                guard let attempt = saveAttempt, newSeq > attempt.sentSeq, let snap = liveSnapshot else { return }
                saveAttempt = nil
                let updatedRoutine = snap.routines.first(where: { $0.id == routineId })
                let updatedDetail = snap.routineDetail?.id == routineId ? snap.routineDetail : nil
                let currentRev = updatedDetail?.rev ?? updatedRoutine?.rev
                let notice = snap.notice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let looksLikeFailure = BotConfigFormatting.noticeIndicatesError(notice)

                let specMatches = attempt.submittedSpec == nil || updatedRoutine?.spec == attempt.submittedSpec
                let promptMatches: Bool
                if let submittedPrompt = attempt.submittedPrompt {
                    if let returnedPrompt = updatedDetail?.prompt.trimmingCharacters(in: .whitespacesAndNewlines) {
                        promptMatches = returnedPrompt == submittedPrompt
                    } else {
                        promptMatches = currentRev != nil && currentRev != attempt.baseRev
                    }
                } else {
                    promptMatches = true
                }

                if !looksLikeFailure && specMatches && promptMatches {
                    DiguesHaptics.tap()
                    dismiss()
                } else {
                    // Keep the original baseRev so retrying cannot silently overwrite a concurrent edit.
                    saveError = notice.isEmpty ? String(localized: "Could not save routine.") : notice
                }
            }
            .onChange(of: store.error(accountId: accountId, messageId: messageId, target: targetKey)) { _, nextError in
                guard let nextError, saveAttempt != nil else { return }
                saveAttempt = nil
                saveError = nextError
            }
            .navigationTitle(String(localized: "Edit routine"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        if isDirty {
                            showingDiscardConfirm = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(String(localized: "Save")) {
                            submitSave()
                        }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                    }
                }
            }
            .confirmationDialog(
                String(localized: "Discard changes?"),
                isPresented: $showingDiscardConfirm,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Discard changes"), role: .destructive) {
                    dismiss()
                }
            }
        }
    }

    private func submitSave() {
        guard let snap = liveSnapshot, let baseRev else { return }
        saveError = nil
        store.clearError(accountId: accountId, messageId: messageId, target: targetKey)
        let seq = snap.seq
        let promptArg = promptToSend
        let specArg = specToSend
        saveAttempt = SaveAttempt(
            sentSeq: seq, baseRev: baseRev, submittedPrompt: promptArg, submittedSpec: specArg)

        Task {
            let ok = await store.sendAction(
                .updateRoutine(
                    seq: seq,
                    id: routineId,
                    baseRev: baseRev,
                    prompt: promptArg,
                    spec: specArg
                ),
                summary: String(localized: "Updated \(routineLabel)"),
                accountId: accountId,
                messageId: messageId
            )
            if !ok {
                saveAttempt = nil
                saveError =
                    store.error(accountId: accountId, messageId: messageId, target: targetKey)
                    ?? String(localized: "Could not save routine.")
            }
        }
    }
}

// MARK: - Searchable Time Zone Picker

private struct BotConfigTimeZonePicker: View {
    @Binding var selection: String
    let onSelect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.diguesTheme) private var theme
    @State private var query = ""

    private var filteredIdentifiers: [String] {
        let current = TimeZone.current.identifier
        let all = TimeZone.knownTimeZoneIdentifiers
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches: [String]
        if trimmed.isEmpty {
            matches = all
        } else {
            matches = all.filter { id in
                id.lowercased().contains(trimmed)
                    || BotConfigFormatting.localizedTimeZoneName(id).lowercased().contains(trimmed)
            }
        }
        if matches.contains(current) {
            return [current] + matches.filter { $0 != current }
        }
        return matches
    }

    var body: some View {
        List {
            ForEach(filteredIdentifiers, id: \.self) { id in
                Button {
                    selection = id
                    onSelect()
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(BotConfigFormatting.localizedTimeZoneName(id))
                                .font(DiguesTypography.listRowTitle)
                                .foregroundStyle(theme.list.primaryText)
                            Text(verbatim: id)
                                .font(.caption)
                                .foregroundStyle(theme.list.secondaryText)
                        }
                        Spacer()
                        if id == selection {
                            Image(systemName: "checkmark")
                                .foregroundStyle(theme.accent)
                        }
                    }
                }
                .listRowBackground(theme.list.blockCardBackground)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .background(theme.list.blocksBackground)
        .searchable(text: $query, prompt: String(localized: "Search time zones"))
        .navigationTitle(String(localized: "Time zone"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Formatting Helpers

private enum BotConfigFormatting {
    static func documentTitle(for doc: BotConfigDocument) -> String {
        switch doc.id {
        case "soul": String(localized: "Personality")
        case "memory": String(localized: "Memory")
        case "rules": String(localized: "Rules")
        default: doc.name
        }
    }

    static func documentSymbol(for id: String) -> String {
        switch id {
        case "soul": "sparkles"
        case "memory": "brain"
        case "rules": "list.bullet.rectangle"
        default: "doc.text"
        }
    }

    static func documentDescription(for doc: BotConfigDocument) -> String {
        switch doc.id {
        case "soul":
            String(localized: "Defines how the bot speaks and behaves.")
        case "memory":
            String(localized: "Stores what the bot remembers about you across chats.")
        case "rules":
            String(localized: "Defines boundaries and guidelines the bot follows.")
        default:
            String(localized: "Configuration document shared by this bot.")
        }
    }

    static func documentPreview(_ content: String) -> String? {
        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "-*• "))
            guard !cleaned.isEmpty, !cleaned.hasSuffix(":") else { continue }
            return cleaned
        }
        return nil
    }

    static func renderedMarkdown(_ markdown: String) -> AttributedString {
        if var attributed = try? AttributedString(
            markdown: markdown,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            // Strip link attributes so bot-supplied Markdown cannot disguise clickable URLs or custom schemes.
            for run in attributed.runs where run.link != nil {
                attributed[run.range].link = nil
            }
            return attributed
        }
        return AttributedString(markdown)
    }

    static func formatInterval(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
    }

    static func scheduleLabel(for routine: BotConfigRoutine) -> String? {
        if let spec = routine.spec {
            switch spec {
            case .every(let minutes):
                return String(localized: "Every \(formatInterval(minutes))")
            case .daily(let days, let hour, let minute, _):
                var comps = DateComponents()
                comps.hour = hour
                comps.minute = minute
                let date = Calendar.current.date(from: comps) ?? Date()
                let timeString = date.formatted(date: .omitted, time: .shortened)
                if days == "weekdays" {
                    return String(localized: "Weekdays at \(timeString)")
                }
                return String(localized: "Daily at \(timeString)")
            }
        }
        return routine.schedule
    }

    static func localizedTimeZoneName(_ identifier: String) -> String {
        guard let tz = TimeZone(identifier: identifier) else { return identifier }
        if let name = tz.localizedName(for: .generic, locale: .current) {
            return name
        }
        return identifier.replacingOccurrences(of: "_", with: " ")
    }

    static func noticeIndicatesError(_ notice: String) -> Bool {
        let lower = notice.lowercased()
        if lower.hasPrefix("saved ") || lower.hasPrefix("enabled ") || lower.hasPrefix("paused ") {
            return false
        }
        let errorHints = [
            "conflict", "changed", "stale", "error", "failed", "could not", "couldn't", "invalid", "rejected",
            "too large", "read-only", "readonly", "not found", "conflicte", "fallat",
        ]
        return errorHints.contains { lower.contains($0) }
    }

    static func parseISO(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    static func relativeOrDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
