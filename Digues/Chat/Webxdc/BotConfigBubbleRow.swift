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
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.bubbles.incomingAccentText)
                        .frame(width: 30, height: 30)
                        .background(theme.bubbles.incomingAccentText.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.bubbles.incomingText)
                            .lineLimit(2)
                        Text(summaryLine(for: snapshot))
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
                BotConfigSheet(accountId: actions.accountId, messageId: message.id)
            }
        }
    }

    private func summaryLine(for snapshot: BotConfigSnapshot) -> String {
        var parts: [String] = []
        if !snapshot.documents.isEmpty {
            parts.append("\(snapshot.documents.count) docs")
        }
        if !snapshot.routines.isEmpty {
            parts.append("\(snapshot.routines.count) routines")
        }
        if !snapshot.settings.isEmpty {
            parts.append("\(snapshot.settings.count) settings")
        }
        return parts.isEmpty ? String(localized: "Settings") : parts.joined(separator: " · ")
    }
}

private struct BotConfigSheet: View {
    let accountId: Int
    let messageId: Int

    @Environment(\.dismiss) private var dismiss

    private var reduced: BotConfigReducedState? {
        BotConfigStore.shared.state(accountId: accountId, messageId: messageId)
    }

    private var errorMessage: String? {
        BotConfigStore.shared.errorMessage(accountId: accountId, messageId: messageId)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = reduced?.snapshot {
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
                                            messageId: messageId,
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
                                                        messageId: messageId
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
                                                get: { routine.enabled },
                                                set: { nextValue in
                                                    Task {
                                                        await BotConfigStore.shared.sendAction(
                                                            .toggleRoutine(
                                                                seq: snapshot.seq, id: routine.id, enabled: nextValue),
                                                            summary: "\(nextValue ? "Enabled" : "Paused") \(routine.label)",
                                                            accountId: accountId,
                                                            messageId: messageId
                                                        )
                                                    }
                                                }
                                            )
                                        )
                                        .labelsHidden()
                                        .disabled(isBusy)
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
                                                get: { current },
                                                set: { nextValue in
                                                    Task {
                                                        await BotConfigStore.shared.sendAction(
                                                            .setSettingBool(
                                                                seq: snapshot.seq, id: setting.id, value: nextValue),
                                                            summary: "Updated \(setting.label)",
                                                            accountId: accountId,
                                                            messageId: messageId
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
                                                get: { current },
                                                set: { nextValue in
                                                    Task {
                                                        await BotConfigStore.shared.sendAction(
                                                            .setSettingString(
                                                                seq: snapshot.seq, id: setting.id, value: nextValue),
                                                            summary: "Updated \(setting.label)",
                                                            accountId: accountId,
                                                            messageId: messageId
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
                } else {
                    ProgressView()
                }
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

    init(
        accountId: Int, messageId: Int, snapshot: BotConfigSnapshot, document: BotConfigDocument, isBusy: Bool
    ) {
        self.accountId = accountId
        self.messageId = messageId
        self.snapshot = snapshot
        self.document = document
        self.isBusy = isBusy
        _draft = State(initialValue: document.content)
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
                                    seq: snapshot.seq, id: document.id, baseRev: document.rev, content: draft),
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
