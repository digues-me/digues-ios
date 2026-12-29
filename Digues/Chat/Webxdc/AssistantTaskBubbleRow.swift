import Chatmail
import SwiftUI
import UIKit

/// Pure value-type scheduler for narrated background-task phrases.
/// Enforces readable dwell times (5.5-8.5 s), queues newly arrived batches until the current phrase
/// has been visible for at least 5 s, and stops calmly on the last phrase instead of looping endlessly.
nonisolated struct TaskPhraseScheduler: Equatable, Sendable {
    static let minimumInterBatchDwell: TimeInterval = 5.0

    private(set) var currentBatch: [String] = []
    private(set) var currentIndex: Int = 0
    private(set) var queuedBatch: [String]?
    private(set) var displayedPhrase: String?
    private(set) var displayedAt: TimeInterval = 0

    static func dwellDuration(for phrase: String) -> TimeInterval {
        min(8.5, max(5.5, 2.5 + 0.06 * Double(phrase.count)))
    }

    struct Update: Equatable, Sendable {
        let newPhrase: String?
        let nextFireIn: TimeInterval?
    }

    mutating func setBatch(_ phrases: [String], now: TimeInterval, immediate: Bool = false) -> Update {
        guard !phrases.isEmpty else {
            return Update(newPhrase: nil, nextFireIn: nil)
        }
        if displayedPhrase == nil || immediate {
            return adopt(phrases, now: now)
        }
        if phrases == currentBatch || phrases == queuedBatch {
            return Update(newPhrase: nil, nextFireIn: nil)
        }
        let elapsed = now - displayedAt
        if elapsed >= Self.minimumInterBatchDwell {
            return adopt(phrases, now: now)
        }
        queuedBatch = phrases
        return Update(newPhrase: nil, nextFireIn: max(0.2, Self.minimumInterBatchDwell - elapsed))
    }

    mutating func tick(now: TimeInterval) -> Update {
        if let queued = queuedBatch {
            queuedBatch = nil
            return adopt(queued, now: now)
        }
        let nextIndex = currentIndex + 1
        guard nextIndex < currentBatch.count else {
            return Update(newPhrase: nil, nextFireIn: nil)
        }
        currentIndex = nextIndex
        let phrase = currentBatch[nextIndex]
        displayedPhrase = phrase
        displayedAt = now
        let hasMore = nextIndex + 1 < currentBatch.count
        return Update(newPhrase: phrase, nextFireIn: hasMore ? Self.dwellDuration(for: phrase) : nil)
    }

    mutating func reset() {
        currentBatch = []
        currentIndex = 0
        queuedBatch = nil
        displayedPhrase = nil
        displayedAt = 0
    }

    private mutating func adopt(_ phrases: [String], now: TimeInterval) -> Update {
        currentBatch = phrases
        queuedBatch = nil
        if let current = displayedPhrase, phrases.first == current, phrases.count > 1 {
            currentIndex = 1
        } else {
            currentIndex = 0
        }
        let phrase = currentBatch[currentIndex]
        let changed = phrase != displayedPhrase
        displayedPhrase = phrase
        displayedAt = now
        let hasMore = currentIndex + 1 < currentBatch.count
        return Update(
            newPhrase: changed ? phrase : nil,
            nextFireIn: hasMore ? Self.dwellDuration(for: phrase) : nil
        )
    }
}

/// Compact circular Stop icon button with an expanded 44x44 pt hit target for comfortable mobile taps.
private final class TaskStopCircleButton: UIButton {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let glyphView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 13
        layer.cornerCurve = .continuous
        accessibilityLabel = String(localized: "Stop")

        let cfg = UIImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
        glyphView.image = UIImage(systemName: "stop.fill", withConfiguration: cfg)
        glyphView.contentMode = .scaleAspectFit
        glyphView.isUserInteractionEnabled = false
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyphView)

        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.62, y: 0.62)
        spinner.isUserInteractionEnabled = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)

        NSLayoutConstraint.activate([
            glyphView.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let insetX = min(0, (bounds.width - 44) / 2)
        let insetY = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: insetX, dy: insetY).contains(point)
    }

    func applyStyle(tint: UIColor, fill: UIColor, isPending: Bool) {
        backgroundColor = fill
        glyphView.tintColor = tint
        spinner.color = tint
        glyphView.isHidden = isPending
        if isPending {
            spinner.startAnimating()
            accessibilityLabel = String(localized: "Stopping…")
        } else {
            spinner.stopAnimating()
            accessibilityLabel = String(localized: "Stop")
        }
        isEnabled = !isPending
    }
}

/// Pure UIKit compact fixed-height card for `webxdc-native` `assistant-task` v1.
/// Keeps identical geometry across loading, running, waiting, done, stopped, and failed states
/// so state transitions never cause layout shifts in the chat timeline.
final class AssistantTaskCardUIView: UIView {
    struct Palette: Equatable {
        let titleColor: UIColor
        let secondaryColor: UIColor
        let accentColor: UIColor
        let dangerColor: UIColor
        let dangerFill: UIColor
    }

    private let glyphContainer = UIView()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let stateGlyphView = UIImageView()
    private let titleLabel = UILabel()
    private let stopButton = TaskStopCircleButton(type: .system)
    private let phraseClipView = UIView()
    private let statusLabel = UILabel()

    private var phraseHeightConstraint: NSLayoutConstraint?
    private var scheduler = TaskPhraseScheduler()
    private var rotationTimer: Timer?
    private var isActive = false
    private var currentState: AssistantTaskState?
    private var currentPalette: Palette?
    private var onStop: (() -> Void)?

    static func preferredContentHeight(for traitCollection: UITraitCollection) -> CGFloat {
        let titleFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 14.5, weight: .semibold), compatibleWith: traitCollection)
        let phraseFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .regular), compatibleWith: traitCollection)
        let rowA = ceil(titleFont.lineHeight)
        let rowB = ceil(phraseFont.lineHeight * 2)
        return max(36, rowA + 3 + rowB)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setupViews()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (view: AssistantTaskCardUIView, _) in
            view.refreshColors()
            view.updatePhraseSlotHeight()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        rotationTimer?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if isActive && currentState == .running {
                activityIndicator.startAnimating()
            }
            if isActive, let next = remainingFireInterval() {
                scheduleTimer(after: next)
            }
        } else {
            cancelTimersAndAnimations()
            activityIndicator.stopAnimating()
        }
    }

    private func setupViews() {
        glyphContainer.layer.cornerRadius = 16
        glyphContainer.layer.cornerCurve = .continuous
        glyphContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyphContainer)

        activityIndicator.hidesWhenStopped = true
        activityIndicator.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        glyphContainer.addSubview(activityIndicator)

        stateGlyphView.contentMode = .scaleAspectFit
        stateGlyphView.translatesAutoresizingMaskIntoConstraints = false
        glyphContainer.addSubview(stateGlyphView)

        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 14.5, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        stopButton.addTarget(self, action: #selector(handleStopTap), for: .touchUpInside)
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stopButton)

        phraseClipView.clipsToBounds = true
        phraseClipView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(phraseClipView)

        statusLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .regular))
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        phraseClipView.addSubview(statusLabel)

        let phraseHeight = phraseClipView.heightAnchor.constraint(
            equalToConstant: ceil(statusLabel.font.lineHeight * 2))
        phraseHeightConstraint = phraseHeight

        NSLayoutConstraint.activate([
            glyphContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            glyphContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyphContainer.widthAnchor.constraint(equalToConstant: 32),
            glyphContainer.heightAnchor.constraint(equalToConstant: 32),

            activityIndicator.centerXAnchor.constraint(equalTo: glyphContainer.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: glyphContainer.centerYAnchor),

            stateGlyphView.centerXAnchor.constraint(equalTo: glyphContainer.centerXAnchor),
            stateGlyphView.centerYAnchor.constraint(equalTo: glyphContainer.centerYAnchor),
            stateGlyphView.widthAnchor.constraint(equalToConstant: 18),
            stateGlyphView.heightAnchor.constraint(equalToConstant: 18),

            titleLabel.leadingAnchor.constraint(equalTo: glyphContainer.trailingAnchor, constant: 10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -8),

            stopButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            stopButton.topAnchor.constraint(equalTo: topAnchor),
            stopButton.widthAnchor.constraint(equalToConstant: 26),
            stopButton.heightAnchor.constraint(equalToConstant: 26),

            phraseClipView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            phraseClipView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            // Reserve trailing space for the bottom-right timestamp so wrapped lines never collide with it.
            phraseClipView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -42),
            phraseHeight,

            statusLabel.leadingAnchor.constraint(equalTo: phraseClipView.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: phraseClipView.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: phraseClipView.topAnchor),
        ])
    }

    private func updatePhraseSlotHeight() {
        phraseHeightConstraint?.constant = ceil(statusLabel.font.lineHeight * 2)
    }

    func configure(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        isStopPending: Bool,
        palette: Palette,
        onStop: @escaping () -> Void
    ) {
        self.onStop = onStop
        currentPalette = palette
        titleLabel.text = snapshot.title
        refreshColors()

        let active = snapshot.state.isActive
        let previousState = currentState
        currentState = snapshot.state
        isActive = active

        updateLeadingGlyph(
            for: snapshot.state, palette: palette, animated: previousState != nil && previousState != snapshot.state)

        let showStop = active && snapshot.canStop
        stopButton.isUserInteractionEnabled = showStop
        stopButton.isAccessibilityElement = showStop
        let targetAlpha: CGFloat = showStop ? 1 : 0
        if previousState != nil && stopButton.alpha != targetAlpha && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2) { self.stopButton.alpha = targetAlpha }
        } else {
            stopButton.alpha = targetAlpha
        }
        if showStop {
            stopButton.applyStyle(
                tint: palette.dangerColor,
                fill: palette.dangerFill.resolvedColor(with: traitCollection),
                isPending: isStopPending
            )
        }

        if !active {
            cancelTimersAndAnimations()
            scheduler.reset()
            setStatusText(Self.terminalLabel(for: snapshot.state), animated: previousState?.isActive == true)
            return
        }

        if isStopPending {
            cancelTimersAndAnimations()
            setStatusText(String(localized: "Stopping…"), animated: previousState != nil)
            return
        }

        let incomingPhrases: [String]
        if let phrases = effectivePhrases, !phrases.isEmpty {
            incomingPhrases = phrases
        } else if let line = effectiveStatusLine, !line.isEmpty {
            incomingPhrases = [line]
        } else {
            incomingPhrases = [Self.fallbackActiveLabel(for: snapshot.state)]
        }

        let immediate = snapshot.state == .waiting || previousState == .waiting
        let update = scheduler.setBatch(incomingPhrases, now: CACurrentMediaTime(), immediate: immediate)
        if let phrase = update.newPhrase {
            setStatusText(phrase, animated: previousState != nil)
        } else if statusLabel.text == nil || statusLabel.text?.isEmpty == true {
            setStatusText(scheduler.displayedPhrase ?? incomingPhrases[0], animated: false)
        }
        if let nextFire = update.nextFireIn {
            scheduleTimer(after: nextFire)
        } else if rotationTimer == nil, let next = remainingFireInterval() {
            scheduleTimer(after: next)
        }
    }

    private func refreshColors() {
        guard let palette = currentPalette else { return }
        titleLabel.textColor = palette.titleColor
        statusLabel.textColor = palette.secondaryColor
        activityIndicator.color = palette.accentColor
        if let state = currentState {
            let tint = glyphTint(for: state, palette: palette)
            stateGlyphView.tintColor = tint
            glyphContainer.backgroundColor = tint.withAlphaComponent(0.14).resolvedColor(with: traitCollection)
        }
    }

    private func glyphTint(for state: AssistantTaskState, palette: Palette) -> UIColor {
        switch state {
        case .running: palette.accentColor
        case .waiting: .systemOrange
        case .done: palette.accentColor
        case .stopped: palette.secondaryColor
        case .failed: palette.dangerColor
        }
    }

    private func updateLeadingGlyph(for state: AssistantTaskState, palette: Palette, animated: Bool) {
        let tint = glyphTint(for: state, palette: palette)
        glyphContainer.backgroundColor = tint.withAlphaComponent(0.14).resolvedColor(with: traitCollection)
        if state == .running {
            stateGlyphView.isHidden = true
            activityIndicator.color = palette.accentColor
            if window != nil {
                activityIndicator.startAnimating()
            }
            return
        }
        activityIndicator.stopAnimating()
        stateGlyphView.isHidden = false
        let symbolName: String
        switch state {
        case .running: return
        case .waiting: symbolName = "pause.fill"
        case .done: symbolName = "checkmark"
        case .stopped: symbolName = "stop.fill"
        case .failed: symbolName = "exclamationmark"
        }
        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        guard let image = UIImage(systemName: symbolName, withConfiguration: cfg) else { return }
        stateGlyphView.tintColor = tint
        if animated && !UIAccessibility.isReduceMotionEnabled {
            stateGlyphView.setSymbolImage(image, contentTransition: .replace)
        } else {
            stateGlyphView.image = image
        }
    }

    private func remainingFireInterval() -> TimeInterval? {
        guard isActive else { return nil }
        if scheduler.queuedBatch != nil {
            let elapsed = CACurrentMediaTime() - scheduler.displayedAt
            return max(0.2, TaskPhraseScheduler.minimumInterBatchDwell - elapsed)
        }
        guard scheduler.currentIndex + 1 < scheduler.currentBatch.count,
            let phrase = scheduler.displayedPhrase
        else { return nil }
        let elapsed = CACurrentMediaTime() - scheduler.displayedAt
        return max(0.2, TaskPhraseScheduler.dwellDuration(for: phrase) - elapsed)
    }

    private func scheduleTimer(after delay: TimeInterval) {
        rotationTimer?.invalidate()
        rotationTimer = nil
        guard isActive, window != nil else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.advancePhrase()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rotationTimer = timer
    }

    private func advancePhrase() {
        rotationTimer = nil
        guard isActive else { return }
        let update = scheduler.tick(now: CACurrentMediaTime())
        if let phrase = update.newPhrase {
            setStatusText(phrase, animated: true)
        }
        if let nextFire = update.nextFireIn {
            scheduleTimer(after: nextFire)
        }
    }

    private func cancelTimersAndAnimations() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        statusLabel.layer.removeAllAnimations()
    }

    private func setStatusText(_ text: String, animated: Bool) {
        guard statusLabel.text != text else { return }
        guard animated, window != nil else {
            statusLabel.text = text
            return
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: statusLabel, duration: 0.2, options: .transitionCrossDissolve) {
                self.statusLabel.text = text
            }
            return
        }
        // Subtle 6 pt upward push + fade so phrase transitions feel calm without any height change.
        let outgoingSnapshot = statusLabel.snapshotView(afterScreenUpdates: false)
        if let outgoing = outgoingSnapshot {
            outgoing.frame = statusLabel.frame
            phraseClipView.addSubview(outgoing)
        }
        statusLabel.text = text
        statusLabel.alpha = 0
        statusLabel.transform = CGAffineTransform(translationX: 0, y: 6)
        UIView.animate(
            withDuration: 0.32,
            delay: 0,
            options: [.curveEaseInOut, .allowUserInteraction]
        ) {
            outgoingSnapshot?.alpha = 0
            outgoingSnapshot?.transform = CGAffineTransform(translationX: 0, y: -6)
            self.statusLabel.alpha = 1
            self.statusLabel.transform = .identity
        } completion: { _ in
            outgoingSnapshot?.removeFromSuperview()
        }
    }

    @objc private func handleStopTap() {
        DiguesHaptics.tap()
        onStop?()
    }

    private static func fallbackActiveLabel(for state: AssistantTaskState) -> String {
        switch state {
        case .running: String(localized: "Working…")
        case .waiting: String(localized: "Waiting…")
        case .done, .stopped, .failed: terminalLabel(for: state)
        }
    }

    private static func terminalLabel(for state: AssistantTaskState) -> String {
        switch state {
        case .done: String(localized: "Done")
        case .stopped: String(localized: "Stopped")
        case .failed: String(localized: "Failed")
        case .running: String(localized: "Working…")
        case .waiting: String(localized: "Waiting…")
        }
    }
}

/// Thin SwiftUI bubble host for `AssistantTaskCardUIView` inside `WebxdcBubbleRow`.
/// Uses identical fixed height across active and terminal states so completion never shifts chat history.
struct AssistantTaskBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: AssistantTaskReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta
    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let snapshot = state.snapshot {
            let isStopPending = AssistantTaskStore.shared.isStopPending(
                accountId: actions.accountId, messageId: message.id)
            let cardWidth = min(maxWidth, 300)
            let contentHeight = AssistantTaskCardUIView.preferredContentHeight(
                for: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize)))

            ZStack(alignment: .bottomTrailing) {
                AssistantTaskCardRepresentable(
                    snapshot: snapshot,
                    effectiveStatusLine: state.effectiveStatusLine,
                    effectivePhrases: state.effectivePhrases,
                    isStopPending: isStopPending,
                    palette: AssistantTaskCardUIView.Palette(
                        titleColor: UIColor(theme.bubbles.incomingText),
                        secondaryColor: UIColor(theme.bubbles.incomingSecondaryText),
                        accentColor: UIColor(theme.bubbles.incomingAccentText),
                        dangerColor: .systemRed,
                        dangerFill: UIColor.systemRed.withAlphaComponent(0.14)
                    ),
                    onStop: {
                        Task {
                            await AssistantTaskStore.shared.requestStop(
                                accountId: actions.accountId, messageId: message.id)
                        }
                    }
                )
                .frame(width: max(200, cardWidth - 4), height: contentHeight)

                if showsMeta {
                    meta
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
            .frame(maxWidth: maxWidth, alignment: .leading)
        }
    }
}

private struct AssistantTaskCardRepresentable: UIViewRepresentable {
    let snapshot: AssistantTaskSnapshot
    let effectiveStatusLine: String?
    let effectivePhrases: [String]?
    let isStopPending: Bool
    let palette: AssistantTaskCardUIView.Palette
    let onStop: () -> Void

    func makeUIView(context: Context) -> AssistantTaskCardUIView {
        let view = AssistantTaskCardUIView()
        view.configure(
            snapshot: snapshot,
            effectiveStatusLine: effectiveStatusLine,
            effectivePhrases: effectivePhrases,
            isStopPending: isStopPending,
            palette: palette,
            onStop: onStop
        )
        return view
    }

    func updateUIView(_ uiView: AssistantTaskCardUIView, context: Context) {
        uiView.configure(
            snapshot: snapshot,
            effectiveStatusLine: effectiveStatusLine,
            effectivePhrases: effectivePhrases,
            isStopPending: isStopPending,
            palette: palette,
            onStop: onStop
        )
    }
}
