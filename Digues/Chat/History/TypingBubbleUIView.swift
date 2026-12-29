import SwiftUI
import UIKit

/// Drives the ephemeral in-chat typing bubble with 350 ms show hysteresis and a 4 s post-idle hold
/// so realtime `done`/`idle` arriving ahead of the IMAP reply swaps synchronously in one snapshot.
@MainActor @Observable final class TypingBubbleController {
    nonisolated static let showHysteresisMs = 350
    nonisolated static let postIdleHoldMs = 4_000

    private(set) var isVisible = false
    private(set) var baselineIncomingId: Int?
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private var pendingTask: Task<Void, Never>?

    /// Synchronous visibility check used by `displayedHistoryItems` so `.typing` never coexists
    /// for even a single frame with a newly arrived incoming message.
    func shouldDisplay(latestIncomingMessageId: Int?) -> Bool {
        guard isVisible else { return false }
        if let latest = latestIncomingMessageId, latest != baselineIncomingId {
            return false
        }
        return true
    }

    func update(presence: PresenceStore.ActivePresence?, latestIncomingMessageId: Int?) {
        if !initialized {
            initialized = true
            baselineIncomingId = latestIncomingMessageId
        } else if latestIncomingMessageId != nil && latestIncomingMessageId != baselineIncomingId {
            baselineIncomingId = latestIncomingMessageId
            pendingTask?.cancel()
            pendingTask = nil
            isVisible = false
            return
        }

        let wantsTyping: Bool
        if let kind = presence?.kind {
            switch kind {
            case .typing, .thinking, .searching, .working:
                wantsTyping = true
            default:
                wantsTyping = false
            }
        } else {
            wantsTyping = false
        }

        if wantsTyping {
            if isVisible {
                pendingTask?.cancel()
                pendingTask = nil
                return
            }
            guard pendingTask == nil else { return }
            let capturedBaseline = baselineIncomingId
            pendingTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(Self.showHysteresisMs))
                } catch {
                    return
                }
                guard let self, self.baselineIncomingId == capturedBaseline else { return }
                self.pendingTask = nil
                self.isVisible = true
            }
        } else {
            if !isVisible {
                pendingTask?.cancel()
                pendingTask = nil
                return
            }
            pendingTask?.cancel()
            pendingTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(Self.postIdleHoldMs))
                } catch {
                    return
                }
                guard let self else { return }
                self.pendingTask = nil
                self.isVisible = false
            }
        }
    }

    func reset() {
        pendingTask?.cancel()
        pendingTask = nil
        isVisible = false
        initialized = false
        baselineIncomingId = nil
    }
}

/// Pure UIKit incoming typing bubble (`A1`) with fixed height matching a one-line incoming message bubble.
final class TypingBubbleUIView: UIView {
    static let bubbleHeight: CGFloat = 38
    static let verticalPadding: CGFloat = 2
    static let rowHeight: CGFloat = bubbleHeight + verticalPadding * 2

    private let bubbleView = UIView()
    private let indicator: ChatActivityIndicatorUIView
    private var currentStroke: UIColor?

    override init(frame: CGRect) {
        self.indicator = ChatActivityIndicatorUIView(kind: .typing, color: .secondaryLabel)
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Typing")

        bubbleView.layer.cornerRadius = 18
        bubbleView.layer.cornerCurve = .continuous
        bubbleView.layer.borderWidth = 0.5
        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubbleView)

        indicator.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.addSubview(indicator)

        NSLayoutConstraint.activate([
            bubbleView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            bubbleView.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalPadding),
            bubbleView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalPadding),
            bubbleView.heightAnchor.constraint(equalToConstant: Self.bubbleHeight),
            bubbleView.widthAnchor.constraint(equalToConstant: 56),

            indicator.centerXAnchor.constraint(equalTo: bubbleView.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: bubbleView.centerYAnchor),
            indicator.widthAnchor.constraint(equalToConstant: ChatActivityIndicatorUIView.indicatorSize.width),
            indicator.heightAnchor.constraint(equalToConstant: ChatActivityIndicatorUIView.indicatorSize.height),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TypingBubbleUIView, _) in
            view.refreshBorderColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(fill: UIColor, stroke: UIColor?, dotColor: UIColor) {
        bubbleView.backgroundColor = fill
        currentStroke = stroke
        refreshBorderColor()
        indicator.indicatorColor = dotColor
    }

    private func refreshBorderColor() {
        let color = (currentStroke ?? UIColor.separator.withAlphaComponent(0.2)).resolvedColor(with: traitCollection)
        bubbleView.layer.borderColor = color.cgColor
    }
}

/// Thin SwiftUI host for `TypingBubbleUIView` inside `ChatHistoryView`.
struct TypingBubbleRow: View {
    @Environment(\.diguesTheme) private var theme

    static let rowHeight = TypingBubbleUIView.rowHeight

    var body: some View {
        TypingBubbleRepresentable(
            fill: UIColor(theme.bubbles.incomingFill),
            stroke: theme.bubbles.incomingStroke.map { UIColor($0) },
            dotColor: UIColor(theme.bubbles.incomingSecondaryText)
        )
        .frame(maxWidth: .infinity)
        .frame(height: Self.rowHeight)
    }
}

private struct TypingBubbleRepresentable: UIViewRepresentable {
    let fill: UIColor
    let stroke: UIColor?
    let dotColor: UIColor

    func makeUIView(context: Context) -> TypingBubbleUIView {
        let view = TypingBubbleUIView()
        view.apply(fill: fill, stroke: stroke, dotColor: dotColor)
        return view
    }

    func updateUIView(_ uiView: TypingBubbleUIView, context: Context) {
        uiView.apply(fill: fill, stroke: stroke, dotColor: dotColor)
    }
}
