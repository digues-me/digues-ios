import Chatmail
import SwiftUI
import UIKit

/// Pure UIKit live card (`B1`) for `webxdc-native` `assistant-task` v1.
/// Keeps a fixed two-line status slot while running so rotating phrases never cause layout shifts,
/// and collapses to a single-line terminal status on completion/stop/failure.
final class AssistantTaskCardUIView: UIView {
    struct Palette: Equatable {
        let titleColor: UIColor
        let secondaryColor: UIColor
        let accentColor: UIColor
        let trackColor: UIColor
        let dangerColor: UIColor
        let dangerFill: UIColor
        let dangerBorder: UIColor
    }

    private let titleLabel = UILabel()
    private let dotsView = ChatActivityIndicatorUIView(kind: .typing, color: .secondaryLabel)
    private let statusContainer = UIView()
    private let statusLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let footerStack = UIStackView()
    private let stateLabel = UILabel()
    private let stopButton = UIButton(type: .system)

    private var statusHeightConstraint: NSLayoutConstraint?
    private var progressHeightConstraint: NSLayoutConstraint?
    private var fillWidthConstraint: NSLayoutConstraint?

    private var currentPhrases: [String] = []
    private var phraseIndex = 0
    private var rotationTimer: Timer?
    private var isActive = false
    private var isIndeterminate = false
    private var lastAnimatedTrackWidth: CGFloat = 0
    private var currentPalette: Palette?
    private var onStop: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setupViews()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: AssistantTaskCardUIView, _) in
            view.refreshStopButtonStyle()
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
            updateRotationTimer()
            updateIndeterminateAnimation()
        } else {
            rotationTimer?.invalidate()
            rotationTimer = nil
            progressFill.layer.removeAnimation(forKey: "indeterminateSlide")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isIndeterminate, abs(progressTrack.bounds.width - lastAnimatedTrackWidth) > 0.5 {
            updateIndeterminateAnimation()
        }
    }

    private func setupViews() {
        let headerStack = UIStackView(arrangedSubviews: [titleLabel, dotsView])
        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        dotsView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotsView.widthAnchor.constraint(equalToConstant: ChatActivityIndicatorUIView.indicatorSize.width),
            dotsView.heightAnchor.constraint(equalToConstant: ChatActivityIndicatorUIView.indicatorSize.height),
        ])

        statusContainer.translatesAutoresizingMaskIntoConstraints = false
        statusContainer.clipsToBounds = true
        statusLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusContainer.addSubview(statusLabel)
        let sh = statusContainer.heightAnchor.constraint(equalToConstant: 38)
        statusHeightConstraint = sh
        NSLayoutConstraint.activate([
            sh,
            statusLabel.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
        ])

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.layer.cornerRadius = 1.5
        progressTrack.clipsToBounds = true
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressFill.layer.cornerRadius = 1.5
        progressTrack.addSubview(progressFill)
        let ph = progressTrack.heightAnchor.constraint(equalToConstant: 3)
        progressHeightConstraint = ph
        let fw = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: 0.35)
        fillWidthConstraint = fw
        NSLayoutConstraint.activate([
            ph,
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            fw,
        ])

        stateLabel.font = .systemFont(ofSize: 12, weight: .medium)
        stateLabel.numberOfLines = 1
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var stopConfig = UIButton.Configuration.plain()
        stopConfig.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        stopConfig.background.cornerRadius = 8
        stopConfig.background.strokeWidth = 1
        stopButton.configuration = stopConfig
        stopButton.addTarget(self, action: #selector(handleStopTap), for: .touchUpInside)
        stopButton.setContentHuggingPriority(.required, for: .horizontal)

        footerStack.axis = .horizontal
        footerStack.alignment = .center
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.addArrangedSubview(stateLabel)
        footerStack.addArrangedSubview(stopButton)

        let root = UIStackView(arrangedSubviews: [headerStack, statusContainer, progressTrack, footerStack])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func configure(
        snapshot: AssistantTaskSnapshot,
        effectiveStatusLine: String?,
        effectivePhrases: [String]?,
        effectiveProgress: Double?,
        isStopPending: Bool,
        palette: Palette,
        onStop: @escaping () -> Void
    ) {
        self.onStop = onStop
        currentPalette = palette
        titleLabel.text = snapshot.title
        titleLabel.textColor = palette.titleColor
        statusLabel.textColor = palette.secondaryColor
        stateLabel.textColor = palette.secondaryColor
        dotsView.indicatorColor = palette.secondaryColor
        progressTrack.backgroundColor = palette.trackColor
        progressFill.backgroundColor = palette.accentColor
        refreshStopButtonStyle()

        let active = snapshot.state.isActive
        let activeChanged = active != isActive
        var phrasesChanged = false
        isActive = active
        dotsView.isHidden = !active
        progressTrack.isHidden = !active
        progressHeightConstraint?.constant = active ? 3 : 0
        statusHeightConstraint?.constant = active ? 38 : 20
        statusLabel.numberOfLines = active ? 2 : 1

        if active {
            let newPhrases = effectivePhrases ?? (effectiveStatusLine.map { [$0] } ?? [])
            if newPhrases != currentPhrases {
                currentPhrases = newPhrases
                phraseIndex = 0
                phrasesChanged = true
                setStatusText(newPhrases.first ?? Self.fallbackLabel(for: snapshot.state), animated: window != nil)
            } else if currentPhrases.isEmpty {
                setStatusText(Self.fallbackLabel(for: snapshot.state), animated: false)
            }
        } else {
            if !currentPhrases.isEmpty { phrasesChanged = true }
            currentPhrases = []
            phraseIndex = 0
            setStatusText(effectiveStatusLine ?? Self.fallbackLabel(for: snapshot.state), animated: false)
        }

        if active {
            if let p = effectiveProgress {
                isIndeterminate = false
                lastAnimatedTrackWidth = 0
                progressFill.layer.removeAnimation(forKey: "indeterminateSlide")
                updateFillMultiplier(max(0.05, min(1.0, CGFloat(p))))
            } else {
                let wasIndeterminate = isIndeterminate
                isIndeterminate = true
                if !wasIndeterminate {
                    updateFillMultiplier(0.35)
                    updateIndeterminateAnimation()
                }
            }
        } else {
            isIndeterminate = false
            lastAnimatedTrackWidth = 0
            progressFill.layer.removeAnimation(forKey: "indeterminateSlide")
        }

        stateLabel.text = Self.stateFooterText(for: snapshot.state, isStopPending: isStopPending)

        let showStop = active && snapshot.canStop
        stopButton.isHidden = !showStop
        if showStop {
            let title = isStopPending ? String(localized: "Stopping…") : String(localized: "Stop")
            var cfg = stopButton.configuration ?? .plain()
            cfg.attributedTitle = AttributedString(
                title,
                attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 12.5, weight: .semibold)]))
            cfg.baseForegroundColor = palette.dangerColor
            cfg.background.backgroundColor = palette.dangerFill
            cfg.background.strokeColor = palette.dangerBorder.resolvedColor(with: traitCollection)
            stopButton.configuration = cfg
            stopButton.isEnabled = !isStopPending
        }

        if activeChanged || phrasesChanged || (active && currentPhrases.count > 1 && rotationTimer == nil) {
            updateRotationTimer()
        }
    }

    private func refreshStopButtonStyle() {
        guard let palette = currentPalette, var cfg = stopButton.configuration else { return }
        cfg.baseForegroundColor = palette.dangerColor
        cfg.background.backgroundColor = palette.dangerFill
        cfg.background.strokeColor = palette.dangerBorder.resolvedColor(with: traitCollection)
        stopButton.configuration = cfg
    }

    private func updateFillMultiplier(_ multiplier: CGFloat) {
        if let old = fillWidthConstraint {
            old.isActive = false
        }
        let next = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: multiplier)
        next.isActive = true
        fillWidthConstraint = next
    }

    private func updateIndeterminateAnimation() {
        progressFill.layer.removeAnimation(forKey: "indeterminateSlide")
        guard isActive, isIndeterminate, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let trackWidth = progressTrack.bounds.width
        guard trackWidth > 1 else { return }
        lastAnimatedTrackWidth = trackWidth
        let anim = CABasicAnimation(keyPath: "transform.translation.x")
        anim.fromValue = -trackWidth * 0.35
        anim.toValue = trackWidth
        anim.duration = 1.6
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        progressFill.layer.add(anim, forKey: "indeterminateSlide")
    }

    private func updateRotationTimer() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        guard isActive, currentPhrases.count > 1, window != nil else { return }
        let timer = Timer(timeInterval: 3.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.advancePhrase()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rotationTimer = timer
    }

    private func advancePhrase() {
        guard isActive, currentPhrases.count > 1 else { return }
        phraseIndex = (phraseIndex + 1) % currentPhrases.count
        setStatusText(currentPhrases[phraseIndex], animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func setStatusText(_ text: String, animated: Bool) {
        guard statusLabel.text != text else { return }
        if animated {
            UIView.transition(with: statusLabel, duration: 0.18, options: .transitionCrossDissolve) {
                self.statusLabel.text = text
            }
        } else {
            statusLabel.text = text
        }
    }

    @objc private func handleStopTap() {
        DiguesHaptics.tap()
        onStop?()
    }

    private static func fallbackLabel(for state: AssistantTaskState) -> String {
        switch state {
        case .running: String(localized: "Working…")
        case .waiting: String(localized: "Waiting…")
        case .done: String(localized: "Done")
        case .stopped: String(localized: "Stopped")
        case .failed: String(localized: "Failed")
        }
    }

    private static func stateFooterText(for state: AssistantTaskState, isStopPending: Bool) -> String {
        if isStopPending { return String(localized: "Stopping…") }
        switch state {
        case .running: return String(localized: "Running in background")
        case .waiting: return String(localized: "Waiting")
        case .done: return String(localized: "Done")
        case .stopped: return String(localized: "Stopped")
        case .failed: return String(localized: "Failed")
        }
    }
}

/// Thin SwiftUI bubble host for `AssistantTaskCardUIView` inside `WebxdcBubbleRow`.
struct AssistantTaskBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: AssistantTaskReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta
    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions

    var body: some View {
        if let snapshot = state.snapshot {
            let isStopPending = AssistantTaskStore.shared.isStopPending(
                accountId: actions.accountId, messageId: message.id)
            let cardWidth = min(maxWidth, 300)
            let height: CGFloat = snapshot.state.isActive ? 116 : 68

            VStack(alignment: .leading, spacing: 4) {
                AssistantTaskCardRepresentable(
                    snapshot: snapshot,
                    effectiveStatusLine: state.effectiveStatusLine,
                    effectivePhrases: state.effectivePhrases,
                    effectiveProgress: state.effectiveProgress,
                    isStopPending: isStopPending,
                    palette: AssistantTaskCardUIView.Palette(
                        titleColor: UIColor(theme.bubbles.incomingText),
                        secondaryColor: UIColor(theme.bubbles.incomingSecondaryText),
                        accentColor: UIColor(theme.bubbles.incomingAccentText),
                        trackColor: UIColor(theme.bubbles.incomingSecondaryText).withAlphaComponent(0.16),
                        dangerColor: .systemRed,
                        dangerFill: UIColor.systemRed.withAlphaComponent(0.10),
                        dangerBorder: UIColor.systemRed.withAlphaComponent(0.32)
                    ),
                    onStop: {
                        Task {
                            await AssistantTaskStore.shared.requestStop(
                                accountId: actions.accountId, messageId: message.id)
                        }
                    }
                )
                .frame(width: max(200, cardWidth - 24), height: height)

                if showsMeta {
                    HStack {
                        Spacer(minLength: 0)
                        meta
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: maxWidth, alignment: .leading)
        }
    }
}

private struct AssistantTaskCardRepresentable: UIViewRepresentable {
    let snapshot: AssistantTaskSnapshot
    let effectiveStatusLine: String?
    let effectivePhrases: [String]?
    let effectiveProgress: Double?
    let isStopPending: Bool
    let palette: AssistantTaskCardUIView.Palette
    let onStop: () -> Void

    func makeUIView(context: Context) -> AssistantTaskCardUIView {
        let view = AssistantTaskCardUIView()
        view.configure(
            snapshot: snapshot,
            effectiveStatusLine: effectiveStatusLine,
            effectivePhrases: effectivePhrases,
            effectiveProgress: effectiveProgress,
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
            effectiveProgress: effectiveProgress,
            isStopPending: isStopPending,
            palette: palette,
            onStop: onStop
        )
    }
}
