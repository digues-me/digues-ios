// Adapted from Telegram for iOS (GPL-2.0-or-later), see NOTICE

import Chatmail
import CoreText
import Foundation
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Partial text selection over a lifted message bubble (text, captions, and voice transcriptions).
enum MessageTextSelection {
    /// Complete unclipped selectable text for a message (expanded voice transcript and/or cleaned body).
    @MainActor static func fullSelectableText(for message: ChatMessage, fallbackBlocks: [TextBlock] = []) -> String? {
        var parts: [String] = []
        if let file = message.file {
            let key = VoiceTranscripts.Key(file: URL(fileURLWithPath: file), messageID: message.id)
            if VoiceTranscripts.shared.expanded.contains(key),
                case .done(let transcript) = VoiceTranscripts.shared.states[key]
            {
                let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            }
        }
        let cleans = UserDefaults.standard.bool(forKey: PastedLinkCleaner.receivedKey)
        let body = (PastedLinkCleaner.cleanedReceived(message, enabled: cleans) ?? message.text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { parts.append(body) }
        if parts.isEmpty {
            let fallback =
                fallbackBlocks
                .map { $0.attributedText.string.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            if !fallback.isEmpty { parts.append(fallback) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
    struct TextBlock {
        let frame: CGRect
        let attributedText: NSAttributedString
        let lineSpacing: CGFloat
    }

    struct Theme {
        let selection: UIColor
        let knob: UIColor
        let knobDiameter: CGFloat

        init(selection: UIColor, knob: UIColor, knobDiameter: CGFloat = 12) {
            self.selection = selection
            self.knob = knob
            self.knobDiameter = knobDiameter
        }
    }

    enum Action: Equatable {
        case copy(String)
        case lookup(String)
        case share(String)
    }

    struct Edge: Equatable {
        let x: CGFloat
        let y: CGFloat
        let height: CGFloat
    }

    struct SelectionGeometry: Equatable {
        let rects: [CGRect]
        let startEdge: Edge
        let endEdge: Edge
    }

    /// CoreText line layout matching SwiftUI `Text` wrapping (`TextLines.lines`) for hit-testing and selection rects.
    struct Layout {
        struct LineMetric {
            let line: CTLine
            let range: NSRange
            let top: CGFloat
            let height: CGFloat
        }

        let attributedText: NSAttributedString
        let lines: [LineMetric]

        nonisolated init(attributedText: NSAttributedString, width: CGFloat, lineSpacing: CGFloat = 0) {
            self.attributedText = attributedText
            var metrics: [LineMetric] = []
            var top: CGFloat = 0
            var offset = 0
            for ctLine in TextLines.lines(attributedText, width: width + 1) {
                let length = CTLineGetStringRange(ctLine).length
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
                let height = ascent + descent + leading
                metrics.append(
                    LineMetric(line: ctLine, range: NSRange(location: offset, length: length), top: top, height: height))
                offset += length
                top += height + lineSpacing
            }
            self.lines = metrics
        }

        nonisolated func characterIndex(at point: CGPoint, orNearest: Bool) -> Int? {
            guard !lines.isEmpty, attributedText.length > 0 else { return nil }
            let targetLine: LineMetric
            if let hit = lines.first(where: { point.y >= $0.top && point.y < $0.top + $0.height }) {
                targetLine = hit
            } else if orNearest {
                if point.y < lines[0].top {
                    targetLine = lines[0]
                } else if point.y >= lines[lines.count - 1].top + lines[lines.count - 1].height {
                    targetLine = lines[lines.count - 1]
                } else {
                    targetLine =
                        lines.min {
                            abs(($0.top + $0.height / 2) - point.y) < abs(($1.top + $1.height / 2) - point.y)
                        } ?? lines[0]
                }
            } else {
                return nil
            }

            var localIndex = CTLineGetStringIndexForPosition(targetLine.line, CGPoint(x: point.x, y: 0))
            if localIndex == kCFNotFound {
                return orNearest ? targetLine.range.location : nil
            }
            if !orNearest {
                // Step back when the point is on the left half of a glyph.
                if localIndex > 0, CTLineGetOffsetForStringIndex(targetLine.line, localIndex, nil) > point.x {
                    localIndex -= 1
                }
                let global = targetLine.range.location + localIndex
                guard localIndex >= 0, global < attributedText.length else { return nil }
                return global
            }

            // Clamp away a trailing newline on the line so horizontal drags stay on the current visual line.
            let nsString = attributedText.string as NSString
            var maxLocal = targetLine.range.length
            if maxLocal > 0 {
                let lastGlobal = targetLine.range.location + maxLocal - 1
                if lastGlobal < nsString.length, nsString.character(at: lastGlobal) == 0x0A {
                    maxLocal -= 1
                }
            }
            let clampedLocal = min(max(localIndex, 0), maxLocal)
            return min(max(targetLine.range.location + clampedLocal, 0), attributedText.length)
        }

        nonisolated func wordRange(at index: Int) -> NSRange? {
            let nsString = attributedText.string as NSString
            guard nsString.length > 0 else { return nil }
            let clamped = min(max(index, 0), nsString.length - 1)
            let inputRange = CFRangeMake(0, nsString.length)
            let tokenizer = CFStringTokenizerCreate(
                kCFAllocatorDefault, nsString as CFString, inputRange, UInt(kCFStringTokenizerUnitWord), CFLocaleCopyCurrent())
            var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            while !tokenType.isEmpty {
                let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if token.location <= clamped && token.location + token.length > clamped {
                    return NSRange(location: token.location, length: token.length)
                }
                tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            }
            return nsString.rangeOfComposedCharacterSequence(at: clamped)
        }

        nonisolated func firstWordRange() -> NSRange? {
            let nsString = attributedText.string as NSString
            guard nsString.length > 0 else { return nil }
            let inputRange = CFRangeMake(0, nsString.length)
            let tokenizer = CFStringTokenizerCreate(
                kCFAllocatorDefault, nsString as CFString, inputRange, UInt(kCFStringTokenizerUnitWord), CFLocaleCopyCurrent())
            var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            while !tokenType.isEmpty {
                let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if token.length > 0 {
                    return NSRange(location: token.location, length: token.length)
                }
                tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            }
            return nsString.rangeOfComposedCharacterSequence(at: 0)
        }

        nonisolated func selectionGeometry(for range: NSRange) -> SelectionGeometry? {
            guard range.length > 0, attributedText.length > 0 else { return nil }
            let nsString = attributedText.string as NSString
            var rects: [CGRect] = []
            for metric in lines {
                let lineEnd = NSMaxRange(metric.range)
                let selEnd = NSMaxRange(range)
                let start = max(metric.range.location, range.location)
                let end = min(lineEnd, selEnd)
                guard end > start else { continue }
                var localStart = start - metric.range.location
                var localEnd = end - metric.range.location
                // Exclude trailing newline from the visual highlight box.
                if localEnd > localStart, end - 1 < nsString.length, nsString.character(at: end - 1) == 0x0A {
                    localEnd -= 1
                }
                if localEnd <= localStart {
                    localStart = min(localStart, metric.range.length)
                    localEnd = localStart
                }
                let x0 = CTLineGetOffsetForStringIndex(metric.line, localStart, nil)
                let x1 = CTLineGetOffsetForStringIndex(metric.line, localEnd, nil)
                let minX = min(x0, x1)
                let maxX = max(x0, x1)
                rects.append(
                    CGRect(x: minX, y: metric.top, width: max(maxX - minX, 2), height: metric.height))
            }
            guard !rects.isEmpty else { return nil }
            // Merge small inter-line gaps so multi-line highlights read as one shape.
            if rects.count > 1 {
                for i in 0..<(rects.count - 1) {
                    let deltaY = rects[i + 1].minY - rects[i].maxY
                    if deltaY > 0 && deltaY <= 4 {
                        rects[i].size.height += deltaY * 0.5
                        rects[i + 1].size.height += deltaY * 0.5
                        rects[i + 1].origin.y -= deltaY * 0.5
                    }
                }
            }
            let first = rects[0]
            let last = rects[rects.count - 1]
            return SelectionGeometry(
                rects: rects,
                startEdge: Edge(x: first.minX, y: first.minY, height: first.height),
                endEdge: Edge(x: last.maxX, y: last.minY, height: last.height)
            )
        }
    }
}

private enum SelectionKnob {
    case left
    case right
}

/// Generates the teardrop selection handle image (12pt circle + 2pt vertical stem).
private func makeSelectionKnobImage(color: UIColor, diameter: CGFloat, inverted: Bool) -> UIImage {
    let width = max(diameter, 12)
    let height = width + 4
    let size = CGSize(width: width, height: height)
    let renderer = UIGraphicsImageRenderer(size: size)
    let image = renderer.image { ctx in
        let cg = ctx.cgContext
        if inverted {
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
        }
        cg.setFillColor(color.cgColor)
        // Vertical stem from circle center down to the line bottom.
        cg.fill(CGRect(x: (size.width - 2) / 2, y: size.width / 2, width: 2, height: size.height - size.width / 2 - 1))
        // Teardrop circle.
        cg.fillEllipse(
            in: CGRect(
                x: floor((size.width - diameter) / 2), y: floor((size.width - diameter) / 2), width: diameter,
                height: diameter))
        // Rounded stem cap.
        cg.fillEllipse(in: CGRect(x: (size.width - 2) / 2, y: size.height - 2, width: 2, height: 2))
    }
    let capH = Int(size.width / 2)
    let capV = inverted ? Int(size.height) - (Int(size.width) + 1) : Int(size.width) + 1
    return image.stretchableImage(withLeftCapWidth: capH, topCapHeight: max(1, capV))
}

/// Long-press to select a word and drag either handle to resize the selection.
private final class TextSelectionGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var longTapTimer: Timer?
    private var movingKnob: (SelectionKnob, CGPoint, CGPoint)?
    private var initialLocation: CGPoint?
    private var currentLocation: CGPoint?

    var canBeginSelection: ((CGPoint) -> Bool)?
    var beginSelection: ((CGPoint) -> Void)?
    var knobAtPoint: ((CGPoint) -> (SelectionKnob, CGPoint)?)?
    var moveKnob: ((SelectionKnob, CGPoint) -> Void)?
    var finishedMovingKnob: (() -> Void)?
    var clearSelection: (() -> Void)?
    var isSelecting = false

    override init(target: Any?, action: Selector?) {
        super.init(target: nil, action: nil)
        delegate = self
    }

    override func reset() {
        super.reset()
        longTapTimer?.invalidate()
        longTapTimer = nil
        movingKnob = nil
        initialLocation = nil
        currentLocation = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let location = touches.first?.location(in: view) else { return }
        initialLocation = location
        currentLocation = location

        if let (knob, knobPosition) = knobAtPoint?(location) {
            movingKnob = (knob, knobPosition, location)
            state = .began
        } else if canBeginSelection?(location) ?? false {
            if longTapTimer == nil {
                let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.longTapEvent()
                    }
                }
                longTapTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            state = .failed
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let location = touches.first?.location(in: view) else { return }
        currentLocation = location

        if let (knob, initialKnobPosition, initialGesturePosition) = movingKnob {
            let target = CGPoint(
                x: initialKnobPosition.x + location.x - initialGesturePosition.x,
                y: initialKnobPosition.y + location.y - initialGesturePosition.y)
            moveKnob?(knob, target)
        } else if let initialLocation, hypot(location.x - initialLocation.x, location.y - initialLocation.y) > 10 {
            longTapTimer?.invalidate()
            longTapTimer = nil
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if let timer = longTapTimer {
            longTapTimer = nil
            timer.invalidate()
            if isSelecting {
                clearSelection?()
            }
        } else if movingKnob != nil {
            finishedMovingKnob?()
        }
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        longTapTimer?.invalidate()
        longTapTimer = nil
        state = .cancelled
    }

    private func longTapEvent() {
        longTapTimer = nil
        guard let location = currentLocation else { return }
        beginSelection?(location)
        state = .ended
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { true }
}

/// Compact Liquid Glass floating callout above or below the selected text range.
private final class TextSelectionCalloutView: UIView {
    struct Item {
        let title: String
        let action: () -> Void
    }

    private let glass = UIVisualEffectView(effect: UIGlassEffect())
    private let stack = UIStackView()
    private var actions: [() -> Void] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        glass.cornerConfiguration = .capsule()
        addSubview(glass)
        stack.axis = .horizontal
        stack.alignment = .fill
        stack.spacing = 0
        glass.contentView.addSubview(stack)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(items: [Item]) -> CGSize {
        for subview in stack.arrangedSubviews {
            stack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        actions = items.map(\.action)
        for (index, item) in items.enumerated() {
            if index > 0 {
                let divider = UIView()
                divider.backgroundColor = .separator
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.widthAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)).isActive = true
                stack.addArrangedSubview(divider)
            }
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.title = item.title
            config.baseForegroundColor = .label
            config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = DiguesSystemFont.uiFont(size: 14, weight: .medium)
                return out
            }
            button.configuration = config
            button.accessibilityLabel = item.title
            button.addAction(
                UIAction { [weak self] _ in
                    guard let self, index < self.actions.count else { return }
                    self.actions[index]()
                }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        let fitting = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let size = CGSize(width: ceil(fitting.width), height: max(40, ceil(fitting.height)))
        bounds = CGRect(origin: .zero, size: size)
        glass.frame = bounds
        stack.frame = bounds
        return size
    }
}

private final class PassthroughOverlayView: UIView {
    var onHitTest: ((CGPoint, UIEvent?) -> UIView?)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        onHitTest?(point, event)
    }
}

/// Interactive text selection overlay for `HistoryMessageMenu`'s lifted bubble snapshot.
final class MessageTextSelectionView: UIView {
    private struct PreparedBlock {
        let block: MessageTextSelection.TextBlock
        let layout: MessageTextSelection.Layout
    }

    private let theme: MessageTextSelection.Theme
    private let snapshotSize: CGSize
    private let blocks: [PreparedBlock]
    private let onActiveChanged: (Bool) -> Void
    private let onAction: (MessageTextSelection.Action) -> Void

    private let highlightLayer = CAShapeLayer()
    /// Lives in the menu's coordinate space above `imageView` so handles and callout are never clipped.
    let overlaySurface: UIView = PassthroughOverlayView()
    private let leftKnob = UIImageView()
    private let rightKnob = UIImageView()
    private let callout = TextSelectionCalloutView()
    private let recognizer = TextSelectionGestureRecognizer()

    private var activeBlockIndex: Int?
    private var currentRange: (Int, Int)?
    private var currentRectsInOverlay: [CGRect] = []
    private var containerSafeArea = CGRect.zero

    var isActive: Bool { activeBlockIndex != nil && currentRange != nil }

    init(
        blocks: [MessageTextSelection.TextBlock],
        snapshotSize: CGSize,
        theme: MessageTextSelection.Theme,
        onActiveChanged: @escaping (Bool) -> Void,
        onAction: @escaping (MessageTextSelection.Action) -> Void
    ) {
        self.theme = theme
        self.snapshotSize = snapshotSize
        self.blocks = blocks.map {
            PreparedBlock(
                block: $0,
                layout: MessageTextSelection.Layout(
                    attributedText: $0.attributedText, width: $0.frame.width, lineSpacing: $0.lineSpacing))
        }
        self.onActiveChanged = onActiveChanged
        self.onAction = onAction
        super.init(frame: .zero)

        backgroundColor = .clear
        highlightLayer.fillColor = theme.selection.cgColor
        layer.addSublayer(highlightLayer)

        overlaySurface.backgroundColor = .clear
        overlaySurface.isUserInteractionEnabled = false
        overlaySurface.isHidden = true
        (overlaySurface as? PassthroughOverlayView)?.onHitTest = { [weak self] point, event in
            self?.hitTestOverlay(point, with: event)
        }

        leftKnob.image = makeSelectionKnobImage(color: theme.knob, diameter: theme.knobDiameter, inverted: false)
        leftKnob.alpha = 0
        leftKnob.isUserInteractionEnabled = false
        rightKnob.image = makeSelectionKnobImage(color: theme.knob, diameter: theme.knobDiameter, inverted: true)
        rightKnob.alpha = 0
        rightKnob.isUserInteractionEnabled = false
        overlaySurface.addSubview(leftKnob)
        overlaySurface.addSubview(rightKnob)

        callout.alpha = 0
        callout.isHidden = true
        overlaySurface.addSubview(callout)

        recognizer.canBeginSelection = { [weak self] point in
            self?.blockIndex(at: point) != nil
        }
        recognizer.beginSelection = { [weak self] point in
            self?.beginSelection(at: point)
        }
        recognizer.knobAtPoint = { [weak self] point in
            self?.knobAtPoint(point)
        }
        recognizer.moveKnob = { [weak self] knob, point in
            self?.moveKnob(knob, to: point)
        }
        recognizer.finishedMovingKnob = { [weak self] in
            self?.showCallout(animated: true)
        }
        recognizer.clearSelection = { [weak self] in
            self?.cancelSelection(animated: true)
        }
        addGestureRecognizer(recognizer)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var scaleX: CGFloat { bounds.width / max(snapshotSize.width, 1) }
    private var scaleY: CGFloat { bounds.height / max(snapshotSize.height, 1) }

    /// Keeps the selection view and its unclipped handle/callout surface aligned with `bubbleRect`.
    func updateGeometry(bubbleRect: CGRect, containerBounds: CGRect, safeArea: CGRect) {
        frame = bubbleRect
        highlightLayer.frame = bounds
        overlaySurface.frame = containerBounds
        containerSafeArea = safeArea
        if isActive {
            refreshSelectionVisuals(animateIn: false)
            if !callout.isHidden {
                positionCallout()
            }
        }
    }

    /// Starts selection on the first word of the first text block (for the "Select Text" menu row).
    func beginSelectionFirstWord() {
        guard !blocks.isEmpty else { return }
        for (index, prepared) in blocks.enumerated() {
            if let range = prepared.layout.firstWordRange(), range.length > 0 {
                let wasActive = isActive
                activeBlockIndex = index
                currentRange = (range.location, NSMaxRange(range))
                recognizer.isSelecting = true
                DiguesHaptics.tap()
                refreshSelectionVisuals(animateIn: !wasActive)
                showCallout(animated: true)
                if !wasActive { onActiveChanged(true) }
                return
            }
        }
    }

    func selectAll() {
        guard let blockIndex = activeBlockIndex, blockIndex < blocks.count else { return }
        let length = blocks[blockIndex].block.attributedText.length
        guard length > 0 else { return }
        currentRange = (0, length)
        refreshSelectionVisuals(animateIn: false)
        showCallout(animated: true)
    }

    func cancelSelection(animated: Bool = true) {
        guard isActive else { return }
        activeBlockIndex = nil
        currentRange = nil
        currentRectsInOverlay = []
        recognizer.isSelecting = false
        hideCallout(animated: animated)
        if animated {
            UIView.animate(
                withDuration: 0.18,
                animations: {
                    self.leftKnob.alpha = 0
                    self.rightKnob.alpha = 0
                },
                completion: { _ in
                    if !self.isActive {
                        self.overlaySurface.isHidden = true
                        self.overlaySurface.isUserInteractionEnabled = false
                    }
                })
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = highlightLayer.opacity
            fade.toValue = 0
            fade.duration = 0.18
            highlightLayer.add(fade, forKey: "fadeOut")
            highlightLayer.path = nil
        } else {
            leftKnob.alpha = 0
            rightKnob.alpha = 0
            highlightLayer.path = nil
            overlaySurface.isHidden = true
            overlaySurface.isUserInteractionEnabled = false
        }
        onActiveChanged(false)
    }

    /// Passes touches outside active knobs and callout back to the underlying menu/backdrop.
    func hitTestOverlay(_ pointInOverlay: CGPoint, with event: UIEvent?) -> UIView? {
        if !callout.isHidden, callout.alpha > 0.01 {
            let inCallout = callout.convert(pointInOverlay, from: overlaySurface)
            if let hit = callout.hitTest(inCallout, with: event) {
                return hit
            }
        }
        let inSelf = convert(pointInOverlay, from: overlaySurface)
        if knobAtPoint(inSelf) != nil {
            return self
        }
        return nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if knobAtPoint(point) != nil { return self }
        if bounds.contains(point) { return self }
        return nil
    }

    private func snapshotPoint(from localPoint: CGPoint) -> CGPoint {
        CGPoint(x: localPoint.x / max(scaleX, 0.001), y: localPoint.y / max(scaleY, 0.001))
    }

    private func blockIndex(at localPoint: CGPoint) -> Int? {
        let pt = snapshotPoint(from: localPoint)
        return blocks.firstIndex { $0.block.frame.insetBy(dx: -6, dy: -6).contains(pt) }
    }

    private func beginSelection(at localPoint: CGPoint) {
        guard let idx = blockIndex(at: localPoint) else { return }
        let prepared = blocks[idx]
        let snapPt = snapshotPoint(from: localPoint)
        let blockLocal = CGPoint(x: snapPt.x - prepared.block.frame.minX, y: snapPt.y - prepared.block.frame.minY)
        guard let charIndex = prepared.layout.characterIndex(at: blockLocal, orNearest: true),
            let range = prepared.layout.wordRange(at: charIndex), range.length > 0
        else { return }
        let wasActive = isActive
        activeBlockIndex = idx
        currentRange = (range.location, NSMaxRange(range))
        recognizer.isSelecting = true
        DiguesHaptics.tap()
        refreshSelectionVisuals(animateIn: !wasActive)
        showCallout(animated: true)
        if !wasActive { onActiveChanged(true) }
    }

    private func knobAtPoint(_ localPoint: CGPoint) -> (SelectionKnob, CGPoint)? {
        guard isActive else { return nil }
        let ptInOverlay = convert(localPoint, to: overlaySurface)
        let leftFrame = leftKnob.frame
        let rightFrame = rightKnob.frame
        if leftKnob.alpha > 0, leftFrame.insetBy(dx: -4, dy: -8).contains(ptInOverlay) {
            let anchor = convert(CGPoint(x: leftFrame.midX, y: leftFrame.midY + leftFrame.width / 2), from: overlaySurface)
            return (.left, anchor)
        }
        if rightKnob.alpha > 0, rightFrame.insetBy(dx: -4, dy: -8).contains(ptInOverlay) {
            let anchor = convert(CGPoint(x: rightFrame.midX, y: rightFrame.midY - rightFrame.width / 2), from: overlaySurface)
            return (.right, anchor)
        }
        if leftKnob.alpha > 0, leftFrame.insetBy(dx: -14, dy: -14).contains(ptInOverlay) {
            let anchor = convert(CGPoint(x: leftFrame.midX, y: leftFrame.midY + leftFrame.width / 2), from: overlaySurface)
            return (.left, anchor)
        }
        if rightKnob.alpha > 0, rightFrame.insetBy(dx: -14, dy: -14).contains(ptInOverlay) {
            let anchor = convert(CGPoint(x: rightFrame.midX, y: rightFrame.midY - rightFrame.width / 2), from: overlaySurface)
            return (.right, anchor)
        }
        return nil
    }

    private func moveKnob(_ knob: SelectionKnob, to localPoint: CGPoint) {
        guard let idx = activeBlockIndex, idx < blocks.count, let range = currentRange else { return }
        if !callout.isHidden {
            hideCallout(animated: true)
        }
        let prepared = blocks[idx]
        let snapPt = snapshotPoint(from: localPoint)
        let blockLocal = CGPoint(x: snapPt.x - prepared.block.frame.minX, y: snapPt.y - prepared.block.frame.minY)
        guard let index = prepared.layout.characterIndex(at: blockLocal, orNearest: true) else { return }
        var left = range.0
        var right = range.1
        switch knob {
        case .left: left = index
        case .right: right = index
        }
        // Keep a non-empty selection so handles never vanish.
        guard left != right, left != range.0 || right != range.1 else { return }
        currentRange = (left, right)
        refreshSelectionVisuals(animateIn: false)
    }

    private func normalizedRange() -> NSRange? {
        guard let range = currentRange else { return nil }
        let lo = min(range.0, range.1)
        let hi = max(range.0, range.1)
        guard hi > lo else { return nil }
        return NSRange(location: lo, length: hi - lo)
    }

    private func selectedSubstring() -> String? {
        guard let idx = activeBlockIndex, idx < blocks.count, let range = normalizedRange() else { return nil }
        let text = blocks[idx].block.attributedText.string as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        return text.substring(with: range)
    }

    private func refreshSelectionVisuals(animateIn: Bool) {
        guard let idx = activeBlockIndex, idx < blocks.count, let range = normalizedRange() else { return }
        overlaySurface.isHidden = false
        overlaySurface.isUserInteractionEnabled = true
        let prepared = blocks[idx]
        guard let geometry = prepared.layout.selectionGeometry(for: range) else { return }
        let origin = prepared.block.frame.origin
        let sx = scaleX
        let sy = scaleY

        let path = CGMutablePath()
        var overlayRects: [CGRect] = []
        for r in geometry.rects {
            let scaled = CGRect(
                x: (origin.x + r.minX) * sx,
                y: (origin.y + r.minY) * sy,
                width: r.width * sx,
                height: r.height * sy
            )
            let padded = scaled.insetBy(dx: -1.5, dy: -0.5)
            path.addRoundedRect(in: padded, cornerWidth: 3, cornerHeight: 3)
            overlayRects.append(convert(scaled, to: overlaySurface))
        }
        currentRectsInOverlay = overlayRects
        highlightLayer.path = path
        highlightLayer.opacity = 1

        let startInSelf = CGPoint(x: (origin.x + geometry.startEdge.x) * sx, y: (origin.y + geometry.startEdge.y) * sy)
        let endInSelf = CGPoint(x: (origin.x + geometry.endEdge.x) * sx, y: (origin.y + geometry.endEdge.y) * sy)
        let startInOverlay = convert(startInSelf, to: overlaySurface)
        let endInOverlay = convert(endInSelf, to: overlaySurface)
        let startH = geometry.startEdge.height * sy
        let endH = geometry.endEdge.height * sy
        let knobW = leftKnob.image?.size.width ?? theme.knobDiameter

        leftKnob.frame = CGRect(
            x: floor(startInOverlay.x - knobW / 2),
            y: startInOverlay.y - theme.knobDiameter,
            width: knobW,
            height: theme.knobDiameter + startH)
        rightKnob.frame = CGRect(
            x: floor(endInOverlay.x - knobW / 2),
            y: endInOverlay.y,
            width: knobW,
            height: theme.knobDiameter + endH)

        if animateIn || leftKnob.alpha == 0 {
            let reduceMotion = UIAccessibility.isReduceMotionEnabled || !PowerSaving.shared.allows(.interfaceEffects)
            leftKnob.alpha = 1
            rightKnob.alpha = 1
            if !reduceMotion {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.25
                highlightLayer.add(fade, forKey: "fadeIn")

                for knob in [leftKnob, rightKnob] {
                    knob.layer.animateContextSpring(
                        from: 0.5 as NSNumber, to: 1.0 as NSNumber, keyPath: "transform.scale", duration: 0.22,
                        delay: 0.08, damping: 80)
                }
            }
        }
    }

    private func showCallout(animated: Bool) {
        guard let text = selectedSubstring(), !text.isEmpty,
            let idx = activeBlockIndex, idx < blocks.count,
            let range = normalizedRange()
        else { return }
        let fullLength = blocks[idx].block.attributedText.length

        var items: [TextSelectionCalloutView.Item] = [
            .init(title: String(localized: "Copy")) { [weak self] in
                self?.onAction(.copy(text))
            }
        ]
        if range.location > 0 || range.length < fullLength {
            items.append(
                .init(title: String(localized: "Select All")) { [weak self] in
                    self?.selectAll()
                })
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.count <= 200 {
            items.append(
                .init(title: String(localized: "Look Up")) { [weak self] in
                    self?.onAction(.lookup(trimmed))
                })
        }
        items.append(
            .init(title: String(localized: "Share")) { [weak self] in
                self?.onAction(.share(text))
            })

        _ = callout.configure(items: items)
        positionCallout()
        callout.isHidden = false
        if animated {
            callout.alpha = 0
            callout.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.callout.alpha = 1
                self.callout.transform = .identity
            }
        } else {
            callout.alpha = 1
            callout.transform = .identity
        }
    }

    private func hideCallout(animated: Bool) {
        guard !callout.isHidden else { return }
        if animated {
            UIView.animate(
                withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .curveEaseIn],
                animations: {
                    self.callout.alpha = 0
                },
                completion: { _ in
                    if self.callout.alpha == 0 {
                        self.callout.isHidden = true
                    }
                })
        } else {
            callout.alpha = 0
            callout.isHidden = true
        }
    }

    private func positionCallout() {
        guard !currentRectsInOverlay.isEmpty else { return }
        var union = currentRectsInOverlay[0]
        for rect in currentRectsInOverlay.dropFirst() {
            union = union.union(rect)
        }
        let size = callout.bounds.size
        let safe = containerSafeArea.insetBy(dx: 12, dy: 8)
        let x = min(max(safe.minX, union.midX - size.width / 2), max(safe.minX, safe.maxX - size.width))
        // Leave room for the 12pt teardrop circle above the top edge (or below the bottom edge).
        let aboveY = union.minY - theme.knobDiameter - 10 - size.height
        let belowY = union.maxY + theme.knobDiameter + 10
        let y: CGFloat
        if aboveY >= safe.minY {
            y = aboveY
        } else if belowY + size.height <= safe.maxY {
            y = belowY
        } else {
            y = max(safe.minY, min(safe.maxY - size.height, union.midY - size.height / 2))
        }
        callout.center = CGPoint(x: x + size.width / 2, y: y + size.height / 2)
    }
}

/// Native iOS sheet for selecting any part of a message or voice transcription at full Dynamic Type size.
final class SelectTextSheetController: UIViewController {
    private let text: String
    private let accentColor: UIColor
    private let textView = UITextView()

    init(text: String, accentColor: UIColor = .tintColor) {
        self.text = text
        self.accentColor = accentColor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Wraps the sheet in a navigation controller configured with medium/large detents and grabber.
    static func makePresentationController(text: String, accentColor: UIColor = .tintColor) -> UINavigationController {
        let controller = SelectTextSheetController(text: text, accentColor: accentColor)
        let nav = UINavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = text.count > 360 ? .large : .medium
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = String(localized: "Select Text")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Copy"), style: .plain, target: self, action: #selector(copyAllTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(closeTapped))

        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.backgroundColor = .clear
        textView.textColor = .label
        textView.tintColor = accentColor
        textView.dataDetectorTypes = []
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        textView.adjustsFontForContentSizeCategory = true
        textView.translatesAutoresizingMaskIntoConstraints = false
        applyTypography()
        textView.text = text
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.applyTypography()
        }
    }

    private func applyTypography() {
        let size = DiguesTypography.scaled(DiguesTypography.defaultBaseSize, compatibleWith: traitCollection)
        textView.font = DiguesSystemFont.uiFont(size: size)
    }

    @objc private func copyAllTapped() {
        UIPasteboard.general.string = text
        DiguesHaptics.tap()
        dismiss(animated: true)
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
