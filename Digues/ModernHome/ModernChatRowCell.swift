import Chatmail
import SwiftUI
import UIKit

private final class GradientAvatarView: UIView {
    let gradientLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .circular
        layer.addSublayer(gradientLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        gradientLayer.frame = bounds
    }
}

private final class CapsulePillView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// Pure UIKit chat list cell for New Design Home: divider-free rows with 60pt avatars, Inter typography,
/// inline media thumbnails, delivery checkmarks, status indicators, folder dots, and combined VoiceOver label.
final class ModernChatRowCell: UICollectionViewListCell {
    struct Model: Equatable {
        let id: String
        var accountId: Int? = nil
        let chatId: Int?
        let title: String
        let preview: String
        let isActionPreview: Bool
        let timestamp: String
        let deliveryStatus: MessageDeliveryStatus?
        let unreadCount: Int
        let isMuted: Bool
        let isSilent: Bool
        let isPinned: Bool
        let isDraft: Bool
        let isArchivedRow: Bool
        var isRequestsRow: Bool = false
        var isInboxItem: Bool = false
        let isSelfTalk: Bool
        let isDeviceTalk: Bool
        let isContactRequest: Bool
        let isLocked: Bool
        let avatarPath: String?
        let avatarColor: String?
        let avatarSeedId: Int
        var botAvatar: BotAvatarStore.CachedChatListAvatar? = nil
        let mediaPreview: ChatListMediaPreview?
        var nativePreview: WebxdcNativePreview? = nil
        let folderTagColors: [UIColor]
    }

    private let avatarContainer = GradientAvatarView()
    private let avatarImageView = UIImageView()
    private let avatarInitials = UILabel()
    private let botAvatarView = BotAvatarListIdleUIView()
    private let titleLabel = UILabel()
    private let waitingBadgeContainer = CapsulePillView()
    private let waitingBadgeLabel = UILabel()
    private let folderDotsStack = UIStackView()
    private let verifiedIcon = UIImageView()
    private let requestBadge = UILabel()
    private let muteIcon = UIImageView()
    let statusIcon = UIImageView()
    private let pinIcon = UIImageView()
    let timeLabel = UILabel()
    private let lockIcon = UIImageView()
    private let mediaThumbView = UIImageView()
    private let mediaPlayIcon = UIImageView()
    private let nativeSymbolIcon = UIImageView()
    private let previewLabel = UILabel()
    private let shimmerPreviewLabel = ShimmerTitleLabel()
    private let unreadBadge = UILabel()
    private let unreadContainer = UIView()
    private let previewRow = UIStackView()
    private let textStack = UIStackView()

    var isWaitingBadgeVisibleForTesting: Bool { !waitingBadgeContainer.isHidden }
    var waitingBadgeTextForTesting: String? { waitingBadgeLabel.text }
    var isShimmerPreviewVisibleForTesting: Bool { !shimmerPreviewLabel.isHidden }
    var isShimmerAnimatingForTesting: Bool { shimmerPreviewLabel.isAnimatingShimmerForTesting }
    var isShimmerSuspendedForTesting: Bool { shimmerPreviewLabel.isSuspended }

    private var loadedAvatarPath: String?
    private var loadedBotAvatar: BotAvatarStore.CachedChatListAvatar?
    private var isBotAvatarPlaybackSuspended = false
    private var loadedMediaPath: String?
    private var mediaTask: Task<Void, Never>?
    private var lastModel: Model?
    private var currentTheme = DiguesTheme.classic

    private static let horizontalInset: CGFloat = 16
    private static let avatarToTextGap: CGFloat = 14
    private static let sentCheckmarkImage: UIImage = renderStatusIcon(isRead: false)
    private static let readCheckmarkImage: UIImage = renderStatusIcon(isRead: true)

    private static func renderStatusIcon(isRead: Bool) -> UIImage {
        let size = CGSize(width: 20, height: 17)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(4.0 / 3)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            let y = size.height / 2 - 12.83
            func p(_ px: CGFloat, _ py: CGFloat) -> CGPoint { CGPoint(x: px - 2, y: y + py) }
            cg.beginPath()
            if isRead {
                cg.move(to: p(5, 13))
                cg.addLine(to: p(8.5, 16.5))
                cg.addLine(to: p(15.7, 8.46))
                cg.move(to: p(12.5, 16.5))
                cg.addLine(to: p(19.7, 8.46))
            } else {
                cg.move(to: p(9, 13))
                cg.addLine(to: p(12.5, 16.5))
                cg.addLine(to: p(19.7, 8.46))
            }
            cg.strokePath()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
            (self: Self, _) in
            self.applyTheme(self.currentTheme)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        mediaTask?.cancel()
        mediaTask = nil
        lastModel = nil
        shimmerPreviewLabel.stopShimmer()
        isBotAvatarPlaybackSuspended = false
        shimmerPreviewLabel.isSuspended = false
        setHidden(shimmerPreviewLabel, true)
        setHidden(previewLabel, false)
        setHidden(waitingBadgeContainer, true)
        if loadedBotAvatar != nil {
            loadedBotAvatar = nil
            botAvatarView.configure(
                posterImage: nil,
                videoURL: nil,
                idleWebPURL: nil,
                idleLottieURL: nil,
                floating: true,
                isPlaybackSuspended: false)
        } else {
            botAvatarView.isPlaybackSuspended = false
        }
        botAvatarView.isHidden = true
        avatarContainer.isHidden = false
    }

    func setBotAvatarPlaybackSuspended(_ suspended: Bool) {
        isBotAvatarPlaybackSuspended = suspended
        shimmerPreviewLabel.isSuspended = suspended
        guard let botAvatar = loadedBotAvatar,
            botAvatar.idleVideoURL != nil || botAvatar.idleWebPURL != nil || botAvatar.idleLottieURL != nil
        else { return }
        botAvatarView.isPlaybackSuspended = suspended
    }

    func endDisplayingBotAvatarPlayback() {
        isBotAvatarPlaybackSuspended = true
        shimmerPreviewLabel.isSuspended = true
        guard let botAvatar = loadedBotAvatar,
            botAvatar.idleVideoURL != nil || botAvatar.idleWebPURL != nil || botAvatar.idleLottieURL != nil
        else { return }
        botAvatarView.tearDownForEndDisplay()
    }

    private func setupViews() {
        backgroundConfiguration = .clear()
        isAccessibilityElement = true
        accessibilityTraits = .button

        avatarContainer.translatesAutoresizingMaskIntoConstraints = false

        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true

        avatarInitials.translatesAutoresizingMaskIntoConstraints = false
        avatarInitials.textAlignment = .center
        avatarInitials.textColor = .white
        avatarInitials.adjustsFontSizeToFitWidth = true
        avatarInitials.minimumScaleFactor = 0.6

        avatarContainer.addSubview(avatarInitials)
        avatarContainer.addSubview(avatarImageView)

        botAvatarView.translatesAutoresizingMaskIntoConstraints = false
        botAvatarView.isHidden = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        waitingBadgeContainer.translatesAutoresizingMaskIntoConstraints = false
        waitingBadgeContainer.isHidden = true
        waitingBadgeContainer.setContentHuggingPriority(.required, for: .horizontal)
        waitingBadgeContainer.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        waitingBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        waitingBadgeLabel.text = String(
            localized: "webxdc.badge.waiting",
            defaultValue: "Waiting",
            comment: "Compact status pill next to a bot name in the chat list when the bot is waiting for user input")
        waitingBadgeLabel.textAlignment = .center
        waitingBadgeLabel.numberOfLines = 1
        waitingBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        waitingBadgeLabel.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)
        waitingBadgeContainer.addSubview(waitingBadgeLabel)

        folderDotsStack.translatesAutoresizingMaskIntoConstraints = false
        folderDotsStack.axis = .horizontal
        folderDotsStack.alignment = .center
        folderDotsStack.spacing = 4
        folderDotsStack.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        folderDotsStack.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        verifiedIcon.translatesAutoresizingMaskIntoConstraints = false
        verifiedIcon.contentMode = .scaleAspectFit
        verifiedIcon.image = UIImage(
            systemName: "checkmark.seal.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        verifiedIcon.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        verifiedIcon.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        requestBadge.translatesAutoresizingMaskIntoConstraints = false
        requestBadge.text = String(localized: "Request")
        requestBadge.textAlignment = .center
        requestBadge.layer.cornerRadius = 8
        requestBadge.clipsToBounds = true
        requestBadge.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        requestBadge.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        muteIcon.translatesAutoresizingMaskIntoConstraints = false
        muteIcon.contentMode = .scaleAspectFit
        muteIcon.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        muteIcon.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.contentMode = .scaleAspectFit
        statusIcon.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        statusIcon.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        pinIcon.translatesAutoresizingMaskIntoConstraints = false
        pinIcon.contentMode = .scaleAspectFit
        pinIcon.image = UIImage(named: "ChatListPinned")?.withRenderingMode(.alwaysTemplate)
        pinIcon.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        pinIcon.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.numberOfLines = 1
        timeLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)

        lockIcon.translatesAutoresizingMaskIntoConstraints = false
        lockIcon.contentMode = .scaleAspectFit
        lockIcon.image = UIImage(
            systemName: "lock.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        lockIcon.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        lockIcon.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)
        lockIcon.isHidden = true

        mediaThumbView.translatesAutoresizingMaskIntoConstraints = false
        mediaThumbView.contentMode = .scaleAspectFill
        mediaThumbView.layer.cornerRadius = 3
        mediaThumbView.clipsToBounds = true
        mediaThumbView.setContentHuggingPriority(.required, for: .horizontal)
        mediaThumbView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mediaThumbView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        mediaPlayIcon.translatesAutoresizingMaskIntoConstraints = false
        mediaPlayIcon.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold))
        mediaPlayIcon.tintColor = .white
        mediaThumbView.addSubview(mediaPlayIcon)

        nativeSymbolIcon.translatesAutoresizingMaskIntoConstraints = false
        nativeSymbolIcon.contentMode = .scaleAspectFit
        nativeSymbolIcon.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nativeSymbolIcon.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)
        nativeSymbolIcon.isHidden = true

        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.numberOfLines = 1
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        shimmerPreviewLabel.translatesAutoresizingMaskIntoConstraints = false
        shimmerPreviewLabel.numberOfLines = 1
        shimmerPreviewLabel.lineBreakMode = .byTruncatingTail
        shimmerPreviewLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        shimmerPreviewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shimmerPreviewLabel.isHidden = true

        unreadContainer.translatesAutoresizingMaskIntoConstraints = false
        unreadContainer.layer.cornerRadius = 10
        unreadContainer.clipsToBounds = true
        unreadContainer.setContentHuggingPriority(.required, for: .horizontal)
        unreadContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

        unreadBadge.translatesAutoresizingMaskIntoConstraints = false
        unreadBadge.textAlignment = .center
        unreadBadge.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        unreadBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        unreadContainer.addSubview(unreadBadge)

        let topRow = UIStackView(arrangedSubviews: [
            titleLabel, waitingBadgeContainer, folderDotsStack, verifiedIcon, requestBadge, muteIcon, UIView(),
            statusIcon, timeLabel,
        ])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 4

        previewRow.addArrangedSubview(lockIcon)
        previewRow.addArrangedSubview(mediaThumbView)
        previewRow.addArrangedSubview(nativeSymbolIcon)
        previewRow.addArrangedSubview(previewLabel)
        previewRow.addArrangedSubview(shimmerPreviewLabel)
        previewRow.translatesAutoresizingMaskIntoConstraints = false
        previewRow.axis = .horizontal
        previewRow.alignment = .center
        previewRow.spacing = 6
        previewRow.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bottomRow = UIStackView(arrangedSubviews: [previewRow, pinIcon, unreadContainer])
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.axis = .horizontal
        bottomRow.alignment = .center
        bottomRow.spacing = 10

        textStack.addArrangedSubview(topRow)
        textStack.addArrangedSubview(bottomRow)
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 6

        contentView.addSubview(avatarContainer)
        contentView.addSubview(botAvatarView)
        contentView.addSubview(textStack)

        let mediaThumbWidth = mediaThumbView.widthAnchor.constraint(equalToConstant: 18)
        mediaThumbWidth.priority = UILayoutPriority(999)
        let mediaThumbHeight = mediaThumbView.heightAnchor.constraint(equalToConstant: 18)
        mediaThumbHeight.priority = UILayoutPriority(999)

        // The stack collapses hidden arranged views to zero width.
        let collapsibleWidths = [
            requestBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            waitingBadgeLabel.leadingAnchor.constraint(equalTo: waitingBadgeContainer.leadingAnchor, constant: 7),
            waitingBadgeLabel.trailingAnchor.constraint(equalTo: waitingBadgeContainer.trailingAnchor, constant: -7),
            unreadContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            pinIcon.widthAnchor.constraint(equalToConstant: 20),
            unreadBadge.leadingAnchor.constraint(greaterThanOrEqualTo: unreadContainer.leadingAnchor, constant: 6),
            unreadBadge.trailingAnchor.constraint(lessThanOrEqualTo: unreadContainer.trailingAnchor, constant: -6),
        ]
        for constraint in collapsibleWidths { constraint.priority = UILayoutPriority(999) }
        let compactWidth = unreadContainer.widthAnchor.constraint(equalTo: unreadBadge.widthAnchor, constant: 12)
        compactWidth.priority = .defaultHigh
        NSLayoutConstraint.activate(collapsibleWidths)
        NSLayoutConstraint.activate([
            compactWidth,
            avatarContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.horizontalInset),
            avatarContainer.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 11),
            avatarContainer.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -11),
            avatarContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatarContainer.widthAnchor.constraint(equalToConstant: 60),
            avatarContainer.heightAnchor.constraint(equalToConstant: 60),

            botAvatarView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            botAvatarView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            botAvatarView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            botAvatarView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),

            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),

            avatarInitials.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitials.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarInitials.leadingAnchor.constraint(greaterThanOrEqualTo: avatarContainer.leadingAnchor, constant: 6),
            avatarInitials.trailingAnchor.constraint(lessThanOrEqualTo: avatarContainer.trailingAnchor, constant: -6),

            mediaThumbWidth,
            mediaThumbHeight,
            mediaPlayIcon.centerXAnchor.constraint(equalTo: mediaThumbView.centerXAnchor),
            mediaPlayIcon.centerYAnchor.constraint(equalTo: mediaThumbView.centerYAnchor),

            requestBadge.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
            waitingBadgeContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
            waitingBadgeLabel.topAnchor.constraint(greaterThanOrEqualTo: waitingBadgeContainer.topAnchor, constant: 1),
            waitingBadgeLabel.bottomAnchor.constraint(lessThanOrEqualTo: waitingBadgeContainer.bottomAnchor, constant: -1),
            waitingBadgeLabel.centerYAnchor.constraint(equalTo: waitingBadgeContainer.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: Self.avatarToTextGap),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Self.horizontalInset),
            textStack.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 11),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -11),

            unreadContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            pinIcon.heightAnchor.constraint(equalToConstant: 20),
            unreadBadge.centerXAnchor.constraint(equalTo: unreadContainer.centerXAnchor),
            unreadBadge.centerYAnchor.constraint(equalTo: unreadContainer.centerYAnchor),
        ])

        applyFonts(italicPreview: false)
    }

    func applyTheme(_ theme: DiguesTheme) {
        currentTheme = theme
        applyFonts(italicPreview: lastModel?.isActionPreview == true)
        if let model = lastModel {
            applyPreviewText(model, theme: theme)
            configureFolderDots(model.folderTagColors)
            configureAvatarGradient(model, theme: theme)
            updateBotAvatarShadow(model, theme: theme)
            applyColors(model, theme: theme)
        }
    }

    // UIStackView can leave stale hiding constraints if isHidden is assigned redundantly inside an animation.
    private func setHidden(_ view: UIView, _ hidden: Bool) {
        if view.isHidden != hidden { view.isHidden = hidden }
    }

    func configure(_ model: Model, theme: DiguesTheme, isBotAvatarPlaybackSuspended: Bool? = nil) {
        if let isBotAvatarPlaybackSuspended {
            self.isBotAvatarPlaybackSuspended = isBotAvatarPlaybackSuspended
        }
        shimmerPreviewLabel.isSuspended = self.isBotAvatarPlaybackSuspended
        lastModel = model
        currentTheme = theme
        applyFonts(italicPreview: model.isActionPreview)

        let activity = Self.activeActivity(for: model)
        titleLabel.text = model.title
        timeLabel.text = model.timestamp
        setHidden(timeLabel, model.timestamp.isEmpty)
        setHidden(waitingBadgeContainer, activity != .waiting)
        setHidden(verifiedIcon, !model.isDeviceTalk)
        setHidden(requestBadge, !model.isContactRequest || model.isInboxItem)
        setHidden(pinIcon, !model.isPinned || model.unreadCount > 0)

        if model.isMuted, !model.isArchivedRow, !model.isInboxItem {
            muteIcon.image = UIImage(
                systemName: "bell.slash.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium))
            setHidden(muteIcon, false)
        } else if model.isSilent, !model.isArchivedRow, !model.isInboxItem {
            muteIcon.image = UIImage(
                systemName: "speaker.slash.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium))
            setHidden(muteIcon, false)
        } else {
            muteIcon.image = nil
            setHidden(muteIcon, true)
        }

        if let status = model.deliveryStatus {
            switch status {
            case .sending:
                statusIcon.image = UIImage(
                    systemName: "clock",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            case .sent, .delivered:
                statusIcon.image = Self.sentCheckmarkImage
            case .read:
                statusIcon.image = Self.readCheckmarkImage
            case .failed:
                statusIcon.image = UIImage(
                    systemName: "exclamationmark.circle.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            }
            setHidden(statusIcon, false)
        } else {
            statusIcon.image = nil
            setHidden(statusIcon, true)
        }

        applyPreviewText(model, theme: theme)

        setHidden(unreadContainer, model.unreadCount <= 0)
        if model.unreadCount > 0 {
            unreadBadge.text = model.unreadCount > 999 ? "999+" : "\(model.unreadCount)"
        }

        configureFolderDots(model.folderTagColors)
        setHidden(lockIcon, !model.isLocked)
        let activeMedia = model.isLocked || model.isDraft ? nil : model.mediaPreview
        configureMediaThumb(activeMedia, theme: theme)
        let activeNativeSymbol = (model.isLocked || model.isDraft || activeMedia != nil) ? nil : model.nativePreview?.symbol
        configureNativeSymbol(activeNativeSymbol)
        configureAvatar(model, theme: theme)
        applyColors(model, theme: theme)
        accessibilityLabel = Self.makeAccessibilityLabel(for: model)
    }

    private static func activeActivity(for model: Model) -> WebxdcNativePreview.Activity? {
        guard !model.isLocked, !model.isDraft, !model.isActionPreview, model.mediaPreview == nil else { return nil }
        return model.nativePreview?.resolved().activity
    }

    private func applyPreviewText(_ model: Model, theme: DiguesTheme) {
        let secondary = UIColor(theme.chatList.previewText)
        if Self.activeActivity(for: model) == .running {
            let baseColor = UIColor(theme.chatList.titleText).withAlphaComponent(theme.isDark ? 0.54 : 0.64)
            let highlightColor = UIColor(theme.chatList.titleText)
            shimmerPreviewLabel.configure(
                text: model.preview,
                font: previewLabel.font,
                baseColor: baseColor,
                reduceMotionColor: secondary,
                highlightColor: highlightColor,
                shimmering: true)
            setHidden(previewLabel, true)
            setHidden(shimmerPreviewLabel, false)
            return
        }

        shimmerPreviewLabel.stopShimmer()
        setHidden(shimmerPreviewLabel, true)
        setHidden(previewLabel, false)

        if model.isDraft {
            let prefix = NSMutableAttributedString(
                string: String(localized: "Draft") + ": ",
                attributes: [.foregroundColor: UIColor(theme.chatList.draftText)])
            prefix.append(
                NSAttributedString(
                    string: model.preview,
                    attributes: [.foregroundColor: secondary]))
            previewLabel.attributedText = prefix
        } else {
            previewLabel.attributedText = nil
            previewLabel.text = model.preview
            previewLabel.textColor = secondary
        }
    }

    private func configureNativeSymbol(_ symbolName: String?) {
        guard let symbolName else {
            nativeSymbolIcon.image = nil
            setHidden(nativeSymbolIcon, true)
            return
        }
        let config = UIImage.SymbolConfiguration(font: previewLabel.font, scale: .small)
        nativeSymbolIcon.image = UIImage(systemName: symbolName, withConfiguration: config)
        setHidden(nativeSymbolIcon, false)
    }

    private func configureFolderDots(_ colors: [UIColor]) {
        for view in folderDotsStack.arrangedSubviews {
            folderDotsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let visible = colors.prefix(3)
        setHidden(folderDotsStack, visible.isEmpty)
        for color in visible {
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = color
            dot.layer.cornerRadius = 3.5
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
            folderDotsStack.addArrangedSubview(dot)
        }
    }

    private func configureMediaThumb(_ media: ChatListMediaPreview?, theme: DiguesTheme) {
        mediaTask?.cancel()
        mediaTask = nil
        guard let media else {
            loadedMediaPath = nil
            mediaThumbView.image = nil
            setHidden(mediaThumbView, true)
            setHidden(mediaPlayIcon, true)
            return
        }
        setHidden(mediaThumbView, false)
        setHidden(mediaPlayIcon, !media.showsPlayIcon)
        if let warm = ChatListThumbnailCache.cached(media.file) {
            loadedMediaPath = media.file
            mediaThumbView.image = UIImage(cgImage: warm.image)
            mediaThumbView.backgroundColor = .clear
            return
        }
        if loadedMediaPath != media.file {
            loadedMediaPath = media.file
            mediaThumbView.image = nil
            mediaThumbView.backgroundColor = UIColor(theme.chatList.previewText).withAlphaComponent(0.12)
        }
        let targetFile = media.file
        let isVideo = media.isVideo
        mediaTask = Task { [weak self] in
            let entry = await ChatListThumbnailCache.load(targetFile, isVideo: isVideo)
            guard !Task.isCancelled, let self, self.loadedMediaPath == targetFile else { return }
            if let entry {
                self.mediaThumbView.image = UIImage(cgImage: entry.image)
                self.mediaThumbView.backgroundColor = .clear
            }
        }
    }

    private func configureAvatarGradient(_ model: Model, theme: DiguesTheme) {
        if model.isRequestsRow {
            let fill = UIColor.systemIndigo.resolvedColor(with: traitCollection)
            let top = Self.lightened(fill, by: 0.16)
            avatarContainer.gradientLayer.colors = [top.cgColor, fill.cgColor]
        } else if model.isArchivedRow || model.isSelfTalk || model.isDeviceTalk {
            let fill = UIColor(theme.accentFill).resolvedColor(with: traitCollection)
            let top = Self.lightened(fill, by: 0.14)
            avatarContainer.gradientLayer.colors = [top.cgColor, fill.cgColor]
        } else {
            let pair = DiguesAvatarPalette.gradient(for: model.avatarSeedId, coreColor: model.avatarColor)
            avatarContainer.gradientLayer.colors = [UIColor(pair.top).cgColor, UIColor(pair.bottom).cgColor]
        }
        avatarContainer.gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        avatarContainer.gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
    }

    private func updateBotAvatarShadow(_ model: Model, theme: DiguesTheme) {
        guard let botAvatar = model.botAvatar, !botAvatarView.isHidden else { return }
        let isFloating = botAvatar.presentation == .floating
        botAvatarView.clipsToBounds = !isFloating
        botAvatarView.layer.cornerRadius = isFloating ? 0 : 30
        botAvatarView.layer.cornerCurve = .circular
        if isFloating {
            botAvatarView.layer.shadowColor = UIColor.black.cgColor
            botAvatarView.layer.shadowRadius = 3
            botAvatarView.layer.shadowOffset = CGSize(width: 0, height: 1.5)
            botAvatarView.preferredFloatingShadowOpacity = theme.isDark ? 0.08 : 0.14
        } else {
            botAvatarView.preferredFloatingShadowOpacity = 0
        }
    }

    private func configureAvatar(_ model: Model, theme: DiguesTheme) {
        if !model.isArchivedRow, !model.isRequestsRow, !model.isSelfTalk, !model.isDeviceTalk, !model.isContactRequest,
            let botAvatar = model.botAvatar,
            botAvatar.presentation == .floating || botAvatar.idleVideoURL != nil || botAvatar.idleWebPURL != nil
                || botAvatar.idleLottieURL != nil
        {
            if loadedBotAvatar != botAvatar {
                if let posterImage = UIImage.downsampled(contentsOfFile: botAvatar.posterURL.path, maxPixelSize: 300) {
                    loadedBotAvatar = botAvatar
                    botAvatarView.configure(
                        posterImage: posterImage,
                        videoURL: botAvatar.idleVideoURL,
                        idleWebPURL: botAvatar.idleWebPURL,
                        idleLottieURL: botAvatar.idleLottieURL,
                        floating: botAvatar.presentation == .floating,
                        isPlaybackSuspended: isBotAvatarPlaybackSuspended)
                } else {
                    if let accountId = model.accountId, let chatId = model.chatId {
                        BotAvatarStore.shared.invalidatePersistedAvatar(
                            accountId: accountId, chatId: chatId, posterURL: botAvatar.posterURL)
                    }
                    loadedBotAvatar = nil
                    botAvatarView.configure(
                        posterImage: nil,
                        videoURL: nil,
                        idleWebPURL: nil,
                        idleLottieURL: nil,
                        floating: true,
                        isPlaybackSuspended: isBotAvatarPlaybackSuspended)
                }
            } else {
                botAvatarView.isPlaybackSuspended = isBotAvatarPlaybackSuspended
            }
            if loadedBotAvatar != nil {
                avatarContainer.isHidden = true
                botAvatarView.isHidden = false
                updateBotAvatarShadow(model, theme: theme)
                return
            }
        }

        if loadedBotAvatar != nil {
            loadedBotAvatar = nil
            botAvatarView.configure(
                posterImage: nil,
                videoURL: nil,
                idleWebPURL: nil,
                idleLottieURL: nil,
                floating: true,
                isPlaybackSuspended: isBotAvatarPlaybackSuspended)
        }
        botAvatarView.isHidden = true
        avatarContainer.isHidden = false

        configureAvatarGradient(model, theme: theme)

        if model.isArchivedRow {
            loadedAvatarPath = nil
            avatarImageView.image = UIImage(
                systemName: "archivebox.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
            avatarImageView.contentMode = .center
            avatarImageView.tintColor = .white
            avatarImageView.isHidden = false
            avatarInitials.isHidden = true
            return
        }

        if model.isRequestsRow {
            loadedAvatarPath = nil
            avatarImageView.image = UIImage(
                systemName: "tray.and.arrow.down.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
            avatarImageView.contentMode = .center
            avatarImageView.tintColor = .white
            avatarImageView.isHidden = false
            avatarInitials.isHidden = true
            return
        }

        if model.isSelfTalk {
            loadedAvatarPath = nil
            avatarImageView.image = UIImage(
                systemName: "bookmark.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
            avatarImageView.contentMode = .center
            avatarImageView.tintColor = .white
            avatarImageView.isHidden = false
            avatarInitials.isHidden = true
            return
        }

        if model.isDeviceTalk {
            loadedAvatarPath = nil
            avatarImageView.image = UIImage(
                systemName: "iphone",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .medium))
            avatarImageView.contentMode = .center
            avatarImageView.tintColor = .white
            avatarImageView.isHidden = false
            avatarInitials.isHidden = true
            return
        }

        avatarImageView.contentMode = .scaleAspectFill
        if let path = model.avatarPath, !path.isEmpty {
            if loadedAvatarPath != path {
                loadedAvatarPath = path
                avatarImageView.image = UIImage.downsampled(contentsOfFile: path, maxPixelSize: 180)
            }
            let hasImage = avatarImageView.image != nil
            avatarImageView.isHidden = !hasImage
            avatarInitials.isHidden = hasImage
        } else {
            loadedAvatarPath = nil
            avatarImageView.image = nil
            avatarImageView.isHidden = true
            avatarInitials.isHidden = false
        }
        avatarInitials.text = DiguesAvatarPalette.initials(for: model.title)
    }

    private static func lightened(_ color: UIColor, by amount: CGFloat) -> UIColor {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        return UIColor(
            red: min(1, r + (1 - r) * amount),
            green: min(1, g + (1 - g) * amount),
            blue: min(1, b + (1 - b) * amount),
            alpha: a)
    }

    private func applyFonts(italicPreview: Bool) {
        let titleSize = DiguesTypography.scaled(17, compatibleWith: traitCollection)
        let previewSize = DiguesTypography.scaled(15, compatibleWith: traitCollection)
        let timeSize = DiguesTypography.scaled(13.5, compatibleWith: traitCollection)
        titleLabel.font = DiguesSystemFont.uiFont(size: titleSize, weight: .medium)
        previewLabel.font = DiguesSystemFont.uiFont(size: previewSize, weight: .regular, italic: italicPreview)
        timeLabel.font = DiguesSystemFont.uiFont(size: timeSize, weight: .regular)
        unreadBadge.font = DiguesSystemFont.uiFont(size: 12, weight: .semibold)
        requestBadge.font = DiguesSystemFont.uiFont(size: 11, weight: .semibold)
        let waitingSize = min(14, DiguesTypography.scaled(11, compatibleWith: traitCollection))
        waitingBadgeLabel.font = DiguesSystemFont.uiFont(size: waitingSize, weight: .semibold)
        avatarInitials.font = DiguesSystemFont.uiFont(size: 21, weight: .semibold)
    }

    private func applyColors(_ model: Model, theme: DiguesTheme) {
        let accent = UIColor(theme.accent)
        let accentFill = UIColor(theme.accentFill)
        let muted = UIColor(theme.chatList.mutedIcon)

        let waitingBackground =
            theme.isDark
            ? UIColor(red: 192 / 255, green: 132 / 255, blue: 252 / 255, alpha: 0.18)
            : UIColor(red: 126 / 255, green: 34 / 255, blue: 206 / 255, alpha: 0.12)
        let waitingForeground =
            theme.isDark
            ? UIColor(red: 216 / 255, green: 180 / 255, blue: 254 / 255, alpha: 1)
            : UIColor(red: 126 / 255, green: 34 / 255, blue: 206 / 255, alpha: 1)
        let waitingSymbolAccent =
            theme.isDark
            ? UIColor(red: 192 / 255, green: 132 / 255, blue: 252 / 255, alpha: 1)
            : UIColor(red: 126 / 255, green: 34 / 255, blue: 206 / 255, alpha: 1)

        titleLabel.textColor = UIColor(theme.chatList.titleText)
        timeLabel.textColor = UIColor(theme.chatList.timestampText)
        lockIcon.tintColor = UIColor(theme.chatList.previewText)
        nativeSymbolIcon.tintColor =
            Self.activeActivity(for: model) == .waiting ? waitingSymbolAccent : UIColor(theme.chatList.previewText)
        waitingBadgeContainer.backgroundColor = waitingBackground
        waitingBadgeLabel.textColor = waitingForeground
        muteIcon.tintColor = muted
        pinIcon.tintColor = UIColor(theme.chatList.pinnedIcon)
        verifiedIcon.tintColor = accent
        requestBadge.textColor = accent
        requestBadge.backgroundColor = accent.resolvedColor(with: traitCollection).withAlphaComponent(0.14)
        if let status = model.deliveryStatus {
            statusIcon.tintColor = status.modernTintColor(theme: theme)
        }
        if model.isMuted {
            unreadContainer.backgroundColor = UIColor(theme.chatList.unreadBadgeMutedBackground)
            unreadBadge.textColor = UIColor(theme.chatList.unreadBadgeText)
        } else {
            unreadContainer.backgroundColor = accentFill
            unreadBadge.textColor = UIColor(theme.chatList.unreadBadgeText)
        }
    }

    static func makeAccessibilityLabel(for model: Model) -> String {
        var parts: [String] = [model.title]
        switch Self.activeActivity(for: model) {
        case .waiting:
            parts.append(
                String(
                    localized: "webxdc.badge.waiting",
                    defaultValue: "Waiting",
                    comment: "Compact status pill next to a bot name in the chat list when the bot is waiting for user input"
                ))
        case .running:
            parts.append(String(localized: "Working…"))
        case nil:
            break
        }
        if model.isContactRequest, !model.isInboxItem {
            parts.append(String(localized: "Request"))
        }
        if model.isMuted, !model.isArchivedRow, !model.isInboxItem {
            parts.append(String(localized: "Muted"))
        } else if model.isSilent, !model.isArchivedRow, !model.isInboxItem {
            parts.append(String(localized: "Silent"))
        }
        if model.isPinned {
            parts.append(String(localized: "Pinned"))
        }
        if model.isDraft {
            parts.append(String(localized: "Draft") + ": " + model.preview)
        } else if !model.preview.isEmpty {
            if let native = model.nativePreview, !model.isLocked,
                !model.preview.lowercased().hasPrefix(native.accessibilityType.lowercased())
            {
                parts.append(
                    String(
                        localized: "webxdc.a11y.typeAndPreview",
                        defaultValue: "\(native.accessibilityType): \(model.preview)",
                        comment: "VoiceOver chat list preview: card type followed by preview text"))
            } else {
                parts.append(model.preview)
            }
        }
        if let status = model.deliveryStatus {
            parts.append(status.modernAccessibilityLabel)
        }
        if !model.timestamp.isEmpty {
            parts.append(model.timestamp)
        }
        if model.unreadCount > 0 {
            if model.isRequestsRow {
                parts.append(String(localized: "\(model.unreadCount) pending requests"))
            } else {
                parts.append(String(localized: "\(model.unreadCount) unread messages"))
            }
        }
        return parts.joined(separator: ", ")
    }

    static func makeModel(
        for row: ChatListStore.Row,
        accountId: Int?,
        selfName: String?,
        folderTagColors: [UIColor] = [],
        mediaPreview: ChatListMediaPreview?,
        nativePreview: WebxdcNativePreview? = nil,
        isInboxItem: Bool = false
    ) -> Model {
        switch row {
        case .archive(let unread, let names):
            let preview = names.isEmpty ? String(localized: "Archived chats") : names.joined(separator: ", ")
            return Model(
                id: row.id,
                chatId: nil,
                title: String(localized: "Archived Chats"),
                preview: preview,
                isActionPreview: false,
                timestamp: "",
                deliveryStatus: nil,
                unreadCount: unread,
                isMuted: true,
                isSilent: false,
                isPinned: false,
                isDraft: false,
                isArchivedRow: true,
                isSelfTalk: false,
                isDeviceTalk: false,
                isContactRequest: false,
                isLocked: false,
                avatarPath: nil,
                avatarColor: nil,
                avatarSeedId: 0,
                botAvatar: nil,
                mediaPreview: nil,
                folderTagColors: []
            )
        case .requests(let count, let names):
            let preview = names.isEmpty ? String(localized: "Message and group requests") : names.joined(separator: ", ")
            return Model(
                id: row.id,
                chatId: nil,
                title: String(localized: "Requests"),
                preview: preview,
                isActionPreview: false,
                timestamp: "",
                deliveryStatus: nil,
                unreadCount: count,
                isMuted: false,
                isSilent: false,
                isPinned: false,
                isDraft: false,
                isArchivedRow: false,
                isRequestsRow: true,
                isSelfTalk: false,
                isDeviceTalk: false,
                isContactRequest: false,
                isLocked: false,
                avatarPath: nil,
                avatarColor: nil,
                avatarSeedId: 0,
                botAvatar: nil,
                mediaPreview: nil,
                folderTagColors: []
            )
        case .chat(let item):
            let isLocked = accountId.map { ChatLockPreferences.isLocked(accountId: $0, chatId: item.id) } ?? false
            let isDraft = !isLocked && item.summaryStatus == 19
            let isOutgoing = (20...28).contains(item.summaryStatus)
            let cleans = !isOutgoing && UserDefaults.standard.bool(forKey: PastedLinkCleaner.receivedKey)
            let cleanedText = MessageMarkup.summaryPreview(
                PastedLinkCleaner.cleanedShown(item.summaryText2, enabled: cleans) ?? item.summaryText2)
            let senderName =
                isOutgoing ? (selfName ?? item.summaryText1) : (item.summaryText1.isEmpty ? item.name : item.summaryText1)
            let action = (isLocked || isDraft) ? nil : MessageMarkup.actionPreview(item.summaryText2, by: senderName)
            let isSubbot =
                accountId.map {
                    item.chatType == "Group" && BotProfileIndex.shared.isKnownSubbotChat(accountId: $0, chatId: item.id)
                } ?? false
            let preview: String
            if isLocked {
                preview = String(localized: "Locked chat")
            } else if let action {
                preview = action
            } else if isDraft {
                preview = item.summaryText2
            } else if !item.summaryText1.isEmpty, item.chatType == "Group", !isSubbot, item.summaryText1 != selfName {
                preview = "\(item.summaryText1): \(cleanedText)"
            } else {
                preview = cleanedText
            }
            let rawStatus = isLocked ? nil : MessageDeliveryStatus(coreState: item.summaryStatus)
            let status = (rawStatus != nil && (!item.isSelfTalk || rawStatus == .sending)) ? rawStatus : nil
            let isSilent: Bool =
                if let accountId, !item.isMuted, !item.isSelfTalk, !item.isDeviceTalk {
                    NotificationPreferences.isSilent(accountId: accountId, chatId: item.id)
                } else {
                    false
                }
            let timestamp = item.lastUpdatedDate.map { ChatListDate.format($0) } ?? ""
            let botAvatar: BotAvatarStore.CachedChatListAvatar? =
                if let accountId, !item.isContactRequest, !item.isSelfTalk, !item.isDeviceTalk {
                    BotAvatarStore.shared.chatListAvatar(accountId: accountId, chatId: item.id)
                } else {
                    nil
                }
            return Model(
                id: row.id,
                accountId: accountId,
                chatId: item.id,
                title: item.displayName,
                preview: preview,
                isActionPreview: action != nil,
                timestamp: timestamp,
                deliveryStatus: status,
                unreadCount: item.freshMessageCounter,
                isMuted: item.isMuted,
                isSilent: isSilent,
                isPinned: item.isPinned,
                isDraft: isDraft,
                isArchivedRow: false,
                isInboxItem: isInboxItem,
                isSelfTalk: item.isSelfTalk,
                isDeviceTalk: item.isDeviceTalk,
                isContactRequest: item.isContactRequest,
                isLocked: isLocked,
                avatarPath: item.avatarPath,
                avatarColor: item.avatarContactColor,
                avatarSeedId: item.id,
                botAvatar: botAvatar,
                mediaPreview: isLocked ? nil : mediaPreview,
                nativePreview: (isLocked || isDraft || action != nil) ? nil : nativePreview,
                folderTagColors: folderTagColors
            )
        }
    }
}

extension MessageDeliveryStatus {
    fileprivate var modernAccessibilityLabel: String {
        switch self {
        case .sending: String(localized: "Sending")
        case .sent, .delivered: String(localized: "Sent")
        case .read: String(localized: "delivery.read", defaultValue: "Read", comment: "Message status: it was read")
        case .failed: String(localized: "Not Sent")
        }
    }

    @MainActor
    fileprivate func modernTintColor(theme: DiguesTheme) -> UIColor {
        switch self {
        case .sending:
            UIColor(theme.isDark ? theme.chatList.titleText : theme.chatList.timestampText)
        case .sent, .delivered, .read:
            UIColor(theme.chatList.checkmark)
        case .failed:
            UIColor(theme.bubbles.failedIndicator)
        }
    }
}
