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

/// Razor-sharp vector 13 pt arc spinner (replaces blurry scaled `UIActivityIndicatorView`).
private final class CrispArcSpinnerView: UIView {
    private let trackLayer = CAShapeLayer()
    private let arcLayer = CAShapeLayer()
    private var isSpinning = false

    var tint: UIColor = .tintColor {
        didSet { applyColors() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        trackLayer.fillColor = UIColor.clear.cgColor
        trackLayer.lineWidth = 1.8
        layer.addSublayer(trackLayer)

        arcLayer.fillColor = UIColor.clear.cgColor
        arcLayer.lineWidth = 1.8
        arcLayer.lineCap = .round
        arcLayer.strokeStart = 0
        arcLayer.strokeEnd = 0.28
        layer.addSublayer(arcLayer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CrispArcSpinnerView, _) in
            view.applyColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = bounds.insetBy(dx: 1.4, dy: 1.4)
        let path = UIBezierPath(ovalIn: rect).cgPath
        trackLayer.frame = bounds
        trackLayer.path = path
        arcLayer.frame = bounds
        arcLayer.path = path
        if isSpinning { updateAnimation() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && isSpinning {
            updateAnimation()
        } else {
            arcLayer.removeAnimation(forKey: "spin")
        }
    }

    func startAnimating() {
        isHidden = false
        isSpinning = true
        applyColors()
        updateAnimation()
    }

    func stopAnimating() {
        isSpinning = false
        isHidden = true
        arcLayer.removeAnimation(forKey: "spin")
    }

    private func applyColors() {
        let resolved = tint.resolvedColor(with: traitCollection)
        trackLayer.strokeColor = resolved.withAlphaComponent(0.22).cgColor
        arcLayer.strokeColor = resolved.cgColor
    }

    private func updateAnimation() {
        arcLayer.removeAnimation(forKey: "spin")
        guard isSpinning, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0
        anim.toValue = CGFloat.pi * 2
        anim.duration = 0.95
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        arcLayer.add(anim, forKey: "spin")
    }
}

/// Refined iOS 26 Stop capsule pill (`stop.fill` + "Stop") with an expanded 44x44 pt hit target.
private final class TaskStopPillButton: UIButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 10)
        cfg.imagePadding = 4
        let symCfg = UIImage.SymbolConfiguration(pointSize: 7.5, weight: .bold)
        cfg.image = UIImage(systemName: "stop.fill", withConfiguration: symCfg)
        cfg.attributedTitle = AttributedString(
            String(localized: "Stop"),
            attributes: AttributeContainer([
                .font: UIFontMetrics(forTextStyle: .caption1).scaledFont(
                    for: .systemFont(ofSize: 12, weight: .semibold))
            ]))
        configuration = cfg
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        accessibilityLabel = String(localized: "Stop")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let insetX = min(0, (bounds.width - 44) / 2)
        let insetY = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: insetX, dy: insetY).contains(point)
    }

    func applyTint(_ danger: UIColor, traitCollection: UITraitCollection) {
        guard var cfg = configuration else { return }
        let resolved = danger.resolvedColor(with: traitCollection)
        cfg.baseForegroundColor = resolved
        cfg.baseBackgroundColor = resolved.withAlphaComponent(0.14)
        configuration = cfg
    }
}

/// Pure UIKit `D1 · Missatge viu` card for `webxdc-native` `assistant-task` v1.
/// Fits content tightly with zero dead vertical voids: 1-2 line title, subtle Stop capsule pill,
/// crisp 13 pt vector arc spinner / SF Symbol inline with the status phrase, and baseline-aligned timestamp.
final class AssistantTaskCardUIView: UIView {
    struct Palette: Equatable {
        let titleColor: UIColor
        let secondaryColor: UIColor
        let accentColor: UIColor
        let dangerColor: UIColor
    }

    private let titleLabel = UILabel()
    private let stopButton = TaskStopPillButton(type: .system)
    private let glyphSlot = UIView()
    private let arcSpinner = CrispArcSpinnerView()
    private let stateGlyphView = UIImageView()
    private let phraseClipView = UIView()
    private let statusLabel = UILabel()

    private var titleTrailingToStop: NSLayoutConstraint?
    private var titleTrailingToEdge: NSLayoutConstraint?
    private var phraseTrailingConstraint: NSLayoutConstraint?

    private var scheduler = TaskPhraseScheduler()
    private var rotationTimer: Timer?
    private var isActive = false
    private var currentState: AssistantTaskState?
    private var currentStopPending = false
    private var currentPalette: Palette?
    private var onStop: (() -> Void)?

    private static func titleFont(for traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .callout).scaledFont(
            for: .systemFont(ofSize: 15.5, weight: .semibold), compatibleWith: traits)
    }

    private static func phraseFont(for traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.5, weight: .regular), compatibleWith: traits)
    }

    private static func stopPillWidth(for traits: UITraitCollection) -> CGFloat {
        let font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: 12, weight: .semibold), compatibleWith: traits)
        let textW = ceil((String(localized: "Stop") as NSString).size(withAttributes: [.font: font]).width)
        return textW + 44
    }

    /// Computes tight, exact content size matching actual title + current phrase (zero dead void).
    static func preferredContentSize(
        title: String,
        statusText: String,
        statusCandidates: [String] = [],
        maxWidth: CGFloat,
        showsStop: Bool,
        showsMeta: Bool,
        traits: UITraitCollection
    ) -> CGSize {
        let tFont = titleFont(for: traits)
        let pFont = phraseFont(for: traits)
        let stopW = showsStop ? stopPillWidth(for: traits) + 12 : 0
        let metaW: CGFloat = showsMeta ? 42 : 0
        let candidates = statusCandidates.isEmpty ? [statusText] : statusCandidates

        let naturalTitleW = ceil((title as NSString).size(withAttributes: [.font: tFont]).width) + stopW + 8
        let widestStatusW =
            candidates.map { ceil(($0 as NSString).size(withAttributes: [.font: pFont]).width) }.max() ?? 0
        let naturalStatusW = 14 + 6 + widestStatusW + metaW + 4
        let targetWidth = min(maxWidth, max(showsStop ? 228 : 184, max(naturalTitleW, naturalStatusW)))

        let titleAvail = max(100, targetWidth - stopW)
        let titleRect = (title as NSString).boundingRect(
            with: CGSize(width: titleAvail, height: ceil(tFont.lineHeight * 2) + 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: tFont],
            context: nil
        )
        let titleLines = min(2, max(1, Int(ceil(titleRect.height / max(1, tFont.lineHeight) - 0.15))))
        let titleH = max(showsStop ? 24 : 0, ceil(tFont.lineHeight * CGFloat(titleLines)))

        let statusAvail = max(100, targetWidth - 20 - metaW)
        let maxStatusLines =
            candidates.map { candidate in
                let rect = (candidate as NSString).boundingRect(
                    with: CGSize(width: statusAvail, height: ceil(pFont.lineHeight * 2) + 2),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: pFont],
                    context: nil
                )
                return min(2, max(1, Int(ceil(rect.height / max(1, pFont.lineHeight) - 0.15))))
            }.max() ?? 1
        let statusH = ceil(pFont.lineHeight * CGFloat(maxStatusLines))

        return CGSize(width: targetWidth, height: titleH + 4 + statusH)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setupViews()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: AssistantTaskCardUIView, _) in
            view.refreshColors()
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
            if currentState == .running || currentStopPending {
                arcSpinner.startAnimating()
            }
            if isActive && !currentStopPending, let next = remainingFireInterval() {
                scheduleTimer(after: next)
            }
        } else {
            cancelTimersAndAnimations()
            arcSpinner.stopAnimating()
        }
    }

    private func setupViews() {
        titleLabel.font = Self.titleFont(for: traitCollection)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        stopButton.addTarget(self, action: #selector(handleStopTap), for: .touchUpInside)
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stopButton)

        glyphSlot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyphSlot)

        arcSpinner.translatesAutoresizingMaskIntoConstraints = false
        glyphSlot.addSubview(arcSpinner)

        stateGlyphView.contentMode = .scaleAspectFit
        stateGlyphView.translatesAutoresizingMaskIntoConstraints = false
        glyphSlot.addSubview(stateGlyphView)

        phraseClipView.clipsToBounds = true
        phraseClipView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(phraseClipView)

        statusLabel.font = Self.phraseFont(for: traitCollection)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        phraseClipView.addSubview(statusLabel)

        let toStop = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: stopButton.leadingAnchor, constant: -10)
        let toEdge = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        titleTrailingToStop = toStop
        titleTrailingToEdge = toEdge

        let phraseTrail = phraseClipView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -42)
        phraseTrailingConstraint = phraseTrail

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 1),

            stopButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            stopButton.topAnchor.constraint(equalTo: topAnchor),
            stopButton.heightAnchor.constraint(equalToConstant: 24),

            glyphSlot.leadingAnchor.constraint(equalTo: leadingAnchor),
            glyphSlot.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            glyphSlot.widthAnchor.constraint(equalToConstant: 13),
            glyphSlot.heightAnchor.constraint(equalToConstant: 13),

            arcSpinner.leadingAnchor.constraint(equalTo: glyphSlot.leadingAnchor),
            arcSpinner.trailingAnchor.constraint(equalTo: glyphSlot.trailingAnchor),
            arcSpinner.topAnchor.constraint(equalTo: glyphSlot.topAnchor),
            arcSpinner.bottomAnchor.constraint(equalTo: glyphSlot.bottomAnchor),

            stateGlyphView.leadingAnchor.constraint(equalTo: glyphSlot.leadingAnchor),
            stateGlyphView.trailingAnchor.constraint(equalTo: glyphSlot.trailingAnchor),
            stateGlyphView.topAnchor.constraint(equalTo: glyphSlot.topAnchor),
            stateGlyphView.bottomAnchor.constraint(equalTo: glyphSlot.bottomAnchor),

            phraseClipView.leadingAnchor.constraint(equalTo: glyphSlot.trailingAnchor, constant: 6),
            phraseClipView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            phraseTrail,
            phraseClipView.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: phraseClipView.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: phraseClipView.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: phraseClipView.topAnchor),
            statusLabel.bottomAnchor.constraint(equalTo: phraseClipView.bottomAnchor),
        ])
    }

    func configure(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        isStopPending: Bool,
        showsMeta: Bool,
        palette: Palette,
        onStop: @escaping () -> Void
    ) {
        self.onStop = onStop
        currentPalette = palette
        titleLabel.text = snapshot.title
        phraseTrailingConstraint?.constant = showsMeta ? -42 : 0

        let active = snapshot.state.isActive
        let previousState = currentState
        let previousStopPending = currentStopPending
        currentState = snapshot.state
        currentStopPending = isStopPending
        isActive = active

        let showStop = active && snapshot.canStop && !isStopPending
        stopButton.isHidden = !showStop
        stopButton.isUserInteractionEnabled = showStop
        titleTrailingToStop?.isActive = showStop
        titleTrailingToEdge?.isActive = !showStop

        refreshColors()
        updateInlineGlyph(
            for: snapshot.state,
            isStopPending: isStopPending,
            palette: palette,
            animated: previousState != nil && (previousState != snapshot.state || previousStopPending != isStopPending)
        )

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
        stopButton.applyTint(palette.dangerColor, traitCollection: traitCollection)
        statusLabel.textColor = currentState == .failed ? palette.dangerColor : palette.secondaryColor
        arcSpinner.tint = currentStopPending ? palette.secondaryColor : palette.accentColor
        if let state = currentState {
            stateGlyphView.tintColor = glyphTint(for: state, palette: palette)
        }
    }

    private func glyphTint(for state: AssistantTaskState, palette: Palette) -> UIColor {
        switch state {
        case .running: palette.accentColor
        case .waiting: .systemOrange
        case .done: .systemGreen
        case .stopped: palette.secondaryColor
        case .failed: palette.dangerColor
        }
    }

    private func updateInlineGlyph(
        for state: AssistantTaskState,
        isStopPending: Bool,
        palette: Palette,
        animated: Bool
    ) {
        if isStopPending || state == .running {
            stateGlyphView.isHidden = true
            arcSpinner.tint = isStopPending ? palette.secondaryColor : palette.accentColor
            arcSpinner.startAnimating()
            return
        }
        arcSpinner.stopAnimating()
        stateGlyphView.isHidden = false
        let symbolName: String
        let pointSize: CGFloat
        let weight: UIImage.SymbolWeight
        switch state {
        case .running: return
        case .waiting:
            symbolName = "hourglass"
            pointSize = 11.5
            weight = .semibold
        case .done:
            symbolName = "checkmark"
            pointSize = 11.5
            weight = .bold
        case .stopped:
            symbolName = "stop.fill"
            pointSize = 9
            weight = .semibold
        case .failed:
            symbolName = "exclamationmark.circle.fill"
            pointSize = 12
            weight = .semibold
        }
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = UIImage(systemName: symbolName, withConfiguration: cfg) else { return }
        stateGlyphView.tintColor = glyphTint(for: state, palette: palette)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            stateGlyphView.setSymbolImage(image, contentTransition: .replace)
        } else {
            stateGlyphView.image = image
        }
    }

    private func remainingFireInterval() -> TimeInterval? {
        guard isActive && !currentStopPending else { return nil }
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
        guard isActive && !currentStopPending, window != nil else { return }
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
        guard isActive && !currentStopPending else { return }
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
        let outgoingSnapshot = statusLabel.snapshotView(afterScreenUpdates: false)
        if let outgoing = outgoingSnapshot {
            outgoing.frame = statusLabel.frame
            phraseClipView.addSubview(outgoing)
        }
        statusLabel.text = text
        statusLabel.alpha = 0
        statusLabel.transform = CGAffineTransform(translationX: 0, y: 4)
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            options: [.curveEaseInOut, .allowUserInteraction]
        ) {
            outgoingSnapshot?.alpha = 0
            outgoingSnapshot?.transform = CGAffineTransform(translationX: 0, y: -4)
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

    static func previewStatusCandidates(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        isStopPending: Bool
    ) -> [String] {
        if !snapshot.state.isActive { return [terminalLabel(for: snapshot.state)] }
        if isStopPending { return [String(localized: "Stopping…")] }
        let nonEmpty = (effectivePhrases ?? []).filter { !$0.isEmpty }
        if !nonEmpty.isEmpty { return nonEmpty }
        if let line = effectiveStatusLine, !line.isEmpty { return [line] }
        return [fallbackActiveLabel(for: snapshot.state)]
    }

    static func previewStatusText(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        isStopPending: Bool
    ) -> String {
        previewStatusCandidates(
            snapshot: snapshot,
            effectiveStatusLine: effectiveStatusLine,
            effectivePhrases: effectivePhrases,
            isStopPending: isStopPending
        ).first ?? fallbackActiveLabel(for: snapshot.state)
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

/// Thin SwiftUI bubble host for `AssistantTaskCardUIView` (`D1 · Missatge viu`) inside `WebxdcBubbleRow`.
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
            let showStop = snapshot.state.isActive && snapshot.canStop && !isStopPending && actions.canSend()
            let statusCandidates = AssistantTaskCardUIView.previewStatusCandidates(
                snapshot: snapshot,
                effectiveStatusLine: state.effectiveStatusLine,
                effectivePhrases: state.effectivePhrases,
                isStopPending: isStopPending
            )
            let statusPreview = statusCandidates.first ?? ""
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
            let maxInnerWidth = max(200, min(maxWidth, 318) - 4)
            let size = AssistantTaskCardUIView.preferredContentSize(
                title: snapshot.title,
                statusText: statusPreview,
                statusCandidates: statusCandidates,
                maxWidth: maxInnerWidth,
                showsStop: showStop,
                showsMeta: showsMeta,
                traits: traits
            )

            ZStack(alignment: .bottomTrailing) {
                AssistantTaskCardRepresentable(
                    snapshot: snapshot,
                    effectiveStatusLine: state.effectiveStatusLine,
                    effectivePhrases: state.effectivePhrases,
                    isStopPending: isStopPending,
                    showsMeta: showsMeta,
                    palette: AssistantTaskCardUIView.Palette(
                        titleColor: UIColor(theme.bubbles.incomingText),
                        secondaryColor: UIColor(theme.bubbles.incomingSecondaryText),
                        accentColor: UIColor(theme.bubbles.incomingAccentText),
                        dangerColor: .systemRed
                    ),
                    onStop: {
                        guard actions.canSend() else { return }
                        Task {
                            await AssistantTaskStore.shared.requestStop(
                                accountId: actions.accountId, messageId: message.id)
                        }
                    }
                )
                .frame(width: size.width, height: size.height)

                if showsMeta {
                    meta
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
            .frame(maxWidth: maxWidth, alignment: .leading)
        }
    }
}

private struct AssistantTaskCardRepresentable: UIViewRepresentable {
    let snapshot: AssistantTaskSnapshot
    let effectiveStatusLine: String?
    let effectivePhrases: [String]?
    let isStopPending: Bool
    let showsMeta: Bool
    let palette: AssistantTaskCardUIView.Palette
    let onStop: () -> Void

    func makeUIView(context: Context) -> AssistantTaskCardUIView {
        let view = AssistantTaskCardUIView()
        view.configure(
            snapshot: snapshot,
            effectiveStatusLine: effectiveStatusLine,
            effectivePhrases: effectivePhrases,
            isStopPending: isStopPending,
            showsMeta: showsMeta,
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
            showsMeta: showsMeta,
            palette: palette,
            onStop: onStop
        )
    }
}
