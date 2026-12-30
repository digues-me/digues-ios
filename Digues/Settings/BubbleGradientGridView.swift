import UIKit

/// Pure UIKit 5x2 swatch grid for selecting preset bubble gradients in Appearance and Chat Theme settings.
@MainActor
final class BubbleGradientGridView: UIView {
    static let columns = 5
    static let rows = 2
    static let rowHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 4
    static let fixedHeight: CGFloat = CGFloat(rows) * rowHeight + CGFloat(rows - 1) * rowSpacing

    private var buttons: [GradientSwatchButton] = []
    private var options: [NewDesignAccentOption] = []
    private var selectedId: String?
    private var ringColor: UIColor = .label
    private var onSelect: ((NewDesignAccentOption) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = String(localized: "Gradients", comment: "Accent picker section header for bubble gradients")
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (self: BubbleGradientGridView, _) in
            self.refreshTraits()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.fixedHeight)
    }

    func configure(
        options: [NewDesignAccentOption],
        selectedId: String?,
        ringColor: UIColor,
        onSelect: @escaping (NewDesignAccentOption) -> Void
    ) {
        self.options = options
        self.selectedId = selectedId
        self.ringColor = ringColor
        self.onSelect = onSelect

        if buttons.count != options.count {
            for button in buttons {
                button.removeFromSuperview()
            }
            buttons = options.indices.map { index in
                let button = GradientSwatchButton()
                button.tag = index
                button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
                addSubview(button)
                return button
            }
            setNeedsLayout()
        }

        for (index, option) in options.enumerated() {
            buttons[index].configure(
                option: option,
                isSelected: option.id == selectedId,
                ringColor: ringColor
            )
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, !buttons.isEmpty else { return }
        let columnWidth = bounds.width / CGFloat(Self.columns)
        for (index, button) in buttons.enumerated() {
            let row = index / Self.columns
            let col = index % Self.columns
            let x = CGFloat(col) * columnWidth
            let y = CGFloat(row) * (Self.rowHeight + Self.rowSpacing)
            button.frame = CGRect(x: x, y: y, width: columnWidth, height: Self.rowHeight)
        }
    }

    private func refreshTraits() {
        for (index, option) in options.enumerated() where index < buttons.count {
            buttons[index].configure(
                option: option,
                isSelected: option.id == selectedId,
                ringColor: ringColor
            )
        }
    }

    @objc private func handleTap(_ sender: UIButton) {
        let index = sender.tag
        guard options.indices.contains(index) else { return }
        onSelect?(options[index])
    }
}

private final class GradientSwatchButton: UIButton {
    private static let swatchDiameter: CGFloat = 30
    private static let ringOuterDiameter: CGFloat = 38
    private static let ringLineWidth: CGFloat = 2
    private static let hairlineWidth: CGFloat = 1

    private let gradientLayer = CAGradientLayer()
    private let hairlineLayer = CAShapeLayer()
    private let ringLayer = CAShapeLayer()

    private var currentGradient: BubbleGradient?
    private var currentSelected = false

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let scale: CGFloat = isHighlighted ? 0.92 : 1.0
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIgnoresInvertColors = true

        gradientLayer.masksToBounds = true
        gradientLayer.locations = [0, 1]
        layer.addSublayer(gradientLayer)

        hairlineLayer.fillColor = UIColor.clear.cgColor
        hairlineLayer.lineWidth = Self.hairlineWidth
        layer.addSublayer(hairlineLayer)

        ringLayer.fillColor = UIColor.clear.cgColor
        ringLayer.lineWidth = Self.ringLineWidth
        ringLayer.opacity = 0
        layer.addSublayer(ringLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(option: NewDesignAccentOption, isSelected: Bool, ringColor: UIColor) {
        let gradient = option.gradient
        if currentGradient != gradient {
            currentGradient = gradient
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let gradient {
                gradientLayer.colors = [Self.cgColor(gradient.from), Self.cgColor(gradient.to)]
                let points = gradient.unitPoints(circle: true)
                gradientLayer.startPoint = points.start
                gradientLayer.endPoint = points.end
            } else {
                let solid = Self.cgColor(option.deep)
                gradientLayer.colors = [solid, solid]
            }
            CATransaction.commit()
        }

        traitCollection.performAsCurrent {
            hairlineLayer.strokeColor = UIColor.label.withAlphaComponent(0.12).cgColor
            ringLayer.strokeColor = ringColor.cgColor
        }

        if currentSelected != isSelected {
            currentSelected = isSelected
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ringLayer.opacity = isSelected ? 1 : 0
            CATransaction.commit()
        }

        accessibilityLabel = String(localized: option.name)
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        let swatchRect = CGRect(
            x: center.x - Self.swatchDiameter / 2,
            y: center.y - Self.swatchDiameter / 2,
            width: Self.swatchDiameter,
            height: Self.swatchDiameter
        )
        let ringRect = CGRect(
            x: center.x - Self.ringOuterDiameter / 2,
            y: center.y - Self.ringOuterDiameter / 2,
            width: Self.ringOuterDiameter,
            height: Self.ringOuterDiameter
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = swatchRect
        gradientLayer.cornerRadius = Self.swatchDiameter / 2

        hairlineLayer.frame = swatchRect
        let hairlineInset = Self.hairlineWidth / 2
        hairlineLayer.path =
            UIBezierPath(
                ovalIn: swatchRect.offsetBy(dx: -swatchRect.minX, dy: -swatchRect.minY).insetBy(
                    dx: hairlineInset, dy: hairlineInset)
            ).cgPath

        ringLayer.frame = ringRect
        let ringInset = Self.ringLineWidth / 2
        ringLayer.path =
            UIBezierPath(ovalIn: ringRect.offsetBy(dx: -ringRect.minX, dy: -ringRect.minY).insetBy(dx: ringInset, dy: ringInset))
            .cgPath
        CATransaction.commit()
    }

    private static func cgColor(_ hex: UInt32) -> CGColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        ).cgColor
    }
}
