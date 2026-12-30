// Adapted from Signal-iOS (AGPL-3.0-only), see NOTICE
import UIKit

/// Tracks live `ViewportGradientView` instances in a scroll viewport and re-maps their gradient slices on scroll or layout.
@MainActor
final class ViewportGradientHost {
    weak var referenceView: UIView?
    private let views = NSHashTable<ViewportGradientView>.weakObjects()

    func register(_ view: ViewportGradientView) {
        views.add(view)
    }

    func unregister(_ view: ViewportGradientView) {
        views.remove(view)
    }

    func updateAll() {
        for view in views.allObjects {
            view.updatePoints()
        }
    }
}

/// Pure UIKit view painting a viewport-anchored slice of a `BubbleGradient` via `CAGradientLayer`.
@MainActor
final class ViewportGradientView: UIView {
    override class var layerClass: AnyClass {
        CAGradientLayer.self
    }

    private var gradientLayer: CAGradientLayer? {
        layer as? CAGradientLayer
    }

    private var currentGradient: BubbleGradient?
    private weak var host: ViewportGradientHost?
    private var lastStart: CGPoint = .zero
    private var lastEnd: CGPoint = .zero
    private var hasAppliedPoints = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ gradient: BubbleGradient, host: ViewportGradientHost?) {
        if currentGradient != gradient {
            currentGradient = gradient
            hasAppliedPoints = false
            if let gradientLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                gradientLayer.colors = [Self.cgColor(gradient.from), Self.cgColor(gradient.to)]
                gradientLayer.locations = [0, 1]
                CATransaction.commit()
            }
        }

        if self.host !== host {
            self.host?.unregister(self)
            self.host = host
            host?.register(self)
        }

        updatePoints()
    }

    func detach() {
        host?.unregister(self)
        host = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            host?.register(self)
            updatePoints()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updatePoints()
    }

    func updatePoints() {
        guard let gradient = currentGradient, let gradientLayer else { return }
        let unit = gradient.unitPoints(circle: false)
        let points: (start: CGPoint, end: CGPoint)
        if let ref = host?.referenceView,
            let win = window,
            ref.window === win,
            bounds.width > 0, bounds.height > 0,
            ref.bounds.width > 0, ref.bounds.height > 0
        {
            let referenceInLocal = convert(ref.bounds, from: ref)
            points = BubbleGradient.localPoints(unit, reference: referenceInLocal, bounds: bounds)
        } else {
            points = unit
        }

        let epsilon: CGFloat = 0.0005
        if hasAppliedPoints,
            abs(points.start.x - lastStart.x) < epsilon,
            abs(points.start.y - lastStart.y) < epsilon,
            abs(points.end.x - lastEnd.x) < epsilon,
            abs(points.end.y - lastEnd.y) < epsilon
        {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.startPoint = points.start
        gradientLayer.endPoint = points.end
        CATransaction.commit()

        lastStart = points.start
        lastEnd = points.end
        hasAppliedPoints = true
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
