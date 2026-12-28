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

struct BotConfigSheet: View {
    let accountId: Int
    let chatId: Int
    let messageId: Int?
    let messages: () -> [ChatMessage]
    let onRequestConfig: () -> Void

    private struct PendingDeleteRoutine {
        let messageId: Int
        let seq: Int
        let routine: BotConfigRoutine
    }

    @Environment(\.dismiss) private var dismiss
    @State private var timedOut = false
    @State private var retryNonce = 0
    @State private var pendingDeleteRoutine: PendingDeleteRoutine?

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

    var body: some View {
        NavigationStack {
            Group {
                if let activeMessageId, let snapshot = reduced?.snapshot {
                    let isBusy = reduced?.pendingAction != nil || snapshot.state == .closed
                    Form {
                        if let errorMessage {
                            Section {
                                Text(errorMessage)
                                    .foregroundStyle(.red)
                                    .font(.footnote)
                            }
                        } else if let notice = snapshot.notice {
                            Section {
                                Text(notice)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !snapshot.documents.isEmpty {
                            Section(String(localized: "Documents")) {
                                ForEach(snapshot.documents) { doc in
                                    NavigationLink {
                                        BotConfigDocumentEditor(
                                            accountId: accountId,
                                            messageId: activeMessageId,
                                            snapshot: snapshot,
                                            document: doc,
                                            isBusy: isBusy
                                        )
                                    } label: {
                                        HStack {
                                            Text(doc.name)
                                            Spacer()
                                            Text(doc.rev)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }

                        if !snapshot.routines.isEmpty {
                            Section(String(localized: "Routines")) {
                                ForEach(snapshot.routines) { routine in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(routine.label)
                                            if let schedule = routine.schedule {
                                                Text(schedule)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if routine.canRunNow {
                                            Button(String(localized: "Run")) {
                                                Task {
                                                    await BotConfigStore.shared.sendAction(
                                                        .runRoutine(seq: snapshot.seq, id: routine.id),
                                                        summary: "Ran \(routine.label)",
                                                        accountId: accountId,
                                                        messageId: activeMessageId
                                                    )
                                                }
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .disabled(isBusy)
                                        }
                                        Toggle(
                                            routine.label,
                                            isOn: Binding(
                                                get: { routineEnabled(routine) },
                                                set: { nextValue in
                                                    Task {
                                                        await BotConfigStore.shared.sendAction(
                                                            .toggleRoutine(
                                                                seq: snapshot.seq, id: routine.id, enabled: nextValue),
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
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        if routine.canDelete {
                                            Button(String(localized: "Delete"), role: .destructive) {
                                                pendingDeleteRoutine = PendingDeleteRoutine(
                                                    messageId: activeMessageId,
                                                    seq: snapshot.seq,
                                                    routine: routine
                                                )
                                            }
                                            .disabled(isBusy)
                                        }
                                    }
                                }
                            }
                        }

                        if !snapshot.settings.isEmpty {
                            Section(String(localized: "Settings")) {
                                ForEach(snapshot.settings) { setting in
                                    switch setting.value {
                                    case .toggle(let current):
                                        Toggle(
                                            setting.label,
                                            isOn: Binding(
                                                get: { settingBool(setting, fallback: current) },
                                                set: { nextValue in
                                                    Task {
                                                        await BotConfigStore.shared.sendAction(
                                                            .setSettingBool(
                                                                seq: snapshot.seq, id: setting.id, value: nextValue),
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
                                        .disabled(isBusy)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle(snapshot.title)
                    .confirmationDialog(
                        pendingDeleteRoutine.map { String(localized: "Delete \($0.routine.label)?") } ?? "",
                        isPresented: Binding(
                            get: { pendingDeleteRoutine != nil },
                            set: { if !$0 { pendingDeleteRoutine = nil } }
                        ),
                        titleVisibility: .visible,
                        presenting: pendingDeleteRoutine
                    ) { pending in
                        Button(String(localized: "Delete"), role: .destructive) {
                            guard let currentMsgId = self.activeMessageId,
                                currentMsgId == pending.messageId,
                                let currentSnap = self.reduced?.snapshot,
                                currentSnap.seq == pending.seq,
                                currentSnap.state == .open,
                                self.reduced?.pendingAction == nil,
                                currentSnap.routines.contains(where: { $0.id == pending.routine.id && $0.canDelete })
                            else { return }
                            Task {
                                await BotConfigStore.shared.sendAction(
                                    .deleteRoutine(seq: currentSnap.seq, id: pending.routine.id),
                                    summary: "Deleted \(pending.routine.label)",
                                    accountId: accountId,
                                    messageId: currentMsgId
                                )
                            }
                        }
                    } message: { _ in
                        Text(String(localized: "This removes the routine from the bot."))
                    }
                } else if timedOut {
                    VStack(spacing: 12) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Button(String(localized: "Retry")) {
                            timedOut = false
                            retryNonce += 1
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .navigationTitle(String(localized: "Settings"))
                } else {
                    ProgressView()
                        .navigationTitle(String(localized: "Settings"))
                }
            }
            .task(id: retryNonce) {
                guard messageId == nil else { return }
                timedOut = false
                if await BotConfigStore.shared.discoverLatest(
                    in: messages(), accountId: accountId, chatId: chatId) != nil
                {
                    return
                }
                onRequestConfig()
                for _ in 0..<20 {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    if await BotConfigStore.shared.discoverLatest(
                        in: messages(), accountId: accountId, chatId: chatId) != nil
                    {
                        return
                    }
                }
                timedOut = true
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
    }
}

private struct BotConfigDocumentEditor: View {
    let accountId: Int
    let messageId: Int
    let snapshot: BotConfigSnapshot
    let document: BotConfigDocument
    let isBusy: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var initialBaseRev: String

    init(
        accountId: Int, messageId: Int, snapshot: BotConfigSnapshot, document: BotConfigDocument, isBusy: Bool
    ) {
        self.accountId = accountId
        self.messageId = messageId
        self.snapshot = snapshot
        self.document = document
        self.isBusy = isBusy
        _draft = State(initialValue: document.content)
        _initialBaseRev = State(initialValue: document.rev)
    }

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $draft)
                .font(.body.monospaced())
                .disabled(!document.editable || isBusy)
                .padding(.horizontal, 12)
        }
        .navigationTitle(document.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if document.editable {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        Task {
                            let ok = await BotConfigStore.shared.sendAction(
                                .updateDocument(
                                    seq: snapshot.seq, id: document.id, baseRev: initialBaseRev, content: draft),
                                summary: "Updated \(document.name)",
                                accountId: accountId,
                                messageId: messageId
                            )
                            if ok { dismiss() }
                        }
                    }
                    .disabled(isBusy || draft == document.content)
                }
            }
        }
    }
}
