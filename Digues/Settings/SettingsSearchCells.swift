// Adapted from Telegram for iOS (GPL-2.0-or-later), see NOTICE

import SwiftUI
import UIKit

/// Native `.insetGrouped` Settings Search row cell used for both Recent and Search Results:
/// 30x30pt squircle icon badge (or reserved icon slot for grouped consecutive results),
/// 17pt title, optional 13pt muted breadcrumb subtitle, native disclosure chevron,
/// and theme-matched card/highlight backgrounds.
final class SettingsSearchRowCell: UITableViewCell {
    static let reuseId = "SettingsSearchRowCell"

    private static var emptyIconCache: [CGFloat: UIImage] = [:]

    private var currentTheme: DiguesTheme?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        automaticallyUpdatesBackgroundConfiguration = false
        accessoryType = .disclosureIndicator
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(style:reuseIdentifier:)") }

    func configure(item: SettingsSearchItem, showIcon: Bool, theme: DiguesTheme) {
        currentTheme = theme
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let subtitle = item.formattedBreadcrumbs(isRTL: isRTL)

        var config = UIListContentConfiguration.subtitleCell()
        config.text = item.title
        config.textProperties.font = DiguesSystemFont.uiFont(
            size: DiguesTypography.scaled(17, compatibleWith: traitCollection), weight: .regular)
        config.textProperties.color = UIColor(theme.list.primaryText)
        config.textProperties.numberOfLines = 2
        config.textProperties.lineBreakMode = .byTruncatingTail

        if !subtitle.isEmpty {
            config.secondaryText = subtitle
            config.secondaryTextProperties.font = DiguesSystemFont.uiFont(
                size: DiguesTypography.scaled(13, compatibleWith: traitCollection), weight: .regular)
            config.secondaryTextProperties.color = UIColor(theme.list.secondaryText)
            config.secondaryTextProperties.numberOfLines = 1
            config.secondaryTextProperties.lineBreakMode = .byTruncatingTail
            config.textToSecondaryTextVerticalPadding = 2
        }

        let iconSize = DiguesMetrics.List.settingsIconSize
        let scale = traitCollection.displayScale
        config.image =
            showIcon
            ? SettingsSearchIconCache.image(for: item.icon, scale: scale)
            : Self.emptyIconImage(scale: scale)
        config.imageProperties.maximumSize = CGSize(width: iconSize, height: iconSize)
        config.imageProperties.reservedLayoutSize = CGSize(width: iconSize, height: iconSize)
        config.imageToTextPadding = 12
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 11, leading: 16, bottom: 11, trailing: 12)
        contentConfiguration = config

        accessibilityLabel = subtitle.isEmpty ? item.title : "\(item.title), \(subtitle)"
        setNeedsUpdateConfiguration()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        guard let theme = currentTheme else { return }
        var background = UIBackgroundConfiguration.listCell()
        background.backgroundColor =
            (state.isHighlighted || state.isSelected)
            ? UIColor(theme.list.highlightedBackground)
            : UIColor(theme.list.blockCardBackground)
        backgroundConfiguration = background
    }

    private static func emptyIconImage(scale: CGFloat) -> UIImage {
        let effectiveScale = max(1, scale)
        if let cached = emptyIconCache[effectiveScale] { return cached }
        let size = DiguesMetrics.List.settingsIconSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = effectiveScale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { _ in }
        emptyIconCache[effectiveScale] = image
        return image
    }
}

/// Native `.insetGrouped` section header for recent Settings searches:
/// `Recent` on the leading edge and accent-tinted `Clear` button (>= 44pt hit target) on the trailing edge.
final class SettingsSearchRecentHeaderView: UITableViewHeaderFooterView {
    static let reuseId = "SettingsSearchRecentHeaderView"

    var onClear: (() -> Void)?

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 1
        label.accessibilityTraits = .header
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }()

    private let clearButton: UIButton = {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.contentHorizontalAlignment = .trailing
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }()

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        contentView.addSubview(titleLabel)
        contentView.addSubview(clearButton)
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)

        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 12),
            titleLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),

            clearButton.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            clearButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),
            clearButton.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
            clearButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            clearButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            clearButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(reuseIdentifier:)") }

    func configure(theme: DiguesTheme, onClear: @escaping () -> Void) {
        self.onClear = onClear
        let headerFont = DiguesSystemFont.uiFont(
            size: DiguesTypography.scaled(15, compatibleWith: traitCollection), weight: .semibold)
        let clearFont = DiguesSystemFont.uiFont(
            size: DiguesTypography.scaled(15, compatibleWith: traitCollection), weight: .regular)
        let accentColor = UIColor(theme.accent)

        titleLabel.font = headerFont
        titleLabel.text = String(localized: "Recent")
        titleLabel.textColor = UIColor(theme.list.sectionHeaderText)

        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 18, leading: 0, bottom: 8, trailing: 0)
        buttonConfig.baseForegroundColor = accentColor
        buttonConfig.attributedTitle = AttributedString(
            String(localized: "Clear"),
            attributes: AttributeContainer([.font: clearFont])
        )
        clearButton.configuration = buttonConfig
        clearButton.tintColor = accentColor

        backgroundConfiguration = .clear()
    }

    @objc private func clearTapped() {
        onClear?()
    }
}
