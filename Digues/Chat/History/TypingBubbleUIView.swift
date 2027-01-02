import SwiftUI
import UIKit

/// Drives the ephemeral in-chat typing bubble with 350 ms show hysteresis and a 4 s post-idle hold
/// so realtime `done`/`idle` arriving ahead of the IMAP reply swaps synchronously in one snapshot.
@MainActor @Observable final class TypingBubbleController {
    nonisolated static let showHysteresisMs = 350
    nonisolated static let postIdleHoldMs = 4_000

    private(set) var isVisible = false
    private(set) var statusText: String?
    private(set) var baselineIncomingId: Int?
    @ObservationIgnored private let showHysteresisMs: Int
    @ObservationIgnored private let postIdleHoldMs: Int
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private var suppressedPresenceAt: Date?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var pendingTask: Task<Void, Never>?

    init(
        showHysteresisMs: Int = TypingBubbleController.showHysteresisMs,
        postIdleHoldMs: Int = TypingBubbleController.postIdleHoldMs,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.showHysteresisMs = showHysteresisMs
        self.postIdleHoldMs = postIdleHoldMs
        self.sleep = sleep
    }

    /// Returns the newest visible incoming message id, skipping hidden `.service` rows such as Live Status anchors.
    nonisolated static func latestIncomingMessageId(in items: [HistoryItem]) -> Int? {
        for item in items.reversed() {
            if case .message(let msg, _, _, _, _, _, _, _, _) = item, !msg.isOutgoing {
                return msg.id
            }
        }
        return nil
    }

    /// Synchronous visibility check used by `displayedHistoryItems` so `.typing` never coexists
    /// for even a single frame with a newly arrived incoming message.
    func shouldDisplay(latestIncomingMessageId: Int?) -> Bool {
        guard isVisible else { return false }
        if initialized, let latest = latestIncomingMessageId, latest != baselineIncomingId {
            return false
        }
        return true
    }

    func update(
        presence: PresenceStore.ActivePresence?,
        latestIncomingMessageId: Int?,
        isHistoryLoaded: Bool = true
    ) {
        if isHistoryLoaded {
            if !initialized {
                initialized = true
                baselineIncomingId = latestIncomingMessageId
            } else if latestIncomingMessageId != nil && latestIncomingMessageId != baselineIncomingId {
                baselineIncomingId = latestIncomingMessageId
                generation &+= 1
                pendingTask?.cancel()
                pendingTask = nil
                isVisible = false
                statusText = nil
                suppressedPresenceAt = presence?.receivedAt
                return
            }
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
            if let suppressed = suppressedPresenceAt, let receivedAt = presence?.receivedAt, receivedAt <= suppressed {
                return
            }
            suppressedPresenceAt = nil
            statusText = presence?.kind == .typing ? nil : presence?.displayText
            if isVisible {
                pendingTask?.cancel()
                pendingTask = nil
                return
            }
            guard pendingTask == nil else { return }
            let capturedGeneration = generation
            let delayMs = showHysteresisMs
            let sleep = sleep
            pendingTask = Task { [weak self] in
                do {
                    try await sleep(.milliseconds(delayMs))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.generation == capturedGeneration else { return }
                self.pendingTask = nil
                self.isVisible = true
            }
        } else {
            suppressedPresenceAt = nil
            if !isVisible {
                pendingTask?.cancel()
                pendingTask = nil
                statusText = nil
                return
            }
            pendingTask?.cancel()
            let capturedGeneration = generation
            let delayMs = postIdleHoldMs
            let sleep = sleep
            pendingTask = Task { [weak self] in
                do {
                    try await sleep(.milliseconds(delayMs))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.generation == capturedGeneration else { return }
                self.pendingTask = nil
                self.isVisible = false
                self.statusText = nil
            }
        }
    }

    func reset() {
        generation &+= 1
        pendingTask?.cancel()
        pendingTask = nil
        isVisible = false
        statusText = nil
        initialized = false
        baselineIncomingId = nil
        suppressedPresenceAt = nil
    }

    func awaitPendingTaskForTesting() async {
        await pendingTask?.value
    }
}

/// Expressive pure UIKit + CoreGraphics + CADisplayLink 3-dot wave sized specifically for chat bubbles.
final class TypingBubbleDotsUIView: UIView {
    static let dotsSize = CGSize(width: 44, height: 22)

    var dotColor: UIColor {
        didSet { setNeedsDisplay() }
    }

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = CACurrentMediaTime()
    private var elapsed: CFTimeInterval = 0

    @MainActor private final class DisplayLinkProxy: NSObject {
        weak var target: TypingBubbleDotsUIView?
        init(target: TypingBubbleDotsUIView) { self.target = target }
        @objc func tick(_ link: CADisplayLink) { target?.tick(link) }
    }

    init(color: UIColor) {
        self.dotColor = color
        super.init(frame: CGRect(origin: .zero, size: Self.dotsSize))
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TypingBubbleDotsUIView, _) in
            view.setNeedsDisplay()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleReduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        displayLink?.invalidate()
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                stopAnimation()
            } else if window != nil {
                startAnimation()
            }
        }
    }

    @objc private func handleReduceMotionChanged() {
        if window != nil && !isHidden {
            startAnimation()
        }
    }

    override var intrinsicContentSize: CGSize { Self.dotsSize }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && !isHidden {
            startAnimation()
        } else {
            stopAnimation()
        }
    }

    private func startAnimation() {
        stopAnimation()
        if UIAccessibility.isReduceMotionEnabled || isHidden {
            elapsed = 0
            setNeedsDisplay()
            return
        }
        startTime = CACurrentMediaTime()
        let link = CADisplayLink(target: DisplayLinkProxy(target: self), selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func tick(_ link: CADisplayLink) {
        elapsed = link.timestamp - startTime
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.clear(bounds)
        let resolved = dotColor.resolvedColor(with: traitCollection)
        let reduced = UIAccessibility.isReduceMotionEnabled

        let baseDiameter: CGFloat = 8.0
        let spacing: CGFloat = 13.0
        let cycle: CFTimeInterval = 1.15
        let stagger: CFTimeInterval = 0.16
        let bounceHeight: CGFloat = 5.5
        let baselineY = bounds.midY + 1.5
        let startX = bounds.midX - spacing

        for i in 0..<3 {
            let phase: CGFloat
            if reduced {
                phase = 0.35
            } else {
                let t =
                    ((elapsed - Double(i) * stagger).truncatingRemainder(dividingBy: cycle) + cycle)
                    .truncatingRemainder(dividingBy: cycle) / cycle
                // Active hop occupies first 58% of each cycle; rests cleanly on baseline for the rest.
                if t < 0.58 {
                    let u = t / 0.58
                    phase = CGFloat(sin(u * .pi))
                } else {
                    phase = 0
                }
            }

            let scale: CGFloat = reduced ? 1.0 : (0.88 + 0.22 * phase)
            let diameter = baseDiameter * scale
            let alpha: CGFloat = reduced ? 0.72 : (0.45 + 0.55 * phase)
            let cx = startX + CGFloat(i) * spacing
            let cy = baselineY - (reduced ? 0 : bounceHeight * phase)

            context.setFillColor(resolved.withAlphaComponent(alpha).cgColor)
            context.fillEllipse(
                in: CGRect(x: cx - diameter / 2, y: cy - diameter / 2, width: diameter, height: diameter))
        }
    }
}

/// Pure UIKit incoming typing bubble (`A1`) with fixed height matching a one-line incoming message bubble.
final class TypingBubbleUIView: UIView {
    static let bubbleHeight: CGFloat = 38
    static let verticalPadding: CGFloat = 2
    static let rowHeight: CGFloat = bubbleHeight + verticalPadding * 2

    private let bubbleView = UIView()
    private let dotsView: TypingBubbleDotsUIView
    private let statusLabel = UILabel()
    private var bubbleLeadingConstraint: NSLayoutConstraint?
    private var compactTrailingConstraint: NSLayoutConstraint?
    private var expandedConstraints: [NSLayoutConstraint] = []
    private var currentStroke: UIColor?
    private var onTap: (() -> Void)?

    var bubbleFrame: CGRect { bubbleView.frame }
    var statusTextForTesting: String? { statusLabel.isHidden ? nil : statusLabel.text }

    override init(frame: CGRect) {
        self.dotsView = TypingBubbleDotsUIView(color: .secondaryLabel)
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Typing")

        bubbleView.layer.cornerRadius = 19
        bubbleView.layer.cornerCurve = .continuous
        bubbleView.layer.borderWidth = 0.5
        bubbleView.clipsToBounds = true
        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.isUserInteractionEnabled = true
        addSubview(bubbleView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        bubbleView.addGestureRecognizer(tap)

        dotsView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.addSubview(dotsView)

        statusLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.maximumContentSizeCategory = .extraLarge
        statusLabel.numberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        bubbleView.addSubview(statusLabel)

        let leadingConstraint = bubbleView.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: DiguesMetrics.Bubble.incomingLeadingInset(reservesAvatarColumn: false))
        bubbleLeadingConstraint = leadingConstraint

        let compactTrailing = dotsView.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12)
        compactTrailingConstraint = compactTrailing

        expandedConstraints = [
            statusLabel.leadingAnchor.constraint(equalTo: dotsView.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -14),
            statusLabel.centerYAnchor.constraint(equalTo: bubbleView.centerYAnchor),
        ]

        NSLayoutConstraint.activate([
            leadingConstraint,
            bubbleView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            bubbleView.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalPadding),
            bubbleView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalPadding),
            bubbleView.heightAnchor.constraint(equalToConstant: Self.bubbleHeight),

            dotsView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12),
            dotsView.centerYAnchor.constraint(equalTo: bubbleView.centerYAnchor),
            dotsView.widthAnchor.constraint(equalToConstant: TypingBubbleDotsUIView.dotsSize.width),
            dotsView.heightAnchor.constraint(equalToConstant: TypingBubbleDotsUIView.dotsSize.height),
            compactTrailing,
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TypingBubbleUIView, _) in
            view.refreshBorderColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(
        fill: UIColor,
        stroke: UIColor?,
        dotColor: UIColor,
        reservesAvatarColumn: Bool = false,
        statusText: String? = nil,
        onTap: (() -> Void)? = nil
    ) {
        bubbleView.backgroundColor = fill
        currentStroke = stroke
        refreshBorderColor()
        dotsView.dotColor = dotColor
        statusLabel.textColor = dotColor
        bubbleLeadingConstraint?.constant = DiguesMetrics.Bubble.incomingLeadingInset(
            reservesAvatarColumn: reservesAvatarColumn)

        let trimmed = statusText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedText = (trimmed?.isEmpty == false) ? trimmed : nil
        let showsStatus = resolvedText != nil
        let layoutChanged: Bool

        if showsStatus {
            let textChanged = statusLabel.text != resolvedText
            statusLabel.text = resolvedText
            if statusLabel.isHidden {
                statusLabel.isHidden = false
                compactTrailingConstraint?.isActive = false
                NSLayoutConstraint.activate(expandedConstraints)
                layoutChanged = true
            } else {
                layoutChanged = textChanged
            }
        } else if !statusLabel.isHidden {
            statusLabel.text = nil
            statusLabel.isHidden = true
            NSLayoutConstraint.deactivate(expandedConstraints)
            compactTrailingConstraint?.isActive = true
            layoutChanged = true
        } else {
            layoutChanged = false
        }

        if layoutChanged {
            setNeedsLayout()
            if window != nil && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(
                    withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    self.layoutIfNeeded()
                }
            }
        }

        self.onTap = onTap
        accessibilityLabel = resolvedText ?? String(localized: "Typing")
        accessibilityTraits = onTap != nil ? .button : []
    }

    override func accessibilityActivate() -> Bool {
        guard let onTap else { return false }
        onTap()
        return true
    }

    func simulateTapForTesting() {
        handleTap()
    }

    @objc private func handleTap() {
        onTap?()
    }

    private func refreshBorderColor() {
        let color = (currentStroke ?? UIColor.separator.withAlphaComponent(0.2)).resolvedColor(with: traitCollection)
        bubbleView.layer.borderColor = color.cgColor
    }
}

/// Thin SwiftUI host for `TypingBubbleUIView` inside `ChatHistoryView`.
struct TypingBubbleRow: View {
    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions
    var reservesAvatarColumn = false

    static let rowHeight = TypingBubbleUIView.rowHeight

    var body: some View {
        let statusText = actions.typingStatusText()
        let activeTaskMessageId: Int? =
            statusText != nil && actions.accountId > 0 && actions.chatId > 0
            ? AssistantTaskStore.shared.newestActiveMessageId(accountId: actions.accountId, chatId: actions.chatId)
            : nil

        TypingBubbleRepresentable(
            fill: UIColor(theme.bubbles.incomingFill),
            stroke: theme.bubbles.incomingStroke.map { UIColor($0) },
            dotColor: UIColor(theme.bubbles.incomingSecondaryText),
            reservesAvatarColumn: reservesAvatarColumn,
            statusText: statusText,
            onTap: activeTaskMessageId.map { id in { actions.jumpToMessage(id) } }
        )
        .frame(maxWidth: .infinity)
        .frame(height: Self.rowHeight)
    }
}

private struct TypingBubbleRepresentable: UIViewRepresentable {
    let fill: UIColor
    let stroke: UIColor?
    let dotColor: UIColor
    let reservesAvatarColumn: Bool
    let statusText: String?
    let onTap: (() -> Void)?

    func makeUIView(context: Context) -> TypingBubbleUIView {
        let view = TypingBubbleUIView()
        view.apply(
            fill: fill, stroke: stroke, dotColor: dotColor, reservesAvatarColumn: reservesAvatarColumn,
            statusText: statusText, onTap: onTap)
        return view
    }

    func updateUIView(_ uiView: TypingBubbleUIView, context: Context) {
        uiView.apply(
            fill: fill, stroke: stroke, dotColor: dotColor, reservesAvatarColumn: reservesAvatarColumn,
            statusText: statusText, onTap: onTap)
    }
}
