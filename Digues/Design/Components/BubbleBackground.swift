import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var viewportGradientHost: ViewportGradientHost? = nil
}

/// Thin UIKit host for `ViewportGradientView` inside legacy SwiftUI bubble shapes.
private struct ViewportGradientFill: UIViewRepresentable {
    let gradient: BubbleGradient
    let host: ViewportGradientHost?

    func makeUIView(context: Context) -> ViewportGradientView {
        let view = ViewportGradientView()
        view.configure(gradient, host: host)
        return view
    }

    func updateUIView(_ uiView: ViewportGradientView, context: Context) {
        uiView.configure(gradient, host: host)
    }

    static func dismantleUIView(_ uiView: ViewportGradientView, coordinator: ()) {
        uiView.detach()
    }
}

/// Anchors a `ViewportGradientHost` to the bounds of its container view.
struct ViewportGradientReference: UIViewRepresentable {
    let host: ViewportGradientHost

    func makeUIView(context: Context) -> ReferenceView {
        let view = ReferenceView()
        view.host = host
        return view
    }

    func updateUIView(_ uiView: ReferenceView, context: Context) {
        uiView.host = host
        uiView.bindReference()
    }

    final class ReferenceView: UIView {
        weak var host: ViewportGradientHost?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            bindReference()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            bindReference()
        }

        func bindReference() {
            guard let host else { return }
            host.referenceView = self
            host.updateAll()
        }
    }
}

/// Fills an outgoing bubble shape with the active viewport-anchored gradient, falling back to solid under Increase Contrast.
struct OutgoingBubbleFill<S: Shape>: View {
    let shape: S
    @Environment(\.diguesTheme) private var theme
    @Environment(\.viewportGradientHost) private var gradientHost
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        if let gradient = theme.bubbles.outgoingGradient, colorSchemeContrast != .increased {
            ViewportGradientFill(gradient: gradient, host: gradientHost)
                .clipShape(shape)
        } else {
            shape.fill(theme.bubbles.outgoingFill)
        }
    }
}

// MARK: - BubbleBackground

/// Theme-aware fill and optional Classic outline (`1px + 0.25pt`) for `BubbleShape`.
public struct BubbleBackground: View {
    @Environment(\.diguesTheme) private var theme
    @Environment(\.hairline) private var hairline
    @Environment(\.bubbleCornerRadius) private var cornerRadius
    @Environment(\.bubbleAuxiliaryRadius) private var auxiliaryRadius
    @Environment(\.bubbleTailGutter) private var tailGutter
    @Environment(RowEntrance.self) private var entrance: RowEntrance?

    private let direction: BubbleDirection
    private let position: BubbleMergePosition
    private let isHighlighted: Bool
    private let reservesTailGutter: Bool

    public init(
        direction: BubbleDirection,
        position: BubbleMergePosition = .standalone,
        isHighlighted: Bool = false,
        reservesTailGutter: Bool = true
    ) {
        self.direction = direction
        self.position = position
        self.isHighlighted = isHighlighted
        self.reservesTailGutter = reservesTailGutter
    }

    public var body: some View {
        let effectiveTailGutter = reservesTailGutter && tailGutter > 0
        let shape = BubbleShape(
            direction: direction,
            position: position,
            mainRadius: cornerRadius,
            auxiliaryRadius: auxiliaryRadius,
            tailWidth: effectiveTailGutter ? tailGutter : 0,
            reservesTailGutter: effectiveTailGutter
        )

        ZStack {
            fillLayer(for: shape)

            if let strokeColor {
                shape.stroke(
                    strokeColor,
                    style: StrokeStyle(
                        lineWidth: hairline + DiguesMetrics.Bubble.strokeExtraWidth,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
        }
        .opacity(entrance?.fillHidden == true ? 0 : 1)
    }

    @ViewBuilder
    private func fillLayer(for shape: BubbleShape) -> some View {
        if isHighlighted {
            shape.fill(
                direction == .outgoing
                    ? theme.bubbles.outgoingHighlightedFill
                    : theme.bubbles.incomingHighlightedFill
            )
        } else {
            switch direction {
            case .incoming:
                shape.fill(theme.bubbles.incomingFill)
            case .outgoing:
                OutgoingBubbleFill(shape: shape)
            }
        }
    }

    private var strokeColor: Color? {
        direction == .outgoing ? theme.bubbles.outgoingStroke : theme.bubbles.incomingStroke
    }
}

// MARK: - Previews

private struct BubbleShapePreviewContent: View {
    @Environment(\.diguesTheme) private var theme
    @Environment(\.hairline) private var hairline

    var body: some View {
        ZStack {
            ChatWallpaperView()

            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    sampleBubble("First incoming bubble", direction: .incoming, position: .first)
                    sampleBubble("Middle merged message", direction: .incoming, position: .middle)
                    sampleBubble("Last in cluster gets the tail", direction: .incoming, position: .last)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 0) {
                    sampleBubble("First outgoing", direction: .outgoing, position: .first)
                    sampleBubble("Middle outgoing message", direction: .outgoing, position: .middle)
                    sampleBubble("Tail only on the last bubble!", direction: .outgoing, position: .last)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)

                HStack {
                    sampleBubble("Standalone", direction: .incoming, position: .standalone)
                    Spacer()
                    sampleBubble("Extracted", direction: .outgoing, position: .extracted)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func sampleBubble(
        _ text: String,
        direction: BubbleDirection,
        position: BubbleMergePosition
    ) -> some View {
        Text(text)
            .font(DiguesTypography.messageBody())
            .foregroundStyle(direction == .outgoing ? theme.bubbles.outgoingText : theme.bubbles.incomingText)
            .padding(direction.textContentInsets(hairline: hairline, includeTailGutter: position != .extracted))
            .background(BubbleBackground(direction: direction, position: position))
    }
}

#Preview("Light") {
    BubbleShapePreviewContent()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    BubbleShapePreviewContent()
        .preferredColorScheme(.dark)
}
