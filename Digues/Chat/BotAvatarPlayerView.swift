import AVFoundation
import SwiftUI
import UIKit

/// Shared policy checks for all bot-avatar video playback on iOS.
@MainActor enum BotAvatarPlaybackPolicy {
    static var allowsVideoPlayback: Bool {
        !UIAccessibility.isReduceMotionEnabled
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
            && UIApplication.shared.applicationState != .background
    }

    static func configureSilentPlayer(_ player: AVPlayer) {
        player.isMuted = true
        player.volume = 0
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        player.actionAtItemEnd = .none
        if #available(iOS 27.0, *) {
            // Completes asynchronously, so `.ambient` remains required as the fallback for the initial `play()`.
            player.setDisconnectedFromSystemAudio(true)
        }
    }

    static func prepareForSilentPlayback() {
        AppAudioSession.ensureAmbientIfSoloAmbient()
    }
}

/// Bounds concurrent active bot-avatar players in the chat list to at most 3 sessions
/// and promotes waiting players when a slot frees.
@MainActor final class BotAvatarListPlaybackPool {
    static let shared = BotAvatarListPlaybackPool()

    private static let maxActivePlayers = 3
    private struct Waiter {
        let id: ObjectIdentifier
        let isEligible: (() -> Bool)?
        let promote: () -> Void
    }

    private var activeIds: [ObjectIdentifier] = []
    private var waiters: [Waiter] = []
    private var deferralDepth = 0

    init() {}

    func performBatchUpdates(_ updates: () -> Void) {
        deferralDepth += 1
        defer {
            deferralDepth -= 1
            if deferralDepth == 0 {
                promoteWaitersIfPossible()
            }
        }
        updates()
    }

    func acquire(
        id: ObjectIdentifier,
        onAvailable: (() -> Void)? = nil,
        isEligible: (() -> Bool)? = nil
    ) -> Bool {
        if activeIds.contains(id) {
            waiters.removeAll { $0.id == id }
            return true
        }
        if activeIds.count < Self.maxActivePlayers {
            waiters.removeAll { $0.id == id }
            activeIds.append(id)
            return true
        }
        if let onAvailable {
            waiters.removeAll { $0.id == id }
            waiters.append(Waiter(id: id, isEligible: isEligible, promote: onAvailable))
        }
        return false
    }

    func release(id: ObjectIdentifier) {
        waiters.removeAll { $0.id == id }
        let previousCount = activeIds.count
        activeIds.removeAll { $0 == id }
        guard activeIds.count < previousCount, deferralDepth == 0 else { return }
        promoteWaitersIfPossible()
    }

    private func promoteWaitersIfPossible() {
        while activeIds.count < Self.maxActivePlayers, !waiters.isEmpty {
            let next = waiters.removeFirst()
            if let isEligible = next.isEligible, !isEligible() {
                continue
            }
            next.promote()
        }
    }
}

/// Pure UIKit 2-deck A/B `AVPlayerLayer` view for bot-avatar video playback in chat headers and profiles.
/// Uses `AVQueuePlayer` + `AVPlayerLooper` for gapless loops, gates reveal on `isReadyForDisplay`,
/// holds non-terminal clips for at least 1s to avoid rapid mid-motion cuts, and keeps outgoing opaque
/// behind incoming during circular crossfades (zero dark dip).
@MainActor final class BotAvatarHeaderVideoUIView: UIView {
    private struct PendingRequest {
        let url: URL
        let loop: Bool
        let cacheKey: String
    }

    private let posterImageView = UIImageView()
    private let deckA = AVPlayerLayer()
    private let deckB = AVPlayerLayer()
    private let playerA = AVQueuePlayer()
    private let playerB = AVQueuePlayer()
    private var looperA: AVPlayerLooper?
    private var looperB: AVPlayerLooper?

    private var activeIsA = true
    private var currentURL: URL?
    private var currentLoop = true
    private var currentCacheKey = ""
    private var isFloating = false
    private var transitionGeneration = 0
    private var lastClipStartedAt: ContinuousClock.Instant?
    private var pendingRequest: PendingRequest?
    private var dwellTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var readyObservation: NSKeyValueObservation?
    private var policyObservers: [NSObjectProtocol] = []
    private var onFinishedNonLooping: (() -> Void)?

    private static let minimumDwellDuration: Duration = .milliseconds(950)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        posterImageView.contentMode = .scaleAspectFill
        posterImageView.backgroundColor = .clear
        posterImageView.isOpaque = false
        addSubview(posterImageView)

        BotAvatarPlaybackPolicy.configureSilentPlayer(playerA)
        BotAvatarPlaybackPolicy.configureSilentPlayer(playerB)

        for (deck, player) in [(deckA, playerA), (deckB, playerB)] {
            deck.player = player
            deck.videoGravity = .resizeAspectFill
            deck.backgroundColor = UIColor.clear.cgColor
            deck.isOpaque = false
            deck.opacity = 0
            layer.addSublayer(deck)
        }

        installPolicyObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        dwellTask?.cancel()
        readyObservation?.invalidate()
        looperA?.disableLooping()
        looperB?.disableLooping()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        for obs in policyObservers { NotificationCenter.default.removeObserver(obs) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        posterImageView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        deckA.frame = bounds
        deckB.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlaybackState()
    }

    func configure(
        videoURL: URL,
        posterImage: CGImage,
        loop: Bool,
        cacheKey: String,
        floating: Bool,
        onFinishedNonLooping: @escaping () -> Void
    ) {
        self.onFinishedNonLooping = onFinishedNonLooping
        self.isFloating = floating
        posterImageView.image = UIImage(cgImage: posterImage)
        posterImageView.contentMode = floating ? .scaleAspectFit : .scaleAspectFill
        let gravity: AVLayerVideoGravity = floating ? .resizeAspect : .resizeAspectFill
        deckA.videoGravity = gravity
        deckB.videoGravity = gravity

        guard cacheKey != currentCacheKey || videoURL != currentURL else {
            currentLoop = loop
            updatePlaybackState()
            return
        }

        // Terminal clips (`done`/`error`, loop == false) play immediately; rapid looping bursts wait for min dwell.
        if loop, let started = lastClipStartedAt, currentURL != nil {
            let elapsed = ContinuousClock.now - started
            if elapsed < Self.minimumDwellDuration {
                pendingRequest = PendingRequest(url: videoURL, loop: loop, cacheKey: cacheKey)
                scheduleDwellFlush(remaining: Self.minimumDwellDuration - elapsed)
                return
            }
        }

        dwellTask?.cancel()
        dwellTask = nil
        pendingRequest = nil
        currentURL = videoURL
        currentLoop = loop
        currentCacheKey = cacheKey
        startClip(url: videoURL, loop: loop)
    }

    private func scheduleDwellFlush(remaining: Duration) {
        guard dwellTask == nil else { return }
        dwellTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: remaining)
            } catch {
                return
            }
            guard let self else { return }
            self.dwellTask = nil
            guard let next = self.pendingRequest else { return }
            self.pendingRequest = nil
            guard next.cacheKey != self.currentCacheKey || next.url != self.currentURL else { return }
            self.currentURL = next.url
            self.currentLoop = next.loop
            self.currentCacheKey = next.cacheKey
            self.startClip(url: next.url, loop: next.loop)
        }
    }

    private func player(forIsA isA: Bool) -> AVQueuePlayer { isA ? playerA : playerB }
    private func deck(forIsA isA: Bool) -> AVPlayerLayer { isA ? deckA : deckB }

    private func clearDeck(isA: Bool) {
        if isA {
            looperA?.disableLooping()
            looperA = nil
            playerA.pause()
            playerA.removeAllItems()
        } else {
            looperB?.disableLooping()
            looperB = nil
            playerB.pause()
            playerB.removeAllItems()
        }
    }

    private func startClip(url: URL, loop: Bool) {
        transitionGeneration += 1
        let gen = transitionGeneration

        readyObservation?.invalidate()
        readyObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        guard window != nil, BotAvatarPlaybackPolicy.allowsVideoPlayback else {
            pauseAndShowPoster()
            return
        }

        let incomingIsA = !activeIsA
        let outgoingIsA = activeIsA
        clearDeck(isA: incomingIsA)

        let incomingPlayer = player(forIsA: incomingIsA)
        let incomingDeck = deck(forIsA: incomingIsA)
        let outgoingDeck = deck(forIsA: outgoingIsA)

        let item = AVPlayerItem(url: url)
        if loop {
            let looper = AVPlayerLooper(player: incomingPlayer, templateItem: item)
            if incomingIsA { looperA = looper } else { looperB = looper }
        } else {
            incomingPlayer.insert(item, after: nil)
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.transitionGeneration == gen else { return }
                    self.onFinishedNonLooping?()
                }
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        incomingDeck.opacity = 0
        incomingDeck.zPosition = 2
        outgoingDeck.zPosition = 1
        CATransaction.commit()

        // Start playback immediately so AVPlayerLayer decodes and renders frame 0 before `isReadyForDisplay` fires.
        BotAvatarPlaybackPolicy.prepareForSilentPlayback()
        incomingPlayer.play()

        if incomingDeck.isReadyForDisplay {
            revealDeck(incomingIsA: incomingIsA, outgoingIsA: outgoingIsA, gen: gen)
        } else {
            readyObservation = incomingDeck.observe(\.isReadyForDisplay, options: [.new]) { [weak self] observed, _ in
                guard observed.isReadyForDisplay else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.transitionGeneration == gen else { return }
                    self.revealDeck(incomingIsA: incomingIsA, outgoingIsA: outgoingIsA, gen: gen)
                }
            }
        }
    }

    private func revealDeck(incomingIsA: Bool, outgoingIsA: Bool, gen: Int) {
        readyObservation?.invalidate()
        readyObservation = nil
        guard window != nil, BotAvatarPlaybackPolicy.allowsVideoPlayback else {
            pauseAndShowPoster()
            return
        }

        // Flip `activeIsA` immediately on reveal start so a rapid mid-fade transition never targets the visible deck.
        activeIsA = incomingIsA
        lastClipStartedAt = ContinuousClock.now

        let incomingDeck = deck(forIsA: incomingIsA)
        let outgoingDeck = deck(forIsA: outgoingIsA)
        let wasShowingPoster = !posterImageView.isHidden
        let simultaneousFade = isFloating

        if wasShowingPoster, isFloating {
            // Avoid a transparent frame-0 blink when swapping from the static alpha poster to the first video deck.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            incomingDeck.opacity = 1
            outgoingDeck.opacity = 0
            CATransaction.commit()
            posterImageView.isHidden = true
            finishTransition(outgoingIsA: outgoingIsA)
            return
        }

        let duration: CFTimeInterval = simultaneousFade ? 0.14 : 0.25

        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.posterImageView.isHidden = true
                self.finishTransition(outgoingIsA: outgoingIsA)
            }
        }
        incomingDeck.opacity = 1
        if simultaneousFade {
            outgoingDeck.opacity = 0
        }
        CATransaction.commit()
        if !wasShowingPoster {
            posterImageView.isHidden = true
        }
    }

    private func finishTransition(outgoingIsA: Bool) {
        let outgoingDeck = deck(forIsA: outgoingIsA)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoingDeck.opacity = 0
        CATransaction.commit()
        clearDeck(isA: outgoingIsA)
    }

    private func pauseAndShowPoster() {
        playerA.pause()
        playerB.pause()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        deckA.opacity = 0
        deckB.opacity = 0
        CATransaction.commit()
        posterImageView.isHidden = false
    }

    private func updatePlaybackState() {
        guard window != nil, BotAvatarPlaybackPolicy.allowsVideoPlayback else {
            pauseAndShowPoster()
            return
        }
        let activePlayer = player(forIsA: activeIsA)
        let activeAssetURL = (activePlayer.currentItem?.asset as? AVURLAsset)?.url
        if activePlayer.currentItem != nil, activeAssetURL == currentURL {
            let activeDeck = deck(forIsA: activeIsA)
            if activeDeck.opacity < 0.99 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                activeDeck.opacity = 1
                CATransaction.commit()
                posterImageView.isHidden = true
            }
            BotAvatarPlaybackPolicy.prepareForSilentPlayback()
            activePlayer.play()
        } else if let url = currentURL {
            startClip(url: url, loop: currentLoop)
        }
    }

    private func installPolicyObservers() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification,
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
        ]
        policyObservers = names.map { name in
            nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updatePlaybackState()
                }
            }
        }
    }
}

/// Thin `UIViewRepresentable` host for `BotAvatarHeaderVideoUIView`.
struct BotAvatarVideoView: UIViewRepresentable {
    let videoURL: URL
    let posterImage: CGImage
    let loop: Bool
    let cacheKey: String
    let floating: Bool
    let onFinishedNonLooping: () -> Void

    func makeUIView(context: Context) -> BotAvatarHeaderVideoUIView {
        BotAvatarHeaderVideoUIView()
    }

    func updateUIView(_ uiView: BotAvatarHeaderVideoUIView, context: Context) {
        uiView.configure(
            videoURL: videoURL,
            posterImage: posterImage,
            loop: loop,
            cacheKey: cacheKey,
            floating: floating,
            onFinishedNonLooping: onFinishedNonLooping
        )
    }
}

/// Pure, drift-free elapsed-time frame timeline for animated WebP clips.
struct WebPPlaybackTimeline: Sendable {
    let frameDurations: [TimeInterval]
    let cumulativeEndTimes: [TimeInterval]
    let totalDuration: TimeInterval

    nonisolated init(durations: [TimeInterval]) {
        let clamped = durations.map { max($0, BotAvatarLoader.minWebPFrameDelay) }
        self.frameDurations = clamped
        var cumulative: [TimeInterval] = []
        cumulative.reserveCapacity(clamped.count)
        var sum: TimeInterval = 0
        for duration in clamped {
            sum += duration
            cumulative.append(sum)
        }
        self.cumulativeEndTimes = cumulative
        self.totalDuration = sum
    }

    nonisolated func frameIndex(elapsed: TimeInterval, loop: Bool) -> (index: Int, finished: Bool) {
        guard !frameDurations.isEmpty else { return (0, !loop) }
        let clampedElapsed = max(0, elapsed)
        if frameDurations.count == 1 {
            return (0, !loop && clampedElapsed >= 1.8)
        }
        guard totalDuration > 0 else { return (0, !loop) }
        if !loop && clampedElapsed >= totalDuration {
            return (frameDurations.count - 1, true)
        }
        let phase = loop ? clampedElapsed.truncatingRemainder(dividingBy: totalDuration) : clampedElapsed
        for (index, endTime) in cumulativeEndTimes.enumerated() where phase < endTime {
            return (index, false)
        }
        return (frameDurations.count - 1, !loop)
    }
}

/// Single shared 60 fps `CADisplayLink` clock driving animated WebP bot-avatar layers in one `CATransaction` per vsync.
@MainActor final class BotAvatarWebPDisplayClock: NSObject {
    static let shared = BotAvatarWebPDisplayClock()

    private final class Entry {
        weak var animator: BotAvatarWebPAnimator?
        init(_ animator: BotAvatarWebPAnimator) { self.animator = animator }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var link: CADisplayLink?
    private var appActive = true

    override private init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(handleResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(
            self, selector: #selector(handleBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func register(_ animator: BotAvatarWebPAnimator) {
        entries[ObjectIdentifier(animator)] = Entry(animator)
        updateLink()
    }

    func unregister(_ animator: BotAvatarWebPAnimator) {
        entries.removeValue(forKey: ObjectIdentifier(animator))
        updateLink()
    }

    @objc private func handleResignActive() {
        appActive = false
        stopLink()
    }

    @objc private func handleBecomeActive() {
        appActive = true
        updateLink()
    }

    private func updateLink() {
        entries = entries.filter { $0.value.animator != nil }
        guard appActive, !entries.isEmpty else {
            stopLink()
            return
        }
        guard link == nil else { return }
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let timestamp = link.targetTimestamp
        var hasDead = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in Array(entries.values) {
            guard let animator = entry.animator else {
                hasDead = true
                continue
            }
            animator.present(at: timestamp)
        }
        CATransaction.commit()
        if hasDead { updateLink() }
    }
}

/// Drives direct `CALayer.contents` swaps for an animated WebP clip on `BotAvatarWebPDisplayClock`.
@MainActor final class BotAvatarWebPAnimator {
    private weak var layer: CALayer?
    private var frames: [BotAvatar.AnimatedFrame] = []
    private var timeline = WebPPlaybackTimeline(durations: [])
    private var loop = true
    private var started: CFTimeInterval = 0
    private var pausedAt: CFTimeInterval?
    private var shown = -1
    private var finished = false
    private var isPaused = false
    private var onFinished: (() -> Void)?

    init(layer: CALayer) {
        self.layer = layer
    }

    isolated deinit {
        BotAvatarWebPDisplayClock.shared.unregister(self)
    }

    var isActive: Bool { !frames.isEmpty }
    var isPausedForTesting: Bool { isPaused }

    func start(frames: [BotAvatar.AnimatedFrame], loop: Bool, paused: Bool = false, onFinished: (() -> Void)? = nil) {
        stop()
        guard !frames.isEmpty else { return }
        self.frames = frames
        self.timeline = WebPPlaybackTimeline(durations: frames.map(\.duration))
        self.loop = loop
        self.onFinished = onFinished
        self.finished = false
        self.isPaused = paused
        let now = CACurrentMediaTime()
        self.started = now
        self.pausedAt = paused ? now : nil
        self.shown = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = frames[0].image
        CATransaction.commit()
        if !paused, frames.count > 1 || !loop {
            BotAvatarWebPDisplayClock.shared.register(self)
        }
    }

    func setPaused(_ paused: Bool) {
        guard !frames.isEmpty, paused != isPaused else { return }
        isPaused = paused
        if paused {
            if pausedAt == nil { pausedAt = CACurrentMediaTime() }
            BotAvatarWebPDisplayClock.shared.unregister(self)
        } else {
            let now = CACurrentMediaTime()
            if let pausedSince = pausedAt {
                pausedAt = nil
                started += max(0, now - pausedSince)
            }
            if !finished, frames.count > 1 || !loop {
                BotAvatarWebPDisplayClock.shared.register(self)
                present(at: now)
            }
        }
    }

    func stop() {
        BotAvatarWebPDisplayClock.shared.unregister(self)
        frames = []
        timeline = WebPPlaybackTimeline(durations: [])
        onFinished = nil
        pausedAt = nil
        shown = -1
        finished = false
        isPaused = false
    }

    func present(at timestamp: CFTimeInterval) {
        guard !isPaused, !frames.isEmpty else { return }
        let elapsed = max(0, timestamp - started)
        let (index, didFinish) = timeline.frameIndex(elapsed: elapsed, loop: loop)
        if index != shown, frames.indices.contains(index) {
            layer?.contents = frames[index].image
            shown = index
        }
        if didFinish, !finished {
            finished = true
            BotAvatarWebPDisplayClock.shared.unregister(self)
            onFinished?()
        }
    }
}

/// Pure UIKit 2-deck A/B player for Lottie (`.tgs`/`.json`) and animated WebP bot avatars in chat headers and profiles.
/// Runs at native 60 fps on `StickerDisplayClock` / `BotAvatarWebPDisplayClock`, keeps `posterImage` underneath until
/// frame 0 is ready, pauses/resumes cleanly without tearing down on `shouldAnimate` toggles, and applies dwell/crossfade
/// matching `BotAvatarHeaderVideoUIView`.
@MainActor final class BotAvatarHeaderMediaUIView: UIView {
    private struct ClipIdentity: Equatable {
        let cacheKey: String
        let loop: Bool
    }

    private struct PendingRequest {
        let clip: BotAvatar.StateClip
    }

    @MainActor private final class Deck {
        let container = UIView()
        let lottiePlayer = LottieFramesPlayer()
        let webpLayer = CALayer()
        let webpAnimator: BotAvatarWebPAnimator

        init() {
            container.backgroundColor = .clear
            container.isOpaque = false
            container.isUserInteractionEnabled = false
            container.alpha = 0

            lottiePlayer.backgroundColor = .clear
            lottiePlayer.isOpaque = false
            lottiePlayer.isHidden = true
            container.addSubview(lottiePlayer)

            webpLayer.backgroundColor = UIColor.clear.cgColor
            webpLayer.isOpaque = false
            webpLayer.isHidden = true
            container.layer.addSublayer(webpLayer)

            webpAnimator = BotAvatarWebPAnimator(layer: webpLayer)
        }

        func layout(in bounds: CGRect) {
            container.frame = bounds
            lottiePlayer.frame = bounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            webpLayer.frame = bounds
            CATransaction.commit()
        }

        func setFloating(_ floating: Bool) {
            let gravity: CALayerContentsGravity = floating ? .resizeAspect : .resizeAspectFill
            lottiePlayer.layer.contentsGravity = gravity
            webpLayer.contentsGravity = gravity
        }

        func setPaused(_ paused: Bool) {
            if !lottiePlayer.isHidden {
                lottiePlayer.setPaused(paused)
            }
            if !webpLayer.isHidden {
                webpAnimator.setPaused(paused)
            }
        }

        func clear() {
            lottiePlayer.onFirstFrame = nil
            lottiePlayer.onFinishedOnce = nil
            lottiePlayer.stop()
            lottiePlayer.isHidden = true
            webpAnimator.stop()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            webpLayer.contents = nil
            webpLayer.isHidden = true
            CATransaction.commit()
        }
    }

    private let posterImageView = UIImageView()
    private let deckA = Deck()
    private let deckB = Deck()

    private var activeIsA = true
    private var hasRevealedActiveDeck = false
    private var currentClip: BotAvatar.StateClip?
    private var currentIdentity: ClipIdentity?
    private var isFloating = false
    private var shouldAnimate = true
    private var transitionGeneration = 0
    private var lastClipStartedAt: ContinuousClock.Instant?
    private var pendingRequest: PendingRequest?
    private var dwellTask: Task<Void, Never>?
    private var onFinishedNonLooping: (() -> Void)?

    var minimumDwellDuration: Duration = .milliseconds(950)
    var currentClipCacheKeyForTesting: String? { currentIdentity?.cacheKey }
    var currentClipLoopForTesting: Bool? { currentIdentity?.loop }
    var hasPendingDwellForTesting: Bool { pendingRequest != nil || dwellTask != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        posterImageView.contentMode = .scaleAspectFill
        posterImageView.backgroundColor = .clear
        posterImageView.isOpaque = false
        addSubview(posterImageView)

        addSubview(deckA.container)
        addSubview(deckB.container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        dwellTask?.cancel()
        deckA.clear()
        deckB.clear()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        posterImageView.frame = bounds
        deckA.layout(in: bounds)
        deckB.layout(in: bounds)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlaybackState()
    }

    func configure(
        clip: BotAvatar.StateClip,
        posterImage: CGImage,
        shouldAnimate: Bool,
        floating: Bool,
        onFinishedNonLooping: @escaping () -> Void
    ) {
        self.onFinishedNonLooping = onFinishedNonLooping
        self.isFloating = floating
        self.shouldAnimate = shouldAnimate
        posterImageView.image = UIImage(cgImage: posterImage)
        posterImageView.contentMode = floating ? .scaleAspectFit : .scaleAspectFill
        deckA.setFloating(floating)
        deckB.setFloating(floating)

        let identity = ClipIdentity(cacheKey: clip.cacheKey, loop: clip.loop)
        if identity == currentIdentity {
            dwellTask?.cancel()
            dwellTask = nil
            pendingRequest = nil
            updatePlaybackState()
            return
        }

        // Terminal clips (`done`/`error`, loop == false) play immediately; rapid looping bursts wait for min dwell.
        if clip.loop, shouldAnimate, let started = lastClipStartedAt, currentIdentity != nil {
            let elapsed = ContinuousClock.now - started
            if elapsed < minimumDwellDuration {
                pendingRequest = PendingRequest(clip: clip)
                scheduleDwellFlush(remaining: minimumDwellDuration - elapsed)
                return
            }
        }

        dwellTask?.cancel()
        dwellTask = nil
        pendingRequest = nil
        currentClip = clip
        currentIdentity = identity
        startClip(clip)
    }

    func tearDown() {
        dwellTask?.cancel()
        dwellTask = nil
        pendingRequest = nil
        onFinishedNonLooping = nil
        transitionGeneration += 1
        hasRevealedActiveDeck = false
        currentClip = nil
        currentIdentity = nil
        deckA.clear()
        deckB.clear()
        deckA.container.alpha = 0
        deckB.container.alpha = 0
        posterImageView.isHidden = false
    }

    private func deck(forIsA isA: Bool) -> Deck { isA ? deckA : deckB }

    private func scheduleDwellFlush(remaining: Duration) {
        guard dwellTask == nil else { return }
        dwellTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: remaining)
            } catch {
                return
            }
            guard let self else { return }
            self.dwellTask = nil
            guard let next = self.pendingRequest else { return }
            self.pendingRequest = nil
            let nextIdentity = ClipIdentity(cacheKey: next.clip.cacheKey, loop: next.clip.loop)
            guard nextIdentity != self.currentIdentity else { return }
            self.currentClip = next.clip
            self.currentIdentity = nextIdentity
            self.startClip(next.clip)
        }
    }

    private func startClip(_ clip: BotAvatar.StateClip) {
        transitionGeneration += 1
        let gen = transitionGeneration

        guard window != nil else {
            hasRevealedActiveDeck = false
            deck(forIsA: activeIsA).setPaused(true)
            return
        }

        let incomingIsA = !activeIsA
        let outgoingIsA = activeIsA
        let incoming = deck(forIsA: incomingIsA)

        incoming.clear()
        incoming.setFloating(isFloating)
        incoming.container.alpha = 0
        bringSubviewToFront(incoming.container)

        switch clip.media {
        case .video:
            return
        case .lottie(let animation):
            incoming.lottiePlayer.isHidden = false
            incoming.lottiePlayer.setPaused(!shouldAnimate)
            incoming.lottiePlayer.onFirstFrame = { [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.revealDeck(incomingIsA: incomingIsA, outgoingIsA: outgoingIsA, gen: gen)
            }
            incoming.lottiePlayer.onFinishedOnce = { [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.onFinishedNonLooping?()
            }
            incoming.lottiePlayer.show(
                animation,
                key: clip.cacheKey,
                playback: clip.loop ? .loop : .once,
                tier: .chat,
                preloadFirstFrame: true
            )
            if !shouldAnimate {
                // Keep poster visible while paused before first frame has rendered.
                hasRevealedActiveDeck = false
            }
        case .frames(let frames):
            incoming.webpLayer.isHidden = false
            incoming.webpAnimator.start(frames: frames, loop: clip.loop, paused: !shouldAnimate) { [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.onFinishedNonLooping?()
            }
            revealDeck(incomingIsA: incomingIsA, outgoingIsA: outgoingIsA, gen: gen)
        }
    }

    private func revealDeck(incomingIsA: Bool, outgoingIsA: Bool, gen: Int) {
        guard window != nil else {
            hasRevealedActiveDeck = false
            deck(forIsA: incomingIsA).setPaused(true)
            return
        }

        activeIsA = incomingIsA
        hasRevealedActiveDeck = true
        lastClipStartedAt = ContinuousClock.now

        let incoming = deck(forIsA: incomingIsA)
        let outgoing = deck(forIsA: outgoingIsA)
        let wasShowingPoster = !posterImageView.isHidden

        if wasShowingPoster, isFloating {
            incoming.container.alpha = 1
            outgoing.container.alpha = 0
            posterImageView.isHidden = true
            finishTransition(outgoingIsA: outgoingIsA)
            return
        }

        let simultaneousFade = isFloating
        let duration: TimeInterval = simultaneousFade ? 0.14 : 0.25
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            incoming.container.alpha = 1
            if simultaneousFade {
                outgoing.container.alpha = 0
            }
        } completion: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.posterImageView.isHidden = true
                self.finishTransition(outgoingIsA: outgoingIsA)
            }
        }
        if !wasShowingPoster {
            posterImageView.isHidden = true
        }
    }

    private func finishTransition(outgoingIsA: Bool) {
        let outgoing = deck(forIsA: outgoingIsA)
        outgoing.container.alpha = 0
        outgoing.clear()
    }

    private func updatePlaybackState() {
        let active = deck(forIsA: activeIsA)
        guard window != nil, shouldAnimate else {
            active.setPaused(true)
            return
        }
        if hasRevealedActiveDeck {
            active.setPaused(false)
        } else if let clip = currentClip {
            startClip(clip)
        }
    }
}

/// Thin `UIViewRepresentable` host for `BotAvatarHeaderMediaUIView`.
struct BotAvatarHeaderMediaView: UIViewRepresentable {
    let clip: BotAvatar.StateClip
    let posterImage: CGImage
    let shouldAnimate: Bool
    let floating: Bool
    let onFinishedNonLooping: () -> Void

    func makeUIView(context: Context) -> BotAvatarHeaderMediaUIView {
        BotAvatarHeaderMediaUIView()
    }

    func updateUIView(_ uiView: BotAvatarHeaderMediaUIView, context: Context) {
        uiView.configure(
            clip: clip,
            posterImage: posterImage,
            shouldAnimate: shouldAnimate,
            floating: floating,
            onFinishedNonLooping: onFinishedNonLooping
        )
    }

    static func dismantleUIView(_ uiView: BotAvatarHeaderMediaUIView, coordinator: ()) {
        uiView.tearDown()
    }
}

/// Pure UIKit idle player for chat-list rows supporting HEVC+Alpha `.mov` (`AVQueuePlayer`),
/// Lottie `.tgs`/`.json` (`LottieFramesPlayer` at 60 fps), and animated `.webp` (`CADisplayLink`).
/// Always shows `poster.png` underneath on frame 0 and respects `BotAvatarListPlaybackPool` (max 3 active rows).
@MainActor final class BotAvatarListIdleUIView: UIView {
    /// Optical scale boost so transparent floating silhouettes match the visual weight of 60pt circular avatars.
    private static let floatingOpticalScale: CGFloat = 1.16
    private static var decodedWebPCache: [URL: [BotAvatar.AnimatedFrame]] = [:]
    private static var decodedWebPOrder: [URL] = []
    private static var memoryWarningObserver: NSObjectProtocol?

    private let posterImageView = UIImageView()
    private let playerLayer = AVPlayerLayer()
    private let lottiePlayer = LottieFramesPlayer()
    private let webpLayer = CALayer()
    private lazy var webpAnimator = BotAvatarWebPAnimator(layer: webpLayer)
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var lottieLoadTask: Task<Void, Never>?
    private var lottieGeneration = 0
    private var isLottieStarted = false
    private var webpTask: Task<Void, Never>?
    private var webpGeneration = 0
    private var basePosterImage: UIImage?
    private var currentVideoURL: URL?
    private var currentLottieURL: URL?
    private var currentWebPURL: URL?
    private var isFloating = true
    private var tearDownCount = 0
    var preferredFloatingShadowOpacity: Float = 0 {
        didSet {
            guard preferredFloatingShadowOpacity != oldValue else { return }
            updateShadowOpacity()
        }
    }
    var hasAnimatedMedia: Bool {
        currentVideoURL != nil || currentLottieURL != nil || currentWebPURL != nil
    }
    var isLottieStartedForTesting: Bool { isLottieStarted }
    var isWebPActiveForTesting: Bool { webpAnimator.isActive }
    var isWebPPausedForTesting: Bool { webpAnimator.isPausedForTesting }
    var tearDownCountForTesting: Int { tearDownCount }
    var onWebPLoadCompletedForTesting: (() -> Void)?
    private var playbackSuspended = false
    var isPlaybackSuspended: Bool {
        get { playbackSuspended }
        set {
            guard playbackSuspended != newValue else { return }
            playbackSuspended = newValue
            guard hasAnimatedMedia else { return }
            if playbackSuspended {
                pausePlayer()
            } else {
                startIfAllowed()
            }
        }
    }
    private var readyObservation: NSKeyValueObservation?
    private var policyObservers: [NSObjectProtocol] = []
    var playbackPool: BotAvatarListPlaybackPool = .shared
    private var poolId: ObjectIdentifier { ObjectIdentifier(self) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        posterImageView.contentMode = .scaleAspectFill
        posterImageView.backgroundColor = .clear
        posterImageView.isOpaque = false
        addSubview(posterImageView)

        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = UIColor.clear.cgColor
        playerLayer.isOpaque = false
        playerLayer.opacity = 0
        layer.addSublayer(playerLayer)

        lottiePlayer.backgroundColor = .clear
        lottiePlayer.isOpaque = false
        lottiePlayer.alpha = 0
        addSubview(lottiePlayer)

        webpLayer.contentsGravity = .resizeAspectFill
        webpLayer.backgroundColor = UIColor.clear.cgColor
        webpLayer.isOpaque = false
        webpLayer.opacity = 0
        layer.addSublayer(webpLayer)

        installPolicyObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        readyObservation?.invalidate()
        looper?.disableLooping()
        lottieLoadTask?.cancel()
        lottiePlayer.stop()
        webpTask?.cancel()
        webpAnimator.stop()
        playbackPool.release(id: ObjectIdentifier(self))
        for obs in policyObservers { NotificationCenter.default.removeObserver(obs) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let contentFrame = effectiveMediaFrame(for: bounds)
        posterImageView.frame = contentFrame
        lottiePlayer.frame = contentFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = contentFrame
        webpLayer.frame = contentFrame
        CATransaction.commit()
    }

    private func effectiveMediaFrame(for bounds: CGRect) -> CGRect {
        guard isFloating else { return bounds }
        let s = Self.floatingOpticalScale
        let w = bounds.width * s
        let h = bounds.height * s
        return CGRect(
            x: bounds.midX - w * 0.5,
            y: bounds.midY - h * 0.5,
            width: w,
            height: h
        )
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            tearDownPlayer()
        } else if isPlaybackSuspended {
            pausePlayer()
        } else {
            startIfAllowed()
        }
    }

    func tearDownForEndDisplay() {
        playbackSuspended = true
        tearDownPlayer()
    }

    func configure(
        posterImage: UIImage?,
        videoURL: URL?,
        idleWebPURL: URL? = nil,
        idleLottieURL: URL? = nil,
        floating: Bool,
        isPlaybackSuspended: Bool? = nil
    ) {
        let floatingChanged = isFloating != floating
        let mediaChanged =
            currentVideoURL != videoURL || currentLottieURL != idleLottieURL || currentWebPURL != idleWebPURL
        isFloating = floating
        basePosterImage = posterImage
        posterImageView.image = posterImage
        posterImageView.contentMode = floating ? .scaleAspectFit : .scaleAspectFill
        playerLayer.videoGravity = floating ? .resizeAspect : .resizeAspectFill
        let gravity: CALayerContentsGravity = floating ? .resizeAspect : .resizeAspectFill
        lottiePlayer.layer.contentsGravity = gravity
        webpLayer.contentsGravity = gravity
        if floatingChanged {
            setNeedsLayout()
        }

        if mediaChanged {
            tearDownPlayer()
            currentVideoURL = videoURL
            currentLottieURL = idleLottieURL
            currentWebPURL = idleWebPURL
        }
        if let isPlaybackSuspended {
            playbackSuspended = isPlaybackSuspended
        }
        updateShadowOpacity()
        startIfAllowed()
    }

    private func startIfAllowed() {
        guard window != nil, BotAvatarPlaybackPolicy.allowsVideoPlayback else {
            tearDownPlayer()
            return
        }
        guard !isPlaybackSuspended else {
            pausePlayer()
            return
        }
        if let url = currentVideoURL {
            startVideoIfAllowed(url: url)
        } else if let lottieURL = currentLottieURL {
            startLottieIfAllowed(url: lottieURL)
        } else if let webpURL = currentWebPURL {
            startWebPIfAllowed(url: webpURL)
        } else {
            tearDownPlayer()
        }
    }

    private func pausePlayer() {
        queuePlayer?.pause()
        if isLottieStarted {
            lottiePlayer.setPaused(true)
        }
        if webpAnimator.isActive {
            webpAnimator.setPaused(true)
        }
        playbackPool.release(id: poolId)
        updateShadowOpacity()
    }

    private func updateShadowOpacity() {
        let suppressShadow = !isFloating || hasAnimatedMedia
        let targetOpacity: Float = suppressShadow ? 0 : preferredFloatingShadowOpacity
        if layer.shadowOpacity != targetOpacity {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.shadowOpacity = targetOpacity
            CATransaction.commit()
        }
    }

    private func acquirePlaybackSlot() -> Bool {
        playbackPool.acquire(
            id: poolId,
            onAvailable: { [weak self] in self?.startIfAllowed() },
            isEligible: { [weak self] in
                guard let self else { return false }
                return !self.isPlaybackSuspended && self.window != nil && BotAvatarPlaybackPolicy.allowsVideoPlayback
            }
        )
    }

    private func startVideoIfAllowed(url: URL) {
        guard queuePlayer == nil else {
            guard acquirePlaybackSlot() else { return }
            BotAvatarPlaybackPolicy.prepareForSilentPlayback()
            queuePlayer?.play()
            updateShadowOpacity()
            return
        }
        guard acquirePlaybackSlot() else { return }

        let player = AVQueuePlayer()
        BotAvatarPlaybackPolicy.configureSilentPlayer(player)
        BotAvatarPlaybackPolicy.prepareForSilentPlayback()
        let template = AVPlayerItem(url: url)
        let looper = AVPlayerLooper(player: player, templateItem: template)
        self.queuePlayer = player
        self.looper = looper
        playerLayer.player = player
        updateShadowOpacity()
        player.play()

        if playerLayer.isReadyForDisplay {
            revealIdleLayer()
        } else {
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] observed, _ in
                guard observed.isReadyForDisplay else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.queuePlayer != nil else { return }
                    self.revealIdleLayer()
                }
            }
        }
    }

    private func startLottieIfAllowed(url: URL) {
        if isLottieStarted {
            guard acquirePlaybackSlot() else { return }
            lottiePlayer.setPaused(false)
            updateShadowOpacity()
            return
        }
        guard lottieLoadTask == nil else { return }
        guard acquirePlaybackSlot() else { return }

        lottieGeneration &+= 1
        let generation = lottieGeneration
        let targetURL = url
        lottieLoadTask = Task { @MainActor [weak self] in
            let animation = await Self.loadLottieAnimation(at: targetURL)
            guard let self, self.lottieGeneration == generation else { return }
            self.lottieLoadTask = nil
            guard let animation,
                self.currentLottieURL == targetURL,
                !self.isPlaybackSuspended,
                self.window != nil,
                BotAvatarPlaybackPolicy.allowsVideoPlayback
            else {
                self.playbackPool.release(id: self.poolId)
                return
            }
            guard self.acquirePlaybackSlot() else { return }
            self.isLottieStarted = true
            self.updateShadowOpacity()
            self.lottiePlayer.setPaused(false)
            self.lottiePlayer.layer.contentsGravity = self.isFloating ? .resizeAspect : .resizeAspectFill
            self.lottiePlayer.onFirstFrame = { [weak self] in
                guard let self, self.lottieGeneration == generation else { return }
                self.revealLottiePlayer()
            }
            self.lottiePlayer.onFirstFrameFailed = { [weak self] in
                guard let self, self.lottieGeneration == generation else { return }
                self.handleLottiePreloadFailure()
            }
            self.lottiePlayer.show(
                animation,
                key: targetURL.path,
                playback: .loop,
                tier: .chat,
                preloadFirstFrame: true
            )
        }
    }

    private func handleLottiePreloadFailure() {
        isLottieStarted = false
        lottiePlayer.onFirstFrame = nil
        lottiePlayer.onFirstFrameFailed = nil
        lottiePlayer.stop()
        lottiePlayer.alpha = 0
        posterImageView.image = basePosterImage
        posterImageView.isHidden = false
        playbackPool.release(id: poolId)
        updateShadowOpacity()
    }

    private func revealLottiePlayer() {
        if isFloating {
            lottiePlayer.alpha = 1
            posterImageView.isHidden = true
            return
        }
        UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            self.lottiePlayer.alpha = 1
        } completion: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lottiePlayer.alpha > 0.99 else { return }
                self.posterImageView.isHidden = true
            }
        }
    }

    @concurrent private nonisolated static func loadLottieAnimation(at url: URL) async -> LottieSticker.Animation? {
        if url.pathExtension.lowercased() == "tgs" {
            return await LottieSticker.animation(url.path)
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            data.count <= BotAvatarManifest.maxLottieBytes
        else { return nil }
        return LottieSticker.parseJSON(data)
    }

    private func startWebPIfAllowed(url: URL) {
        if webpAnimator.isActive {
            guard acquirePlaybackSlot() else { return }
            webpAnimator.setPaused(false)
            updateShadowOpacity()
            return
        }
        guard webpTask == nil else { return }
        if let cached = Self.decodedWebPCache[url], cached.count <= 1 {
            return
        }
        guard acquirePlaybackSlot() else { return }

        webpGeneration &+= 1
        let generation = webpGeneration
        let targetURL = url
        webpTask = Task { @MainActor [weak self] in
            let frames: [BotAvatar.AnimatedFrame]
            if let cached = Self.decodedWebPCache[targetURL] {
                frames = cached
            } else {
                let decoded = await Self.decodeWebPFrames(at: targetURL)
                guard !Task.isCancelled else {
                    if let self, self.webpGeneration == generation {
                        self.webpTask = nil
                        self.playbackPool.release(id: self.poolId)
                        self.onWebPLoadCompletedForTesting?()
                    }
                    return
                }
                guard let decoded, decoded.count > 1 else {
                    Self.storeDecodedWebP([], for: targetURL)
                    if let self, self.webpGeneration == generation {
                        self.webpTask = nil
                        self.playbackPool.release(id: self.poolId)
                        self.onWebPLoadCompletedForTesting?()
                    }
                    return
                }
                Self.storeDecodedWebP(decoded, for: targetURL)
                frames = decoded
            }

            guard let self, self.webpGeneration == generation else { return }
            self.webpTask = nil
            guard frames.count > 1,
                self.currentWebPURL == targetURL,
                !self.isPlaybackSuspended,
                self.window != nil,
                BotAvatarPlaybackPolicy.allowsVideoPlayback
            else {
                self.playbackPool.release(id: self.poolId)
                self.onWebPLoadCompletedForTesting?()
                return
            }
            guard self.acquirePlaybackSlot() else {
                self.onWebPLoadCompletedForTesting?()
                return
            }
            self.webpLayer.contentsGravity = self.isFloating ? .resizeAspect : .resizeAspectFill
            self.webpAnimator.start(frames: frames, loop: true)
            self.updateShadowOpacity()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.webpLayer.opacity = 1
            CATransaction.commit()
            self.posterImageView.isHidden = true
            self.onWebPLoadCompletedForTesting?()
        }
    }

    @concurrent private nonisolated static func decodeWebPFrames(at url: URL) async -> [BotAvatar.AnimatedFrame]? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return BotAvatarLoader.decodeValidAnimatedFrames(data)
    }

    private static func installMemoryWarningObserverIfNeeded() {
        guard memoryWarningObserver == nil else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                decodedWebPCache.removeAll()
                decodedWebPOrder.removeAll()
            }
        }
    }

    private static func storeDecodedWebP(_ frames: [BotAvatar.AnimatedFrame], for url: URL) {
        installMemoryWarningObserverIfNeeded()
        decodedWebPCache[url] = frames
        decodedWebPOrder.removeAll { $0 == url }
        decodedWebPOrder.append(url)
        while decodedWebPOrder.count > 6 {
            let evicted = decodedWebPOrder.removeFirst()
            decodedWebPCache.removeValue(forKey: evicted)
        }
    }

    private func revealIdleLayer() {
        readyObservation?.invalidate()
        readyObservation = nil
        if isFloating {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.opacity = 1
            CATransaction.commit()
            posterImageView.isHidden = true
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.20)
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.queuePlayer != nil else { return }
                self.posterImageView.isHidden = true
            }
        }
        playerLayer.opacity = 1
        CATransaction.commit()
    }

    private func tearDownPlayer() {
        let hadResources =
            queuePlayer != nil || looper != nil || lottieLoadTask != nil || isLottieStarted || webpTask != nil
            || webpAnimator.isActive || readyObservation != nil
        if hadResources {
            tearDownCount += 1
        }
        readyObservation?.invalidate()
        readyObservation = nil
        looper?.disableLooping()
        looper = nil
        queuePlayer?.pause()
        queuePlayer?.removeAllItems()
        queuePlayer = nil
        playerLayer.player = nil
        lottieGeneration &+= 1
        lottieLoadTask?.cancel()
        lottieLoadTask = nil
        isLottieStarted = false
        lottiePlayer.onFirstFrame = nil
        lottiePlayer.onFirstFrameFailed = nil
        lottiePlayer.stop()
        lottiePlayer.alpha = 0
        webpGeneration &+= 1
        webpTask?.cancel()
        webpTask = nil
        webpAnimator.stop()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.opacity = 0
        webpLayer.opacity = 0
        webpLayer.contents = nil
        CATransaction.commit()
        posterImageView.image = basePosterImage
        posterImageView.isHidden = false
        playbackPool.release(id: poolId)
        updateShadowOpacity()
    }

    private func installPolicyObservers() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification,
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
        ]
        policyObservers = names.map { name in
            nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !BotAvatarPlaybackPolicy.allowsVideoPlayback || self.window == nil {
                        self.tearDownPlayer()
                    } else if self.isPlaybackSuspended {
                        self.pausePlayer()
                    } else {
                        self.startIfAllowed()
                    }
                }
            }
        }
    }
}

/// Thin `UIViewRepresentable` host for subtle `idle` playback in chat-list rows.
struct BotAvatarListIdleView: UIViewRepresentable {
    let posterImage: UIImage?
    let videoURL: URL?
    var idleWebPURL: URL? = nil
    var idleLottieURL: URL? = nil
    let floating: Bool

    func makeUIView(context: Context) -> BotAvatarListIdleUIView {
        BotAvatarListIdleUIView()
    }

    func updateUIView(_ uiView: BotAvatarListIdleUIView, context: Context) {
        uiView.configure(
            posterImage: posterImage,
            videoURL: videoURL,
            idleWebPURL: idleWebPURL,
            idleLottieURL: idleLottieURL,
            floating: floating
        )
    }

    static func dismantleUIView(_ uiView: BotAvatarListIdleUIView, coordinator: ()) {
        uiView.configure(posterImage: nil, videoURL: nil, idleWebPURL: nil, idleLottieURL: nil, floating: true)
    }
}
