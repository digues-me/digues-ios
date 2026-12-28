import Chatmail
import SwiftUI

/// Native inline bubble for `webxdc-native` `bot-config` v1 cards, opening a native configuration sheet.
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
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.bubbles.incomingAccentText)
                        .frame(width: 30, height: 30)
                        .background(theme.bubbles.incomingAccentText.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.bubbles.incomingText)
                            .lineLimit(2)
                        Text(String(localized: "Settings"))
                            .font(.caption)
                            .foregroundStyle(theme.bubbles.incomingSecondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                if let notice = snapshot.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(theme.bubbles.incomingText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.bubbles.incomingAccentText.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                if snapshot.state == .closed {
                    Text(String(localized: "Closed"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.bubbles.incomingSecondaryText)
                } else {
                    Button {
                        showingSheet = true
                    } label: {
                        HStack {
                            Spacer()
                            Text(state.pendingAction != nil ? String(localized: "Saving…") : String(localized: "Open"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .padding(.vertical, 8)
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
            .frame(width: min(maxWidth, 310), alignment: .leading)
            .sheet(isPresented: $showingSheet) {
                BotConfigSheet(
                    accountId: actions.accountId, chatId: message.chatId, messageId: message.id,
                    messages: { [] }, onRequestConfig: {}
                )
            }
        }
    }
}

/// Self-contained top-bar button that opens the bot's `bot-config` v1 sheet (discovering existing cards or requesting `/config`).
struct BotConfigHeaderButton: View {
    let accountId: Int
    let chatId: Int
    let tint: Color
    let messages: () -> [ChatMessage]
    let onRequestConfig: () -> Void

    @State private var showingSheet = false

    var body: some View {
        Button {
            DiguesHaptics.tap()
            showingSheet = true
        } label: {
            Image(systemName: "gearshape")
                .foregroundStyle(tint)
        }
        .accessibilityLabel("Settings")
        .sheet(isPresented: $showingSheet) {
            BotConfigSheet(
                accountId: accountId, chatId: chatId, messageId: nil,
                messages: messages, onRequestConfig: onRequestConfig
            )
        }
    }
}

private enum BotConfigTab: String, CaseIterable, Identifiable {
    case identity
    case routines
    case permissions
    case settings

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .identity: "sparkles"
        case .routines: "clock.arrow.circlepath"
        case .permissions: "checkmark.shield"
        case .settings: "gearshape"
        }
    }

    var title: String {
        switch self {
        case .identity: String(localized: "Identity")
        case .routines: String(localized: "Routines")
        case .permissions: String(localized: "Permissions")
        case .settings: String(localized: "Settings")
        }
    }
}

struct BotConfigSheet: View {
    let accountId: Int
    let chatId: Int
    let messageId: Int?
    let messages: () -> [ChatMessage]
    let onRequestConfig: () -> Void

    private struct PendingRevokePermission: Identifiable {
        let id: String
        let label: String
        let isLegacySetting: Bool
        let messageId: Int
        let seq: Int
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDiscovering = true
    @State private var requestedConfig = false
    @State private var selectedTab: BotConfigTab = .identity
    @State private var openedDocumentId: String?
    @State private var selectedRoutineId: String?
    @State private var pendingRevoke: PendingRevokePermission?

    private var activeMessageId: Int? {
        messageId ?? BotConfigStore.shared.latestMessageId(accountId: accountId, chatId: chatId)
    }

    private var reduced: BotConfigReducedState? {
        guard let activeMessageId else { return nil }
        return BotConfigStore.shared.state(accountId: accountId, messageId: activeMessageId)
    }

    private var errorMessage: String? {
        guard let activeMessageId else { return nil }
        return BotConfigStore.shared.errorMessage(accountId: accountId, messageId: activeMessageId)
    }

    private func botDisplayName(from title: String) -> String {
        let suffixes = [" settings", " Settings", " configuració", " Configuració"]
        for suffix in suffixes where title.hasSuffix(suffix) {
            let trimmed = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return title
    }

    private func activeModelLabel(in snapshot: BotConfigSnapshot) -> String? {
        for setting in snapshot.settings where setting.id == "model" {
            if case .select(let value, _) = setting.value {
                return value
            }
        }
        return nil
    }

    private func routineEnabled(_ routine: BotConfigRoutine) -> Bool {
        if case .toggleRoutine(_, let id, let enabled) = reduced?.pendingAction, id == routine.id {
            return enabled
        }
        return routine.enabled
    }

    private func settingBool(_ setting: BotConfigSetting, fallback: Bool) -> Bool {
        if case .setSettingBool(_, let id, let value) = reduced?.pendingAction, id == setting.id {
            return value
        }
        return fallback
    }

    private func settingString(_ setting: BotConfigSetting, fallback: String) -> String {
        if case .setSettingString(_, let id, let value) = reduced?.pendingAction, id == setting.id {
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
        if !snapshot.permissions.isEmpty {
            return snapshot.permissions.map { ($0.id, $0.label, $0.grantedAt, false) }
        }
        return snapshot.settings.compactMap { setting in
            guard setting.id.hasPrefix("allow_") else { return nil }
            let cleanLabel =
                setting.label.hasPrefix("Allow: ")
                ? String(setting.label.dropFirst("Allow: ".count))
                : setting.label
            return (setting.id, cleanLabel, nil, true)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let activeMessageId, let snapshot = reduced?.snapshot {
                    openContent(snapshot: snapshot, activeMessageId: activeMessageId)
                } else if isDiscovering {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground))
                } else {
                    requestConfigView
                }
            }
            .task {
                guard messageId == nil else {
                    isDiscovering = false
                    return
                }
                isDiscovering = true
                _ = await BotConfigStore.shared.discoverLatest(
                    in: messages(), accountId: accountId, chatId: chatId)
                guard !Task.isCancelled else { return }
                isDiscovering = false
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .accessibilityLabel(String(localized: "Close"))
                }
            }
        }
    }

    private var requestConfigView: some View {
        VStack(spacing: 12) {
            if requestedConfig {
                ProgressView()
                Text(String(localized: "Waiting for bot settings…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "gearshape")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text(String(localized: "No settings loaded yet"))
                    .font(.headline)
            }
            Button(requestedConfig ? String(localized: "Request again") : String(localized: "Request settings")) {
                requestedConfig = true
                onRequestConfig()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func openContent(snapshot: BotConfigSnapshot, activeMessageId: Int) -> some View {
        let isBusy = reduced?.pendingAction != nil || snapshot.state == .closed
        let openedDocBinding = Binding<BotConfigDocument?>(
            get: {
                guard let id = openedDocumentId else { return nil }
                return snapshot.documents.first(where: { $0.id == id })
            },
            set: { if $0 == nil { openedDocumentId = nil } }
        )
        let revokePresentedBinding = Binding<Bool>(
            get: { pendingRevoke != nil },
            set: { if !$0 { pendingRevoke = nil } }
        )

        ScrollView {
            VStack(spacing: 20) {
                profileHeader(snapshot: snapshot)
                iconTabBar

                if let errorMessage {
                    statusBanner(text: errorMessage, isError: true)
                } else if let notice = snapshot.notice {
                    statusBanner(text: notice, isError: false)
                }

                tabContent(snapshot: snapshot, activeMessageId: activeMessageId, isBusy: isBusy)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .navigationDestination(item: $selectedRoutineId) { routineId in
            BotConfigRoutineDetailView(
                accountId: accountId,
                messageId: activeMessageId,
                routineId: routineId
            )
        }
        .sheet(item: openedDocBinding) { doc in
            BotConfigDocumentReaderSheet(
                accountId: accountId,
                messageId: activeMessageId,
                documentId: doc.id
            )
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
    }

    @ViewBuilder
    private func tabContent(snapshot: BotConfigSnapshot, activeMessageId: Int, isBusy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(selectedTab.title)
                .font(.title2.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)

            switch selectedTab {
            case .identity:
                identitySection(snapshot: snapshot)
            case .routines:
                routinesSection(snapshot: snapshot, activeMessageId: activeMessageId, isBusy: isBusy)
            case .permissions:
                permissionsSection(snapshot: snapshot, isBusy: isBusy)
            case .settings:
                settingsSection(snapshot: snapshot, activeMessageId: activeMessageId, isBusy: isBusy)
            }
        }
    }

    private func confirmRevoke(_ item: PendingRevokePermission) {
        guard let currentMsgId = self.activeMessageId,
            currentMsgId == item.messageId,
            let currentSnap = self.reduced?.snapshot,
            currentSnap.seq == item.seq,
            currentSnap.state == .open,
            self.reduced?.pendingAction == nil
        else { return }
        Task {
            if item.isLegacySetting {
                await BotConfigStore.shared.sendAction(
                    .setSettingBool(seq: currentSnap.seq, id: item.id, value: false),
                    summary: "Revoked \(item.label)",
                    accountId: accountId,
                    messageId: currentMsgId
                )
            } else {
                await BotConfigStore.shared.sendAction(
                    .revokePermission(seq: currentSnap.seq, id: item.id),
                    summary: "Revoked \(item.label)",
                    accountId: accountId,
                    messageId: currentMsgId
                )
            }
        }
    }

    // MARK: - Header & Tab Bar

    @ViewBuilder
    private func profileHeader(snapshot: BotConfigSnapshot) -> some View {
        let name = botDisplayName(from: snapshot.title)
        let initial = String(name.prefix(1)).uppercased()
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.85), Color.purple.opacity(0.75)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Text(verbatim: initial.isEmpty ? "B" : initial)
                    .font(.largeTitle.weight(.bold))
                    .fontDesign(.rounded)
                    .foregroundStyle(.white)
            }
            .frame(width: 88, height: 88)
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 10, y: 4)

            Text(verbatim: name)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)

            HStack(spacing: 6) {
                Image(systemName: snapshot.state == .open ? "bolt.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(snapshot.state == .open ? Color.green : Color.secondary)
                    .font(.subheadline)
                if let model = activeModelLabel(in: snapshot) {
                    Text(
                        snapshot.state == .open
                            ? String(localized: "Connected · \(model)")
                            : String(localized: "Closed")
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                } else {
                    Text(snapshot.state == .open ? String(localized: "Connected") : String(localized: "Closed"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var iconTabBar: some View {
        HStack(spacing: 4) {
            ForEach(BotConfigTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    DiguesHaptics.tap()
                    withAnimation(.snappy(duration: 0.22)) {
                        selectedTab = tab
                    }
                } label: {
                    Image(systemName: tab.symbolName)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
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
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), lineWidth: 1)
        }
    }

    private func statusBanner(text: String, isError: Bool) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(isError ? Color.red : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                (isError ? Color.red.opacity(0.1) : Color(.secondarySystemGroupedBackground)),
                in: RoundedRectangle(cornerRadius: 12)
            )
    }

    // MARK: - Tab 1: Identity

    @ViewBuilder
    private func identitySection(snapshot: BotConfigSnapshot) -> some View {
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
                            documentCard(
                                doc: soulDoc,
                                title: "SOUL",
                                subtitle: String(localized: "Personality"),
                                symbol: "heart.fill",
                                colors: [Color(red: 0.49, green: 0.30, blue: 0.77), Color(red: 0.71, green: 0.53, blue: 0.87)],
                                minHeight: 132
                            )
                        }
                        if let memoryDoc {
                            documentCard(
                                doc: memoryDoc,
                                title: "MEMORY",
                                subtitle: String(localized: "What it remembers"),
                                symbol: "bubble.left.fill",
                                colors: [Color(red: 0.46, green: 0.56, blue: 0.17), Color(red: 0.74, green: 0.60, blue: 0.22)],
                                minHeight: 132
                            )
                        }
                    }
                }
                ForEach(otherDocs) { doc in
                    let isRules = doc.id == "rules"
                    documentCard(
                        doc: doc,
                        title: isRules ? "RULES" : doc.name.replacingOccurrences(of: ".md", with: "").uppercased(),
                        subtitle: isRules ? String(localized: "Limits & behavior") : doc.name,
                        symbol: isRules ? "list.bullet.rectangle.fill" : "doc.text.fill",
                        colors: [Color(red: 0.18, green: 0.40, blue: 0.78), Color(red: 0.33, green: 0.65, blue: 0.86)],
                        minHeight: 92
                    )
                }
            }
        }
    }

    private func documentCard(
        doc: BotConfigDocument,
        title: String,
        subtitle: String,
        symbol: String,
        colors: [Color],
        minHeight: CGFloat
    ) -> some View {
        let lineCount = doc.content.isEmpty ? 0 : doc.content.components(separatedBy: .newlines).count
        return Button {
            DiguesHaptics.tap()
            openedDocumentId = doc.id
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
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer(minLength: 0)
                }
                Text(subtitle)
                    .font(.caption2.monospaced().weight(.medium))
                    .textCase(.uppercase)
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Spacer(minLength: 10)
                HStack {
                    Text("\(lineCount) lines")
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Image(systemName: symbol)
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.88))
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
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Routines

    @ViewBuilder
    private func routinesSection(snapshot: BotConfigSnapshot, activeMessageId: Int, isBusy: Bool) -> some View {
        if snapshot.routines.isEmpty {
            emptyStateCard(
                icon: "clock",
                title: String(localized: "No routines yet"),
                subtitle: String(localized: "Ask the bot in chat to create a routine or reminder.")
            )
        } else {
            VStack(spacing: 0) {
                ForEach(Array(snapshot.routines.enumerated()), id: \.element.id) { idx, routine in
                    if idx > 0 {
                        Divider().padding(.leading, 16)
                    }
                    HStack(spacing: 12) {
                        Button {
                            DiguesHaptics.tap()
                            selectedRoutineId = routine.id
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(routine.label)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                if let summary = routine.summary {
                                    Text(summary)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                routineMetaLine(routine: routine)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Toggle(
                            routine.label,
                            isOn: Binding(
                                get: { routineEnabled(routine) },
                                set: { nextValue in
                                    Task {
                                        await BotConfigStore.shared.sendAction(
                                            .toggleRoutine(seq: snapshot.seq, id: routine.id, enabled: nextValue),
                                            summary: "\(nextValue ? "Enabled" : "Paused") \(routine.label)",
                                            accountId: accountId,
                                            messageId: activeMessageId
                                        )
                                    }
                                }
                            )
                        )
                        .labelsHidden()
                        .disabled(isBusy)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    @ViewBuilder
    private func routineMetaLine(routine: BotConfigRoutine) -> some View {
        let enabled = routineEnabled(routine)
        if !enabled && (routine.failStreak ?? 0) >= 5 {
            Text(String(localized: "Paused after repeated errors"))
                .font(.caption)
                .foregroundStyle(.red)
        } else if !enabled {
            Text(
                routine.schedule.map { "\(String(localized: "Paused")) · \($0)" }
                    ?? String(localized: "Paused")
            )
            .font(.caption)
            .foregroundStyle(.orange)
        } else if let schedule = routine.schedule {
            Text(schedule)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Tab 3: Permissions (Muse Approvals list with explicit Revoke button)

    @ViewBuilder
    private func permissionsSection(snapshot: BotConfigSnapshot, isBusy: Bool) -> some View {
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
                            Divider().padding(.leading, 62)
                        }
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, height: 34)
                                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(perm.label)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(permissionSubtitle(grantedAt: perm.grantedAt))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button(String(localized: "Revoke"), role: .destructive) {
                                guard let currentMsgId = activeMessageId else { return }
                                pendingRevoke = PendingRevokePermission(
                                    id: perm.id, label: perm.label, isLegacySetting: perm.isLegacy,
                                    messageId: currentMsgId, seq: snapshot.seq)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isBusy)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                Text(String(localized: "Actions this bot can run without asking for approval each time."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func permissionSubtitle(grantedAt: String?) -> String {
        guard let grantedAt, let date = BotConfigDateFormatting.parseISO(grantedAt) else {
            return String(localized: "Always allowed")
        }
        return "\(String(localized: "Always allowed")) · \(BotConfigDateFormatting.shortDate(date))"
    }

    // MARK: - Tab 4: Settings & Commands

    @ViewBuilder
    private func settingsSection(snapshot: BotConfigSnapshot, activeMessageId: Int, isBusy: Bool) -> some View {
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
                            Group {
                                switch setting.value {
                                case .toggle(let current):
                                    Toggle(
                                        setting.label,
                                        isOn: Binding(
                                            get: { settingBool(setting, fallback: current) },
                                            set: { nextValue in
                                                Task {
                                                    await BotConfigStore.shared.sendAction(
                                                        .setSettingBool(seq: snapshot.seq, id: setting.id, value: nextValue),
                                                        summary: "Updated \(setting.label)",
                                                        accountId: accountId,
                                                        messageId: activeMessageId
                                                    )
                                                }
                                            }
                                        )
                                    )
                                    .disabled(isBusy)
                                case .select(let current, let options):
                                    HStack {
                                        Text(setting.label)
                                            .font(.body)
                                        Spacer()
                                        Picker(
                                            setting.label,
                                            selection: Binding(
                                                get: { settingString(setting, fallback: current) },
                                                set: { nextValue in
                                                    Task {
                                                        await BotConfigStore.shared.sendAction(
                                                            .setSettingString(
                                                                seq: snapshot.seq, id: setting.id, value: nextValue),
                                                            summary: "Updated \(setting.label)",
                                                            accountId: accountId,
                                                            messageId: activeMessageId
                                                        )
                                                    }
                                                }
                                            )
                                        ) {
                                            ForEach(options, id: \.self) { opt in
                                                Text(opt).tag(opt)
                                            }
                                        }
                                        .pickerStyle(.menu)
                                        .labelsHidden()
                                        .disabled(isBusy)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }

                if !snapshot.commands.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "Commands"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(snapshot.commands.enumerated()), id: \.element.id) { idx, cmd in
                                if idx > 0 {
                                    Divider().padding(.leading, 16)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "/\(cmd.name)")
                                        .font(.subheadline.monospaced().weight(.medium))
                                    if !cmd.description.isEmpty {
                                        Text(cmd.description)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
        }
    }

    private func emptyStateCard(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Document Reader & Editor

private struct BotConfigDocumentReaderSheet: View {
    let accountId: Int
    let messageId: Int
    let documentId: String

    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false
    @State private var draft = ""
    @State private var baseRev = ""
    @State private var waitingForSaveSeq: Int?
    @State private var submittedBaseRev: String?
    @State private var submittedContent: String?
    @State private var saveError: String?

    private var reduced: BotConfigReducedState? {
        BotConfigStore.shared.state(accountId: accountId, messageId: messageId)
    }

    private var snapshot: BotConfigSnapshot? { reduced?.snapshot }

    private var document: BotConfigDocument? {
        snapshot?.documents.first(where: { $0.id == documentId })
    }

    private var isBusy: Bool {
        reduced?.pendingAction != nil || snapshot?.state == .closed || waitingForSaveSeq != nil
    }

    private func aboutCopy(for doc: BotConfigDocument) -> String {
        switch doc.id {
        case "soul":
            return String(
                localized:
                    "Defines how the bot speaks and behaves. Read at the start of every conversation. You can edit it anytime.")
        case "memory":
            return String(localized: "Stores what the bot remembers about you and your preferences across chats.")
        case "rules":
            return String(localized: "Defines boundaries, safety rules, and guidelines the bot must follow.")
        default:
            return String(localized: "Configuration document shared by this bot.")
        }
    }

    private func aboutText(for doc: BotConfigDocument) -> AttributedString {
        var prefix = AttributedString(String(localized: "About this file."))
        prefix.inlinePresentationIntent = [.stronglyEmphasized, .emphasized]
        var body = AttributedString(" " + aboutCopy(for: doc))
        body.inlinePresentationIntent = .emphasized
        return prefix + body
    }

    var body: some View {
        NavigationStack {
            Group {
                if let doc = document, let snapshot {
                    if isEditing {
                        VStack(spacing: 0) {
                            if let saveError {
                                HStack(spacing: 8) {
                                    Text(saveError)
                                        .font(.footnote)
                                        .foregroundStyle(.red)
                                    Spacer()
                                    Button(String(localized: "Reload")) {
                                        draft = doc.content
                                        baseRev = doc.rev
                                        self.saveError = nil
                                    }
                                    .font(.footnote.weight(.semibold))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Color.red.opacity(0.1))
                            }
                            TextEditor(text: $draft)
                                .font(.body.monospaced())
                                .disabled(isBusy)
                                .padding(.horizontal, 12)
                            HStack {
                                Text(verbatim: "\(draft.unicodeScalars.count) / \(BotConfigReducer.maxDocContentCodePoints)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(
                                        draft.unicodeScalars.count > BotConfigReducer.maxDocContentCodePoints
                                            ? Color.red : Color.secondary
                                    )
                                Spacer()
                                if waitingForSaveSeq != nil {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemBackground))
                        }
                        .onChange(of: snapshot.seq) { _, newSeq in
                            guard let waiting = waitingForSaveSeq, newSeq > waiting else { return }
                            waitingForSaveSeq = nil
                            // A new revision confirms the save even if the bot trimmed content to fit the snapshot budget.
                            let revChanged = submittedBaseRev != nil && doc.rev != submittedBaseRev
                            let unchangedContentApplied =
                                submittedContent == doc.content && (snapshot.notice ?? "").isEmpty
                            let applied = revChanged || unchangedContentApplied
                            submittedBaseRev = nil
                            submittedContent = nil
                            if applied {
                                saveError = nil
                                isEditing = false
                            } else {
                                let notice = snapshot.notice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                saveError = notice.isEmpty ? String(localized: "Could not save document.") : notice
                            }
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(aboutText(for: doc))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)

                                if !doc.editable {
                                    Text(String(localized: "This document is read-only."))
                                        .font(.footnote)
                                        .foregroundStyle(.orange)
                                }

                                if doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(String(localized: "Empty document."))
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                } else {
                                    EditorialMarkdownView(markdown: doc.content)
                                }
                            }
                            .padding(20)
                        }
                        .background(Color(.systemBackground))
                        .onChange(of: snapshot.seq) { _, _ in
                            if !isEditing {
                                draft = doc.content
                                baseRev = doc.rev
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(document?.name ?? String(localized: "Document"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if isEditing {
                        Button(String(localized: "Cancel")) {
                            waitingForSaveSeq = nil
                            submittedBaseRev = nil
                            submittedContent = nil
                            saveError = nil
                            isEditing = false
                        }
                    } else {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .accessibilityLabel(String(localized: "Close"))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let doc = document, let snapshot {
                        if isEditing {
                            Button(String(localized: "Save")) {
                                saveError = nil
                                let seq = snapshot.seq
                                let contentToSave = draft
                                let revToSave = baseRev
                                waitingForSaveSeq = seq
                                submittedBaseRev = revToSave
                                submittedContent = contentToSave
                                Task {
                                    let ok = await BotConfigStore.shared.sendAction(
                                        .updateDocument(
                                            seq: seq, id: doc.id, baseRev: revToSave, content: contentToSave),
                                        summary: "Updated \(doc.name)",
                                        accountId: accountId,
                                        messageId: messageId
                                    )
                                    if !ok {
                                        waitingForSaveSeq = nil
                                        submittedBaseRev = nil
                                        submittedContent = nil
                                        saveError =
                                            BotConfigStore.shared.errorMessage(
                                                accountId: accountId, messageId: messageId)
                                            ?? String(localized: "Could not save document.")
                                    }
                                }
                            }
                            .disabled(
                                isBusy || draft == doc.content
                                    || draft.unicodeScalars.count > BotConfigReducer.maxDocContentCodePoints)
                        } else if doc.editable {
                            Button {
                                draft = doc.content
                                baseRev = doc.rev
                                saveError = nil
                                isEditing = true
                            } label: {
                                Image(systemName: "square.and.pencil")
                            }
                            .disabled(isBusy)
                            .accessibilityLabel(String(localized: "Edit"))
                        }
                    }
                }
            }
        }
    }
}

private struct EditorialMarkdownView: View {
    private struct MarkdownLine: Identifiable {
        let id: Int
        let text: String
    }

    let markdown: String

    private var indexedLines: [MarkdownLine] {
        markdown.components(separatedBy: .newlines).enumerated().map { MarkdownLine(id: $0.offset, text: $0.element) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(indexedLines) { item in
                let rawLine = item.text
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Spacer().frame(height: 4)
                } else if trimmed.hasPrefix("### ") {
                    inlineText(String(trimmed.dropFirst(4)))
                        .font(.headline)
                        .padding(.top, 4)
                } else if trimmed.hasPrefix("## ") {
                    inlineText(String(trimmed.dropFirst(3)))
                        .font(.title3.weight(.semibold))
                        .padding(.top, 6)
                } else if trimmed.hasPrefix("# ") {
                    inlineText(String(trimmed.dropFirst(2)))
                        .font(.title2.weight(.bold))
                        .padding(.top, 6)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                        inlineText(String(trimmed.dropFirst(2)))
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    inlineText(rawLine)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inlineText(_ text: String) -> Text {
        if var attributed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            // Strip link attributes so bot-supplied Markdown cannot disguise clickable URLs or custom schemes.
            for run in attributed.runs where run.link != nil {
                attributed[run.range].link = nil
            }
            return Text(attributed)
        }
        return Text(verbatim: text)
    }
}

// MARK: - Routine Detail & Editor

private struct BotConfigRoutineDetailView: View {
    let accountId: Int
    let messageId: Int
    let routineId: String

    @Environment(\.dismiss) private var dismiss
    @State private var showingDeleteConfirm = false
    @State private var pendingDeleteSeq: Int?
    @State private var showingEditor = false
    @State private var requestedDetail = false
    @State private var cachedDetail: BotConfigRoutineDetail?

    private var reduced: BotConfigReducedState? {
        BotConfigStore.shared.state(accountId: accountId, messageId: messageId)
    }

    private var snapshot: BotConfigSnapshot? { reduced?.snapshot }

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

    private var isBusy: Bool {
        reduced?.pendingAction != nil || snapshot?.state == .closed
    }

    private func routineEnabled(_ routine: BotConfigRoutine) -> Bool {
        if case .toggleRoutine(_, let id, let enabled) = reduced?.pendingAction, id == routine.id {
            return enabled
        }
        return routine.enabled
    }

    var body: some View {
        Group {
            if let snapshot, let routine {
                Form {
                    Section {
                        Toggle(
                            String(localized: "Enabled"),
                            isOn: Binding(
                                get: { routineEnabled(routine) },
                                set: { nextValue in
                                    Task {
                                        await BotConfigStore.shared.sendAction(
                                            .toggleRoutine(seq: snapshot.seq, id: routine.id, enabled: nextValue),
                                            summary: "\(nextValue ? "Enabled" : "Paused") \(routine.label)",
                                            accountId: accountId,
                                            messageId: messageId
                                        )
                                    }
                                }
                            )
                        )
                        .disabled(isBusy)
                    }

                    Section(String(localized: "Instruction")) {
                        if let detail {
                            Text(detail.prompt)
                                .font(.body)
                                .textSelection(.enabled)
                        } else if let summary = routine.summary {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(summary)
                                    .font(.body)
                                if supportsDetail(routine) {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text(String(localized: "Loading full instruction…"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } else if supportsDetail(routine) {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(String(localized: "Loading instruction…"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(String(localized: "Instruction details are not shared by this bot."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section(String(localized: "Schedule")) {
                        if let schedule = routine.schedule {
                            LabeledContent(String(localized: "Frequency"), value: schedule)
                        }
                        if case .daily(_, _, _, let tz) = routine.spec {
                            LabeledContent(String(localized: "Time zone"), value: tz)
                        }
                        if let nextRunAt = routine.nextRunAt,
                            let date = BotConfigDateFormatting.parseISO(nextRunAt)
                        {
                            LabeledContent(
                                String(localized: "Next run"),
                                value: BotConfigDateFormatting.relativeOrDate(date)
                            )
                        }
                    }

                    if routine.lastRunAt != nil || routine.runs != nil || routine.lastError != nil {
                        Section(String(localized: "Execution history")) {
                            if let lastRunAt = routine.lastRunAt,
                                let date = BotConfigDateFormatting.parseISO(lastRunAt)
                            {
                                HStack {
                                    Text(BotConfigDateFormatting.relativeOrDate(date))
                                    Spacer()
                                    statusLabel(routine.lastStatus)
                                }
                            }
                            if let runs = routine.runs {
                                LabeledContent(String(localized: "Total runs"), value: "\(runs)")
                            }
                            if let lastError = routine.lastError {
                                Text(lastError)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                        }
                    }

                    Section {
                        if routine.canRunNow {
                            Button {
                                Task {
                                    await BotConfigStore.shared.sendAction(
                                        .runRoutine(seq: snapshot.seq, id: routine.id),
                                        summary: "Ran \(routine.label)",
                                        accountId: accountId,
                                        messageId: messageId
                                    )
                                }
                            } label: {
                                HStack {
                                    Label(String(localized: "Run now"), systemImage: "play.fill")
                                    Spacer()
                                    if case .runRoutine(_, let id) = reduced?.pendingAction, id == routine.id {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                            }
                            .disabled(isBusy)
                        }
                        if routine.canEdit {
                            Button {
                                showingEditor = true
                            } label: {
                                Label(String(localized: "Edit routine"), systemImage: "pencil")
                            }
                            .disabled(isBusy || (detail == nil && routine.spec == nil))
                        }
                        if supportsDetail(routine), detail == nil, !isBusy {
                            Button {
                                guard let currentSnap = self.reduced?.snapshot, !isBusy else { return }
                                requestedDetail = true
                                Task {
                                    await BotConfigStore.shared.sendAction(
                                        .openRoutine(seq: currentSnap.seq, id: routine.id),
                                        summary: "Opened \(routine.label)",
                                        accountId: accountId,
                                        messageId: messageId
                                    )
                                }
                            } label: {
                                Label(String(localized: "Reload details"), systemImage: "arrow.clockwise")
                            }
                            .disabled(isBusy)
                        }
                    }

                    if routine.canDelete {
                        Section {
                            Button(role: .destructive) {
                                pendingDeleteSeq = snapshot.seq
                                showingDeleteConfirm = true
                            } label: {
                                Text(String(localized: "Delete routine"))
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .disabled(isBusy)
                        }
                    }
                }
                .navigationTitle(routine.label)
                .navigationBarTitleDisplayMode(.inline)
                .onChange(of: liveDetail) { _, newDetail in
                    if let newDetail {
                        cachedDetail = newDetail
                    }
                }
                .task(id: "\(routineId)-\(isBusy)") {
                    if let liveDetail {
                        cachedDetail = liveDetail
                        return
                    }
                    // Send at most one automatic `open_routine` per explicit navigation; retries are user-initiated.
                    guard supportsDetail(routine), detail == nil, !isBusy, !requestedDetail else { return }
                    requestedDetail = true
                    await BotConfigStore.shared.sendAction(
                        .openRoutine(seq: snapshot.seq, id: routine.id),
                        summary: "Opened \(routine.label)",
                        accountId: accountId,
                        messageId: messageId
                    )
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
                        guard let expectedSeq = pendingDeleteSeq,
                            let currentSnap = self.reduced?.snapshot,
                            currentSnap.seq == expectedSeq,
                            currentSnap.state == .open,
                            self.reduced?.pendingAction == nil
                        else { return }
                        Task {
                            let ok = await BotConfigStore.shared.sendAction(
                                .deleteRoutine(seq: currentSnap.seq, id: routine.id),
                                summary: "Deleted \(routine.label)",
                                accountId: accountId,
                                messageId: messageId
                            )
                            if ok { dismiss() }
                        }
                    }
                } message: {
                    Text(String(localized: "This removes the routine from the bot."))
                }
            } else {
                ProgressView()
                    .onAppear { dismiss() }
            }
        }
        .onChange(of: routine == nil) { _, gone in
            if gone { dismiss() }
        }
    }

    @ViewBuilder
    private func statusLabel(_ status: String?) -> some View {
        switch status {
        case "ok":
            Text(String(localized: "OK")).foregroundStyle(.green)
        case "no_reply":
            Text(String(localized: "No reply")).foregroundStyle(.secondary)
        case "error":
            Text(String(localized: "Error")).foregroundStyle(.red)
        case "skipped_budget":
            Text(String(localized: "Skipped")).foregroundStyle(.orange)
        default:
            EmptyView()
        }
    }
}

private struct BotConfigRoutineEditorSheet: View {
    enum ScheduleKind: String, CaseIterable, Identifiable {
        case every
        case daily
        case weekdays

        var id: String { rawValue }

        var title: String {
            switch self {
            case .every: String(localized: "Every…")
            case .daily: String(localized: "Daily")
            case .weekdays: String(localized: "Weekdays")
            }
        }
    }

    let accountId: Int
    let messageId: Int
    let routine: BotConfigRoutine
    let detail: BotConfigRoutineDetail?

    @Environment(\.dismiss) private var dismiss
    @State private var promptDraft: String
    @State private var scheduleKind: ScheduleKind
    @State private var intervalMinutes: Int
    @State private var dailyTime: Date
    @State private var timeZoneId: String
    @State private var scheduleTouched = false
    @State private var waitingForSaveSeq: Int?
    @State private var submittedBaseRev: String?
    @State private var submittedPrompt: String?
    @State private var submittedSpec: BotConfigRoutineScheduleSpec?
    @State private var saveError: String?

    private let initialPrompt: String
    private let initialSpec: BotConfigRoutineScheduleSpec?
    private let canEditPrompt: Bool

    init(accountId: Int, messageId: Int, routine: BotConfigRoutine, detail: BotConfigRoutineDetail?) {
        self.accountId = accountId
        self.messageId = messageId
        self.routine = routine
        self.detail = detail
        let editablePrompt = detail?.editable == true
        self.canEditPrompt = editablePrompt
        let loadedPrompt = detail?.prompt ?? routine.summary ?? ""
        self.initialPrompt = loadedPrompt
        self.initialSpec = routine.spec
        _promptDraft = State(initialValue: loadedPrompt)

        let defaultTz = TimeZone.current.identifier
        switch routine.spec {
        case .every(let minutes):
            _scheduleKind = State(initialValue: .every)
            _intervalMinutes = State(initialValue: min(43_200, max(15, minutes)))
            _dailyTime = State(initialValue: Self.dateFrom(hour: 8, minute: 0))
            _timeZoneId = State(initialValue: defaultTz)
        case .daily(let days, let hour, let minute, let tz):
            _scheduleKind = State(initialValue: days == "weekdays" ? .weekdays : .daily)
            _intervalMinutes = State(initialValue: 60)
            _dailyTime = State(initialValue: Self.dateFrom(hour: hour, minute: minute))
            _timeZoneId = State(initialValue: tz)
        case nil:
            _scheduleKind = State(initialValue: .every)
            _intervalMinutes = State(initialValue: 60)
            _dailyTime = State(initialValue: Self.dateFrom(hour: 8, minute: 0))
            _timeZoneId = State(initialValue: defaultTz)
        }
    }

    private static func dateFrom(hour: Int, minute: Int) -> Date {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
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

    private var liveSnapshot: BotConfigSnapshot? {
        BotConfigStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot
    }

    private var isValid: Bool {
        guard waitingForSaveSeq == nil,
            let snap = liveSnapshot,
            let baseRev = detail?.rev ?? routine.rev
        else { return false }
        let p = promptToSend
        let s = specToSend
        guard p != nil || s != nil else { return false }
        if let p {
            let count = p.unicodeScalars.count
            guard count >= 1 && count <= BotConfigReducer.maxRoutinePromptCodePoints else { return false }
        }
        return BotConfigReducer.encodeAction(
            .updateRoutine(seq: snap.seq, id: routine.id, baseRev: baseRev, prompt: p, spec: s),
            summary: "Updated \(routine.label)",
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
                            .foregroundStyle(.red)
                    }
                }

                Section(String(localized: "Schedule")) {
                    Picker(String(localized: "Type"), selection: $scheduleKind) {
                        ForEach(ScheduleKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: scheduleKind) { _, _ in scheduleTouched = true }

                    if scheduleKind == .every {
                        Stepper(value: $intervalMinutes, in: 15...43_200, step: 15) {
                            HStack {
                                Text(String(localized: "Interval"))
                                Spacer()
                                Text(formatInterval(intervalMinutes))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onChange(of: intervalMinutes) { _, _ in scheduleTouched = true }
                    } else {
                        DatePicker(
                            String(localized: "Time"),
                            selection: $dailyTime,
                            displayedComponents: .hourAndMinute
                        )
                        .onChange(of: dailyTime) { _, _ in scheduleTouched = true }
                        Picker(String(localized: "Time zone"), selection: $timeZoneId) {
                            ForEach(commonTimeZones, id: \.self) { tz in
                                Text(tz).tag(tz)
                            }
                        }
                        .onChange(of: timeZoneId) { _, _ in scheduleTouched = true }
                    }
                }

                Section {
                    if canEditPrompt {
                        TextEditor(text: $promptDraft)
                            .font(.body)
                            .frame(minHeight: 150)
                            .disabled(waitingForSaveSeq != nil)
                    } else {
                        Text(promptDraft)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(String(localized: "Instruction"))
                } footer: {
                    if !canEditPrompt {
                        Text(
                            String(
                                localized:
                                    "Prompt is read-only because it could not be loaded in full. You can still update the schedule."
                            )
                        )
                        .foregroundStyle(.orange)
                    } else {
                        let count = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
                        Text(verbatim: "\(count) / \(BotConfigReducer.maxRoutinePromptCodePoints)")
                            .foregroundStyle(
                                count > BotConfigReducer.maxRoutinePromptCodePoints ? Color.red : Color.secondary)
                    }
                }
            }
            .disabled(waitingForSaveSeq != nil)
            .onChange(of: liveSnapshot?.seq ?? 0) { _, newSeq in
                guard let waiting = waitingForSaveSeq, newSeq > waiting else { return }
                waitingForSaveSeq = nil
                let updatedRoutine = liveSnapshot?.routines.first(where: { $0.id == routine.id })
                let updatedDetail = liveSnapshot?.routineDetail?.id == routine.id ? liveSnapshot?.routineDetail : nil
                let currentRev = updatedDetail?.rev ?? updatedRoutine?.rev
                // A new revision confirms the save even if the bot trimmed `routineDetail.prompt` to fit the snapshot budget.
                let revChanged = currentRev != nil && currentRev != submittedBaseRev
                let specMatches = submittedSpec == nil || updatedRoutine?.spec == submittedSpec
                let applied = revChanged && specMatches
                submittedBaseRev = nil
                submittedPrompt = nil
                submittedSpec = nil
                if applied {
                    dismiss()
                } else {
                    let notice = liveSnapshot?.notice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    saveError = notice.isEmpty ? String(localized: "Could not save routine.") : notice
                }
            }
            .navigationTitle(String(localized: "Edit routine"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        guard let snap = liveSnapshot,
                            let baseRev = detail?.rev ?? routine.rev
                        else { return }
                        saveError = nil
                        let seq = snap.seq
                        let promptArg = promptToSend
                        let specArg = specToSend
                        waitingForSaveSeq = seq
                        submittedBaseRev = baseRev
                        submittedPrompt = promptArg
                        submittedSpec = specArg
                        Task {
                            let ok = await BotConfigStore.shared.sendAction(
                                .updateRoutine(
                                    seq: seq,
                                    id: routine.id,
                                    baseRev: baseRev,
                                    prompt: promptArg,
                                    spec: specArg
                                ),
                                summary: "Updated \(routine.label)",
                                accountId: accountId,
                                messageId: messageId
                            )
                            if !ok {
                                waitingForSaveSeq = nil
                                submittedBaseRev = nil
                                submittedPrompt = nil
                                submittedSpec = nil
                                saveError =
                                    BotConfigStore.shared.errorMessage(
                                        accountId: accountId, messageId: messageId)
                                    ?? String(localized: "Could not save routine.")
                            }
                        }
                    }
                    .disabled(!isValid)
                }
            }
        }
    }

    private func formatInterval(_ minutes: Int) -> String {
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return "\(hours) h"
        }
        return "\(minutes) min"
    }

    private var commonTimeZones: [String] {
        var list = [
            TimeZone.current.identifier,
            timeZoneId,
            "Europe/Madrid",
            "UTC",
            "Europe/London",
            "America/New_York",
            "America/Los_Angeles",
            "Asia/Tokyo",
        ]
        var seen: Set<String> = []
        list = list.filter { seen.insert($0).inserted && TimeZone(identifier: $0) != nil }
        return list
    }
}

private enum BotConfigDateFormatting {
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
