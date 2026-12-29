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
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        player.actionAtItemEnd = .none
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

/// Pure UIKit 2-deck A/B `AVPlayerLayer` view for transparent HEVC+Alpha bot avatars in chat headers and profiles.
@MainActor final class BotAvatarHeaderVideoUIView: UIView {
    private let posterImageView = UIImageView()
    private let deckA = AVPlayerLayer()
    private let deckB = AVPlayerLayer()
    private let playerA = AVPlayer()
    private let playerB = AVPlayer()

    private var activeIsA = true
    private var currentURL: URL?
    private var currentLoop = true
    private var currentCacheKey = ""
    private var transitionGeneration = 0
    private var endObserver: NSObjectProtocol?
    private var readyObservation: NSKeyValueObservation?
    private var policyObservers: [NSObjectProtocol] = []
    private var onFinishedNonLooping: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        posterImageView.contentMode = .scaleAspectFit
        posterImageView.backgroundColor = .clear
        posterImageView.isOpaque = false
        addSubview(posterImageView)

        BotAvatarPlaybackPolicy.configureSilentPlayer(playerA)
        BotAvatarPlaybackPolicy.configureSilentPlayer(playerB)

        for (deck, player) in [(deckA, playerA), (deckB, playerB)] {
            deck.player = player
            deck.videoGravity = .resizeAspect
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
        readyObservation?.invalidate()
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

        currentURL = videoURL
        currentLoop = loop
        currentCacheKey = cacheKey
        startClip(url: videoURL, loop: loop)
    }

    private func player(forIsA isA: Bool) -> AVPlayer { isA ? playerA : playerB }
    private func deck(forIsA isA: Bool) -> AVPlayerLayer { isA ? deckA : deckB }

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
        let incomingPlayer = player(forIsA: incomingIsA)
        let incomingDeck = deck(forIsA: incomingIsA)
        let outgoingDeck = deck(forIsA: outgoingIsA)

        let item = AVPlayerItem(url: url)
        incomingPlayer.replaceCurrentItem(with: item)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        incomingDeck.opacity = 0
        incomingDeck.zPosition = 2
        outgoingDeck.zPosition = 1
        CATransaction.commit()

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                if self.currentLoop {
                    let targetPlayer = self.player(forIsA: incomingIsA)
                    await targetPlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    guard self.transitionGeneration == gen, self.window != nil,
                        BotAvatarPlaybackPolicy.allowsVideoPlayback
                    else { return }
                    targetPlayer.play()
                } else {
                    self.onFinishedNonLooping?()
                }
            }
        }

        readyObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            guard observed.status == .readyToPlay else { return }
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.revealDeck(incomingIsA: incomingIsA, outgoingIsA: outgoingIsA, gen: gen)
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

        let incomingPlayer = player(forIsA: incomingIsA)
        let incomingDeck = deck(forIsA: incomingIsA)
        let outgoingDeck = deck(forIsA: outgoingIsA)
        incomingPlayer.play()

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == gen else { return }
                self.finishTransition(incomingIsA: incomingIsA, outgoingIsA: outgoingIsA)
            }
        }
        incomingDeck.opacity = 1
        outgoingDeck.opacity = 0
        CATransaction.commit()
        // Hide static poster immediately once the first video frame is revealing so transparent pixels never show a ghost wolf underneath.
        posterImageView.isHidden = true
    }

    private func finishTransition(incomingIsA: Bool, outgoingIsA: Bool) {
        let outgoingDeck = deck(forIsA: outgoingIsA)
        let outgoingPlayer = player(forIsA: outgoingIsA)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoingDeck.opacity = 0
        CATransaction.commit()
        outgoingPlayer.pause()
        outgoingPlayer.replaceCurrentItem(with: nil)
        activeIsA = incomingIsA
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
            }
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

/// Pure UIKit single-player (`AVQueuePlayer` + `AVPlayerLooper`) for subtle `idle` playback in chat-list rows.
/// Always shows `poster.png` underneath on frame 0 and respects `BotAvatarListPlaybackPool` (max 3 active rows).
@MainActor final class BotAvatarListIdleUIView: UIView {
    private let posterImageView = UIImageView()
    private let playerLayer = AVPlayerLayer()
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var currentVideoURL: URL?
    private var readyObservation: NSKeyValueObservation?
    private var policyObservers: [NSObjectProtocol] = []
    private var poolId: ObjectIdentifier { ObjectIdentifier(self) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        posterImageView.contentMode = .scaleAspectFit
        posterImageView.backgroundColor = .clear
        posterImageView.isOpaque = false
        addSubview(posterImageView)

        playerLayer.videoGravity = .resizeAspect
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
        for obs in policyObservers { NotificationCenter.default.removeObserver(obs) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        posterImageView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            tearDownPlayer()
        } else {
            startIfAllowed()
        }
    }

    func configure(posterImage: UIImage?, videoURL: URL?, floating: Bool) {
        posterImageView.image = posterImage
        posterImageView.contentMode = floating ? .scaleAspectFit : .scaleAspectFill
        playerLayer.videoGravity = floating ? .resizeAspect : .resizeAspectFill

        if currentVideoURL != videoURL {
            tearDownPlayer()
            currentVideoURL = videoURL
        }
        startIfAllowed()
    }

    private func startIfAllowed() {
        guard window != nil,
            let url = currentVideoURL,
            BotAvatarPlaybackPolicy.allowsVideoPlayback
        else {
            tearDownPlayer()
            return
        }
        guard queuePlayer == nil else {
            queuePlayer?.play()
            return
        }
        guard BotAvatarListPlaybackPool.shared.acquire(id: poolId) else { return }

        let player = AVQueuePlayer()
        BotAvatarPlaybackPolicy.configureSilentPlayer(player)
        let template = AVPlayerItem(url: url)
        let looper = AVPlayerLooper(player: player, templateItem: template)
        self.queuePlayer = player
        self.looper = looper
        playerLayer.player = player

        readyObservation = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] observed, _ in
            guard observed.currentItem?.status == .readyToPlay else { return }
            Task { @MainActor [weak self] in
                guard let self, self.queuePlayer != nil else { return }
                self.readyObservation?.invalidate()
                self.readyObservation = nil
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.18)
                self.playerLayer.opacity = 1
                CATransaction.commit()
                self.posterImageView.isHidden = true
            }
        }
        player.play()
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.opacity = 0
        CATransaction.commit()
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
    let floating: Bool

    func makeUIView(context: Context) -> BotAvatarListIdleUIView {
        BotAvatarListIdleUIView()
    }

    func updateUIView(_ uiView: BotAvatarListIdleUIView, context: Context) {
        uiView.configure(posterImage: posterImage, videoURL: videoURL, floating: floating)
    }

    static func dismantleUIView(_ uiView: BotAvatarListIdleUIView, coordinator: ()) {
        uiView.configure(posterImage: nil, videoURL: nil, floating: true)
    }
}
