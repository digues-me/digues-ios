import Chatmail
import SwiftUI

/// Renders the centered chat header avatar with `bot-avatar` v1 Lottie playback or subtle `presence` v1 motion.
struct BotHeaderAvatarView: View {
    let chat: ChatInfo?
    let seed: ChatListItem?
    let size: CGFloat
    let avatar: BotAvatar?
    let presence: PresenceStore.ActivePresence?
    var elevated: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.diguesTheme) private var theme
    @State private var pulse = false
    @State private var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalThrottled =
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    @State private var finishedTerminalPresence: PresenceStore.ActivePresence?

    private var activeKind: PresenceKind {
        guard let presence else { return .idle }
        if finishedTerminalPresence == presence { return .idle }
        return presence.kind
    }

    private var shouldAnimate: Bool {
        !reduceMotion && !lowPowerMode && !thermalThrottled && scenePhase == .active
    }

    private var isFloating: Bool {
        avatar?.presentation == .floating
    }

    var body: some View {
        Group {
            if isFloating, let avatar {
                customAvatarContent(avatar, floating: true)
                    .frame(width: size, height: size)
                    .background {
                        // Static elliptical shadow avoids per-frame offscreen alpha shadow recomputation at 60 fps.
                        Ellipse()
                            .fill(Color.black.opacity(colorScheme == .dark ? 0.08 : (elevated ? 0.22 : 0.16)))
                            .frame(width: size * 0.72, height: size * 0.72)
                            .blur(radius: elevated ? 10 : 6)
                            .offset(y: elevated ? 5 : 4)
                            .allowsHitTesting(false)
                    }
            } else {
                ZStack {
                    if let avatar {
                        customAvatarContent(avatar, floating: false)
                    } else {
                        defaultAvatarContent
                    }
                }
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay {
                    if avatar == nil {
                        statusRing
                    }
                }
                .shadow(color: .black.opacity(elevated ? 0.24 : 0), radius: 10, x: 0, y: 4)
            }
        }
        .onChange(of: presence) { _, next in
            if next != finishedTerminalPresence {
                finishedTerminalPresence = nil
            }
        }
        .onChange(of: activeKind, initial: true) { _, next in
            updatePulse(for: next)
        }
        .onChange(of: shouldAnimate) { _, _ in
            updatePulse(for: activeKind)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalThrottled = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        }
    }

    @ViewBuilder
    private func customAvatarContent(_ avatar: BotAvatar, floating: Bool) -> some View {
        if let clip = avatar.clip(for: activeKind) {
            if case .video(let url) = clip.media {
                if shouldAnimate {
                    BotAvatarVideoView(
                        videoURL: url,
                        posterImage: avatar.posterImage,
                        loop: clip.loop,
                        cacheKey: clip.cacheKey,
                        floating: floating,
                        onFinishedNonLooping: {
                            if let presence, presence.kind == .done || presence.kind == .error {
                                finishedTerminalPresence = presence
                            }
                        }
                    )
                } else if floating {
                    Image(decorative: avatar.posterImage, scale: 1).resizable().scaledToFit()
                } else {
                    Image(decorative: avatar.posterImage, scale: 1).resizable().scaledToFill()
                }
            } else {
                BotAvatarHeaderMediaView(
                    clip: clip,
                    posterImage: avatar.posterImage,
                    shouldAnimate: shouldAnimate,
                    floating: floating,
                    onFinishedNonLooping: {
                        if let presence, presence.kind == .done || presence.kind == .error {
                            finishedTerminalPresence = presence
                        }
                    }
                )
            }
        } else if floating {
            Image(decorative: avatar.posterImage, scale: 1).resizable().scaledToFit()
        } else {
            Image(decorative: avatar.posterImage, scale: 1).resizable().scaledToFill()
        }
    }

    private var defaultAvatarContent: some View {
        ChatHeaderAvatarView(chat: chat, seed: seed, size: size)
            .scaleEffect(pulse && shouldAnimate && isActiveBreathing ? 1.07 : 1.0)
            .animation(
                shouldAnimate && isActiveBreathing
                    ? .easeInOut(duration: 0.95).repeatForever(autoreverses: true)
                    : .easeOut(duration: 0.2),
                value: pulse
            )
    }

    @ViewBuilder
    private var statusRing: some View {
        if let ringColor = ringColor(for: activeKind) {
            Circle()
                .strokeBorder(
                    ringColor.opacity(pulse && shouldAnimate ? 0.95 : 0.45),
                    lineWidth: 2
                )
                .animation(
                    shouldAnimate && isActiveBreathing
                        ? .easeInOut(duration: 1.0).repeatForever(autoreverses: true)
                        : .easeOut(duration: 0.25),
                    value: pulse
                )
        } else if !elevated {
            Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
        }
    }

    private var isActiveBreathing: Bool {
        switch activeKind {
        case .thinking, .searching, .working, .waitingForUser, .speaking, .typing,
            .recordingVoice, .recordingVideo, .choosingSticker, .choosingGif,
            .uploading, .uploadingPhoto, .uploadingVideo, .uploadingFile:
            true
        case .idle, .done, .error:
            false
        }
    }

    private func ringColor(for kind: PresenceKind) -> Color? {
        switch kind {
        case .idle: nil
        case .thinking, .searching, .working, .speaking, .typing, .recordingVoice, .recordingVideo,
            .choosingSticker, .choosingGif, .uploading, .uploadingPhoto, .uploadingVideo, .uploadingFile:
            theme.accent
        case .waitingForUser: .orange
        case .done: .green
        case .error: .red
        }
    }

    private func updatePulse(for kind: PresenceKind) {
        guard shouldAnimate else {
            pulse = false
            return
        }
        switch kind {
        case .idle:
            pulse = false
        case .thinking, .searching, .working, .waitingForUser, .speaking, .typing,
            .recordingVoice, .recordingVideo, .choosingSticker, .choosingGif,
            .uploading, .uploadingPhoto, .uploadingVideo, .uploadingFile, .done, .error:
            pulse = true
        }
    }
}
