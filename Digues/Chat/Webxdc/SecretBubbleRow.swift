import Chatmail
import SwiftUI

/// Native inline card rendered inside a chat bubble for `webxdc-native` `secret` v1 messages.
struct SecretBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: SecretReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    static func minimumWidth(for maxWidth: CGFloat) -> CGFloat { min(268, max(0, maxWidth)) }

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.openURL) private var openURL

    @State private var values: [String: String] = [:]
    @State private var revealedFields: Set<String> = []
    @State private var isSubmitting = false
    @State private var expiredTick = false

    private var isOutgoing: Bool { message.isOutgoing }
    private var primaryText: Color { isOutgoing ? theme.bubbles.outgoingText : theme.bubbles.incomingText }
    private var secondaryText: Color { isOutgoing ? theme.bubbles.outgoingSecondaryText : theme.bubbles.incomingSecondaryText }
    private var accent: Color { isOutgoing ? theme.bubbles.outgoingAccentControl : theme.bubbles.incomingAccentText }
    private var accentInk: Color {
        accent == Color(hex: 0xFFFFFF) ? theme.bubbles.outgoingFill : DiguesTheme.textColor(over: [accent])
    }

    var body: some View {
        if let snapshot = state.snapshot {
            let isExpiredNow =
                snapshot.state == .open
                && (expiredTick || Int(Date().timeIntervalSince1970) >= snapshot.expiresAt)
            let isTerminal = snapshot.state != .open || isExpiredNow
            Group {
                if isTerminal {
                    compactResolvedCard(snapshot: snapshot, isExpiredNow: isExpiredNow)
                } else {
                    openCard(snapshot: snapshot)
                }
            }
            .padding(.horizontal, 5)
            .frame(minWidth: Self.minimumWidth(for: maxWidth))
            .transaction { $0.animation = nil }
            .task(id: snapshot.expiresAt) {
                guard snapshot.state == .open else { return }
                let remaining = Double(snapshot.expiresAt) - Date().timeIntervalSince1970
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                expiredTick = true
                values.removeAll()
                revealedFields.removeAll()
            }
            .onChange(of: snapshot.state) { _, newState in
                if newState != .open {
                    values.removeAll()
                    revealedFields.removeAll()
                }
            }
            .onChange(of: snapshot.seq) { _, _ in
                values.removeAll()
                revealedFields.removeAll()
            }
            .onChange(of: snapshot.fields) { _, _ in
                values.removeAll()
                revealedFields.removeAll()
            }
        }
    }

    private func compactResolvedCard(snapshot: SecretSnapshot, isExpiredNow: Bool) -> some View {
        let iconName: String
        let statusLabel: String
        if snapshot.state == .received {
            iconName = "checkmark.shield.fill"
            statusLabel = String(localized: "Saved securely")
        } else if snapshot.state == .cancelled {
            iconName = "minus.circle"
            statusLabel = String(localized: "Declined")
        } else if snapshot.state == .expired || isExpiredNow {
            iconName = "clock"
            statusLabel = String(localized: "Expired")
        } else {
            iconName = "lock.fill"
            statusLabel = String(localized: "Closed")
        }

        let heading =
            snapshot.title ?? snapshot.prompt.split(separator: "\n").first.map(String.init) ?? String(localized: "Secret")

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(snapshot.state == .received ? accent : secondaryText)
                Text("\(heading) · \(statusLabel)")
                    .font(DiguesFont(size: 14, weight: .medium))
                    .foregroundStyle(secondaryText)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)

            if showsMeta {
                meta.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func openCard(snapshot: SecretSnapshot) -> some View {
        let isPending = state.pendingAction != nil || isSubmitting
        let errorMessage =
            snapshot.error ?? SecretStore.shared.errorMessage(accountId: actions.accountId, messageId: message.id)
        let canSubmit = canSubmitValues(for: snapshot) && actions.canSend() && !isPending

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                Text(snapshot.title ?? String(localized: "Secret request"))
                    .font(DiguesFont(size: 15, weight: .semibold))
                    .foregroundStyle(primaryText)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }

            Text(snapshot.prompt)
                .font(DiguesFont(size: 14))
                .foregroundStyle(primaryText)
                .fixedSize(horizontal: false, vertical: true)

            if let url = snapshot.url {
                Button {
                    DiguesHaptics.tap()
                    openURL(url)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .medium))
                        Text(url.host ?? url.absoluteString)
                            .font(DiguesFont(size: 13, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(snapshot.fields) { field in
                    fieldInput(field)
                }
            }

            if !snapshot.allowedHosts.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .medium))
                    Text(String(localized: "Allowed for: \(snapshot.allowedHosts.joined(separator: ", "))"))
                        .font(DiguesFont(size: 12, weight: .medium))
                        .lineLimit(2)
                }
                .foregroundStyle(secondaryText)
            }

            HStack(spacing: 5) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 11, weight: .medium))
                Text(privacyNote(for: snapshot.retention))
                    .font(DiguesFont(size: 12))
            }
            .foregroundStyle(secondaryText)

            if let errorMessage {
                Text(errorMessage)
                    .font(DiguesFont(size: 12, weight: .medium))
                    .foregroundStyle(Color.red)
            }

            HStack(spacing: 8) {
                Button {
                    DiguesHaptics.tap()
                    isSubmitting = true
                    Task {
                        let ok = await SecretStore.shared.dismiss(
                            accountId: actions.accountId, messageId: message.id, expectedSeq: snapshot.seq)
                        if ok {
                            values.removeAll()
                            revealedFields.removeAll()
                        }
                        isSubmitting = false
                    }
                } label: {
                    Text(
                        state.pendingAction == .dismiss
                            ? String(localized: "Declining…") : String(localized: "Decline")
                    )
                    .font(DiguesFont(size: 14, weight: .semibold))
                    .foregroundStyle(secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(primaryText.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isPending || !actions.canSend())

                Button {
                    DiguesHaptics.tap()
                    let payloadValues = values
                    isSubmitting = true
                    Task {
                        let ok = await SecretStore.shared.submit(
                            accountId: actions.accountId,
                            messageId: message.id,
                            expectedSeq: snapshot.seq,
                            values: payloadValues
                        )
                        if ok {
                            values.removeAll()
                            revealedFields.removeAll()
                        }
                        isSubmitting = false
                    }
                } label: {
                    Text(
                        state.pendingAction == .submit
                            ? String(localized: "Sending…") : String(localized: "Save securely")
                    )
                    .font(DiguesFont(size: 14, weight: .semibold))
                    .foregroundStyle(canSubmit ? accentInk : secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(canSubmit ? accent : primaryText.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
            .padding(.top, 2)

            if showsMeta {
                meta.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
    }

    private func fieldInput(_ field: SecretField) -> some View {
        let binding = Binding<String>(
            get: { values[field.id] ?? "" },
            set: { values[field.id] = $0 }
        )
        let isRevealed = revealedFields.contains(field.id)
        let labelText =
            field.optional
            ? String(localized: "\(field.label) (optional)")
            : field.label

        return VStack(alignment: .leading, spacing: 4) {
            Text(labelText)
                .font(DiguesFont(size: 12, weight: .medium))
                .foregroundStyle(secondaryText)

            HStack(spacing: 6) {
                Group {
                    if field.kind == .secret && !isRevealed {
                        SecureField(field.placeholder ?? "", text: binding)
                            .textContentType(contentType(for: field.autocomplete))
                            .privacySensitive()
                    } else {
                        TextField(field.placeholder ?? "", text: binding)
                            .textContentType(contentType(for: field.autocomplete))
                            .privacySensitive(field.kind == .secret)
                    }
                }
                .font(DiguesFont(size: 14))
                .foregroundStyle(primaryText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

                if field.kind == .secret {
                    Button {
                        if isRevealed {
                            revealedFields.remove(field.id)
                        } else {
                            revealedFields.insert(field.id)
                        }
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 13))
                            .foregroundStyle(secondaryText)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isRevealed ? String(localized: "Hide secret") : String(localized: "Show secret"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(primaryText.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(primaryText.opacity(0.12), lineWidth: 0.5)
            )
        }
    }

    private func canSubmitValues(for snapshot: SecretSnapshot) -> Bool {
        var nonEmptyCount = 0
        for field in snapshot.fields {
            let trimmed = (values[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if !field.optional { return false }
            } else {
                nonEmptyCount += 1
            }
        }
        return nonEmptyCount > 0
    }

    private func contentType(for autocomplete: SecretAutocomplete) -> UITextContentType? {
        switch autocomplete {
        case .off: nil
        case .username: .username
        case .password: .password
        case .oneTimeCode: .oneTimeCode
        }
    }

    private func privacyNote(for retention: SecretRetention) -> String {
        switch retention {
        case .ephemeral:
            String(localized: "Sealed for this bot · Cleared after use")
        case .task:
            String(localized: "Sealed for this bot · Cleared when this task ends")
        case .vault:
            String(localized: "Sealed for this bot · Saved to vault")
        }
    }
}
