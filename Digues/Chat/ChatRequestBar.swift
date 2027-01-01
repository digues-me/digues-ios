import Chatmail
import SwiftUI

/// What the chat shows where the composer goes.
enum ChatBottomBar: Equatable {
    case deviceNotice, request, groupRequest, composer, draftError, none

    static func kind(
        for chat: ChatInfo?, hasReadDraft: Bool, hasDraftError: Bool, isSearching: Bool,
        isPendingGroupRequest: Bool = false
    ) -> Self {
        guard let chat else { return .none }
        if chat.isDeviceChat { return isSearching ? .none : .deviceNotice }
        // Core can't send to a request until it is accepted.
        if chat.isContactRequest { return isSearching ? .none : .request }
        if isPendingGroupRequest { return isSearching ? .none : .groupRequest }
        guard chat.canSend == true else { return .none }
        if hasReadDraft { return .composer }
        return hasDraftError && !isSearching ? .draftError : .none
    }
}

/// Shared floating glass request card for contact requests and pending group invitations.
private struct RequestActionCard: View {
    let headline: String
    let subtitle: String?
    let destructiveTitle: String
    let acceptTitle: String
    let aboveMinimizedApp: Bool
    let onDestructive: () -> Void
    let onAccept: () -> Void
    @Environment(\.diguesTheme) private var theme

    private static let buttonHeight: CGFloat = 50
    private static let padding: CGFloat = 12

    var body: some View {
        let insets = DiguesMetrics.Composer.insets(
            keyboardPresented: false,
            safeBottom: aboveMinimizedApp ? 0 : UIApplication.shared.activeWindow?.safeAreaInsets.bottom ?? 0)
        VStack(spacing: Self.padding) {
            VStack(spacing: 4) {
                Text(headline)
                    .font(DiguesTypography.chatListTitle)
                    .foregroundStyle(theme.composer.inputText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(theme.list.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
            .accessibilityElement(children: .combine)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: Self.padding) {
                    destructiveButton
                    acceptButton
                }
                VStack(spacing: 8) {
                    acceptButton
                    destructiveButton
                }
            }
        }
        .buttonStyle(.pressDim)
        .padding(Self.padding)
        .diguesGlassCard(.panel, cornerRadius: Self.buttonHeight / 2 + Self.padding)
        .padding(.horizontal, insets.horizontal)
        .padding(.bottom, insets.bottom)
    }

    private var destructiveButton: some View {
        Button(action: onDestructive) {
            Text(destructiveTitle)
                .font(DiguesTypography.compactButton)
                .foregroundStyle(theme.list.destructive)
                .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(theme.isDark ? 0.12 : 0.07))
                )
                .contentShape(Capsule(style: .continuous))
        }
    }

    private var acceptButton: some View {
        Button(action: onAccept) {
            Text(acceptTitle)
                .font(DiguesTypography.compactButton)
                .foregroundStyle(theme.composer.sendButtonIcon)
                .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.composer.sendButtonBackground)
                )
                .contentShape(Capsule(style: .continuous))
        }
    }
}

/// A contact request in the composer's place: who is asking on its own line, then two large buttons.
/// Taller than the composer on purpose; accepting animates it down to the composer.
struct ChatRequestBar: View {
    let name: String
    let aboveMinimizedApp: Bool
    let accept: () -> Void
    let block: () -> Void

    var body: some View {
        RequestActionCard(
            headline: String(localized: "\(name) wants to chat with you"),
            subtitle: nil,
            destructiveTitle: String(localized: "Block"),
            acceptTitle: String(localized: "Accept"),
            aboveMinimizedApp: aboveMinimizedApp,
            onDestructive: block,
            onAccept: accept
        )
    }
}

/// Pending group request bar in the composer's place: shows who added the user and Accept / Leave actions.
struct GroupRequestBar: View {
    let name: String
    let inviterName: String?
    let aboveMinimizedApp: Bool
    let accept: () -> Void
    let leave: () -> Void

    private var headline: String {
        if let inviterName, !inviterName.isEmpty {
            return String(localized: "\(inviterName) added you to \(name)")
        }
        return String(localized: "You were added to \(name)")
    }

    var body: some View {
        RequestActionCard(
            headline: headline,
            subtitle: String(localized: "Accept to start chatting, or leave the group."),
            destructiveTitle: String(localized: "Leave"),
            acceptTitle: String(localized: "Accept"),
            aboveMinimizedApp: aboveMinimizedApp,
            onDestructive: leave,
            onAccept: accept
        )
    }
}
