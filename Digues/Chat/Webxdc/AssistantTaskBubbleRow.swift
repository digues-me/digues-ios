import Chatmail
import SwiftUI
import UIKit

/// Pure value-type scheduler for narrated background-task phrases (retained for unit test coverage).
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

/// Pure UIKit label that sweeps a smooth, seamless letter-by-letter highlight across its text while active.
final class ShimmerTitleLabel: UIView {
    private let baseLabel = UILabel()
    private let highlightLabel = UILabel()
    private let shimmerMask = CAGradientLayer()
    private var isShimmering = false
    private var activeBaseColor: UIColor = .secondaryLabel
    private var reduceMotionBaseColor: UIColor = .secondaryLabel

    var numberOfLines: Int {
        get { baseLabel.numberOfLines }
        set {
            baseLabel.numberOfLines = newValue
            highlightLabel.numberOfLines = newValue
        }
    }

    var lineBreakMode: NSLineBreakMode {
        get { baseLabel.lineBreakMode }
        set {
            baseLabel.lineBreakMode = newValue
            highlightLabel.lineBreakMode = newValue
        }
    }

    /// Suspends CoreAnimation sweeps (e.g. off-screen folder pages or end-display cells) without losing configuration.
    var isSuspended = false {
        didSet {
            guard oldValue != isSuspended else { return }
            updateShimmerPlayback()
        }
    }

    var isShimmeringForTesting: Bool { isShimmering }
    var isAnimatingShimmerForTesting: Bool { shimmerMask.animation(forKey: "shimmer") != nil }
    var isShimmerRTLSweepForTesting: Bool { shimmerMask.startPoint.x > shimmerMask.endPoint.x }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        for label in [baseLabel, highlightLabel] {
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.adjustsFontForContentSizeCategory = true
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor),
                label.trailingAnchor.constraint(equalTo: trailingAnchor),
                label.topAnchor.constraint(equalTo: topAnchor),
                label.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        // Pure horizontal (90deg) bell-shaped sweep so multi-line text glides cleanly in unison like ChatGPT / assistant-ui.
        shimmerMask.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.32).cgColor,
            UIColor.white.cgColor,
            UIColor.white.withAlphaComponent(0.32).cgColor,
            UIColor.clear.cgColor,
        ]
        shimmerMask.locations = [-0.50, -0.35, -0.25, -0.15, 0.0]
        shimmerMask.startPoint = CGPoint(x: 0.0, y: 0.5)
        shimmerMask.endPoint = CGPoint(x: 1.0, y: 0.5)
        highlightLabel.layer.mask = shimmerMask
        highlightLabel.isHidden = true
        highlightLabel.isAccessibilityElement = false

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func setContentHuggingPriority(_ priority: UILayoutPriority, for axis: NSLayoutConstraint.Axis) {
        super.setContentHuggingPriority(priority, for: axis)
        baseLabel.setContentHuggingPriority(priority, for: axis)
        highlightLabel.setContentHuggingPriority(priority, for: axis)
    }

    override func setContentCompressionResistancePriority(_ priority: UILayoutPriority, for axis: NSLayoutConstraint.Axis) {
        super.setContentCompressionResistancePriority(priority, for: axis)
        baseLabel.setContentCompressionResistancePriority(priority, for: axis)
        highlightLabel.setContentCompressionResistancePriority(priority, for: axis)
    }

    @objc private func handleReduceMotionChanged() {
        updateShimmerPlayback()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shimmerMask.frame = bounds
        updateShimmerDirection()
        CATransaction.commit()
        if isShimmering, !isSuspended, !UIAccessibility.isReduceMotionEnabled { startAnimationIfNeeded() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateShimmerPlayback()
    }

    func configure(
        text: String,
        font: UIFont,
        baseColor: UIColor,
        reduceMotionColor: UIColor? = nil,
        highlightColor: UIColor,
        shimmering: Bool
    ) {
        activeBaseColor = baseColor
        reduceMotionBaseColor = reduceMotionColor ?? baseColor

        baseLabel.font = font
        baseLabel.text = text

        highlightLabel.font = font
        highlightLabel.text = text
        highlightLabel.textColor = highlightColor

        isShimmering = shimmering
        updateShimmerPlayback()
    }

    func stopShimmer() {
        isShimmering = false
        baseLabel.text = nil
        highlightLabel.text = nil
        updateShimmerPlayback()
    }

    private func updateShimmerPlayback() {
        let effectiveShimmer = isShimmering && !isSuspended && !UIAccessibility.isReduceMotionEnabled
        baseLabel.textColor = (isShimmering && !effectiveShimmer) ? reduceMotionBaseColor : activeBaseColor
        highlightLabel.isHidden = !effectiveShimmer
        if effectiveShimmer, window != nil {
            startAnimationIfNeeded()
        } else {
            shimmerMask.removeAnimation(forKey: "shimmer")
        }
    }

    private func updateShimmerDirection() {
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        shimmerMask.startPoint = CGPoint(x: isRTL ? 1.0 : 0.0, y: 0.5)
        shimmerMask.endPoint = CGPoint(x: isRTL ? 0.0 : 1.0, y: 0.5)
    }

    private func startAnimationIfNeeded() {
        guard isShimmering, !isSuspended, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateShimmerDirection()
        CATransaction.commit()
        guard shimmerMask.animation(forKey: "shimmer") == nil else { return }

        // Both start and end positions place the entire band outside [0, 1], so the loop restarts invisibly.
        let anim = CABasicAnimation(keyPath: "locations")
        anim.fromValue = [-0.50, -0.35, -0.25, -0.15, 0.0]
        anim.toValue = [1.0, 1.15, 1.25, 1.35, 1.50]
        anim.duration = 1.45
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.isRemovedOnCompletion = false
        shimmerMask.add(anim, forKey: "shimmer")
    }
}

/// Circular stop button (rounded square inside a subtle tinted circle) with a 44x44 pt hit target.
private final class TaskStopControl: UIControl {
    static let diameter: CGFloat = 26

    private let circleView = UIView()
    private let squareView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = String(localized: "Stop")
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        circleView.isUserInteractionEnabled = false
        circleView.layer.cornerRadius = Self.diameter / 2
        circleView.layer.borderWidth = 1
        circleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(circleView)

        squareView.isUserInteractionEnabled = false
        squareView.layer.cornerRadius = 2.5
        squareView.layer.cornerCurve = .continuous
        squareView.translatesAutoresizingMaskIntoConstraints = false
        circleView.addSubview(squareView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),
            circleView.leadingAnchor.constraint(equalTo: leadingAnchor),
            circleView.trailingAnchor.constraint(equalTo: trailingAnchor),
            circleView.topAnchor.constraint(equalTo: topAnchor),
            circleView.bottomAnchor.constraint(equalTo: bottomAnchor),
            squareView.centerXAnchor.constraint(equalTo: circleView.centerXAnchor),
            squareView.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),
            squareView.widthAnchor.constraint(equalToConstant: 9),
            squareView.heightAnchor.constraint(equalToConstant: 9),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.diameter, height: Self.diameter)
    }

    override var isHighlighted: Bool {
        didSet {
            let alpha: CGFloat = isHighlighted ? 0.5 : 1.0
            let scale: CGFloat = isHighlighted ? 0.92 : 1.0
            circleView.alpha = alpha
            circleView.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let insetX = min(0, (bounds.width - 44) / 2)
        let insetY = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: insetX, dy: insetY).contains(point)
    }

    func applyStyle(palette: NativeCardPalette) {
        circleView.backgroundColor = palette.destructive.withAlphaComponent(palette.isDark ? 0.16 : 0.10)
        circleView.layer.borderColor = palette.destructive.withAlphaComponent(palette.isDark ? 0.36 : 0.28).cgColor
        squareView.backgroundColor = palette.destructive
    }
}

/// Pure UIKit incoming bubble content for `webxdc-native` `assistant-task` v1.
/// Active: just the task title with a letter-by-letter shimmer sweep + Stop (no intermediate phrases).
/// Terminal: leading status icon + title (+ optional error/result detail).
final class AssistantTaskCardUIView: UIView {
    private static let terminalSpacing: CGFloat = 8
    private static let activeSpacing: CGFloat = 10

    private let rowStack = UIStackView()
    private let statusIconView = UIImageView()
    private let textStack = UIStackView()
    private let shimmerTitle = ShimmerTitleLabel()
    private let detailLabel = UILabel()
    private let stopButton = TaskStopControl()

    private var statusIconWidthConstraint: NSLayoutConstraint!
    private var statusIconHeightConstraint: NSLayoutConstraint!
    private var onStop: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = Self.activeSpacing
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowStack)

        statusIconView.contentMode = .center
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusIconWidthConstraint = statusIconView.widthAnchor.constraint(equalToConstant: 16)
        statusIconHeightConstraint = statusIconView.heightAnchor.constraint(equalToConstant: 20)
        rowStack.addArrangedSubview(statusIconView)

        textStack.axis = .vertical
        textStack.spacing = 3
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rowStack.addArrangedSubview(textStack)

        textStack.addArrangedSubview(shimmerTitle)

        detailLabel.numberOfLines = 2
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(detailLabel)

        stopButton.addTarget(self, action: #selector(handleStopTap), for: .touchUpInside)
        rowStack.addArrangedSubview(stopButton)

        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rowStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            rowStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Expand vertical hit target by 9 pt so the 26 pt stop button reaches a full 44 pt tap area.
        bounds.insetBy(dx: -8, dy: -9).contains(point)
    }

    func configure(
        snapshot: AssistantTaskSnapshot,
        isStopPending: Bool,
        showsStop: Bool,
        palette: NativeCardPalette,
        traits: UITraitCollection? = nil,
        onStop: @escaping () -> Void
    ) {
        self.onStop = onStop
        let traits = traits ?? traitCollection
        let font = Self.titleFont(traits: traits)
        let isActive = snapshot.state.isActive

        if isActive {
            rowStack.alignment = .center
            rowStack.spacing = Self.activeSpacing
            statusIconView.isHidden = true
            statusIconWidthConstraint.isActive = false
            statusIconHeightConstraint.isActive = false
            detailLabel.isHidden = true
            detailLabel.text = nil

            let dimmedBase = palette.primaryText.withAlphaComponent(palette.isDark ? 0.45 : 0.42)
            let brightHighlight = palette.primaryText
            shimmerTitle.configure(
                text: snapshot.title,
                font: font,
                baseColor: isStopPending ? palette.secondaryText : dimmedBase,
                reduceMotionColor: palette.secondaryText,
                highlightColor: brightHighlight,
                shimmering: !isStopPending
            )

            let showStopSlot = showsStop || (snapshot.canStop && isStopPending)
            stopButton.isHidden = !showStopSlot
            stopButton.isEnabled = showsStop && !isStopPending
            stopButton.isUserInteractionEnabled = showsStop && !isStopPending
            stopButton.alpha = isStopPending ? 0.38 : 1.0
            stopButton.applyStyle(palette: palette)
            return
        }

        // Terminal state (done / failed / stopped): center the icon inside a first-line-tall slot.
        rowStack.alignment = .top
        rowStack.spacing = Self.terminalSpacing
        stopButton.isHidden = true
        stopButton.isUserInteractionEnabled = false

        let (symbol, iconColor) = terminalIcon(for: snapshot.state, palette: palette)
        statusIconView.isHidden = false
        statusIconWidthConstraint.constant = Self.iconSlotWidth(traits: traits)
        statusIconHeightConstraint.constant = ceil(font.lineHeight)
        statusIconWidthConstraint.isActive = true
        statusIconHeightConstraint.isActive = true
        let symCfg = UIImage.SymbolConfiguration(
            pointSize: Self.iconPointSize(for: snapshot.state, traits: traits), weight: .semibold)
        statusIconView.image = UIImage(systemName: symbol, withConfiguration: symCfg)
        statusIconView.tintColor = iconColor

        shimmerTitle.configure(
            text: snapshot.title,
            font: font,
            baseColor: snapshot.state == .stopped ? palette.secondaryText : palette.primaryText,
            highlightColor: palette.primaryText,
            shimmering: false
        )

        if let detail = Self.terminalDetail(for: snapshot), !detail.isEmpty {
            detailLabel.isHidden = false
            detailLabel.font = Self.detailFont(traits: traits)
            detailLabel.textColor = snapshot.state == .failed ? palette.destructive : palette.secondaryText
            detailLabel.text = detail
        } else {
            detailLabel.isHidden = true
            detailLabel.text = nil
        }
    }

    private func terminalIcon(for state: AssistantTaskState, palette: NativeCardPalette) -> (String, UIColor) {
        switch state {
        case .done: ("checkmark", palette.positive)
        case .failed: ("xmark", palette.destructive)
        case .stopped, .running, .waiting: ("stop.fill", palette.secondaryText)
        }
    }

    static func terminalDetail(for snapshot: AssistantTaskSnapshot) -> String? {
        switch snapshot.state {
        case .done:
            return snapshot.resultSummary
        case .failed:
            return snapshot.statusLine ?? String(localized: "Failed")
        case .stopped:
            return snapshot.statusLine ?? String(localized: "Stopped")
        case .running, .waiting:
            return nil
        }
    }

    static func preferredSize(
        snapshot: AssistantTaskSnapshot,
        isStopPending: Bool,
        showsStop: Bool,
        maxWidth: CGFloat,
        traits: UITraitCollection
    ) -> CGSize {
        let tFont = titleFont(traits: traits)
        let dFont = detailFont(traits: traits)
        let displayTitle = snapshot.title
        let showStopSlot = snapshot.state.isActive && (showsStop || (snapshot.canStop && isStopPending))
        let stopW: CGFloat = showStopSlot ? (TaskStopControl.diameter + Self.activeSpacing) : 0
        let iconW: CGFloat = snapshot.state.isTerminal ? (Self.iconSlotWidth(traits: traits) + Self.terminalSpacing) : 0

        let maxTextW = max(80, maxWidth - iconW - stopW)
        let titleRect = (displayTitle as NSString).boundingRect(
            with: CGSize(width: maxTextW, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: tFont],
            context: nil
        )
        let detailText = snapshot.state.isTerminal ? terminalDetail(for: snapshot) : nil
        let detailRect: CGRect? = detailText.flatMap { text in
            guard !text.isEmpty else { return nil }
            return (text as NSString).boundingRect(
                with: CGSize(width: maxTextW, height: ceil(dFont.lineHeight * 2) + 4),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: dFont],
                context: nil
            )
        }

        // Hug the actual wrapped text width so multi-line titles leave no dead gap before Stop or the trailing edge.
        let fittedTextW = ceil(max(titleRect.width, detailRect?.width ?? 0)) + 1
        let targetW = min(maxWidth, max(64, fittedTextW + iconW + stopW))

        var totalH = ceil(titleRect.height)
        if let detailRect {
            totalH += 3 + ceil(detailRect.height)
        }
        let minH: CGFloat = showStopSlot ? TaskStopControl.diameter : ceil(tFont.lineHeight)
        return CGSize(width: targetW, height: max(minH, totalH))
    }

    @objc private func handleStopTap() {
        DiguesHaptics.tap()
        onStop?()
    }

    private static func iconSlotWidth(traits: UITraitCollection) -> CGFloat {
        ceil(UIFontMetrics(forTextStyle: .body).scaledValue(for: 16, compatibleWith: traits))
    }

    private static func iconPointSize(for state: AssistantTaskState, traits: UITraitCollection) -> CGFloat {
        let base: CGFloat = state == .stopped ? 12 : 13.5
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: traits)
    }

    private static func titleFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .regular), compatibleWith: traits)
    }

    private static func detailFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .regular), compatibleWith: traits)
    }
}

/// Thin SwiftUI host for `AssistantTaskCardUIView` inside a normal incoming chat bubble.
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
            let size = AssistantTaskCardUIView.preferredSize(
                snapshot: snapshot,
                isStopPending: isStopPending,
                showsStop: showStop,
                maxWidth: max(120, maxWidth),
                traits: traits
            )

            AssistantTaskCardRepresentable(
                snapshot: snapshot,
                isStopPending: isStopPending,
                showsStop: showStop,
                palette: NativeCardPalette.incoming(theme: theme),
                traits: traits,
                onStop: {
                    actions.lastBubbleActionAt = CACurrentMediaTime()
                    guard actions.canSend() else { return }
                    Task {
                        await AssistantTaskStore.shared.requestStop(
                            accountId: actions.accountId, messageId: message.id)
                    }
                }
            )
            .frame(width: size.width, height: size.height)
        }
    }
}

private struct AssistantTaskCardRepresentable: UIViewRepresentable {
    let snapshot: AssistantTaskSnapshot
    let isStopPending: Bool
    let showsStop: Bool
    let palette: NativeCardPalette
    let traits: UITraitCollection
    let onStop: () -> Void

    func makeUIView(context: Context) -> AssistantTaskCardUIView {
        let view = AssistantTaskCardUIView()
        view.configure(
            snapshot: snapshot,
            isStopPending: isStopPending,
            showsStop: showsStop,
            palette: palette,
            traits: traits,
            onStop: onStop
        )
        return view
    }

    func updateUIView(_ uiView: AssistantTaskCardUIView, context: Context) {
        uiView.configure(
            snapshot: snapshot,
            isStopPending: isStopPending,
            showsStop: showsStop,
            palette: palette,
            traits: traits,
            onStop: onStop
        )
    }
}
