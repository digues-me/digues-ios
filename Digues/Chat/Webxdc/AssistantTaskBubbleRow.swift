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

/// Crisp vector 14 pt arc spinner (replaces blurry scaled `UIActivityIndicatorView`).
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

/// Quiet red text Stop button with expanded 44x44 pt hit target (`B2`).
private final class TaskStopTextButton: UIButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        setTitle(String(localized: "Stop"), for: .normal)
        titleLabel?.adjustsFontForContentSizeCategory = true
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

    func applyStyle(color: UIColor, traits: UITraitCollection) {
        titleLabel?.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.5, weight: .semibold), compatibleWith: traits)
        setTitleColor(color, for: .normal)
        setTitleColor(color.withAlphaComponent(0.45), for: .highlighted)
    }
}

/// Pure UIKit bubbleless full-width service strip (`B2`) for `webxdc-native` `assistant-task` v1.
/// Active and terminal states share the same left-aligned strip geometry (zero layout jump):
/// icon/spinner on left, 1-2 line title + 1-2 line status/result/error, and Stop on the right only while active.
final class AssistantTaskCardUIView: UIView {
    private let activeContainer = UIView()
    private let glyphSlot = UIView()
    private let arcSpinner = CrispArcSpinnerView()
    private let stateGlyphView = UIImageView()
    private let textStack = UIStackView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let stopButton = TaskStopTextButton(type: .system)

    private var textTrailingToStop: NSLayoutConstraint?
    private var textTrailingToEdge: NSLayoutConstraint?

    private var scheduler = TaskPhraseScheduler()
    private var rotationTimer: Timer?
    private var isActive = false
    private var currentState: AssistantTaskState?
    private var currentStopPending = false
    private var currentPalette: NativeCardPalette?
    private var onStop: (() -> Void)?

    private static let activeSideInset: CGFloat = 12
    private static let activeVerticalInset: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setupViews()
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
        // Active full-width strip
        activeContainer.layer.cornerRadius = 12
        activeContainer.layer.cornerCurve = .continuous
        activeContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(activeContainer)

        glyphSlot.translatesAutoresizingMaskIntoConstraints = false
        activeContainer.addSubview(glyphSlot)

        arcSpinner.translatesAutoresizingMaskIntoConstraints = false
        glyphSlot.addSubview(arcSpinner)

        stateGlyphView.contentMode = .scaleAspectFit
        stateGlyphView.translatesAutoresizingMaskIntoConstraints = false
        glyphSlot.addSubview(stateGlyphView)

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        activeContainer.addSubview(textStack)

        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(titleLabel)

        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(statusLabel)

        stopButton.addTarget(self, action: #selector(handleStopTap), for: .touchUpInside)
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        activeContainer.addSubview(stopButton)

        let toStop = textStack.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -10)
        let toEdge = textStack.trailingAnchor.constraint(equalTo: activeContainer.trailingAnchor, constant: -Self.activeSideInset)
        textTrailingToStop = toStop
        textTrailingToEdge = toEdge

        NSLayoutConstraint.activate([
            activeContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            activeContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            activeContainer.topAnchor.constraint(equalTo: topAnchor),
            activeContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            glyphSlot.leadingAnchor.constraint(equalTo: activeContainer.leadingAnchor, constant: Self.activeSideInset),
            glyphSlot.centerYAnchor.constraint(equalTo: activeContainer.centerYAnchor),
            glyphSlot.widthAnchor.constraint(equalToConstant: 16),
            glyphSlot.heightAnchor.constraint(equalToConstant: 16),

            arcSpinner.leadingAnchor.constraint(equalTo: glyphSlot.leadingAnchor),
            arcSpinner.trailingAnchor.constraint(equalTo: glyphSlot.trailingAnchor),
            arcSpinner.topAnchor.constraint(equalTo: glyphSlot.topAnchor),
            arcSpinner.bottomAnchor.constraint(equalTo: glyphSlot.bottomAnchor),

            stateGlyphView.leadingAnchor.constraint(equalTo: glyphSlot.leadingAnchor),
            stateGlyphView.trailingAnchor.constraint(equalTo: glyphSlot.trailingAnchor),
            stateGlyphView.topAnchor.constraint(equalTo: glyphSlot.topAnchor),
            stateGlyphView.bottomAnchor.constraint(equalTo: glyphSlot.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: glyphSlot.trailingAnchor, constant: 10),
            textStack.topAnchor.constraint(equalTo: activeContainer.topAnchor, constant: Self.activeVerticalInset),
            textStack.bottomAnchor.constraint(equalTo: activeContainer.bottomAnchor, constant: -Self.activeVerticalInset),

            stopButton.trailingAnchor.constraint(equalTo: activeContainer.trailingAnchor, constant: -Self.activeSideInset),
            stopButton.centerYAnchor.constraint(equalTo: activeContainer.centerYAnchor),
        ])
    }

    func configure(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        isStopPending: Bool,
        hasWallpaper: Bool,
        palette: NativeCardPalette,
        onStop: @escaping () -> Void
    ) {
        self.onStop = onStop
        currentPalette = palette

        let active = snapshot.state.isActive
        let previousState = currentState
        currentState = snapshot.state
        currentStopPending = isStopPending
        isActive = active

        let traits = traitCollection
        activeContainer.backgroundColor = palette.serviceStripFill
        titleLabel.font = Self.titleFont(traits: traits)
        titleLabel.text = snapshot.title
        statusLabel.font = Self.phraseFont(traits: traits)

        if !active {
            cancelTimersAndAnimations()
            arcSpinner.stopAnimating()
            scheduler.reset()

            stopButton.isHidden = true
            stopButton.isUserInteractionEnabled = false
            textTrailingToStop?.isActive = false
            textTrailingToEdge?.isActive = true

            let (symbol, iconColor, statusColor) = terminalStyle(for: snapshot.state, palette: palette)
            stateGlyphView.isHidden = false
            let symCfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            stateGlyphView.image = UIImage(systemName: symbol, withConfiguration: symCfg)
            stateGlyphView.tintColor = iconColor

            titleLabel.textColor = snapshot.state == .stopped ? palette.secondaryText : palette.primaryText
            statusLabel.textColor = statusColor
            statusLabel.text = Self.terminalDetail(for: snapshot)
            return
        }

        titleLabel.textColor = palette.primaryText
        statusLabel.textColor = palette.secondaryText

        let showStop = snapshot.canStop && !isStopPending
        stopButton.isHidden = !showStop
        stopButton.isUserInteractionEnabled = showStop
        stopButton.applyStyle(color: palette.destructive, traits: traits)
        textTrailingToStop?.isActive = showStop
        textTrailingToEdge?.isActive = !showStop

        if isStopPending || snapshot.state == .running {
            stateGlyphView.isHidden = true
            arcSpinner.tint = isStopPending ? palette.secondaryText : palette.accent
            arcSpinner.startAnimating()
        } else {
            arcSpinner.stopAnimating()
            stateGlyphView.isHidden = false
            let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            stateGlyphView.image = UIImage(systemName: "hourglass", withConfiguration: cfg)
            stateGlyphView.tintColor = .systemOrange
        }

        if isStopPending {
            cancelTimersAndAnimations()
            statusLabel.text = String(localized: "Stopping…")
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
            statusLabel.text = phrase
        } else if statusLabel.text == nil || statusLabel.text?.isEmpty == true {
            statusLabel.text = scheduler.displayedPhrase ?? incomingPhrases[0]
        }
        if let nextFire = update.nextFireIn {
            scheduleTimer(after: nextFire)
        } else if rotationTimer == nil, let next = remainingFireInterval() {
            scheduleTimer(after: next)
        }
    }

    private func terminalStyle(
        for state: AssistantTaskState, palette: NativeCardPalette
    ) -> (symbol: String, iconColor: UIColor, statusColor: UIColor) {
        switch state {
        case .done:
            return ("checkmark.circle.fill", palette.positive, palette.secondaryText)
        case .failed:
            return ("exclamationmark.circle.fill", palette.destructive, palette.destructive)
        case .stopped, .running, .waiting:
            return ("stop.circle.fill", palette.secondaryText, palette.secondaryText)
        }
    }

    static func terminalDetail(for snapshot: AssistantTaskSnapshot) -> String {
        switch snapshot.state {
        case .done:
            if let summary = snapshot.resultSummary, !summary.isEmpty { return summary }
            return String(localized: "Done")
        case .failed:
            if let reason = snapshot.statusLine, !reason.isEmpty { return reason }
            return String(localized: "Failed")
        case .stopped:
            if let reason = snapshot.statusLine, !reason.isEmpty { return reason }
            return String(localized: "Stopped")
        case .running, .waiting:
            return ""
        }
    }

    static func preferredHeight(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        isStopPending: Bool,
        showsStop: Bool,
        width: CGFloat,
        traits: UITraitCollection
    ) -> CGFloat {
        let tFont = titleFont(traits: traits)
        let pFont = phraseFont(traits: traits)
        let stopFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.5, weight: .semibold), compatibleWith: traits)
        let stopW: CGFloat =
            (snapshot.state.isActive && showsStop)
            ? ceil((String(localized: "Stop") as NSString).size(withAttributes: [.font: stopFont]).width) + 10
            : 0
        let textAvail = max(100, width - activeSideInset * 2 - 16 - 10 - stopW)

        let titleRect = (snapshot.title as NSString).boundingRect(
            with: CGSize(width: textAvail, height: ceil(tFont.lineHeight * 2) + 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: tFont],
            context: nil
        )
        let candidates: [String]
        if snapshot.state.isTerminal {
            candidates = [terminalDetail(for: snapshot)]
        } else if isStopPending {
            candidates = [String(localized: "Stopping…")]
        } else if let phrases = effectivePhrases, !phrases.isEmpty {
            candidates = phrases
        } else if let line = effectiveStatusLine, !line.isEmpty {
            candidates = [line]
        } else {
            candidates = [fallbackActiveLabel(for: snapshot.state)]
        }
        let statusH =
            candidates.map { candidate -> CGFloat in
                let rect = (candidate as NSString).boundingRect(
                    with: CGSize(width: textAvail, height: ceil(pFont.lineHeight * 2) + 2),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: pFont],
                    context: nil
                )
                return ceil(rect.height)
            }.max() ?? ceil(pFont.lineHeight)

        return max(48, ceil(titleRect.height) + 2 + statusH + activeVerticalInset * 2)
    }

    private func remainingFireInterval() -> TimeInterval? {
        guard isActive, !currentStopPending else { return nil }
        let now = CACurrentMediaTime()
        if scheduler.queuedBatch != nil {
            let elapsed = now - scheduler.displayedAt
            return max(0.2, TaskPhraseScheduler.minimumInterBatchDwell - elapsed)
        }
        guard scheduler.currentIndex + 1 < scheduler.currentBatch.count,
            let phrase = scheduler.displayedPhrase
        else { return nil }
        let dwell = TaskPhraseScheduler.dwellDuration(for: phrase)
        return max(0.2, dwell - (now - scheduler.displayedAt))
    }

    private func scheduleTimer(after interval: TimeInterval) {
        rotationTimer?.invalidate()
        guard window != nil else { return }
        let timer = Timer(timeInterval: max(0.2, interval), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleTimerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        rotationTimer = timer
    }

    private func handleTimerFired() {
        rotationTimer = nil
        guard isActive, !currentStopPending else { return }
        let update = scheduler.tick(now: CACurrentMediaTime())
        if let phrase = update.newPhrase {
            statusLabel.text = phrase
        }
        if let nextFire = update.nextFireIn {
            scheduleTimer(after: nextFire)
        }
    }

    private func cancelTimersAndAnimations() {
        rotationTimer?.invalidate()
        rotationTimer = nil
    }

    @objc private func handleStopTap() {
        DiguesHaptics.tap()
        onStop?()
    }

    private static func fallbackActiveLabel(for state: AssistantTaskState) -> String {
        switch state {
        case .waiting: String(localized: "Waiting…")
        case .running, .done, .stopped, .failed: String(localized: "Working…")
        }
    }

    private static func titleFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.5, weight: .semibold), compatibleWith: traits)
    }

    private static func phraseFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: 12.5, weight: .regular), compatibleWith: traits)
    }
}

/// Thin SwiftUI host for `AssistantTaskCardUIView` (`B2` bubbleless full-width service strip).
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
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
            let width = max(200, maxWidth)
            let height = AssistantTaskCardUIView.preferredHeight(
                snapshot: snapshot,
                effectiveStatusLine: state.effectiveStatusLine,
                effectivePhrases: state.effectivePhrases,
                isStopPending: isStopPending,
                showsStop: showStop,
                width: width,
                traits: traits
            )

            AssistantTaskCardRepresentable(
                snapshot: snapshot,
                effectiveStatusLine: state.effectiveStatusLine,
                effectivePhrases: state.effectivePhrases,
                isStopPending: isStopPending,
                hasWallpaper: theme.wallpaper.hasWallpaper,
                palette: NativeCardPalette.incoming(theme: theme),
                onStop: {
                    guard actions.canSend() else { return }
                    Task {
                        await AssistantTaskStore.shared.requestStop(
                            accountId: actions.accountId, messageId: message.id)
                    }
                }
            )
            .frame(width: width, height: height)
        }
    }
}

private struct AssistantTaskCardRepresentable: UIViewRepresentable {
    let snapshot: AssistantTaskSnapshot
    let effectiveStatusLine: String?
    let effectivePhrases: [String]?
    let isStopPending: Bool
    let hasWallpaper: Bool
    let palette: NativeCardPalette
    let onStop: () -> Void

    func makeUIView(context: Context) -> AssistantTaskCardUIView {
        let view = AssistantTaskCardUIView()
        view.configure(
            snapshot: snapshot,
            effectiveStatusLine: effectiveStatusLine,
            effectivePhrases: effectivePhrases,
            isStopPending: isStopPending,
            hasWallpaper: hasWallpaper,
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
            hasWallpaper: hasWallpaper,
            palette: palette,
            onStop: onStop
        )
    }
}
