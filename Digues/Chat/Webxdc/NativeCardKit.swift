import SwiftUI
import UIKit

/// Resolved color palette for pure UIKit native WebXDC cards (`A1` hairline style).
struct NativeCardPalette: Equatable {
    let primaryText: UIColor
    let secondaryText: UIColor
    let accent: UIColor
    let destructive: UIColor
    let positive: UIColor
    let hairline: UIColor
    let codeFill: UIColor
    let pressHighlight: UIColor
    let serviceStripFill: UIColor
    let isDark: Bool

    static func incoming(theme: DiguesTheme) -> NativeCardPalette {
        let isDark = theme.isDark
        return NativeCardPalette(
            primaryText: UIColor(theme.bubbles.incomingText),
            secondaryText: UIColor(theme.bubbles.incomingSecondaryText),
            accent: UIColor(theme.bubbles.incomingAccentText),
            destructive: isDark
                ? UIColor(red: 1.0, green: 0.35, blue: 0.32, alpha: 1)
                : UIColor(red: 0.85, green: 0.18, blue: 0.13, alpha: 1),
            positive: isDark ? .systemGreen : UIColor(red: 0.14, green: 0.54, blue: 0.24, alpha: 1),
            hairline: isDark
                ? UIColor.white.withAlphaComponent(0.14)
                : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.18),
            codeFill: isDark
                ? UIColor.white.withAlphaComponent(0.06)
                : UIColor.black.withAlphaComponent(0.045),
            pressHighlight: isDark
                ? UIColor.white.withAlphaComponent(0.08)
                : UIColor.black.withAlphaComponent(0.06),
            serviceStripFill: isDark
                ? UIColor.white.withAlphaComponent(0.09)
                : UIColor(red: 118 / 255, green: 118 / 255, blue: 128 / 255, alpha: 0.11),
            isDark: isDark
        )
    }
}

/// Semantic role for one edge-to-edge hairline action in a native WebXDC card.
enum NativeCardActionRole: Equatable {
    case primary
    case `default`
    case destructive
    case muted
}

/// One actionable button inside a `NativeCardActionGridView`.
struct NativeCardAction {
    let id: String
    let title: String
    let subtitle: String?
    let role: NativeCardActionRole
    let isEnabled: Bool
    let handler: () -> Void

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        role: NativeCardActionRole = .default,
        isEnabled: Bool = true,
        handler: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.role = role
        self.isEnabled = isEnabled
        self.handler = handler
    }
}

/// Visual layout for one row inside `NativeHairlineCardUIView`.
enum NativeCardActionRowStyle: Equatable {
    case buttons
    case list
    case inputPrompt
}

/// One row of 1 or 2 side-by-side hairline actions, an option-list row, or a composer-style input prompt.
struct NativeCardActionRow {
    let actions: [NativeCardAction]
    let style: NativeCardActionRowStyle

    init(_ actions: [NativeCardAction], style: NativeCardActionRowStyle = .buttons) {
        self.actions = actions
        self.style = style
    }
}

/// Resolved / terminal outcome displayed at the bottom of a compact card (no timestamp).
struct NativeCardOutcome: Equatable {
    enum Tone: Equatable {
        case positive
        case destructive
        case neutral
    }

    let symbolName: String
    let text: String
    let tone: Tone
    let showsDisclosure: Bool

    init(symbolName: String, text: String, tone: Tone, showsDisclosure: Bool = false) {
        self.symbolName = symbolName
        self.text = text
        self.tone = tone
        self.showsDisclosure = showsDisclosure
    }
}

/// Model passed to `NativeHairlineCardUIView`.
struct NativeHairlineCardModel {
    let title: String?
    let body: String?
    let codePreview: String?
    let onTapCodePreview: (() -> Void)?
    let metadata: String?
    let errorText: String?
    let outcome: NativeCardOutcome?
    let onTapCard: (() -> Void)?
    let actionRows: [NativeCardActionRow]
    let prefersFullWidth: Bool

    init(
        title: String? = nil,
        body: String? = nil,
        codePreview: String? = nil,
        onTapCodePreview: (() -> Void)? = nil,
        metadata: String? = nil,
        errorText: String? = nil,
        outcome: NativeCardOutcome? = nil,
        onTapCard: (() -> Void)? = nil,
        actionRows: [NativeCardActionRow] = [],
        prefersFullWidth: Bool = false
    ) {
        self.title = title
        self.body = body
        self.codePreview = codePreview
        self.onTapCodePreview = onTapCodePreview
        self.metadata = metadata
        self.errorText = errorText
        self.outcome = outcome
        self.onTapCard = onTapCard
        self.actionRows = actionRows
        self.prefersFullWidth = prefersFullWidth
    }
}

// MARK: - Pure UIKit Hairline Action Button

private final class NativeHairlineButton: UIControl {
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let stack = UIStackView()
    private var handler: (() -> Void)?
    private var highlightColor: UIColor = .clear

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? highlightColor : .clear
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 2
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(titleLabel)

        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 9),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(
        action: NativeCardAction,
        palette: NativeCardPalette,
        traits: UITraitCollection,
        onInteraction: (() -> Void)? = nil
    ) {
        self.handler = {
            onInteraction?()
            action.handler()
        }
        self.highlightColor = palette.pressHighlight
        self.isEnabled = action.isEnabled

        let font: UIFont
        let color: UIColor
        switch action.role {
        case .primary:
            font = Self.titleFont(role: .primary, traits: traits)
            color = palette.accent
        case .default:
            font = Self.titleFont(role: .default, traits: traits)
            color = palette.primaryText
        case .destructive:
            font = Self.titleFont(role: .destructive, traits: traits)
            color = palette.destructive
        case .muted:
            font = Self.titleFont(role: .muted, traits: traits)
            color = palette.secondaryText
        }

        titleLabel.font = font
        titleLabel.text = action.title
        titleLabel.textColor = action.isEnabled ? color : color.withAlphaComponent(0.4)

        if let sub = action.subtitle, !sub.isEmpty {
            subtitleLabel.isHidden = false
            subtitleLabel.font = Self.subtitleFont(traits: traits)
            subtitleLabel.text = sub
            subtitleLabel.textColor = palette.secondaryText
        } else {
            subtitleLabel.isHidden = true
            subtitleLabel.text = nil
        }

        accessibilityLabel = action.subtitle.map { "\(action.title), \($0)" } ?? action.title
        accessibilityTraits = action.isEnabled ? .button : [.button, .notEnabled]
    }

    @objc private func handleTap() {
        DiguesHaptics.tap()
        handler?()
    }

    static func titleFont(role: NativeCardActionRole, traits: UITraitCollection) -> UIFont {
        switch role {
        case .primary:
            UIFontMetrics(forTextStyle: .callout).scaledFont(
                for: .systemFont(ofSize: 15, weight: .semibold), compatibleWith: traits)
        case .default, .destructive:
            UIFontMetrics(forTextStyle: .callout).scaledFont(
                for: .systemFont(ofSize: 15, weight: .medium), compatibleWith: traits)
        case .muted:
            UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .systemFont(ofSize: 14, weight: .regular), compatibleWith: traits)
        }
    }

    static func subtitleFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: 12, weight: .regular), compatibleWith: traits)
    }
}

// MARK: - Left-Aligned Option List Row (Opus A1)

private final class NativeOptionListButton: UIControl {
    static let leadingInset: CGFloat = 16
    static let trailingInset: CGFloat = 16
    static let circleSize: CGFloat = 22
    static let circleGap: CGFloat = 12
    static let textLeadingInset: CGFloat = leadingInset + circleSize + circleGap  // 50 pt
    static let topInset: CGFloat = 11
    static let bottomInset: CGFloat = 12

    private let circleView = UIImageView()
    private let textStack = UIStackView()
    private let titleLabel = UILabel()
    private let descriptionLabel = UILabel()
    private var handler: (() -> Void)?
    private var onInteraction: (() -> Void)?
    private var highlightColor: UIColor = .clear
    private var selectedTint: UIColor = .systemBlue

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? highlightColor : .clear
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button

        circleView.contentMode = .scaleAspectFit
        circleView.isUserInteractionEnabled = false
        circleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(circleView)

        textStack.axis = .vertical
        textStack.alignment = .fill
        textStack.spacing = 2
        textStack.isUserInteractionEnabled = false
        textStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textStack)

        titleLabel.textAlignment = .natural
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(titleLabel)

        descriptionLabel.textAlignment = .natural
        descriptionLabel.numberOfLines = 0
        descriptionLabel.lineBreakMode = .byWordWrapping
        descriptionLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(descriptionLabel)

        let bottomConstraint = textStack.bottomAnchor.constraint(
            equalTo: bottomAnchor, constant: -Self.bottomInset)
        bottomConstraint.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            circleView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leadingInset),
            circleView.topAnchor.constraint(equalTo: topAnchor, constant: Self.topInset),
            circleView.widthAnchor.constraint(equalToConstant: Self.circleSize),
            circleView.heightAnchor.constraint(equalToConstant: Self.circleSize),

            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textLeadingInset),
            textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailingInset),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: Self.topInset),
            bottomConstraint,
            heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
        ])

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(
        action: NativeCardAction,
        palette: NativeCardPalette,
        traits: UITraitCollection,
        onInteraction: (() -> Void)? = nil
    ) {
        self.handler = action.handler
        self.onInteraction = onInteraction
        self.highlightColor = palette.pressHighlight
        self.selectedTint = palette.accent
        self.isEnabled = action.isEnabled

        let circleCfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .light)
        circleView.image = UIImage(systemName: "circle", withConfiguration: circleCfg)
        circleView.tintColor = palette.secondaryText.withAlphaComponent(action.isEnabled ? 0.55 : 0.28)

        let titleColor: UIColor = action.role == .destructive ? palette.destructive : palette.primaryText
        titleLabel.font = Self.titleFont(traits: traits)
        titleLabel.text = action.title
        titleLabel.textColor = action.isEnabled ? titleColor : titleColor.withAlphaComponent(0.4)

        if let sub = action.subtitle, !sub.isEmpty {
            descriptionLabel.isHidden = false
            descriptionLabel.font = Self.descriptionFont(traits: traits)
            descriptionLabel.text = sub
            descriptionLabel.textColor = palette.secondaryText
        } else {
            descriptionLabel.isHidden = true
            descriptionLabel.text = nil
        }

        accessibilityLabel = action.subtitle.map { "\(action.title), \($0)" } ?? action.title
        accessibilityTraits = action.isEnabled ? .button : [.button, .notEnabled]
    }

    @objc private func handleTap() {
        onInteraction?()
        DiguesHaptics.tap()
        isEnabled = false
        let checkCfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        circleView.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: checkCfg)
        circleView.tintColor = selectedTint

        let actionHandler = handler
        if UIAccessibility.isReduceMotionEnabled {
            actionHandler?()
            return
        }
        // Keep the committed tap alive even if an unrelated store update rebuilds the button during the 110 ms feedback.
        Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            actionHandler?()
        }
    }

    static func titleFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .callout).scaledFont(
            for: .systemFont(ofSize: 15.5, weight: .semibold), compatibleWith: traits)
    }

    static func descriptionFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.5, weight: .regular), compatibleWith: traits)
    }
}

// MARK: - Composer-Style Input Prompt Row (Opus A1)

private final class NativeCardInputPromptControl: UIControl {
    static let height: CGFloat = 40

    private let iconView = UIImageView()
    private let label = UILabel()
    private var handler: (() -> Void)?
    private var normalFill: UIColor = .clear
    private var highlightFill: UIColor = .clear

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? highlightFill : normalFill
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button

        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        iconView.image = UIImage(systemName: "pencil", withConfiguration: cfg)
        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.height),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: 0, dy: dy).contains(point)
    }

    func configure(
        action: NativeCardAction,
        palette: NativeCardPalette,
        traits: UITraitCollection,
        onInteraction: (() -> Void)? = nil
    ) {
        self.handler = {
            onInteraction?()
            action.handler()
        }
        self.normalFill = palette.codeFill
        self.highlightFill = palette.pressHighlight
        self.isEnabled = action.isEnabled
        backgroundColor = normalFill

        iconView.tintColor = palette.secondaryText.withAlphaComponent(action.isEnabled ? 0.85 : 0.4)
        label.font = Self.labelFont(traits: traits)
        label.text = action.title
        label.textColor = palette.secondaryText.withAlphaComponent(action.isEnabled ? 1.0 : 0.4)
        accessibilityLabel = action.title
        accessibilityTraits = action.isEnabled ? .button : [.button, .notEnabled]
    }

    static func labelFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .regular), compatibleWith: traits)
    }

    static func measuredHeight(traits: UITraitCollection) -> CGFloat {
        max(44, ceil(labelFont(traits: traits).lineHeight) + 16)
    }

    @objc private func handleTap() {
        DiguesHaptics.tap()
        handler?()
    }
}

// MARK: - 1-Line Monospace Command Preview Row

private final class NativeCardCodePreviewControl: UIControl {
    private let codeLabel = UILabel()
    private let chevronView = UIImageView()
    private var handler: (() -> Void)?
    private var normalFill: UIColor = .clear
    private var highlightFill: UIColor = .clear

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? highlightFill : normalFill
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button

        codeLabel.numberOfLines = 1
        codeLabel.lineBreakMode = .byTruncatingMiddle
        codeLabel.adjustsFontForContentSizeCategory = true
        codeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(codeLabel)

        let cfg = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        chevronView.image = UIImage(systemName: "chevron.forward", withConfiguration: cfg)
        chevronView.contentMode = .scaleAspectFit
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            codeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            codeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            codeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            chevronView.leadingAnchor.constraint(equalTo: codeLabel.trailingAnchor, constant: 8),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: 0, dy: dy).contains(point)
    }

    func configure(code: String, palette: NativeCardPalette, traits: UITraitCollection, onTap: @escaping () -> Void) {
        self.handler = onTap
        self.normalFill = palette.codeFill
        self.highlightFill = palette.pressHighlight
        backgroundColor = normalFill

        let singleLine =
            code
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        codeLabel.font = Self.font(traits: traits)
        codeLabel.text = singleLine
        codeLabel.textColor = palette.primaryText
        chevronView.tintColor = palette.secondaryText
        accessibilityLabel = String(localized: "Details")
        accessibilityValue = singleLine
    }

    @objc private func handleTap() {
        DiguesHaptics.tap()
        handler?()
    }

    static func font(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 12.5, weight: .regular), compatibleWith: traits)
    }
}

// MARK: - Unified Edge-to-Edge Hairline Card (UIKit)

/// Pure UIKit edge-to-edge hairline card (`A1` + `H1`: zero nested boxes, zero internal timestamp).
final class NativeHairlineCardUIView: UIView, UIGestureRecognizerDelegate {
    private let rootStack = UIStackView()
    private let bodyContainer = UIView()
    private let bodyStack = UIStackView()
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let codeRow = NativeCardCodePreviewControl()
    private let metaLabel = UILabel()
    private let errorLabel = UILabel()
    private let outcomeStack = UIStackView()
    private let outcomeIcon = UIImageView()
    private let outcomeLabel = UILabel()
    private let outcomeChevron = UIImageView()
    private let actionsStack = UIStackView()
    private let cardTapRecognizer = UITapGestureRecognizer()

    private var bodyTrailingToEdge: NSLayoutConstraint?
    private var bodyTrailingToChevron: NSLayoutConstraint?

    private var onTapCard: (() -> Void)?
    private var onInteraction: (() -> Void)?
    private var lastModel: NativeHairlineCardModel?
    private var lastPalette: NativeCardPalette?

    private static let bodyTopInset: CGFloat = 12
    private static let bodyBottomInset: CGFloat = 12
    private static let bodySideInset: CGFloat = 14
    private static let bodySpacing: CGFloat = 6

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        rootStack.axis = .vertical
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        bodyStack.axis = .vertical
        bodyStack.spacing = Self.bodySpacing
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(bodyStack)

        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true
        bodyStack.addArrangedSubview(titleLabel)

        bodyLabel.numberOfLines = 0
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyStack.addArrangedSubview(bodyLabel)

        bodyStack.addArrangedSubview(codeRow)

        metaLabel.numberOfLines = 2
        metaLabel.adjustsFontForContentSizeCategory = true
        bodyStack.addArrangedSubview(metaLabel)

        errorLabel.numberOfLines = 0
        errorLabel.adjustsFontForContentSizeCategory = true
        bodyStack.addArrangedSubview(errorLabel)

        outcomeStack.axis = .horizontal
        outcomeStack.alignment = .firstBaseline
        outcomeStack.spacing = 6
        outcomeIcon.contentMode = .scaleAspectFit
        outcomeIcon.setContentHuggingPriority(.required, for: .horizontal)
        outcomeIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        outcomeLabel.numberOfLines = 2
        outcomeLabel.adjustsFontForContentSizeCategory = true
        outcomeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        outcomeStack.addArrangedSubview(outcomeIcon)
        outcomeStack.addArrangedSubview(outcomeLabel)
        bodyStack.addArrangedSubview(outcomeStack)

        outcomeChevron.contentMode = .scaleAspectFit
        outcomeChevron.setContentHuggingPriority(.required, for: .horizontal)
        outcomeChevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        outcomeChevron.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(outcomeChevron)

        rootStack.addArrangedSubview(bodyContainer)

        actionsStack.axis = .vertical
        actionsStack.spacing = 0
        rootStack.addArrangedSubview(actionsStack)

        let toEdge = bodyStack.trailingAnchor.constraint(
            equalTo: bodyContainer.trailingAnchor, constant: -Self.bodySideInset)
        let toChevron = bodyStack.trailingAnchor.constraint(
            equalTo: outcomeChevron.leadingAnchor, constant: -10)
        bodyTrailingToEdge = toEdge
        bodyTrailingToChevron = toChevron

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: Self.bodySideInset),
            toEdge,
            bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: Self.bodyTopInset),
            bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -Self.bodyBottomInset),

            outcomeChevron.trailingAnchor.constraint(
                equalTo: bodyContainer.trailingAnchor, constant: -Self.bodySideInset),
            outcomeChevron.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
        ])

        cardTapRecognizer.addTarget(self, action: #selector(handleCardTap))
        cardTapRecognizer.cancelsTouchesInView = false
        cardTapRecognizer.delegate = self
        bodyContainer.addGestureRecognizer(cardTapRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === cardTapRecognizer {
            var current: UIView? = touch.view
            while let v = current, v !== bodyContainer {
                if v is UIControl { return false }
                current = v.superview
            }
        }
        return true
    }

    func configure(
        model: NativeHairlineCardModel,
        palette: NativeCardPalette,
        traits: UITraitCollection? = nil,
        onInteraction: (() -> Void)? = nil
    ) {
        lastModel = model
        lastPalette = palette
        self.onInteraction = onInteraction
        onTapCard = model.onTapCard
        cardTapRecognizer.isEnabled = model.onTapCard != nil
        bodyContainer.isAccessibilityElement = model.onTapCard != nil
        if model.onTapCard != nil {
            bodyContainer.accessibilityTraits = .button
            bodyContainer.accessibilityLabel = [model.title, model.outcome?.text].compactMap { $0 }.joined(
                separator: ", ")
        } else {
            bodyContainer.accessibilityTraits = .none
            bodyContainer.accessibilityLabel = nil
        }

        let traits = traits ?? traitCollection
        if let title = model.title, !title.isEmpty {
            titleLabel.isHidden = false
            titleLabel.font = Self.titleFont(traits: traits)
            titleLabel.text = title
            titleLabel.textColor = palette.primaryText
        } else {
            titleLabel.isHidden = true
            titleLabel.text = nil
        }

        if let body = model.body, !body.isEmpty {
            bodyLabel.isHidden = false
            bodyLabel.font = Self.bodyFont(traits: traits)
            bodyLabel.text = body
            bodyLabel.textColor = palette.primaryText
        } else {
            bodyLabel.isHidden = true
            bodyLabel.text = nil
        }

        if let code = model.codePreview, !code.isEmpty, let onTap = model.onTapCodePreview {
            codeRow.isHidden = false
            codeRow.configure(code: code, palette: palette, traits: traits) { [weak self] in
                self?.onInteraction?()
                onTap()
            }
        } else {
            codeRow.isHidden = true
        }

        if let metadata = model.metadata, !metadata.isEmpty {
            metaLabel.isHidden = false
            metaLabel.font = Self.metaFont(traits: traits)
            metaLabel.text = metadata
            metaLabel.textColor = palette.secondaryText
        } else {
            metaLabel.isHidden = true
            metaLabel.text = nil
        }

        if let error = model.errorText, !error.isEmpty {
            errorLabel.isHidden = false
            errorLabel.font = Self.metaFont(traits: traits)
            errorLabel.text = error
            errorLabel.textColor = palette.destructive
        } else {
            errorLabel.isHidden = true
            errorLabel.text = nil
        }

        if let outcome = model.outcome {
            outcomeStack.isHidden = false
            let symCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            outcomeIcon.image = UIImage(systemName: outcome.symbolName, withConfiguration: symCfg)
            switch outcome.tone {
            case .positive:
                outcomeIcon.tintColor = palette.positive
                outcomeLabel.textColor = palette.secondaryText
            case .destructive:
                outcomeIcon.tintColor = palette.destructive
                outcomeLabel.textColor = palette.destructive
            case .neutral:
                outcomeIcon.tintColor = palette.secondaryText
                outcomeLabel.textColor = palette.secondaryText
            }
            outcomeLabel.font = Self.outcomeFont(traits: traits)
            outcomeLabel.text = outcome.text

            if outcome.showsDisclosure {
                outcomeChevron.isHidden = false
                let chevCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                outcomeChevron.image = UIImage(systemName: "chevron.forward", withConfiguration: chevCfg)
                outcomeChevron.tintColor = palette.secondaryText
                bodyTrailingToEdge?.isActive = false
                bodyTrailingToChevron?.isActive = true
            } else {
                outcomeChevron.isHidden = true
                bodyTrailingToChevron?.isActive = false
                bodyTrailingToEdge?.isActive = true
            }
        } else {
            outcomeStack.isHidden = true
            outcomeChevron.isHidden = true
            bodyTrailingToChevron?.isActive = false
            bodyTrailingToEdge?.isActive = true
        }

        rebuildActions(model.actionRows, palette: palette, traits: traits)
    }

    private func rebuildActions(_ rows: [NativeCardActionRow], palette: NativeCardPalette, traits: UITraitCollection) {
        for sub in actionsStack.arrangedSubviews {
            actionsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        actionsStack.isHidden = rows.isEmpty
        guard !rows.isEmpty else { return }

        let hairlineThickness = 1.0 / max(1.0, traitCollection.displayScale)
        var previousStyle: NativeCardActionRowStyle?
        for row in rows where !row.actions.isEmpty {
            switch row.style {
            case .list:
                let sepWrap = UIView()
                sepWrap.backgroundColor = .clear
                let line = UIView()
                line.backgroundColor = palette.hairline
                line.translatesAutoresizingMaskIntoConstraints = false
                sepWrap.addSubview(line)
                let leadingInset: CGFloat = (previousStyle == .list) ? NativeOptionListButton.textLeadingInset : 0
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: leadingInset),
                    line.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor),
                    line.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                    line.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: hairlineThickness),
                ])
                actionsStack.addArrangedSubview(sepWrap)

                for action in row.actions {
                    let button = NativeOptionListButton()
                    button.configure(action: action, palette: palette, traits: traits, onInteraction: onInteraction)
                    actionsStack.addArrangedSubview(button)
                }

            case .inputPrompt:
                guard let action = row.actions.first else { continue }
                let wrap = UIView()
                wrap.backgroundColor = .clear
                let control = NativeCardInputPromptControl()
                control.translatesAutoresizingMaskIntoConstraints = false
                control.configure(action: action, palette: palette, traits: traits, onInteraction: onInteraction)
                wrap.addSubview(control)
                NSLayoutConstraint.activate([
                    control.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 12),
                    control.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -12),
                    control.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 4),
                    control.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -12),
                ])
                actionsStack.addArrangedSubview(wrap)

            case .buttons:
                let topLine = UIView()
                topLine.backgroundColor = palette.hairline
                topLine.translatesAutoresizingMaskIntoConstraints = false
                topLine.heightAnchor.constraint(equalToConstant: hairlineThickness).isActive = true
                actionsStack.addArrangedSubview(topLine)

                let rowStack = UIStackView()
                rowStack.axis = .horizontal
                rowStack.distribution = .fill
                rowStack.alignment = .fill
                rowStack.spacing = 0

                var buttons: [NativeHairlineButton] = []
                for (index, action) in row.actions.enumerated() {
                    if index > 0 {
                        let vLine = UIView()
                        vLine.backgroundColor = palette.hairline
                        vLine.translatesAutoresizingMaskIntoConstraints = false
                        vLine.widthAnchor.constraint(equalToConstant: hairlineThickness).isActive = true
                        rowStack.addArrangedSubview(vLine)
                    }
                    let button = NativeHairlineButton()
                    button.configure(action: action, palette: palette, traits: traits, onInteraction: onInteraction)
                    rowStack.addArrangedSubview(button)
                    buttons.append(button)
                }
                if buttons.count == 2 {
                    buttons[0].widthAnchor.constraint(equalTo: buttons[1].widthAnchor).isActive = true
                }
                actionsStack.addArrangedSubview(rowStack)
            }
            previousStyle = row.style
        }
    }

    @objc private func handleCardTap() {
        onInteraction?()
        DiguesHaptics.tap()
        onTapCard?()
    }

    static func preferredWidth(for model: NativeHairlineCardModel, maxWidth: CGFloat, traits: UITraitCollection) -> CGFloat {
        let clampedMax = max(120, maxWidth)
        if model.prefersFullWidth || model.codePreview != nil || model.body != nil {
            return clampedMax
        }
        let tFont = titleFont(traits: traits)
        let oFont = outcomeFont(traits: traits)
        let titleW =
            (model.title ?? "").isEmpty
            ? 0 : ceil(((model.title ?? "") as NSString).size(withAttributes: [.font: tFont]).width)
        let outcomeW =
            model.outcome.map {
                ceil(($0.text as NSString).size(withAttributes: [.font: oFont]).width) + 22
            } ?? 0
        let chevronExtra: CGFloat = model.outcome?.showsDisclosure == true ? 22 : 0
        var contentW = max(titleW, outcomeW) + chevronExtra + bodySideInset * 2
        for row in model.actionRows where row.style == .buttons && !row.actions.isEmpty {
            let cols = CGFloat(row.actions.count)
            let maxLabelW =
                row.actions.map { action -> CGFloat in
                    let f = NativeHairlineButton.titleFont(role: action.role, traits: traits)
                    return ceil((action.title as NSString).size(withAttributes: [.font: f]).width)
                }.max() ?? 0
            contentW = max(contentW, cols * (maxLabelW + 24) + (cols - 1))
        }
        let minCardWidth: CGFloat = model.actionRows.isEmpty ? 168 : 210
        return min(clampedMax, max(minCardWidth, contentW))
    }

    static func preferredHeight(
        for model: NativeHairlineCardModel, width: CGFloat, traits: UITraitCollection
    ) -> CGFloat {
        let chevronExtra: CGFloat = model.outcome?.showsDisclosure == true ? 20 : 0
        let innerW = max(60, width - bodySideInset * 2 - chevronExtra)
        var visibleBlocks = 0
        var bodyH: CGFloat = bodyTopInset + bodyBottomInset

        func addHeight(_ h: CGFloat) {
            if visibleBlocks > 0 { bodyH += bodySpacing }
            bodyH += h
            visibleBlocks += 1
        }

        if let title = model.title, !title.isEmpty {
            addHeight(measureText(title, font: titleFont(traits: traits), width: innerW, maxLines: 0))
        }
        if let body = model.body, !body.isEmpty {
            addHeight(measureText(body, font: bodyFont(traits: traits), width: innerW, maxLines: 0))
        }
        if let code = model.codePreview, !code.isEmpty {
            let lineH = ceil(NativeCardCodePreviewControl.font(traits: traits).lineHeight)
            addHeight(lineH + 16)
        }
        if let metadata = model.metadata, !metadata.isEmpty {
            addHeight(measureText(metadata, font: metaFont(traits: traits), width: innerW, maxLines: 2))
        }
        if let error = model.errorText, !error.isEmpty {
            addHeight(measureText(error, font: metaFont(traits: traits), width: innerW, maxLines: 0))
        }
        if let outcome = model.outcome {
            // `innerW` already subtracts `chevronExtra`; only reserve 20 pt for the outcome icon + spacing.
            let avail = max(60, innerW - 20)
            addHeight(max(18, measureText(outcome.text, font: outcomeFont(traits: traits), width: avail, maxLines: 2)))
        }

        var actionsH: CGFloat = 0
        for row in model.actionRows where !row.actions.isEmpty {
            switch row.style {
            case .list:
                let textW = max(
                    60, width - NativeOptionListButton.textLeadingInset - NativeOptionListButton.trailingInset)
                actionsH += 0.5
                for action in row.actions {
                    let tH = measureText(
                        action.title, font: NativeOptionListButton.titleFont(traits: traits),
                        width: textW, maxLines: 0)
                    let dH: CGFloat =
                        if let sub = action.subtitle, !sub.isEmpty {
                            2
                                + measureText(
                                    sub, font: NativeOptionListButton.descriptionFont(traits: traits),
                                    width: textW, maxLines: 0)
                        } else {
                            0
                        }
                    actionsH += max(
                        52, tH + dH + NativeOptionListButton.topInset + NativeOptionListButton.bottomInset)
                }

            case .inputPrompt:
                actionsH += 4 + NativeCardInputPromptControl.measuredHeight(traits: traits) + 12

            case .buttons:
                let cols = max(1, row.actions.count)
                let colW = max(60, (width - CGFloat(cols - 1)) / CGFloat(cols) - 20)
                let rowH =
                    row.actions.map { action -> CGFloat in
                        let tH = measureText(
                            action.title, font: NativeHairlineButton.titleFont(role: action.role, traits: traits),
                            width: colW, maxLines: 2)
                        let sH: CGFloat =
                            if let sub = action.subtitle, !sub.isEmpty {
                                2 + ceil(NativeHairlineButton.subtitleFont(traits: traits).lineHeight)
                            } else {
                                0
                            }
                        return max(44, tH + sH + 18)
                    }.max() ?? 44
                actionsH += 0.5 + rowH
            }
        }

        return ceil(bodyH + actionsH)
    }

    private static func measureText(_ text: String, font: UIFont, width: CGFloat, maxLines: Int) -> CGFloat {
        let maxH = maxLines > 0 ? ceil(font.lineHeight * CGFloat(maxLines)) + 2 : CGFloat.greatestFiniteMagnitude
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: maxH),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return ceil(rect.height)
    }

    static func titleFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .callout).scaledFont(
            for: .systemFont(ofSize: 16, weight: .semibold), compatibleWith: traits)
    }

    static func bodyFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .regular), compatibleWith: traits)
    }

    static func metaFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .regular), compatibleWith: traits)
    }

    static func outcomeFont(traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.5, weight: .medium), compatibleWith: traits)
    }
}

/// Thin SwiftUI host for `NativeHairlineCardUIView`.
struct NativeHairlineCardHost: View {
    let model: NativeHairlineCardModel
    let maxWidth: CGFloat

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let width = NativeHairlineCardUIView.preferredWidth(for: model, maxWidth: maxWidth, traits: traits)
        let height = NativeHairlineCardUIView.preferredHeight(for: model, width: width, traits: traits)
        let palette = NativeCardPalette.incoming(theme: theme)

        NativeHairlineCardRepresentable(
            model: model,
            palette: palette,
            traits: traits,
            onInteraction: { actions.lastBubbleActionAt = CACurrentMediaTime() }
        )
        .frame(width: width, height: height)
    }
}

private struct NativeHairlineCardRepresentable: UIViewRepresentable {
    let model: NativeHairlineCardModel
    let palette: NativeCardPalette
    let traits: UITraitCollection
    let onInteraction: () -> Void

    func makeUIView(context: Context) -> NativeHairlineCardUIView {
        let view = NativeHairlineCardUIView()
        view.configure(model: model, palette: palette, traits: traits, onInteraction: onInteraction)
        return view
    }

    func updateUIView(_ uiView: NativeHairlineCardUIView, context: Context) {
        uiView.configure(model: model, palette: palette, traits: traits, onInteraction: onInteraction)
    }
}

// MARK: - Command / Details Sheet (UIKit)

/// Pure UIKit sheet showing full monospace command / payload details with Copy.
final class NativeCardDetailSheetViewController: UIViewController {
    private let sheetTitle: String
    private let detailsText: String
    private let onDismiss: () -> Void

    init(title: String, details: String, onDismiss: @escaping () -> Void) {
        self.sheetTitle = title
        self.detailsText = details
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = sheetTitle
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.onDismiss() }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Copy"),
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                UIPasteboard.general.string = self.detailsText
                DiguesHaptics.tap()
            }
        )

        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .secondarySystemGroupedBackground
        textView.layer.cornerRadius = 12
        textView.layer.cornerCurve = .continuous
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        textView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 13.5, weight: .regular))
        textView.textColor = .label
        textView.text = detailsText
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }
}

struct NativeUIKitSheetPresenter<VC: UIViewController>: UIViewControllerRepresentable {
    let makeController: () -> VC

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: makeController())
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}
