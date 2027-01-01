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

/// Bounds concurrent `AVQueuePlayer` instances in the chat list to at most 3 active hardware decode sessions.
@MainActor final class BotAvatarListPlaybackPool {
    static let shared = BotAvatarListPlaybackPool()

    private static let maxActivePlayers = 3
    private var activeIds: [ObjectIdentifier] = []

    private init() {}

    func acquire(id: ObjectIdentifier) -> Bool {
        if activeIds.contains(id) { return true }
        guard activeIds.count < Self.maxActivePlayers else { return false }
        activeIds.append(id)
        return true
    }

    func release(id: ObjectIdentifier) {
        activeIds.removeAll { $0 == id }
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

/// Pure UIKit idle player for chat-list rows supporting both HEVC+Alpha `.mov` (`AVQueuePlayer`) and animated `.webp`.
/// Always shows `poster.png` underneath on frame 0 and respects `BotAvatarListPlaybackPool` (max 3 active rows).
@MainActor final class BotAvatarListIdleUIView: UIView {
    /// Optical scale boost so transparent floating silhouettes match the visual weight of 60pt circular avatars.
    private static let floatingOpticalScale: CGFloat = 1.16
    private static var decodedWebPCache: [URL: [BotAvatar.AnimatedFrame]] = [:]
    private static var decodedWebPOrder: [URL] = []

    private let posterImageView = UIImageView()
    private let playerLayer = AVPlayerLayer()
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var webpTask: Task<Void, Never>?
    private var webpGeneration = 0
    private var basePosterImage: UIImage?
    private var currentVideoURL: URL?
    private var currentWebPURL: URL?
    private var isFloating = true
    private var readyObservation: NSKeyValueObservation?
    private var policyObservers: [NSObjectProtocol] = []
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

        installPolicyObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        readyObservation?.invalidate()
        looper?.disableLooping()
        webpTask?.cancel()
        for obs in policyObservers { NotificationCenter.default.removeObserver(obs) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let contentFrame = effectiveMediaFrame(for: bounds)
        posterImageView.frame = contentFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = contentFrame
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
        } else {
            startIfAllowed()
        }
    }

    func configure(posterImage: UIImage?, videoURL: URL?, idleWebPURL: URL? = nil, floating: Bool) {
        let floatingChanged = isFloating != floating
        let mediaChanged = currentVideoURL != videoURL || currentWebPURL != idleWebPURL
        isFloating = floating
        basePosterImage = posterImage
        if mediaChanged || webpTask == nil {
            posterImageView.image = posterImage
        }
        posterImageView.contentMode = floating ? .scaleAspectFit : .scaleAspectFill
        playerLayer.videoGravity = floating ? .resizeAspect : .resizeAspectFill
        if floatingChanged {
            setNeedsLayout()
        }

        if mediaChanged {
            tearDownPlayer()
            currentVideoURL = videoURL
            currentWebPURL = idleWebPURL
        }
        startIfAllowed()
    }

    private func startIfAllowed() {
        guard window != nil, BotAvatarPlaybackPolicy.allowsVideoPlayback else {
            tearDownPlayer()
            return
        }
        if let url = currentVideoURL {
            startVideoIfAllowed(url: url)
        } else if let webpURL = currentWebPURL {
            startWebPIfAllowed(url: webpURL)
        } else {
            tearDownPlayer()
        }
    }

    private func startVideoIfAllowed(url: URL) {
        guard queuePlayer == nil else {
            BotAvatarPlaybackPolicy.prepareForSilentPlayback()
            queuePlayer?.play()
            return
        }
        guard BotAvatarListPlaybackPool.shared.acquire(id: poolId) else { return }

        let player = AVQueuePlayer()
        BotAvatarPlaybackPolicy.configureSilentPlayer(player)
        BotAvatarPlaybackPolicy.prepareForSilentPlayback()
        let template = AVPlayerItem(url: url)
        let looper = AVPlayerLooper(player: player, templateItem: template)
        self.queuePlayer = player
        self.looper = looper
        playerLayer.player = player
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

    private func startWebPIfAllowed(url: URL) {
        guard webpTask == nil else { return }
        guard BotAvatarListPlaybackPool.shared.acquire(id: poolId) else { return }

        webpGeneration &+= 1
        let generation = webpGeneration
        let targetURL = url
        webpTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self, self.webpGeneration == generation else { return }
                    self.webpTask = nil
                    self.posterImageView.image = self.basePosterImage
                    BotAvatarListPlaybackPool.shared.release(id: self.poolId)
                }
            }
            let frames: [BotAvatar.AnimatedFrame]
            if let cached = Self.decodedWebPCache[targetURL] {
                frames = cached
            } else {
                guard let decoded = await Self.decodeWebPFrames(at: targetURL),
                    !Task.isCancelled,
                    decoded.count > 1
                else {
                    return
                }
                Self.storeDecodedWebP(decoded, for: targetURL)
                frames = decoded
            }

            let uiFrames = frames.map { (UIImage(cgImage: $0.image), max($0.duration, 0.04)) }
            var index = 0
            while !Task.isCancelled {
                guard let self, self.webpGeneration == generation, self.currentWebPURL == targetURL,
                    self.window != nil, BotAvatarPlaybackPolicy.allowsVideoPlayback
                else { break }
                let (img, duration) = uiFrames[index]
                self.posterImageView.image = img
                index = (index + 1) % uiFrames.count
                do {
                    try await Task.sleep(for: .seconds(duration))
                } catch {
                    break
                }
            }
        }
    }

    @concurrent private nonisolated static func decodeWebPFrames(at url: URL) async -> [BotAvatar.AnimatedFrame]? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return BotAvatarLoader.decodeValidAnimatedFrames(data)
    }

    private static func storeDecodedWebP(_ frames: [BotAvatar.AnimatedFrame], for url: URL) {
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
        readyObservation?.invalidate()
        readyObservation = nil
        looper?.disableLooping()
        looper = nil
        queuePlayer?.pause()
        queuePlayer?.removeAllItems()
        queuePlayer = nil
        playerLayer.player = nil
        webpGeneration &+= 1
        webpTask?.cancel()
        webpTask = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.opacity = 0
        CATransaction.commit()
        posterImageView.image = basePosterImage
        posterImageView.isHidden = false
        BotAvatarListPlaybackPool.shared.release(id: poolId)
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
                    if BotAvatarPlaybackPolicy.allowsVideoPlayback, self.window != nil {
                        self.startIfAllowed()
                    } else {
                        self.tearDownPlayer()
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
    let floating: Bool

    func makeUIView(context: Context) -> BotAvatarListIdleUIView {
        BotAvatarListIdleUIView()
    }

    func updateUIView(_ uiView: BotAvatarListIdleUIView, context: Context) {
        uiView.configure(posterImage: posterImage, videoURL: videoURL, idleWebPURL: idleWebPURL, floating: floating)
    }

    static func dismantleUIView(_ uiView: BotAvatarListIdleUIView, coordinator: ()) {
        uiView.configure(posterImage: nil, videoURL: nil, idleWebPURL: nil, floating: true)
    }
}
