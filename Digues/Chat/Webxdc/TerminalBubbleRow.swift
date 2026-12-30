import Chatmail
import SwiftUI

/// Native inline chat card for `webxdc-native` `terminal` v1.
/// Displays metadata only (title, shell, cwd, dimensions, state) with fixed height and zero live terminal output.
struct TerminalBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: TerminalReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    static func minimumWidth(for maxWidth: CGFloat) -> CGFloat { min(268, max(0, maxWidth)) }

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions

    @State private var presentedMode: TerminalMode?

    private var isOutgoing: Bool { message.isOutgoing }
    private var primaryText: Color { isOutgoing ? theme.bubbles.outgoingText : theme.bubbles.incomingText }
    private var secondaryText: Color { isOutgoing ? theme.bubbles.outgoingSecondaryText : theme.bubbles.incomingSecondaryText }
    private var accent: Color { isOutgoing ? theme.bubbles.outgoingAccentControl : theme.bubbles.incomingAccentText }
    private var accentInk: Color {
        accent == Color(hex: 0xFFFFFF) ? theme.bubbles.outgoingFill : DiguesTheme.textColor(over: [accent])
    }

    var body: some View {
        if let snapshot = state.snapshot {
            let isExpiredNow: Bool = {
                guard !snapshot.state.isTerminal, let exp = snapshot.expiresAt else { return false }
                return Int(Date().timeIntervalSince1970) >= exp
            }()
            let effectiveTerminal = snapshot.state.isTerminal || isExpiredNow

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "apple.terminal")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(effectiveTerminal ? secondaryText : accent)
                    Text(snapshot.title ?? String(localized: "Terminal"))
                        .font(DiguesFont(size: 15, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Text(subtitleLine(for: snapshot))
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(statusLine(for: snapshot, isExpiredNow: isExpiredNow))
                    .font(DiguesFont(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(statusColor(for: snapshot, isExpiredNow: isExpiredNow))
                    .lineLimit(1)

                if !effectiveTerminal {
                    HStack(spacing: 8) {
                        Button {
                            DiguesHaptics.tap()
                            presentedMode = .view
                        } label: {
                            Text(String(localized: "Open"))
                                .font(DiguesFont(size: 14, weight: .semibold))
                                .foregroundStyle(accentInk)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(accent, in: .capsule)
                        }
                        .buttonStyle(.plain)

                        if snapshot.allowControl {
                            Button {
                                DiguesHaptics.tap()
                                presentedMode = .control
                            } label: {
                                Text(String(localized: "Take control"))
                                    .font(DiguesFont(size: 14, weight: .medium))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 34)
                                    .background(accent.opacity(0.14), in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(minHeight: 36)
                }

                if showsMeta {
                    meta.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(minWidth: Self.minimumWidth(for: maxWidth))
            .transaction { $0.animation = nil }
            .fullScreenCover(
                isPresented: Binding(
                    get: { presentedMode != nil },
                    set: { if !$0 { presentedMode = nil } }
                )
            ) {
                if let mode = presentedMode {
                    TerminalViewerPresenter(
                        accountId: actions.accountId,
                        messageId: message.id,
                        initialMode: mode,
                        onDismiss: { presentedMode = nil }
                    )
                    .ignoresSafeArea()
                }
            }
        }
    }

    private func subtitleLine(for snapshot: TerminalSnapshot) -> String {
        var parts: [String] = []
        if let shell = snapshot.shell { parts.append(shell) }
        if let cwd = snapshot.cwd { parts.append(cwd) }
        if let cols = snapshot.cols, let rows = snapshot.rows {
            parts.append("\(cols)×\(rows)")
        }
        return parts.isEmpty ? snapshot.transport : parts.joined(separator: " · ")
    }

    private func statusLine(for snapshot: TerminalSnapshot, isExpiredNow: Bool) -> String {
        if isExpiredNow || snapshot.state == .expired { return String(localized: "Session expired") }
        switch snapshot.state {
        case .waiting:
            return snapshot.allowControl ? String(localized: "Ready · Control available") : String(localized: "Ready · View only")
        case .active:
            return snapshot.mode == .control ? String(localized: "Live · Control") : String(localized: "Live · View only")
        case .closed:
            if let code = snapshot.exitCode {
                return String(localized: "Exited \(code)")
            }
            return String(localized: "Closed")
        case .cancelled:
            return String(localized: "Cancelled")
        case .expired:
            return String(localized: "Session expired")
        }
    }

    private func statusColor(for snapshot: TerminalSnapshot, isExpiredNow: Bool) -> Color {
        if isExpiredNow || snapshot.state == .expired || snapshot.state == .cancelled { return secondaryText }
        if snapshot.state == .closed, let code = snapshot.exitCode, code != 0 { return .red }
        return snapshot.state == .active ? accent : secondaryText
    }
}
