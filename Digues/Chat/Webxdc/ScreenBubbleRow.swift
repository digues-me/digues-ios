import Chatmail
import SwiftUI

/// Native inline chat card for `webxdc-native` `screen` v1.
/// Keeps fixed vertical geometry across all states and never renders live frames inside the chat timeline.
struct ScreenBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: ScreenReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    static func minimumWidth(for maxWidth: CGFloat) -> CGFloat { min(268, max(0, maxWidth)) }

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions

    @State private var presentedMode: ScreenMode?

    private var isOutgoing: Bool { message.isOutgoing }
    private var primaryText: Color { isOutgoing ? theme.bubbles.outgoingText : theme.bubbles.incomingText }
    private var secondaryText: Color { isOutgoing ? theme.bubbles.outgoingSecondaryText : theme.bubbles.incomingSecondaryText }
    private var accent: Color { isOutgoing ? theme.bubbles.outgoingAccentControl : theme.bubbles.incomingAccentText }
    private var accentInk: Color {
        accent == Color(hex: 0xFFFFFF) ? theme.bubbles.outgoingFill : DiguesTheme.textColor(over: [accent])
    }

    var body: some View {
        if let snapshot = state.snapshot {
            let isExpiredNow = !snapshot.state.isTerminal && Int(Date().timeIntervalSince1970) >= snapshot.expiresAt
            let effectiveTerminal = snapshot.state.isTerminal || isExpiredNow

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: iconName(for: snapshot.target.kind))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(effectiveTerminal ? secondaryText : accent)
                    Text(snapshot.title ?? snapshot.target.label ?? String(localized: "Live screen"))
                        .font(DiguesFont(size: 15, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Text(snapshot.reason)
                    .font(DiguesFont(size: 13.5, weight: .regular))
                    .foregroundStyle(secondaryText)
                    .lineLimit(2)
                    .frame(minHeight: 34, alignment: .topLeading)

                Text(statusLine(for: snapshot, isExpiredNow: isExpiredNow))
                    .font(DiguesFont(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(effectiveTerminal ? secondaryText : accent)
                    .lineLimit(1)

                actionRow(for: snapshot, isExpiredNow: isExpiredNow)
                    .frame(minHeight: 36)

                if showsMeta {
                    meta.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(minWidth: Self.minimumWidth(for: maxWidth))
            .transaction { $0.animation = nil }
            #if os(iOS)
                .fullScreenCover(
                    isPresented: Binding(
                        get: { presentedMode != nil },
                        set: { if !$0 { presentedMode = nil } }
                    )
                ) {
                    if let mode = presentedMode {
                        ScreenViewerPresenter(
                            accountId: actions.accountId,
                            messageId: message.id,
                            initialMode: mode,
                            onDismiss: { presentedMode = nil }
                        )
                        .ignoresSafeArea()
                    }
                }
            #endif
        }
    }

    private func iconName(for kind: ScreenTargetKind) -> String {
        switch kind {
        case .browserTab: "globe"
        case .desktop: "desktopcomputer"
        case .simulator: "iphone"
        }
    }

    private func statusLine(for snapshot: ScreenSnapshot, isExpiredNow: Bool) -> String {
        if state.pendingAction != nil {
            return String(localized: "Updating…")
        }
        if isExpiredNow || snapshot.state == .expired {
            return String(localized: "Session expired")
        }
        switch snapshot.state {
        case .waiting:
            if snapshot.mode == .control {
                return String(localized: "Paused for you")
            }
            return snapshot.intent == .intervention
                ? String(localized: "Needs your control")
                : String(localized: "Browser ready")
        case .active:
            return snapshot.mode == .control
                ? String(localized: "You are in control")
                : String(localized: "Watching live")
        case .released:
            return String(localized: "Session ended")
        case .cancelled:
            return String(localized: "Cancelled")
        case .expired:
            return String(localized: "Session expired")
        }
    }

    @ViewBuilder
    private func actionRow(for snapshot: ScreenSnapshot, isExpiredNow: Bool) -> some View {
        if snapshot.state.isTerminal || isExpiredNow {
            Text(String(localized: "Finished"))
                .font(DiguesFont(size: 13, weight: .regular))
                .foregroundStyle(secondaryText)
        } else {
            HStack(spacing: 8) {
                if snapshot.allowControl {
                    Button {
                        presentedMode = .control
                    } label: {
                        Text(
                            snapshot.mode == .control
                                ? String(localized: "Open")
                                : String(localized: "Take control")
                        )
                        .font(DiguesFont(size: 13.5, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(accentInk)
                        .background(accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        presentedMode = .view
                    } label: {
                        Text(String(localized: "Watch live"))
                            .font(DiguesFont(size: 13.5, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(accentInk)
                            .background(accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if snapshot.mode == .control, let sid = snapshot.sid ?? ScreenStore.shared.activeSid {
                    Button {
                        Task {
                            await ScreenStore.shared.sendAction(
                                .returnControl(sid: sid), accountId: actions.accountId, messageId: message.id)
                        }
                    } label: {
                        Text(String(localized: "Return control"))
                            .font(DiguesFont(size: 13.5, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(primaryText)
                            .background(
                                secondaryText.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        Task {
                            await ScreenStore.shared.sendAction(
                                .dismiss, accountId: actions.accountId, messageId: message.id)
                        }
                    } label: {
                        Text(String(localized: "Cancel"))
                            .font(DiguesFont(size: 13.5, weight: .medium))
                            .frame(minWidth: 76, minHeight: 36)
                            .foregroundStyle(secondaryText)
                            .background(
                                secondaryText.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
