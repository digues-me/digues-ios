import Chatmail
import SwiftUI

/// Opaque blurred cover with flickering white dust for Spoiler (`eye.slash.fill`) and View Once (`1.circle.fill`
/// with dashed ring) media, or a dimmed static "Viewed" state while a View Once message is being deleted.
/// Extracted as its own `View` so `MediaBubbleContent` keeps a small SwiftUI stack frame.
struct MediaSpoilerCover: View {
    let file: String?
    let isVideo: Bool
    let concealment: MediaConcealment
    let isRevealed: Bool
    let isViewed: Bool
    let isLockedOutgoing: Bool
    let needsDownload: Bool
    var showsIcon = true
    var showsViewedPill = true
    var animatesDust = true
    var iconSize: CGFloat = 50
    var symbolSize: CGFloat = 22

    @State private var cover: UIImage?
    @State private var loadedFile: String?
    @Environment(\.diguesTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        file: String?, isVideo: Bool, concealment: MediaConcealment = .spoiler,
        isRevealed: Bool = false, isViewed: Bool = false, isLockedOutgoing: Bool = false, needsDownload: Bool,
        showsIcon: Bool = true, showsViewedPill: Bool = true, animatesDust: Bool = true,
        iconSize: CGFloat = 50, symbolSize: CGFloat = 22
    ) {
        self.file = file
        self.isVideo = isVideo
        self.concealment = concealment
        self.isRevealed = isRevealed
        self.isViewed = isViewed
        self.isLockedOutgoing = isLockedOutgoing
        self.needsDownload = needsDownload
        self.showsIcon = showsIcon
        self.showsViewedPill = showsViewedPill
        self.animatesDust = animatesDust
        self.iconSize = iconSize
        self.symbolSize = symbolSize
        let warm = file.flatMap(SpoilerCoverCache.cached)
        _cover = State(initialValue: warm)
        _loadedFile = State(initialValue: warm == nil ? nil : file)
    }

    private var activeCover: UIImage? {
        guard let file else { return nil }
        return loadedFile == file ? cover : SpoilerCoverCache.cached(file)
    }

    private var shouldAnimateDust: Bool {
        animatesDust && !isRevealed && !isViewed && !isLockedOutgoing && !reduceMotion
            && PowerSaving.shared.allows(.interfaceEffects)
    }

    var body: some View {
        ZStack {
            if let image = activeCover {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                theme.bubbles.mediaOverlayPillBackground.opacity(0.85)
            }
            Color.black.opacity(isViewed ? 0.5 : (isLockedOutgoing ? 0.42 : (concealment == .viewOnce ? 0.28 : 0.2)))
            if !isViewed && !isLockedOutgoing {
                if shouldAnimateDust {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
                        dustCanvas(time: timeline.date.timeIntervalSinceReferenceDate)
                    }
                } else {
                    dustCanvas(time: 0)
                }
            }
            if showsIcon && !needsDownload {
                badge
            }
        }
        .opacity(concealment == .spoiler && isRevealed ? 0 : 1)
        .animation(.easeOut(duration: 0.4), value: isRevealed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: file) {
            guard let file, loadedFile != file else { return }
            if let warm = SpoilerCoverCache.cached(file) {
                cover = warm
                loadedFile = file
                return
            }
            let loaded = await SpoilerCoverCache.load(file, isVideo: isVideo)
            guard !Task.isCancelled else { return }
            cover = loaded
            loadedFile = loaded == nil ? nil : file
        }
    }

    @ViewBuilder private var badge: some View {
        if isViewed {
            if showsViewedPill {
                HStack(spacing: 5) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Viewed")
                        .font(DiguesSystemFont.font(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color.black.opacity(0.55)))
            } else {
                Circle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: iconSize, height: iconSize)
                    .overlay {
                        Image(systemName: "eye.slash")
                            .font(.system(size: symbolSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
            }
        } else if isLockedOutgoing {
            if showsViewedPill {
                HStack(spacing: 5) {
                    Image(systemName: "1.circle")
                        .font(.system(size: 13, weight: .semibold))
                    Text("View Once")
                        .font(DiguesSystemFont.font(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color.black.opacity(0.55)))
            } else {
                Circle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: iconSize, height: iconSize)
                    .overlay {
                        Image(systemName: "1.circle")
                            .font(.system(size: symbolSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
            }
        } else if concealment == .viewOnce {
            Circle()
                .fill(Color.black.opacity(0.55))
                .frame(width: iconSize, height: iconSize)
                .overlay {
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(0.85),
                            style: StrokeStyle(lineWidth: max(1.5, iconSize * 0.04), dash: [4, 3])
                        )
                        .padding(2)
                }
                .overlay {
                    Image(systemName: "1.circle.fill")
                        .font(.system(size: symbolSize + 2, weight: .semibold))
                        .foregroundStyle(.white)
                }
        } else {
            Circle()
                .fill(Color.black.opacity(0.5))
                .frame(width: iconSize, height: iconSize)
                .overlay {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: symbolSize, weight: .semibold))
                        .foregroundStyle(.white)
                }
        }
    }

    private func dustCanvas(time: Double) -> some View {
        Canvas { context, size in
            SpoilerDust.draw(
                in: CGRect(origin: .zero, size: size),
                time: time,
                color: .white,
                opacity: 1,
                density: 0.012,
                maxParticles: 900,
                particleSize: 1.6,
                context: context)
        }
    }
}

/// Presents the View Once warning alert after Face ID / passcode authentication succeeds,
/// and the centered recipient confirmation alert before sending hidden media.
struct SpoilerRevealAlertModifier: ViewModifier {
    @Bindable var prompt: SpoilerPromptState
    let onConfirm: (ChatMessage) -> Void

    func body(content: Content) -> some View {
        content
            .diguesAlert(item: $prompt.pending) { message in
                DiguesAlertModel(
                    title: String(localized: "View Once"),
                    message: String(
                        localized: "You can only view this media once. After closing it, it will be deleted from this device."
                    ),
                    layout: .automatic,
                    actions: [
                        .cancel(),
                        DiguesAlertAction("View", style: .default) {
                            onConfirm(message)
                        },
                    ]
                )
            }
            .diguesAlert(
                item: $prompt.sendConfirmation,
                onCancel: {
                    prompt.resolveSendWarning(false)
                },
                content: { confirmation in
                    DiguesAlertModel(
                        title: confirmation.title,
                        message: confirmation.summary.message,
                        layout: .automatic,
                        actions: [
                            DiguesAlertAction("Cancel", style: .generic, id: "cancel") {
                                prompt.resolveSendWarning(false, for: confirmation.id)
                            },
                            DiguesAlertAction("Send", style: .default) {
                                prompt.resolveSendWarning(true, for: confirmation.id)
                            },
                        ],
                        header: AnyView(SpoilerSendAvatarHeader(confirmation: confirmation)),
                        accessory: confirmation.isFirstHiddenSend
                            ? AnyView(SpoilerFirstSendFootnote())
                            : nil,
                        centered: true
                    )
                }
            )
    }
}

private struct SpoilerSendAvatarHeader: View {
    let confirmation: SpoilerSendConfirmation
    @Environment(\.diguesTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    private var ringColor: Color {
        colorScheme == .dark ? Color(white: 0.16) : .white
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ChatHeaderAvatarView(chat: confirmation.chat, seed: confirmation.seed, size: 64)
            badge
                .offset(x: 2, y: 2)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var badge: some View {
        if confirmation.summary.badgeMode == .viewOnce {
            Image(systemName: "1.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, theme.accentFill)
                .font(.system(size: 24, weight: .semibold))
                .background(Circle().fill(ringColor).padding(-2))
        } else {
            Circle()
                .fill(theme.accentFill)
                .frame(width: 24, height: 24)
                .overlay {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .overlay(Circle().stroke(ringColor, lineWidth: 2.5))
        }
    }
}

private struct SpoilerFirstSendFootnote: View {
    @Environment(\.diguesTheme) private var theme

    var body: some View {
        Text("Only Digues hides this media. Other apps show it normally.")
            .font(DiguesFont(size: 13, weight: .regular))
            .foregroundStyle(theme.list.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension SpoilerCoverCache {
    /// Blurred opaque cover for an in-memory image (picker grid cell, gallery preview, pasted media preview).
    @concurrent static func cover(for image: UIImage) async -> UIImage? {
        guard let cg = image.cgImage, let blurred = blur(cg) else { return nil }
        return UIImage(cgImage: blurred, scale: 1, orientation: image.imageOrientation)
    }
}
