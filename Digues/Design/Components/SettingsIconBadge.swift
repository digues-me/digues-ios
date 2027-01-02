import SwiftUI

/// Semantic color palette for `30x30pt` squircle Settings icons (spec §6.2).
public enum SettingsIconColor: Sendable, Hashable {
    case red
    case rose
    case orange
    case amber
    case sand
    case green
    case teal
    case sky
    case blue
    case indigo
    case purple
    case slate
    case gray

    public var color: Color {
        switch self {
        case .red: Color(hex: 0xE83A3A)
        case .rose: Color(hex: 0xE42968)
        case .orange: Color(hex: 0xDD6300)
        case .amber: Color(hex: 0xC57A00)
        case .sand: Color(hex: 0xA48352)
        case .green: Color(hex: 0x24A047)
        case .teal: Color(hex: 0x009B92)
        case .sky: Color(hex: 0x0095BE)
        case .blue: Color(hex: 0x007CEF)
        case .indigo: Color(hex: 0x5C62E5)
        case .purple: Color(hex: 0x9C56D8)
        case .slate: Color(hex: 0x6C7E90)
        case .gray: Color(hex: 0x7C7F84)
        }
    }
}

/// `30x30pt` continuous squircle (`8pt` radius) badge with a centered white SF Symbol (spec §6.2).
public struct SettingsIconBadge: View {
    private let systemName: String
    private let backgroundColor: Color
    private let size: CGFloat

    public init(
        systemName: String,
        color: SettingsIconColor,
        size: CGFloat = DiguesMetrics.List.settingsIconSize
    ) {
        self.systemName = systemName
        self.backgroundColor = color.color
        self.size = size
    }

    public init(
        systemName: String,
        background: Color,
        size: CGFloat = DiguesMetrics.List.settingsIconSize
    ) {
        self.systemName = systemName
        self.backgroundColor = background
        self.size = size
    }

    public var body: some View {
        let cornerRadius = size * (DiguesMetrics.List.settingsIconRadius / DiguesMetrics.List.settingsIconSize)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            shape
                .fill(backgroundColor)
                .overlay(
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(0.16), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                )

            // Each symbol fits the same box, so wide glyphs (a laptop, two gears) don't overflow the squircle.
            Image(systemName: systemName)
                .resizable()
                .fontWeight(.semibold)
                .scaledToFit()
                .frame(width: size * 0.62, height: size * 0.62)
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Previews

private struct SettingsIconBadgePreviewContent: View {
    @Environment(\.diguesTheme) private var theme

    private let items: [(String, String, SettingsIconColor)] = [
        ("bell.badge.fill", "Notifications", .red),
        ("hand.raised.fill", "Privacy & Security", .indigo),
        ("checkmark.shield.fill", "Encryption", .green),
        ("paintbrush.fill", "Appearance", .sky),
        ("folder.fill", "Chat Folders", .sand),
        ("laptopcomputer.and.iphone", "Devices", .orange),
        ("globe", "Language", .blue),
        ("bookmark.fill", "Saved Messages", .teal),
    ]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(spacing: 12) {
                    SettingsIconBadge(systemName: item.0, color: item.2)
                    Text(item.1)
                        .font(DiguesTypography.listRowTitle)
                        .foregroundStyle(theme.list.primaryText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.list.disclosureChevron)
                }
                .padding(.horizontal, 16)
                .frame(height: DiguesMetrics.List.rowMinHeight)

                if index < items.count - 1 {
                    DiguesHairline()
                        .padding(.leading, 58)
                }
            }
        }
        .background(
            theme.list.blockCardBackground,
            in: RoundedRectangle(cornerRadius: DiguesMetrics.List.insetGroupedCardRadius, style: .continuous)
        )
        .padding(DiguesMetrics.List.insetGroupedMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.list.blocksBackground)
    }
}

#Preview("Light") {
    SettingsIconBadgePreviewContent()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    SettingsIconBadgePreviewContent()
        .preferredColorScheme(.dark)
}
