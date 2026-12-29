import SwiftUI
import UIKit

/// Animated launch splash that hands off seamlessly from `LaunchScreen.storyboard` (matching background),
/// animates the Digues delta mark in on Core Animation's render server, and dissolves smoothly into the
/// ready main screen underneath without main-thread frame drops.
struct LaunchSplashView: View {
    let isReady: Bool
    let onDismissed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExiting = false

    enum LaunchSplashAction: Equatable {
        case wait
        case startBreathing
        case exit
    }

    nonisolated static func nextAction(
        isReady: Bool,
        entranceComplete: Bool,
        shouldExit: Bool,
        reduceMotion: Bool,
        breathing: Bool
    ) -> LaunchSplashAction {
        guard entranceComplete, !shouldExit else { return .wait }
        if isReady { return .exit }
        return (!reduceMotion && !breathing) ? .startBreathing : .wait
    }

    /// Clamps a Core Animation presentation scale before handing off from breathing into the exit zoom.
    nonisolated static func resolvedExitStartScale(presentationScale: CGFloat?, fallback: CGFloat = 1.0) -> CGFloat {
        guard let presentationScale, presentationScale.isFinite, presentationScale > 0.5, presentationScale < 2.0 else {
            return fallback
        }
        return presentationScale
    }

    var body: some View {
        LaunchSplashRepresentable(
            isReady: isReady,
            reduceMotion: reduceMotion,
            onExiting: { isExiting = true },
            onDismissed: onDismissed
        )
        .ignoresSafeArea()
        .allowsHitTesting(!isExiting)
        .accessibilityHidden(true)
    }
}

private struct LaunchSplashRepresentable: UIViewRepresentable {
    let isReady: Bool
    let reduceMotion: Bool
    let onExiting: () -> Void
    let onDismissed: () -> Void

    func makeUIView(context: Context) -> LaunchSplashHostView {
        LaunchSplashHostView(
            isReady: isReady,
            reduceMotion: reduceMotion,
            onExiting: onExiting,
            onDismissed: onDismissed
        )
    }

    func updateUIView(_ uiView: LaunchSplashHostView, context: Context) {
        uiView.update(
            isReady: isReady,
            reduceMotion: reduceMotion,
            onExiting: onExiting,
            onDismissed: onDismissed
        )
    }

    static func dismantleUIView(_ uiView: LaunchSplashHostView, coordinator: ()) {
        uiView.tearDown()
    }
}

@MainActor
private final class LaunchSplashHostView: UIView {
    private enum Phase {
        case initial
        case entering
        case entered
        case exiting
        case dismissed
    }

    private enum AnimationKey {
        static let markEntrance = "digues.splash.markEntrance"
        static let wordmarkEntrance = "digues.splash.wordmarkEntrance"
        static let breathing = "digues.splash.breathing"
        static let markExit = "digues.splash.markExit"
        static let wordmarkExit = "digues.splash.wordmarkExit"
        static let backgroundExit = "digues.splash.backgroundExit"
    }

    private let backgroundImageView: UIImageView
    private let markImageView: UIImageView
    private let wordmarkLabel: UILabel

    private var isReady: Bool
    private var reduceMotion: Bool
    private var onExiting: () -> Void
    private var onDismissed: () -> Void

    private var phase: Phase = .initial
    private var entranceComplete = false
    private var shouldExit = false
    private var breathing = false
    private var isTornDown = false
    private var pendingTask: Task<Void, Never>?

    private static let smoothEaseOut = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    private static let smoothEaseInOut = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)

    init(
        isReady: Bool,
        reduceMotion: Bool,
        onExiting: @escaping () -> Void,
        onDismissed: @escaping () -> Void
    ) {
        self.isReady = isReady
        self.reduceMotion = reduceMotion
        self.onExiting = onExiting
        self.onDismissed = onDismissed

        backgroundImageView = UIImageView(image: UIImage(named: "LaunchBackground"))
        backgroundImageView.contentMode = .scaleToFill
        backgroundImageView.clipsToBounds = true

        markImageView = UIImageView(image: UIImage(named: "LaunchMark"))
        markImageView.contentMode = .scaleAspectFit

        wordmarkLabel = UILabel()
        wordmarkLabel.text = "Digues"
        wordmarkLabel.font = DiguesSystemFont.uiFont(size: 17, weight: .semibold)
        wordmarkLabel.textColor = UIColor(named: "LaunchWordmarkColor")
        wordmarkLabel.textAlignment = .center

        super.init(frame: .zero)

        backgroundColor = .clear
        isAccessibilityElement = false
        accessibilityElementsHidden = true

        addSubview(backgroundImageView)
        addSubview(markImageView)
        addSubview(wordmarkLabel)

        applyInitialLayerState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Use bounds + center instead of frame on animated views so active scale/translation transforms stay intact.
        backgroundImageView.frame = bounds

        markImageView.bounds = CGRect(x: 0, y: 0, width: 280, height: 280)
        markImageView.center = CGPoint(x: bounds.midX, y: bounds.midY - 24)

        let labelSize = wordmarkLabel.sizeThatFits(bounds.size)
        let bottomInset = max(safeAreaInsets.bottom, window?.safeAreaInsets.bottom ?? 0)
        wordmarkLabel.bounds = CGRect(origin: .zero, size: labelSize)
        wordmarkLabel.center = CGPoint(
            x: bounds.midX,
            y: bounds.maxY - bottomInset - 12 - labelSize.height / 2
        )
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, !isTornDown, phase == .initial else { return }
        // Match LaunchScreen.storyboard (which always uses system appearance) so forced app themes dissolve on exit instead of cutting on frame 1.
        if let systemStyle = window.windowScene?.screen.traitCollection.userInterfaceStyle, systemStyle != .unspecified {
            overrideUserInterfaceStyle = systemStyle
        }
        startEntranceAfterHandoff()
    }

    func update(
        isReady: Bool,
        reduceMotion: Bool,
        onExiting: @escaping () -> Void,
        onDismissed: @escaping () -> Void
    ) {
        self.isReady = isReady
        self.reduceMotion = reduceMotion
        self.onExiting = onExiting
        self.onDismissed = onDismissed
        evaluateNextAction()
    }

    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        pendingTask?.cancel()
        pendingTask = nil
        backgroundImageView.layer.removeAllAnimations()
        markImageView.layer.removeAllAnimations()
        wordmarkLabel.layer.removeAllAnimations()
    }

    private func applyInitialLayerState() {
        backgroundImageView.layer.opacity = 1
        markImageView.layer.opacity = 0
        markImageView.layer.transform = reduceMotion ? CATransform3DIdentity : CATransform3DMakeScale(0.90, 0.90, 1)
        wordmarkLabel.layer.opacity = 0
        wordmarkLabel.layer.transform = reduceMotion ? CATransform3DIdentity : CATransform3DMakeTranslation(0, 6, 0)
    }

    private func startEntranceAfterHandoff() {
        phase = .entering
        pendingTask?.cancel()
        pendingTask = Task { [weak self] in
            // Let LaunchScreen.storyboard hand off cleanly to the matching background frame before fading the mark in.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard let self, !self.isTornDown, self.phase == .entering else { return }
            self.commitEntranceAnimation()
        }
    }

    private func commitEntranceAnimation() {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isTornDown, self.phase == .entering else { return }
            self.phase = .entered
            self.entranceComplete = true
            self.evaluateNextAction()
        }

        let markLayer = markImageView.layer
        let wordmarkLayer = wordmarkLabel.layer

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        markLayer.opacity = 1
        markLayer.transform = CATransform3DIdentity
        wordmarkLayer.opacity = 1
        wordmarkLayer.transform = CATransform3DIdentity
        CATransaction.commit()

        if reduceMotion {
            let markFade = CABasicAnimation(keyPath: "opacity")
            markFade.fromValue = 0.0
            markFade.toValue = 1.0
            markFade.duration = 0.28
            markFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            markLayer.add(markFade, forKey: AnimationKey.markEntrance)

            let wordFade = CABasicAnimation(keyPath: "opacity")
            wordFade.fromValue = 0.0
            wordFade.toValue = 1.0
            wordFade.duration = 0.28
            wordFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            wordmarkLayer.add(wordFade, forKey: AnimationKey.wordmarkEntrance)
        } else {
            let markOpacity = CABasicAnimation(keyPath: "opacity")
            markOpacity.fromValue = 0.0
            markOpacity.toValue = 1.0
            markOpacity.duration = 0.48
            markOpacity.timingFunction = Self.smoothEaseOut

            let markScale = CABasicAnimation(keyPath: "transform.scale")
            markScale.fromValue = 0.90
            markScale.toValue = 1.0
            markScale.duration = 0.58
            markScale.timingFunction = Self.smoothEaseOut

            let markGroup = CAAnimationGroup()
            markGroup.animations = [markOpacity, markScale]
            markGroup.duration = 0.58
            markLayer.add(markGroup, forKey: AnimationKey.markEntrance)

            let wordDelay = 0.14
            let wordDuration = 0.40

            let wordOpacity = CABasicAnimation(keyPath: "opacity")
            wordOpacity.fromValue = 0.0
            wordOpacity.toValue = 1.0
            wordOpacity.beginTime = wordDelay
            wordOpacity.duration = wordDuration
            wordOpacity.fillMode = .backwards
            wordOpacity.timingFunction = Self.smoothEaseOut

            let wordOffset = CABasicAnimation(keyPath: "transform.translation.y")
            wordOffset.fromValue = 6.0
            wordOffset.toValue = 0.0
            wordOffset.beginTime = wordDelay
            wordOffset.duration = wordDuration
            wordOffset.fillMode = .backwards
            wordOffset.timingFunction = Self.smoothEaseOut

            // Leave the outer group's beginTime unset so the delay is relative to the actual render-server commit.
            let wordGroup = CAAnimationGroup()
            wordGroup.animations = [wordOpacity, wordOffset]
            wordGroup.duration = wordDelay + wordDuration
            wordmarkLayer.add(wordGroup, forKey: AnimationKey.wordmarkEntrance)
        }

        CATransaction.commit()
    }

    private func evaluateNextAction() {
        guard !isTornDown else { return }
        switch LaunchSplashView.nextAction(
            isReady: isReady,
            entranceComplete: entranceComplete,
            shouldExit: shouldExit,
            reduceMotion: reduceMotion,
            breathing: breathing
        ) {
        case .wait:
            break
        case .startBreathing:
            startBreathing()
        case .exit:
            shouldExit = true
            scheduleExit()
        }
    }

    private func startBreathing() {
        breathing = true
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 1.0
        pulse.toValue = 1.03
        pulse.duration = 1.15
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        markImageView.layer.add(pulse, forKey: AnimationKey.breathing)
    }

    private func scheduleExit() {
        pendingTask?.cancel()
        pendingTask = Task { [weak self] in
            // Brief settle beat so the logo rests cleanly and the ready main hierarchy commits its first frame.
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            guard let self, !self.isTornDown, self.phase != .exiting, self.phase != .dismissed else { return }
            self.commitExitAnimation()
        }
    }

    private func commitExitAnimation() {
        phase = .exiting
        isUserInteractionEnabled = false
        onExiting()

        let markLayer = markImageView.layer
        let wordmarkLayer = wordmarkLabel.layer
        let bgLayer = backgroundImageView.layer

        // Sample the live presentation scale before stopping the repeating pulse so there is never a snap.
        let liveScale = LaunchSplashView.resolvedExitStartScale(
            presentationScale: markLayer.presentation()?.value(forKeyPath: "transform.scale") as? CGFloat
        )
        let liveMarkOpacity = markLayer.presentation()?.opacity ?? markLayer.opacity
        let liveWordmarkOpacity = wordmarkLayer.presentation()?.opacity ?? wordmarkLayer.opacity
        markLayer.removeAnimation(forKey: AnimationKey.breathing)
        breathing = false

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isTornDown, self.phase == .exiting else { return }
            self.phase = .dismissed
            self.onDismissed()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        markLayer.opacity = 0
        markLayer.transform = reduceMotion ? CATransform3DIdentity : CATransform3DMakeScale(1.06, 1.06, 1)
        wordmarkLayer.opacity = 0
        wordmarkLayer.transform = reduceMotion ? CATransform3DIdentity : CATransform3DMakeTranslation(0, 4, 0)
        bgLayer.opacity = 0
        CATransaction.commit()

        if reduceMotion {
            let markFade = CABasicAnimation(keyPath: "opacity")
            markFade.fromValue = liveMarkOpacity
            markFade.toValue = 0.0
            markFade.duration = 0.26
            markFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            markLayer.add(markFade, forKey: AnimationKey.markExit)

            let wordFade = CABasicAnimation(keyPath: "opacity")
            wordFade.fromValue = liveWordmarkOpacity
            wordFade.toValue = 0.0
            wordFade.duration = 0.26
            wordFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            wordmarkLayer.add(wordFade, forKey: AnimationKey.wordmarkExit)

            let bgDelay = 0.08
            let bgDuration = 0.26
            let bgFade = CABasicAnimation(keyPath: "opacity")
            bgFade.fromValue = 1.0
            bgFade.toValue = 0.0
            bgFade.beginTime = bgDelay
            bgFade.duration = bgDuration
            bgFade.fillMode = .backwards
            bgFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            let bgGroup = CAAnimationGroup()
            bgGroup.animations = [bgFade]
            bgGroup.duration = bgDelay + bgDuration
            bgLayer.add(bgGroup, forKey: AnimationKey.backgroundExit)
        } else {
            let markFade = CABasicAnimation(keyPath: "opacity")
            markFade.fromValue = liveMarkOpacity
            markFade.toValue = 0.0
            markFade.duration = 0.38
            markFade.timingFunction = Self.smoothEaseInOut

            let markScale = CABasicAnimation(keyPath: "transform.scale")
            markScale.fromValue = liveScale
            markScale.toValue = 1.06
            markScale.duration = 0.40
            markScale.timingFunction = Self.smoothEaseInOut

            let markGroup = CAAnimationGroup()
            markGroup.animations = [markFade, markScale]
            markGroup.duration = 0.40
            markLayer.add(markGroup, forKey: AnimationKey.markExit)

            let wordFade = CABasicAnimation(keyPath: "opacity")
            wordFade.fromValue = liveWordmarkOpacity
            wordFade.toValue = 0.0
            wordFade.duration = 0.28
            wordFade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let wordOffset = CABasicAnimation(keyPath: "transform.translation.y")
            wordOffset.fromValue = 0.0
            wordOffset.toValue = 4.0
            wordOffset.duration = 0.28
            wordOffset.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let wordGroup = CAAnimationGroup()
            wordGroup.animations = [wordFade, wordOffset]
            wordGroup.duration = 0.28
            wordmarkLayer.add(wordGroup, forKey: AnimationKey.wordmarkExit)

            let bgDelay = 0.10
            let bgDuration = 0.42
            let bgFade = CABasicAnimation(keyPath: "opacity")
            bgFade.fromValue = 1.0
            bgFade.toValue = 0.0
            bgFade.beginTime = bgDelay
            bgFade.duration = bgDuration
            bgFade.fillMode = .backwards
            bgFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            let bgGroup = CAAnimationGroup()
            bgGroup.animations = [bgFade]
            bgGroup.duration = bgDelay + bgDuration
            bgLayer.add(bgGroup, forKey: AnimationKey.backgroundExit)
        }

        CATransaction.commit()
    }
}
