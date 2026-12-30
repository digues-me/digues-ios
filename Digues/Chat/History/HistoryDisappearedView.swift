import SwiftUI
import UIKit

/// Pure UIKit content configuration for a disappeared-message marker bubble (View Once or chat ephemeral timer).
struct HistoryDisappearedConfiguration: UIContentConfiguration {
    let group: DisappearedMarkerGroup
    let theme: DiguesTheme
    let appearance: MessageAppearance
    let regularWidth: Bool
    let gradientHost: ViewportGradientHost?
    let onDelete: () -> Void

    func makeContentView() -> any UIView & UIContentView {
        HistoryDisappearedView(configuration: self)
    }

    func updated(for state: any UIConfigurationState) -> HistoryDisappearedConfiguration {
        self
    }
}

/// Pure UIKit view rendering a compact A1 disappeared-message bubble on the original message's side,
/// with SF Symbol icon, italic secondary label, timestamp, frozen outgoing delivery checkmarks,
/// and a native context menu with timing info and "Delete for Me".
final class HistoryDisappearedView: UIView, UIContentView, UIContextMenuInteractionDelegate {
    private static let verticalRowInset: CGFloat = 5
    private static let horizontalRowInset: CGFloat = 16
    private static let bubbleHorizontalPadding: CGFloat = DiguesMetrics.Bubble.textHorizontalInset
    private static let bubbleTopPadding: CGFloat = DiguesMetrics.Bubble.textTopInset
    private static let bubbleBottomPadding: CGFloat = DiguesMetrics.Bubble.textBottomInset
    private static let iconTextSpacing: CGFloat = 6
    private static let textMetaSpacing: CGFloat = 8
    private static let timeTicksSpacing: CGFloat = 3
    private static let ticksWidth: CGFloat = 14
    private static let ticksHeight: CGFloat = 10
    private static let cornerRadius: CGFloat = 18

    private var config: HistoryDisappearedConfiguration
    private let bubbleContainer = UIView()
    private let bubbleFillLayer = CAShapeLayer()
    private let bubbleGradientView = ViewportGradientView()
    private let bubbleGradientMaskLayer = CAShapeLayer()
    private let bubbleStrokeLayer = CAShapeLayer()
    private let iconView = UIImageView()
    private let textLabel = UILabel()
    private let timeLabel = UILabel()
    private let ticksLayer = CAShapeLayer()

    var configuration: any UIContentConfiguration {
        get { config }
        set {
            guard let next = newValue as? HistoryDisappearedConfiguration else { return }
            config = next
            applyConfiguration()
        }
    }

    init(configuration: HistoryDisappearedConfiguration) {
        self.config = configuration
        super.init(frame: .zero)
        setupViews()
        applyConfiguration()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitAccessibilityContrast.self,
        ]) {
            (self: HistoryDisappearedView, _) in
            self.applyThemeAndFonts()
            self.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backgroundColor = .clear

        bubbleContainer.backgroundColor = .clear
        bubbleContainer.layer.addSublayer(bubbleFillLayer)
        bubbleGradientView.isHidden = true
        bubbleGradientView.layer.mask = bubbleGradientMaskLayer
        bubbleContainer.addSubview(bubbleGradientView)
        bubbleContainer.layer.addSublayer(bubbleStrokeLayer)
        bubbleStrokeLayer.fillColor = UIColor.clear.cgColor
        bubbleStrokeLayer.lineCap = .round
        bubbleStrokeLayer.lineJoin = .round
        addSubview(bubbleContainer)

        iconView.contentMode = .scaleAspectFit
        bubbleContainer.addSubview(iconView)

        textLabel.numberOfLines = 0
        textLabel.lineBreakMode = .byWordWrapping
        bubbleContainer.addSubview(textLabel)

        timeLabel.numberOfLines = 1
        bubbleContainer.addSubview(timeLabel)

        ticksLayer.fillColor = UIColor.clear.cgColor
        ticksLayer.lineCap = .round
        ticksLayer.lineJoin = .round
        bubbleContainer.layer.addSublayer(ticksLayer)

        bubbleContainer.addInteraction(UIContextMenuInteraction(delegate: self))
        isAccessibilityElement = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyThemeAndFonts()
    }

    private func applyConfiguration() {
        textLabel.text = config.group.bubbleText
        timeLabel.text = Self.formattedClock(config.group.sentDate)
        applyThemeAndFonts()

        let timeText = timeLabel.text ?? ""
        accessibilityLabel = timeText.isEmpty ? config.group.bubbleText : "\(config.group.bubbleText), \(timeText)"
        setNeedsLayout()
    }

    private func applyThemeAndFonts() {
        let effectiveTraits = Self.effectiveTraits(base: traitCollection, appearance: config.appearance)
        let bodyFont = Self.bodyFont(for: effectiveTraits)
        let timeFont = Self.timestampFont(for: effectiveTraits)
        let iconPointSize = Self.iconPointSize(for: effectiveTraits)

        textLabel.font = bodyFont
        timeLabel.font = timeFont

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: .regular)
        iconView.image = UIImage(systemName: config.group.iconName, withConfiguration: symbolConfig)

        let isOutgoing = config.group.isOutgoing
        let theme = config.theme
        let outgoingGradient = isOutgoing && traitCollection.accessibilityContrast != .high ? theme.bubbles.outgoingGradient : nil
        let fillColor = UIColor(isOutgoing ? theme.bubbles.outgoingFill : theme.bubbles.incomingFill)
        let strokeColor = (isOutgoing ? theme.bubbles.outgoingStroke : theme.bubbles.incomingStroke).map { UIColor($0) }
        let secondaryColor = UIColor(
            isOutgoing ? theme.bubbles.outgoingSecondaryText : theme.bubbles.incomingSecondaryText)
        let checkColor = UIColor(theme.bubbles.outgoingCheckmark)

        if let outgoingGradient {
            bubbleFillLayer.isHidden = true
            bubbleGradientView.isHidden = false
            bubbleGradientView.configure(outgoingGradient, host: config.gradientHost)
        } else {
            bubbleGradientView.isHidden = true
            bubbleGradientView.detach()
            bubbleFillLayer.isHidden = false
        }

        traitCollection.performAsCurrent {
            bubbleFillLayer.fillColor = fillColor.cgColor
            if let strokeColor {
                bubbleStrokeLayer.strokeColor = strokeColor.cgColor
                let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
                bubbleStrokeLayer.lineWidth = (1 / scale) + DiguesMetrics.Bubble.strokeExtraWidth
                bubbleStrokeLayer.isHidden = false
            } else {
                bubbleStrokeLayer.isHidden = true
            }
            ticksLayer.strokeColor = checkColor.cgColor
        }
        iconView.tintColor = secondaryColor
        textLabel.textColor = secondaryColor
        timeLabel.textColor = secondaryColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }

        let effectiveTraits = Self.effectiveTraits(base: traitCollection, appearance: config.appearance)
        let layout = Self.computeLayout(
            for: config.group, width: width, regularWidth: config.regularWidth,
            appearance: config.appearance, traits: effectiveTraits)

        let bubbleX: CGFloat =
            config.group.isOutgoing
            ? max(Self.horizontalRowInset, width - Self.horizontalRowInset - layout.bubbleSize.width)
            : Self.horizontalRowInset
        let bubbleRect = CGRect(
            x: bubbleX, y: Self.verticalRowInset, width: layout.bubbleSize.width, height: layout.bubbleSize.height)
        bubbleContainer.frame = bubbleRect

        let shapePath = UIBezierPath(roundedRect: bubbleContainer.bounds, cornerRadius: Self.cornerRadius).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubbleFillLayer.frame = bubbleContainer.bounds
        bubbleFillLayer.path = shapePath
        bubbleGradientView.frame = bubbleContainer.bounds
        bubbleGradientMaskLayer.frame = bubbleContainer.bounds
        bubbleGradientMaskLayer.path = shapePath
        bubbleStrokeLayer.frame = bubbleContainer.bounds
        bubbleStrokeLayer.path = shapePath
        CATransaction.commit()
        if !bubbleGradientView.isHidden {
            bubbleGradientView.updatePoints()
        }

        iconView.frame = layout.iconFrame
        textLabel.frame = layout.textFrame
        timeLabel.frame = layout.timeFrame

        if let ticksFrame = layout.ticksFrame, let delivery = Self.deliveryStatus(for: config.group) {
            ticksLayer.isHidden = false
            ticksLayer.frame = ticksFrame
            ticksLayer.lineWidth = 1.05
            ticksLayer.path = Self.ticksPath(in: ticksLayer.bounds, isRead: delivery == .read).cgPath
        } else {
            ticksLayer.isHidden = true
            ticksLayer.path = nil
        }
    }

    // MARK: - Context menu (P9)

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        let title = config.group.menuTitle()
        let onDelete = config.onDelete
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            let deleteAction = UIAction(
                title: String(localized: "Delete for Me"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                onDelete()
            }
            return UIMenu(title: title, children: [deleteAction])
        }
    }

    // MARK: - Static measurement & layout

    static func height(
        for group: DisappearedMarkerGroup, width: CGFloat, regularWidth: Bool,
        appearance: MessageAppearance, traits: UITraitCollection, scale: CGFloat
    ) -> CGFloat {
        let effectiveTraits = Self.effectiveTraits(base: traits, appearance: appearance)
        let layout = computeLayout(
            for: group, width: width, regularWidth: regularWidth, appearance: appearance, traits: effectiveTraits)
        let raw = layout.bubbleSize.height + (verticalRowInset * 2)
        let safeScale = max(scale, 1)
        return max(1, (raw * safeScale).rounded(.up) / safeScale)
    }

    private struct Layout {
        let bubbleSize: CGSize
        let iconFrame: CGRect
        let textFrame: CGRect
        let timeFrame: CGRect
        let ticksFrame: CGRect?
    }

    private static func computeLayout(
        for group: DisappearedMarkerGroup, width: CGFloat, regularWidth: Bool,
        appearance: MessageAppearance, traits: UITraitCollection
    ) -> Layout {
        let availableWidth = max(DiguesMetrics.Bubble.minWidth, width - horizontalRowInset * 2)
        let maxBubbleWidth = max(
            DiguesMetrics.Bubble.minWidth,
            min(availableWidth, floor(width * (regularWidth ? 0.65 : 0.81))))

        let bodyFont = bodyFont(for: traits)
        let timeFont = timestampFont(for: traits)
        let iconSide = ceil(iconPointSize(for: traits) + 2)

        let timeString = formattedClock(group.sentDate) as NSString
        let timeSize = timeString.size(withAttributes: [.font: timeFont])
        let timeWidth = ceil(timeSize.width)
        let timeHeight = ceil(timeSize.height)

        let hasTicks = deliveryStatus(for: group) != nil
        let metaWidth = timeWidth + (hasTicks ? (timeTicksSpacing + ticksWidth) : 0)

        let innerHorizontal = bubbleHorizontalPadding * 2
        let textMaxSingleLine = max(
            40, maxBubbleWidth - innerHorizontal - iconSide - iconTextSpacing - textMetaSpacing - metaWidth)

        let textAttr: [NSAttributedString.Key: Any] = [.font: bodyFont]
        let nsText = group.bubbleText as NSString
        let singleLineSize = nsText.size(withAttributes: textAttr)

        let textRect: CGRect
        let bubbleWidth: CGFloat
        let bubbleHeight: CGFloat
        let iconFrame: CGRect
        let timeFrame: CGRect
        let ticksFrame: CGRect?

        if ceil(singleLineSize.width) <= textMaxSingleLine {
            // Single-line compact bubble (~38-40 pt at default Dynamic Type).
            let textW = ceil(singleLineSize.width)
            let textH = ceil(max(singleLineSize.height, bodyFont.lineHeight))
            let contentH = max(iconSide, textH, timeHeight)
            bubbleHeight = max(DiguesMetrics.Bubble.minHeight, bubbleTopPadding + contentH + bubbleBottomPadding)
            bubbleWidth = min(
                maxBubbleWidth,
                innerHorizontal + iconSide + iconTextSpacing + textW + textMetaSpacing + metaWidth)

            let midY = bubbleHeight / 2
            iconFrame = CGRect(x: bubbleHorizontalPadding, y: floor(midY - iconSide / 2), width: iconSide, height: iconSide)
            let textX = iconFrame.maxX + iconTextSpacing
            textRect = CGRect(x: textX, y: floor(midY - textH / 2), width: textW, height: textH)
            let metaStartX = bubbleWidth - bubbleHorizontalPadding - metaWidth
            timeFrame = CGRect(x: metaStartX, y: floor(midY - timeHeight / 2) + 0.5, width: timeWidth, height: timeHeight)
            if hasTicks {
                ticksFrame = CGRect(
                    x: timeFrame.maxX + timeTicksSpacing,
                    y: floor(midY - ticksHeight / 2),
                    width: ticksWidth,
                    height: ticksHeight)
            } else {
                ticksFrame = nil
            }
        } else {
            // Multi-line fallback for long translations or large Dynamic Type sizes.
            let textMaxMultiLine = max(40, maxBubbleWidth - innerHorizontal - iconSide - iconTextSpacing)
            let measured = nsText.boundingRect(
                with: CGSize(width: textMaxMultiLine, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: textAttr,
                context: nil)
            let textW = ceil(measured.width)
            let textH = ceil(measured.height)
            let topContentW = iconSide + iconTextSpacing + textW
            let contentW = max(topContentW, metaWidth)
            bubbleWidth = min(maxBubbleWidth, innerHorizontal + contentW)
            let metaRowTop = bubbleTopPadding + max(iconSide, textH) + 3
            bubbleHeight = max(DiguesMetrics.Bubble.minHeight, metaRowTop + timeHeight + bubbleBottomPadding)

            iconFrame = CGRect(
                x: bubbleHorizontalPadding,
                y: bubbleTopPadding + max(0, floor((bodyFont.lineHeight - iconSide) / 2)),
                width: iconSide,
                height: iconSide)
            textRect = CGRect(
                x: iconFrame.maxX + iconTextSpacing,
                y: bubbleTopPadding,
                width: textW,
                height: textH)
            let metaStartX = bubbleWidth - bubbleHorizontalPadding - metaWidth
            timeFrame = CGRect(x: metaStartX, y: metaRowTop, width: timeWidth, height: timeHeight)
            if hasTicks {
                ticksFrame = CGRect(
                    x: timeFrame.maxX + timeTicksSpacing,
                    y: metaRowTop + floor((timeHeight - ticksHeight) / 2),
                    width: ticksWidth,
                    height: ticksHeight)
            } else {
                ticksFrame = nil
            }
        }

        return Layout(
            bubbleSize: CGSize(width: bubbleWidth, height: bubbleHeight),
            iconFrame: iconFrame,
            textFrame: textRect,
            timeFrame: timeFrame,
            ticksFrame: ticksFrame)
    }

    private static func deliveryStatus(for group: DisappearedMarkerGroup) -> MessageDeliveryStatus? {
        guard group.isOutgoing, let status = MessageDeliveryStatus(coreState: group.deliveryState) else { return nil }
        switch status {
        case .sent, .delivered, .read: return status
        case .sending, .failed: return nil
        }
    }

    private static func ticksPath(in rect: CGRect, isRead: Bool) -> UIBezierPath {
        let path = UIBezierPath()
        let sx = rect.width / 17.0
        let sy = rect.height / 9.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        // Single check (or first check of read pair).
        let xOffset: CGFloat = isRead ? 0 : 4
        path.move(to: pt(1.5 + xOffset, 5.2))
        path.addLine(to: pt(4.6 + xOffset, 8.2))
        path.addLine(to: pt(10.5 + xOffset, 1.3))
        if isRead {
            path.move(to: pt(7.2, 5.8))
            path.addLine(to: pt(9.8, 8.2))
            path.addLine(to: pt(15.7, 1.3))
        }
        return path
    }

    private static func effectiveTraits(base: UITraitCollection, appearance: MessageAppearance) -> UITraitCollection {
        guard let override = appearance.textSize else { return base }
        return UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(override))
    }

    private static func bodyFont(for traits: UITraitCollection) -> UIFont {
        let size = DiguesTypography.scaled(DiguesTypography.defaultBaseSize - 1, compatibleWith: traits)
        let base = UIFont.systemFont(ofSize: size, weight: .regular)
        if let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return UIFont.italicSystemFont(ofSize: size)
    }

    private static func timestampFont(for traits: UITraitCollection) -> UIFont {
        let baseSize = DiguesTypography.bubbleTimestampSize(base: DiguesTypography.defaultBaseSize)
        let size = DiguesTypography.scaled(baseSize, compatibleWith: traits)
        return UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }

    private static func iconPointSize(for traits: UITraitCollection) -> CGFloat {
        DiguesTypography.scaled(16, compatibleWith: traits)
    }

    private static func formattedClock(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }
}
