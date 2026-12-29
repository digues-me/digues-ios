// Adapted from Telegram for iOS (GPL-2.0-or-later), see NOTICE

import SwiftUI
import UIKit

/// Activity indicator style for live chat header status.
enum ChatActivityIndicatorKind: Equatable, Sendable {
    case typing
    case recordingVoice
    case recordingVideo
    case choosing
    case uploading

    init?(presenceKind: PresenceKind) {
        switch presenceKind {
        case .typing: self = .typing
        case .recordingVoice: self = .recordingVoice
        case .recordingVideo: self = .recordingVideo
        case .choosingSticker, .choosingGif: self = .choosing
        case .uploading, .uploadingPhoto, .uploadingVideo, .uploadingFile: self = .uploading
        default: return nil
        }
    }

    var duration: CFTimeInterval {
        switch self {
        case .typing, .recordingVoice: 0.7
        case .recordingVideo: 0.9
        case .choosing: 2.0
        case .uploading: 1.75
        }
    }

    var usesEaseInEaseOut: Bool {
        switch self {
        case .typing, .recordingVoice, .choosing: false
        case .recordingVideo, .uploading: true
        }
    }
}

/// Pure UIKit + CoreGraphics + CADisplayLink activity indicator for typing, recording and uploading states.
final class ChatActivityIndicatorUIView: UIView {
    static let indicatorSize = CGSize(width: 24, height: 16)

    var kind: ChatActivityIndicatorKind {
        didSet {
            guard kind != oldValue else { return }
            startTime = CACurrentMediaTime()
            setNeedsDisplay()
        }
    }

    var indicatorColor: UIColor {
        didSet { setNeedsDisplay() }
    }

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = CACurrentMediaTime()
    private var progress: CGFloat = 0

    @MainActor private final class DisplayLinkProxy: NSObject {
        weak var target: ChatActivityIndicatorUIView?
        init(target: ChatActivityIndicatorUIView) { self.target = target }
        @objc func tick(_ link: CADisplayLink) { target?.tick(link) }
    }

    init(kind: ChatActivityIndicatorKind, color: UIColor) {
        self.kind = kind
        self.indicatorColor = color
        super.init(frame: CGRect(origin: .zero, size: Self.indicatorSize))
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatActivityIndicatorUIView, _) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        displayLink?.invalidate()
    }

    override var intrinsicContentSize: CGSize { Self.indicatorSize }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startAnimation()
        } else {
            stopAnimation()
        }
    }

    private func startAnimation() {
        stopAnimation()
        if UIAccessibility.isReduceMotionEnabled {
            progress = 0.35
            setNeedsDisplay()
            return
        }
        startTime = CACurrentMediaTime()
        let link = CADisplayLink(target: DisplayLinkProxy(target: self), selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func tick(_ link: CADisplayLink) {
        let duration = kind.duration
        guard duration > 0 else { return }
        let elapsed = link.timestamp - startTime
        let raw = CGFloat(elapsed.truncatingRemainder(dividingBy: duration) / duration)
        progress = kind.usesEaseInEaseOut ? Self.easeInEaseOut(raw) : raw
        setNeedsDisplay()
    }

    /// Cubic ease-in-ease-out matching `CAMediaTimingFunctionName.easeInEaseOut` (0.42, 0, 0.58, 1).
    private static func easeInEaseOut(_ t: CGFloat) -> CGFloat {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    private static func interpolate(from: CGFloat, to: CGFloat, value: CGFloat) -> CGFloat {
        (1.0 - value) * from + value * to
    }

    private static func typingRadius(value: CGFloat, timeOffset: CGFloat) -> CGFloat {
        let minDiameter: CGFloat = 3.0
        let maxDiameter: CGFloat = 4.5
        var clamped = value + timeOffset
        if clamped > 1.0 { clamped -= floor(clamped) }
        if clamped < 0.4 {
            return interpolate(from: minDiameter, to: maxDiameter, value: clamped / 0.4)
        } else if clamped < 0.8 {
            return interpolate(from: maxDiameter, to: minDiameter, value: (clamped - 0.4) / 0.4)
        }
        return minDiameter
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.clear(bounds)
        let color = indicatorColor.resolvedColor(with: traitCollection)

        switch kind {
        case .typing:
            drawTyping(in: context, color: color)
        case .recordingVoice:
            drawRecordingVoice(in: context, color: color)
        case .recordingVideo:
            drawRecordingVideo(in: context, color: color)
        case .choosing:
            drawChoosing(in: context, color: color)
        case .uploading:
            drawUploading(in: context, color: color)
        }
    }

    private func drawTyping(in context: CGContext, color: UIColor) {
        let minDiameter: CGFloat = 3.0
        let maxDiameter: CGFloat = 4.5
        let leftPadding: CGFloat = 6.0
        let topPadding: CGFloat = 9.0
        let distance: CGFloat = 5.5
        let minAlpha: CGFloat = 0.75
        let deltaAlpha: CGFloat = 1.0 - minAlpha

        var initialAlpha: CGFloat = 1
        color.getRed(nil, green: nil, blue: nil, alpha: &initialAlpha)

        let offsets: [CGFloat] = [0.4, 0.2, 0.0]
        for (index, offset) in offsets.enumerated() {
            var radius = Self.typingRadius(value: progress, timeOffset: offset)
            radius = (max(minDiameter, radius) - minDiameter) / (maxDiameter - minDiameter)
            radius *= 1.5
            let alpha = (radius * deltaAlpha + minAlpha) * initialAlpha
            context.setFillColor(color.withAlphaComponent(alpha).cgColor)
            let cx = leftPadding + distance * CGFloat(index)
            let diameter = minDiameter + radius
            context.fillEllipse(
                in: CGRect(x: cx - diameter / 2.0, y: topPadding - diameter / 2.0, width: diameter, height: diameter))
        }
    }

    private func drawRecordingVoice(in context: CGContext, color: UIColor) {
        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineWidth(2.0)

        let delta: CGFloat = 5.0
        let origin = CGPoint(x: 3.0, y: bounds.size.height / 2.0 + 1.0)
        let angle = 18.0 * CGFloat.pi / 180.0
        let scaled = progress * delta

        let waves: [(CGFloat, CGFloat)] = [(scaled, 50), (scaled + delta, 10), (scaled + delta * 2.0, 10)]
        for (radius, power) in waves {
            let norm = radius / (3.0 * delta)
            let alpha = 1.0 - pow(cos(norm * CGFloat.pi), power)
            context.setAlpha(max(0, min(1, alpha)))
            context.beginPath()
            context.addArc(center: origin, radius: radius, startAngle: -angle, endAngle: angle, clockwise: false)
            context.strokePath()
        }
    }

    private func drawRecordingVideo(in context: CGContext, color: UIColor) {
        context.setFillColor(color.cgColor)
        let wave: CGFloat = progress < 0.5 ? progress / 0.5 : (1.0 - progress) / 0.5
        let alpha = 1.0 - wave * 0.6
        let radius = 3.5 - wave * 0.66
        context.setAlpha(alpha)
        context.fillEllipse(in: CGRect(x: 16.0 - radius, y: 9.0 - radius, width: radius * 2.0, height: radius * 2.0))
    }

    private func drawChoosing(in context: CGContext, color: UIColor) {
        context.setFillColor(color.cgColor)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1.0)

        var heightProgress: CGFloat = progress * 4.0
        if heightProgress > 3.0 {
            heightProgress = 4.0 - heightProgress
        } else if heightProgress > 2.0 {
            heightProgress = heightProgress - 2.0
            heightProgress *= heightProgress
        } else if heightProgress > 1.0 {
            heightProgress = 2.0 - heightProgress
        } else {
            heightProgress *= heightProgress
        }

        var pupilProgress: CGFloat = progress * 4.0
        if pupilProgress > 2.0 {
            pupilProgress = 3.0 - pupilProgress
        }
        pupilProgress = min(1.0, max(0.0, pupilProgress))
        pupilProgress *= pupilProgress

        var positionProgress: CGFloat = progress * 2.0
        if positionProgress > 1.0 {
            positionProgress = 2.0 - positionProgress
        }

        let eyeWidth: CGFloat = 6.0
        let eyeHeight: CGFloat = 11.0 - 2.0 * heightProgress
        let eyeOffset: CGFloat = -1.0 + positionProgress * 2.0
        let centerY = bounds.height / 2.0
        let leftCenter = CGPoint(x: bounds.width / 2.0 - eyeWidth / 2.0 - 1.0 + eyeOffset, y: centerY)
        let rightCenter = CGPoint(x: bounds.width / 2.0 + eyeWidth / 2.0 + 1.0 + eyeOffset, y: centerY)

        let pupilSize: CGFloat = 4.0
        let pupilOffsetX: CGFloat = (-1.0 + pupilProgress * 2.0) * eyeWidth / 4.0

        for center in [leftCenter, rightCenter] {
            context.strokeEllipse(
                in: CGRect(x: center.x - eyeWidth / 2.0, y: center.y - eyeHeight / 2.0, width: eyeWidth, height: eyeHeight))
            context.fillEllipse(
                in: CGRect(
                    x: center.x - pupilSize / 2.0 + pupilOffsetX, y: center.y - pupilSize / 2.0,
                    width: pupilSize, height: pupilSize))
        }
    }

    private func drawUploading(in context: CGContext, color: UIColor) {
        let pixel = 1.0 / max(traitCollection.displayScale, 1.0)
        let origin = CGPoint(x: 4.0 + pixel, y: 7.0)
        let size = CGSize(width: 13.0, height: 4.0)
        let radius: CGFloat = 1.25

        var initialAlpha: CGFloat = 1
        color.getRed(nil, green: nil, blue: nil, alpha: &initialAlpha)

        context.saveGState()
        let track = UIBezierPath(roundedRect: CGRect(origin: origin, size: size), cornerRadius: radius)
        context.setFillColor(color.withAlphaComponent(initialAlpha * 0.3).cgColor)
        context.addPath(track.cgPath)
        context.fillPath()
        context.addPath(track.cgPath)
        context.clip()

        let shift = Self.interpolate(from: 0.0, to: size.width * 2.0, value: progress)
        let bar = UIBezierPath(
            roundedRect: CGRect(x: origin.x - size.width + shift, y: origin.y, width: size.width, height: size.height),
            cornerRadius: radius)
        context.setFillColor(color.cgColor)
        context.addPath(bar.cgPath)
        context.fillPath()
        context.restoreGState()
    }
}

/// Pure UIKit subtitle container with CoreAnimation fade + 4pt vertical slide transitions
/// (`transitionDuration = 0.2`, `y: ±4`).
final class ChatHeaderSubtitleUIView: UIView {
    struct State: Equatable {
        let text: String
        let indicator: ChatActivityIndicatorKind?
        let isAccent: Bool
    }

    private var currentState: State?
    private var currentContent: UIView?
    private var alignment: NSTextAlignment = .center
    private var font: UIFont = .systemFont(ofSize: 12, weight: .medium)
    private var secondaryColor: UIColor = .secondaryLabel
    private var accentColor: UIColor = .tintColor

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func colorsEqual(_ lhs: UIColor, _ rhs: UIColor, traits: UITraitCollection) -> Bool {
        var lr: CGFloat = 0
        var lg: CGFloat = 0
        var lb: CGFloat = 0
        var la: CGFloat = 0
        var rr: CGFloat = 0
        var rg: CGFloat = 0
        var rb: CGFloat = 0
        var ra: CGFloat = 0
        let a = lhs.resolvedColor(with: traits)
        let b = rhs.resolvedColor(with: traits)
        guard a.getRed(&lr, green: &lg, blue: &lb, alpha: &la),
            b.getRed(&rr, green: &rg, blue: &rb, alpha: &ra)
        else { return a == b }
        return abs(lr - rr) < 0.001 && abs(lg - rg) < 0.001 && abs(lb - rb) < 0.001 && abs(la - ra) < 0.001
    }

    func update(
        state: State,
        font: UIFont,
        secondaryColor: UIColor,
        accentColor: UIColor,
        alignment: NSTextAlignment,
        animated: Bool
    ) {
        let styleChanged =
            self.font != font || self.alignment != alignment
            || !Self.colorsEqual(self.secondaryColor, secondaryColor, traits: traitCollection)
            || !Self.colorsEqual(self.accentColor, accentColor, traits: traitCollection)
        self.font = font
        self.secondaryColor = secondaryColor
        self.accentColor = accentColor
        self.alignment = alignment

        guard state != currentState || styleChanged else { return }
        let isFirst = currentState == nil
        let stateChanged = state != currentState
        currentState = state

        let newContent = makeContentView(for: state)
        newContent.frame = bounds
        addSubview(newContent)

        let oldContent = currentContent
        currentContent = newContent

        guard animated, !isFirst, stateChanged, !UIAccessibility.isReduceMotionEnabled else {
            oldContent?.removeFromSuperview()
            return
        }

        let duration: CFTimeInterval = 0.2
        if let oldContent {
            let fadeOut = CABasicAnimation(keyPath: "opacity")
            fadeOut.fromValue = 1.0
            fadeOut.toValue = 0.0
            fadeOut.duration = duration
            fadeOut.fillMode = .forwards
            fadeOut.isRemovedOnCompletion = false

            let slideOut = CABasicAnimation(keyPath: "position.y")
            slideOut.fromValue = 0.0
            slideOut.toValue = 4.0
            slideOut.duration = duration
            slideOut.isAdditive = true

            oldContent.layer.opacity = 0
            oldContent.layer.add(fadeOut, forKey: "digues.subtitle.fadeOut")
            oldContent.layer.add(slideOut, forKey: "digues.subtitle.slideOut")
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak oldContent] in
                oldContent?.removeFromSuperview()
            }
        }

        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = 0.0
        fadeIn.toValue = 1.0
        fadeIn.duration = duration

        let slideIn = CABasicAnimation(keyPath: "position.y")
        slideIn.fromValue = -4.0
        slideIn.toValue = 0.0
        slideIn.duration = duration
        slideIn.isAdditive = true

        newContent.layer.add(fadeIn, forKey: "digues.subtitle.fadeIn")
        newContent.layer.add(slideIn, forKey: "digues.subtitle.slideIn")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let currentContent {
            currentContent.frame = bounds
            layoutContent(currentContent)
        }
    }

    private func makeContentView(for state: State) -> UIView {
        let container = UIView(frame: bounds)
        container.isOpaque = false
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false

        let textColor = state.isAccent ? accentColor : secondaryColor
        let label = UILabel()
        label.text = state.text
        label.font = font
        label.textColor = textColor
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.tag = 1
        container.addSubview(label)

        if let indicatorKind = state.indicator {
            let indicator = ChatActivityIndicatorUIView(kind: indicatorKind, color: textColor)
            indicator.tag = 2
            container.addSubview(indicator)
        }

        layoutContent(container)
        return container
    }

    private func layoutContent(_ container: UIView) {
        guard let label = container.viewWithTag(1) as? UILabel else { return }
        let indicator = container.viewWithTag(2)
        let indicatorWidth: CGFloat = indicator != nil ? ChatActivityIndicatorUIView.indicatorSize.width : 0
        let availableTextWidth = max(0, container.bounds.width - indicatorWidth)
        let textSize = label.sizeThatFits(CGSize(width: availableTextWidth, height: container.bounds.height))
        let clampedTextWidth = min(textSize.width, availableTextWidth)
        let totalWidth = indicatorWidth + clampedTextWidth
        let startX: CGFloat =
            switch alignment {
            case .center: floor((container.bounds.width - totalWidth) / 2.0)
            case .right: container.bounds.width - totalWidth
            default: 0
            }
        let textY = floor((container.bounds.height - textSize.height) / 2.0)
        if let indicator {
            let indSize = ChatActivityIndicatorUIView.indicatorSize
            let indY = floor((container.bounds.height - indSize.height) / 2.0)
            indicator.frame = CGRect(x: startX, y: indY, width: indSize.width, height: indSize.height)
            label.frame = CGRect(x: startX + indicatorWidth, y: textY, width: clampedTextWidth, height: textSize.height)
        } else {
            label.frame = CGRect(x: startX, y: textY, width: clampedTextWidth, height: textSize.height)
        }
    }
}

/// Thin UIKit host so Digues's header pills render the UIKit/CoreGraphics/CoreAnimation subtitle.
struct ChatHeaderSubtitleHost: UIViewRepresentable {
    let state: ChatHeaderSubtitleUIView.State
    let font: UIFont
    let secondaryColor: UIColor
    let accentColor: UIColor
    let alignment: NSTextAlignment

    func makeUIView(context: Context) -> ChatHeaderSubtitleUIView {
        let view = ChatHeaderSubtitleUIView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.update(
            state: state, font: font, secondaryColor: secondaryColor, accentColor: accentColor,
            alignment: alignment, animated: false)
        return view
    }

    func updateUIView(_ uiView: ChatHeaderSubtitleUIView, context: Context) {
        uiView.update(
            state: state, font: font, secondaryColor: secondaryColor, accentColor: accentColor,
            alignment: alignment, animated: true)
    }
}
