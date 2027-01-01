// Adapted from Signal-iOS (AGPL-3.0-only), see NOTICE
import Chatmail
import SwiftUI
import UIKit

/// Pure UIKit composer chrome: one `UIGlassContainerEffect` holds the attach button, the interactive glass card
/// (accessories + text view + in-field controls), and the trailing Send/Expand buttons so Liquid Glass morphs
/// seamlessly under a single coordinated `UIViewPropertyAnimator`.
struct ComposerInputBarRepresentable: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    @Binding var keyboard: ComposerKeyboard
    @Binding var hasSelection: Bool
    @Binding var mention: MentionRoster.Query?

    var mode: ComposerMode?
    var linkPreviewURL: URL?
    var linkPreview: LinkPreview?
    var mentionInsert: MentionInsert?
    var theme: DiguesTheme
    var dynamicTypeSize: DynamicTypeSize
    var reduceMotion: Bool

    var isEditing: Bool
    var replyDisabled: Bool
    var panelActive: Bool
    var panelShown: Bool
    var panelExpanded: Bool
    var showEmojiToggle: Bool
    var showCameraButton: Bool
    var showDictationButton: Bool
    var showClearButton: Bool
    var showsExternalSend: Bool
    var sendEnabled: Bool
    var sendLabel: String
    var externalTrailingSlot: Bool
    var innerTrailingPadding: CGFloat
    var inlineSearch: Bool
    var mentions: MentionRoster
    var stickerPanel: StickerPanel
    var discardedAt: Date?
    var inlineHint: String?

    var onAttach: () -> Void
    var onCancelAccessory: () -> Void
    var onDismissLinkPreview: () -> Void
    var onToggleEmoji: () -> Void
    var onCamera: () -> Void
    var onDictation: () -> Void
    var onClearInline: () -> Void
    var onSend: () -> Void
    var onExpand: () -> Void
    var onPasteMedia: (([NSItemProvider]) -> Void)?

    func makeUIView(context: Context) -> ComposerInputBarView {
        let bar = ComposerInputBarView()
        context.coordinator.bar = bar
        bar.configureDelegates(context.coordinator)
        return bar
    }

    func updateUIView(_ bar: ComposerInputBarView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.dock = context.environment.composerPanelDock
        bar.update(from: self, coordinator: context.coordinator, dock: context.environment.composerPanelDock)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView bar: ComposerInputBarView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let cardWidth = bar.cardWidth(forTotalWidth: width)
        context.coordinator.lastMeasuredHeight = bar.measureTextHeight(forCardWidth: cardWidth)
        return CGSize(width: width, height: bar.fittingHeight(forWidth: width))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate, UITextPasteDelegate, UIGestureRecognizerDelegate {
        var parent: ComposerInputBarRepresentable
        weak var bar: ComposerInputBarView?
        weak var dock: ComposerPanelDock?
        let noKeyboard = UIView()
        var appliedInsert: UUID?
        var lastMeasuredHeight: CGFloat = 0
        var isUpdating = false
        private var tapLeavesPanel = false

        init(_ parent: ComposerInputBarRepresentable) { self.parent = parent }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            !parent.panelActive
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            guard !isUpdating else { return }
            let selected = view.selectedRange.length > 0
            if parent.hasSelection != selected { parent.hasSelection = selected }
            updateMention(view)
        }

        private func updateMention(_ view: UITextView) {
            let query =
                parent.inlineSearch && view.markedTextRange == nil && view.selectedRange.length == 0
                ? MentionRoster.query(in: view.text, caret: view.selectedRange.location) : nil
            if parent.mention != query { parent.mention = query }
        }

        func textViewDidChange(_ view: UITextView) {
            if let input = view as? ComposerTextView.InputView {
                input.restyle()
                input.updatePlaceholderVisibility()
            }
            let newHeight = bar?.measureTextHeight() ?? lastMeasuredHeight
            let heightChanged = lastMeasuredHeight > 0 && abs(newHeight - lastMeasuredHeight) > 0.5
            lastMeasuredHeight = newHeight
            let animates =
                heightChanged && !UIAccessibility.isReduceMotionEnabled && PowerSaving.shared.allows(.interfaceEffects)
            if heightChanged {
                bar?.scheduleTextHeightUpdate(animated: animates)
            }
            if animates {
                let curve = HistoryInsetCurve.spring(duration: DiguesMotion.composerHeightResponse)
                dock?.animateNextHeight(curve)
                withAnimation(curve.animation) { parent.text = view.text }
            } else {
                parent.text = view.text
            }
            updateMention(view)
        }

        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            if tapLeavesPanel, range.length == 0 {
                tapLeavesPanel = false
                return UIMenu(children: [])
            }
            guard range.length > 0, let view = view as? ComposerTextView.InputView else { return nil }
            func item(_ title: String.LocalizationValue, _ apply: @escaping (ComposerTextView.InputView) -> Void) -> UIAction {
                UIAction(title: String(localized: title)) { [weak view] _ in if let view { apply(view) } }
            }
            let format = UIMenu(
                title: String(localized: "Format"),
                children: [
                    item("Quote") { $0.toggleQuote() },
                    item("Spoiler") { $0.toggle("||") },
                    item("Bold") { $0.toggle("**") },
                    item("Italic") { $0.toggle("_") },
                    item("Monospace") { $0.toggle("`") },
                    item("Link") { $0.askForLink() },
                    item("Strikethrough") { $0.toggle("~~") },
                    item("Code") { $0.toggleCodeBlock() },
                ])
            var actions = suggestedActions
            actions.insert(format, at: min(1, actions.count))
            return UIMenu(children: actions)
        }

        @objc func tapped() {
            if parent.focused, parent.keyboard == .panel { parent.keyboard = .text }
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            tapLeavesPanel = parent.focused && parent.keyboard == .panel
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer)
            -> Bool
        { true }

        func textViewDidBeginEditing(_ view: UITextView) { if !parent.focused { parent.focused = true } }

        func textViewDidEndEditing(_ view: UITextView) {
            tapLeavesPanel = false
            if parent.focused { parent.focused = false }
            if parent.keyboard != .text { parent.keyboard = .text }
        }

        func textPasteConfigurationSupporting(
            _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
            transform item: any UITextPasteItem
        ) {
            guard !parent.panelActive else {
                item.setNoResult()
                return
            }
            guard UserDefaults.standard.bool(forKey: PastedLinkCleaner.preferenceKey) else {
                item.setDefaultResult()
                return
            }
            let filter = TrackingFilterStore.shared.filter
            if item.itemProvider.canLoadObject(ofClass: URL.self) {
                _ = item.itemProvider.loadObject(ofClass: URL.self) { object, _ in
                    guard let url = object, !url.isFileURL else {
                        DispatchQueue.main.async { item.setDefaultResult() }
                        return
                    }
                    let cleaned = PastedLinkCleaner.clean(url.absoluteString, filter: filter)
                    DispatchQueue.main.async { item.setResult(string: cleaned) }
                }
            } else if item.itemProvider.canLoadObject(ofClass: String.self) {
                _ = item.itemProvider.loadObject(ofClass: String.self) { object, _ in
                    guard let raw = object else {
                        DispatchQueue.main.async { item.setDefaultResult() }
                        return
                    }
                    let cleaned = PastedLinkCleaner.clean(
                        raw, filter: filter, skipping: PastedLinkCleaner.codeRanges(raw))
                    DispatchQueue.main.async { item.setResult(string: cleaned) }
                }
            } else {
                item.setDefaultResult()
            }
        }
    }
}

/// Pure UIKit composer row with one shared `UIGlassContainerEffect`, clipped pre-laid-out accessory wrappers
/// (edit, reply, link preview), and a single coordinated `UIViewPropertyAnimator` for controls.
@MainActor final class ComposerInputBarView: UIView {
    private static let buttonSize: CGFloat = DiguesMetrics.Composer.buttonSize
    private static let elementGap: CGFloat = DiguesMetrics.Composer.elementGap

    // MARK: Shared Liquid Glass Container

    private let glassContainer = UIVisualEffectView(effect: UIGlassContainerEffect())
    private let attachBox = ComposerAttachButton.Box()
    private let cardGlassView = UIVisualEffectView(effect: nil)
    private let cardStack = UIStackView()

    // Accessory wrappers (clipped, pre-laid out at final width before height reveal)
    private let editWrapper = UIView()
    private var editHeaderView: EditAccessoryView?
    private var editHeightConstraint: NSLayoutConstraint!
    private var isEditShown = false

    private let replyWrapper = UIView()
    private var replyCardView: ReplyAccessoryView?
    private var replyConstraints: [NSLayoutConstraint] = []
    private var currentReplyId: Int?

    private let linkWrapper = UIView()
    private var linkPreviewView: LinkAccessoryView?
    private var linkConstraints: [NSLayoutConstraint] = []
    private var currentLinkURL: URL?

    // Input row inside the card
    private let inputRow = UIView()
    private let fieldMarker = SendSourceMarker.Marker()
    private let textViewWrapper = UIView()
    let textView = ComposerTextView.InputView()
    private var textViewHeightConstraint: NSLayoutConstraint!
    private let inlineHintLabel = UILabel()

    // In-field trailing buttons
    private let stickerButton = ComposerStickerToggle.Control(frame: CGRect(origin: .zero, size: ComposerStickerToggle.size))
    private let cameraButton: ComposerRowControl = {
        let control = ComposerRowControl(frame: CGRect(origin: .zero, size: ComposerCameraButton.size))
        let image = UIImage(
            systemName: "camera",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular))
        control.content.addSubview(UIImageView(image: image))
        control.accessibilityLabel = String(localized: "Camera")
        return control
    }()
    private let dictationButton = ComposerDictationToggle.Control(
        frame: CGRect(origin: .zero, size: ComposerDictationToggle.size))
    private let clearButton: ComposerRowControl = {
        let control = ComposerRowControl(frame: CGRect(origin: .zero, size: ComposerIconButton.size))
        control.iconArea = CGRect(origin: .zero, size: ComposerIconButton.size).offsetBy(dx: 0, dy: -0.05)
        let image = UIImage(
            systemName: "xmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 19))
        control.content.addSubview(UIImageView(image: image))
        control.accessibilityLabel = String(localized: "Clear")
        return control
    }()
    private var inlineButtonConstraints: [NSLayoutConstraint] = []
    private var currentInnerTrailingPadding: CGFloat = 4

    // Trailing glass controls (inside the same UIGlassContainerEffect)
    private lazy var sendButton: UIButton = {
        let button = UIButton(configuration: .prominentGlass())
        let symbol = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        button.configuration?.image = UIImage(systemName: "arrow.up", withConfiguration: symbol)
        button.configuration?.cornerStyle = .capsule
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addAction(UIAction { [weak self] _ in self?.onSend() }, for: .primaryActionTriggered)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            button.heightAnchor.constraint(equalToConstant: Self.buttonSize),
        ])
        return button
    }()
    private let expandBox = ComposerExpandButton.Box()

    // Dynamic horizontal constraints on the central glass card
    private var cardLeadingConstraint: NSLayoutConstraint!
    private var cardTrailingConstraint: NSLayoutConstraint!
    private var inputRowMinHeightConstraint: NSLayoutConstraint!
    private var clearButtonBottomConstraint: NSLayoutConstraint!

    // State tracking
    private var configured = false
    private var currentGlassTint: Color??
    private var currentCardRadius: CGFloat = 0
    private var currentRowLift: CGFloat = 0
    private var currentCardLeadingHidden: Bool?
    private var currentExternalTrailing: Bool?
    private var currentIsEditing = false
    private var currentSendShown = false
    private var currentSendEnabled = false
    private var currentExpandShown = false
    private var currentAttachHidden = false
    private var currentPanelActive = false
    private var currentEmojiShown = false
    private var currentCameraShown = false
    private var currentDictationShown = false
    private var currentClearShown = false
    private var controlsGeneration = 0
    private(set) var currentTextHeight: CGFloat = DiguesMetrics.Composer.rowHeight
    private var pendingTextHeightAnimated: Bool?
    private var lastMeasuredTextWidth: CGFloat = 0

    private var onAttach: () -> Void = {}
    private var onCancelAccessory: () -> Void = {}
    private var onDismissLinkPreview: () -> Void = {}
    private var onToggleEmoji: () -> Void = {}
    private var onCamera: () -> Void = {}
    private var onDictation: () -> Void = {}
    private var onClearInline: () -> Void = {}
    private var onSend: () -> Void = {}
    private var onExpand: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configureDelegates(_ coordinator: ComposerInputBarRepresentable.Coordinator) {
        textView.delegate = coordinator
        textView.pasteDelegate = coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(ComposerInputBarRepresentable.Coordinator.tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = coordinator
        textView.addGestureRecognizer(tap)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width =
            textView.bounds.width > 0
            ? textView.bounds.width
            : cardWidth(forTotalWidth: bounds.width)
        if let animated = pendingTextHeightAnimated {
            pendingTextHeightAnimated = nil
            if width > 0 { lastMeasuredTextWidth = width }
            applyTextHeight(measureTextHeight(forCardWidth: width), animated: animated)
        } else if width > 0, abs(width - lastMeasuredTextWidth) > 0.5 {
            lastMeasuredTextWidth = width
            applyTextHeight(measureTextHeight(forCardWidth: width), animated: false)
        }
    }

    private func setupHierarchy() {
        backgroundColor = .clear
        clipsToBounds = false
        glassContainer.clipsToBounds = false
        glassContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassContainer)
        NSLayoutConstraint.activate([
            glassContainer.topAnchor.constraint(equalTo: topAnchor, constant: -300),
            glassContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let containerContent = glassContainer.contentView

        // Leading attach button
        attachBox.translatesAutoresizingMaskIntoConstraints = false
        attachBox.control.onTap = { [weak self] in self?.onAttach() }
        attachAttachBoxIfNeeded()

        // Central interactive glass card
        cardGlassView.translatesAutoresizingMaskIntoConstraints = false
        containerContent.addSubview(cardGlassView)

        // Trailing Send + Expand buttons (both inside the same UIGlassContainerEffect)
        sendButton.alpha = 0
        sendButton.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
        containerContent.addSubview(sendButton)

        expandBox.translatesAutoresizingMaskIntoConstraints = false
        expandBox.control.onTap = { [weak self] in self?.onExpand() }
        expandBox.alpha = 0
        expandBox.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
        containerContent.addSubview(expandBox)

        // Card vertical stack: Edit / Reply / Link Preview / Input Row
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = 0
        cardStack.clipsToBounds = true
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardGlassView.contentView.addSubview(cardStack)

        for wrapper in [editWrapper, replyWrapper, linkWrapper] {
            wrapper.clipsToBounds = true
            wrapper.translatesAutoresizingMaskIntoConstraints = false
            cardStack.addArrangedSubview(wrapper)
        }
        editHeightConstraint = editWrapper.heightAnchor.constraint(equalToConstant: 0)
        editHeightConstraint.isActive = true

        let initialReplyHeight = replyWrapper.heightAnchor.constraint(equalToConstant: 0)
        replyConstraints = [initialReplyHeight]
        NSLayoutConstraint.activate(replyConstraints)

        let initialLinkHeight = linkWrapper.heightAnchor.constraint(equalToConstant: 0)
        linkConstraints = [initialLinkHeight]
        NSLayoutConstraint.activate(linkConstraints)

        // Input row
        inputRow.clipsToBounds = true
        inputRow.translatesAutoresizingMaskIntoConstraints = false
        cardStack.addArrangedSubview(inputRow)

        fieldMarker.kind = .field
        fieldMarker.isUserInteractionEnabled = false
        fieldMarker.isAccessibilityElement = false
        fieldMarker.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(fieldMarker)

        textViewWrapper.backgroundColor = .clear
        textViewWrapper.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(textViewWrapper)

        textView.backgroundColor = .clear
        textView.textContainerInset = ComposerTextView.insets
        textView.textContainer.lineFragmentPadding = 0
        textView.topEdgeEffect.isHidden = true
        textView.accessibilityLabel = String(localized: "Message")
        textView.translatesAutoresizingMaskIntoConstraints = false
        textViewWrapper.addSubview(textView)

        inlineHintLabel.isUserInteractionEnabled = false
        inlineHintLabel.isAccessibilityElement = false
        inlineHintLabel.numberOfLines = 1
        inlineHintLabel.lineBreakMode = .byTruncatingTail
        inlineHintLabel.alpha = 0
        inlineHintLabel.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(inlineHintLabel)

        // In-field buttons (anchored directly to `inputRow`, no UIStackView, so they scale in-place on their center)
        for (control, size, action): (ComposerRowControl, CGSize, () -> Void) in [
            (stickerButton, ComposerStickerToggle.size, { [weak self] in self?.onToggleEmoji() }),
            (cameraButton, ComposerCameraButton.size, { [weak self] in self?.onCamera() }),
            (dictationButton, ComposerDictationToggle.size, { [weak self] in self?.onDictation() }),
        ] {
            control.onTap = action
            control.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                control.widthAnchor.constraint(equalToConstant: size.width),
                control.heightAnchor.constraint(equalToConstant: size.height),
            ])
        }

        clearButton.onTap = { [weak self] in self?.onClearInline() }
        clearButton.alpha = 0
        clearButton.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(clearButton)

        textViewHeightConstraint = textView.heightAnchor.constraint(equalToConstant: DiguesMetrics.Composer.rowHeight)
        textViewHeightConstraint.priority = .init(999)
        inputRowMinHeightConstraint = inputRow.heightAnchor.constraint(
            greaterThanOrEqualToConstant: DiguesMetrics.Composer.rowHeight)

        cardLeadingConstraint = cardGlassView.leadingAnchor.constraint(
            equalTo: containerContent.leadingAnchor, constant: Self.buttonSize + Self.elementGap)
        cardTrailingConstraint = cardGlassView.trailingAnchor.constraint(equalTo: containerContent.trailingAnchor)

        clearButtonBottomConstraint = clearButton.bottomAnchor.constraint(equalTo: inputRow.bottomAnchor)
        NSLayoutConstraint.activate([
            cardGlassView.bottomAnchor.constraint(equalTo: containerContent.bottomAnchor),
            cardLeadingConstraint,
            cardTrailingConstraint,

            sendButton.trailingAnchor.constraint(equalTo: containerContent.trailingAnchor),
            sendButton.bottomAnchor.constraint(equalTo: containerContent.bottomAnchor),

            expandBox.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            expandBox.heightAnchor.constraint(equalToConstant: Self.buttonSize),
            expandBox.trailingAnchor.constraint(equalTo: containerContent.trailingAnchor),
            expandBox.bottomAnchor.constraint(equalTo: containerContent.bottomAnchor),

            cardStack.topAnchor.constraint(equalTo: cardGlassView.contentView.topAnchor),
            cardStack.leadingAnchor.constraint(equalTo: cardGlassView.contentView.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: cardGlassView.contentView.trailingAnchor),
            cardStack.bottomAnchor.constraint(equalTo: cardGlassView.contentView.bottomAnchor),

            fieldMarker.topAnchor.constraint(equalTo: inputRow.topAnchor),
            fieldMarker.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor),
            fieldMarker.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor),
            fieldMarker.bottomAnchor.constraint(equalTo: inputRow.bottomAnchor),

            inputRowMinHeightConstraint,
            textViewHeightConstraint,
            textViewWrapper.topAnchor.constraint(equalTo: inputRow.topAnchor),
            textViewWrapper.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor),
            textViewWrapper.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor),
            textViewWrapper.bottomAnchor.constraint(equalTo: inputRow.bottomAnchor),

            textView.topAnchor.constraint(equalTo: textViewWrapper.topAnchor),
            textView.leadingAnchor.constraint(equalTo: textViewWrapper.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: textViewWrapper.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: textViewWrapper.bottomAnchor),

            inlineHintLabel.topAnchor.constraint(equalTo: inputRow.topAnchor, constant: ComposerTextView.insets.top),
            inlineHintLabel.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor, constant: ComposerTextView.insets.left),
            inlineHintLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: inputRow.trailingAnchor, constant: -ComposerTextView.insets.right),

            clearButton.widthAnchor.constraint(equalToConstant: ComposerIconButton.size.width),
            clearButton.heightAnchor.constraint(equalToConstant: ComposerIconButton.size.height),
            clearButton.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor),
            clearButtonBottomConstraint,
        ])
    }

    func update(
        from props: ComposerInputBarRepresentable,
        coordinator: ComposerInputBarRepresentable.Coordinator,
        dock: ComposerPanelDock?
    ) {
        onAttach = props.onAttach
        onCancelAccessory = props.onCancelAccessory
        onDismissLinkPreview = props.onDismissLinkPreview
        onToggleEmoji = props.onToggleEmoji
        onCamera = props.onCamera
        onDictation = props.onDictation
        onClearInline = props.onClearInline
        onSend = props.onSend
        onExpand = props.onExpand

        let animated = configured && window != nil && !props.reduceMotion
        let font = ComposerTextView.font(props.dynamicTypeSize)
        let rowHeight = ComposerTextView.singleLineHeight(font)
        let cardRadius = floor(rowHeight / 2)
        let rowLift = max(0, (rowHeight - Self.buttonSize) / 2)
        let rowLiftChanged = abs(rowLift - currentRowLift) > 0.5
        currentRowLift = rowLift
        clearButtonBottomConstraint.constant = -rowLift
        inputRowMinHeightConstraint.constant = rowHeight

        // Interactive Liquid Glass on the central card (only rebuild effect when tint changes)
        if currentCardRadius != cardRadius {
            currentCardRadius = cardRadius
            cardGlassView.cornerConfiguration = .uniformCorners(radius: .fixed(cardRadius))
        }
        let glassTint = props.theme.chrome.glassPanelTint
        if currentGlassTint != .some(glassTint) {
            currentGlassTint = .some(glassTint)
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = glassTint.map(UIColor.init)
            effect.isInteractive = true
            cardGlassView.effect = effect
        }

        // Leading attach button styling & discard animation
        let iconColor = UIColor(props.theme.composer.inputText)
        attachBox.paperclip.tintColor = iconColor
        attachBox.fadingClip.tintColor = iconColor
        attachBox.setGlass(tint: glassTint)
        attachBox.control.accessibilityLabel =
            props.isEditing ? String(localized: "Cancel editing") : String(localized: "Attach")
        if attachBox.discardedAt != props.discardedAt {
            attachBox.discardedAt = props.discardedAt
            if let started = props.discardedAt, !props.reduceMotion {
                attachBox.playDiscard(since: started)
            } else {
                attachBox.stopDiscard()
            }
        }

        // In-field buttons styling
        stickerButton.tintColor = iconColor
        stickerButton.accessibilityLabel =
            props.keyboard == .panel ? String(localized: "Show keyboard") : String(localized: "Show stickers and emoji")
        let showsKeyboard = props.keyboard == .panel
        if stickerButton.showsKeyboard != showsKeyboard {
            stickerButton.showsKeyboard = showsKeyboard
            let swap = {
                self.stickerButton.keyboard.alpha = showsKeyboard ? 1 : 0
                self.stickerButton.sticker.alpha = showsKeyboard ? 0 : 1
            }
            if animated {
                UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseInOut, animations: swap)
            } else {
                swap()
            }
        }
        cameraButton.tintColor = iconColor
        cameraButton.isEnabled = !props.isEditing
        dictationButton.tintColor = iconColor
        clearButton.tintColor = UIColor(props.theme.composer.placeholderText)

        // Expand button styling
        expandBox.chevron.tintColor = iconColor
        expandBox.setGlass(tint: glassTint)
        expandBox.control.accessibilityLabel =
            props.panelExpanded ? String(localized: "Collapse") : String(localized: "Expand")
        if expandBox.expanded != props.panelExpanded {
            let target = props.panelExpanded ? CGAffineTransform(scaleX: 1, y: -1) : .identity
            if expandBox.expanded == nil || !animated {
                expandBox.chevron.transform = target
            } else {
                UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                    self.expandBox.chevron.transform = target
                }
            }
            expandBox.expanded = props.panelExpanded
        }

        // Send button styling (prominentGlass tinted with accent); defer disabled tint when hiding.
        let sendHidingNow = currentSendShown && !props.showsExternalSend
        let sendBg = props.sendEnabled ? UIColor(props.theme.accentFill) : UIColor.systemGray3
        let sendFg =
            props.sendEnabled ? UIColor(props.theme.composer.sendButtonIcon) : UIColor(props.theme.composer.placeholderText)
        if !sendHidingNow {
            sendButton.tintColor = sendBg
            sendButton.configuration?.baseForegroundColor = sendFg
        }
        sendButton.accessibilityLabel = props.sendLabel

        // Text view content, RTL-aware base & trailing overlap insets, and placeholder
        textView.onPasteMedia = props.onPasteMedia
        textView.inputPaused = props.panelActive
        textView.tintColor = UIColor(props.theme.accent)
        let paddingChanged = props.innerTrailingPadding != currentInnerTrailingPadding
        currentInnerTrailingPadding = props.innerTrailingPadding
        let inlineTrailingOverlap =
            (props.showEmojiToggle ? ComposerStickerToggle.size.width : 0)
            + (props.showCameraButton ? ComposerCameraButton.size.width : 0)
            + (props.showDictationButton ? ComposerDictationToggle.size.width : 0)
            + props.innerTrailingPadding
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var textInset = UIEdgeInsets(
            top: ComposerTextView.insets.top,
            left: isRTL ? ComposerTextView.insets.right : ComposerTextView.insets.left,
            bottom: ComposerTextView.insets.bottom,
            right: isRTL ? ComposerTextView.insets.left : ComposerTextView.insets.right)
        if isRTL {
            textInset.left += inlineTrailingOverlap
        } else {
            textInset.right += inlineTrailingOverlap
        }
        if textView.textContainerInset != textInset { textView.textContainerInset = textInset }
        textView.verticalScrollIndicatorInsets = UIEdgeInsets(top: 10, left: 0, bottom: rowHeight, right: 4)
        textView.configurePlaceholder(
            text: String(localized: "Message"),
            font: font,
            color: UIColor(props.theme.composer.placeholderText))

        let textColor = UIColor(props.theme.composer.inputText)
        let tint = UIColor(props.theme.accent)
        let programmaticTextOrFontChanged = textView.text != props.text || textView.baseFont != font
        if programmaticTextOrFontChanged || textView.markupColor != textColor
            || textView.inlineSearch != props.inlineSearch || textView.accentColor != tint || textView.mentions != props.mentions
        {
            coordinator.isUpdating = true
            defer { coordinator.isUpdating = false }
            if programmaticTextOrFontChanged {
                textView.baseFont = font
                textView.font = font
                textView.typingAttributes = ComposerTextView.attributes(font)
                textView.attributedText = NSAttributedString(string: props.text, attributes: ComposerTextView.attributes(font))
            }
            textView.markupColor = textColor
            textView.inlineSearch = props.inlineSearch
            textView.mentions = props.mentions
            textView.accentColor = tint
            textView.restyle()
        }
        textView.updatePlaceholderVisibility()

        // Inline hint (`@gif ...`)
        if let hint = props.inlineHint, !hint.isEmpty {
            let attr = NSMutableAttributedString(
                string: props.text, attributes: [.font: font, .foregroundColor: UIColor.clear])
            attr.append(
                NSAttributedString(
                    string: hint,
                    attributes: [.font: font, .foregroundColor: UIColor(props.theme.composer.placeholderText)]))
            inlineHintLabel.attributedText = attr
            inlineHintLabel.alpha = 1
        } else {
            inlineHintLabel.alpha = 0
        }

        // Sticker panel dock & inputView swap
        if props.keyboard == .panel, let dock {
            var panel = props.stickerPanel
            panel.onInsert = { [weak textView] in textView?.insertText($0) }
            panel.onDelete = { [weak textView] in textView?.deleteBackward() }
            dock.update(panel, paused: props.panelActive)
        }
        let desiredInput = props.keyboard == .panel ? coordinator.noKeyboard : nil
        if textView.inputView !== desiredInput {
            textView.inputView = desiredInput
            if textView.isFirstResponder { textView.reloadInputViews() }
        }
        if let insert = props.mentionInsert, insert.id != coordinator.appliedInsert {
            coordinator.appliedInsert = insert.id
            DispatchQueue.main.async { [weak textView] in textView?.replace(insert) }
        }
        if props.focused != textView.isFirstResponder {
            DispatchQueue.main.async { [weak textView, weak coordinator] in
                guard let textView, let coordinator else { return }
                let wantsFocus = coordinator.parent.focused
                if wantsFocus, let window = textView.window, window.isKeyWindow,
                    window.windowScene == nil || window.windowScene?.activationState == .foregroundActive,
                    !textView.isFirstResponder
                {
                    textView.becomeFirstResponder()
                } else if !wantsFocus, textView.isFirstResponder {
                    _ = textView.resignFirstResponder()
                }
            }
        }

        // Measure text height at the target card width before animating controls so programmatic changes
        // (clear-on-send, edit mode, width transitions) stay synchronized with the card and history.
        let targetWidth = cardWidth(
            forTotalWidth: bounds.width,
            panelActive: props.panelActive,
            externalTrailing: props.externalTrailingSlot)
        let measured = measureTextHeight(forCardWidth: targetWidth)
        if programmaticTextOrFontChanged {
            pendingTextHeightAnimated = nil
            if animated {
                scheduleTextHeightUpdate(animated: true)
            } else {
                applyTextHeight(measured, animated: false)
            }
        } else if pendingTextHeightAnimated == nil, abs(measured - currentTextHeight) > 0.5 {
            if animated {
                scheduleTextHeightUpdate(animated: true)
            } else {
                applyTextHeight(measured, animated: false)
            }
        }

        // Accessories (pre-laid out clipped wrappers, zero LateFadeIn)
        updateAccessories(
            mode: props.mode,
            replyDisabled: props.replyDisabled,
            linkURL: props.panelActive ? nil : props.linkPreviewURL,
            linkPreview: props.linkPreview,
            theme: props.theme,
            dynamicTypeSize: props.dynamicTypeSize,
            animated: animated)

        // Coordinated single-animator control state update
        applyControlsState(
            isEditing: props.isEditing,
            panelActive: props.panelActive,
            showSend: props.showsExternalSend,
            sendEnabled: props.sendEnabled,
            sendBg: sendBg,
            sendFg: sendFg,
            showExpand: props.panelShown && !props.showsExternalSend && !props.panelActive,
            externalTrailingSlot: props.externalTrailingSlot,
            showEmoji: props.showEmojiToggle && !props.panelActive,
            showCamera: props.showCameraButton && !props.panelActive,
            showDictation: props.showDictationButton && !props.panelActive,
            showClear: props.showClearButton && !props.panelActive,
            paddingChanged: paddingChanged || rowLiftChanged,
            animated: animated)

        configured = true
    }

    func cardWidth(
        forTotalWidth width: CGFloat,
        panelActive: Bool? = nil,
        externalTrailing: Bool? = nil
    ) -> CGFloat {
        let isPanelActive = panelActive ?? currentPanelActive
        let hasExternalTrailing = externalTrailing ?? (currentExternalTrailing == true)
        let horizontalOverhead: CGFloat =
            (isPanelActive ? 0 : Self.buttonSize + Self.elementGap)
            + (hasExternalTrailing ? Self.buttonSize + Self.elementGap : 0)
        return max(80, width - horizontalOverhead)
    }

    func measureTextHeight(forCardWidth width: CGFloat? = nil) -> CGFloat {
        let resolvedWidth: CGFloat =
            if let width, width > 0 {
                width
            } else if textView.bounds.width > 0 {
                textView.bounds.width
            } else {
                cardWidth(forTotalWidth: bounds.width)
            }
        let fitting = textView.sizeThatFits(CGSize(width: resolvedWidth, height: .greatestFiniteMagnitude)).height
        let font = textView.baseFont
        return max(
            ComposerTextView.singleLineHeight(font),
            min(ceil(fitting), ceil(ComposerTextView.maxHeight(font))))
    }

    func scheduleTextHeightUpdate(animated: Bool) {
        pendingTextHeightAnimated = animated
        setNeedsLayout()
    }

    private func applyTextHeight(_ newHeight: CGFloat, animated: Bool) {
        guard abs(newHeight - currentTextHeight) > 0.5 else { return }
        currentTextHeight = newHeight
        textViewHeightConstraint.constant = newHeight
        if animated, window != nil {
            let animator = UIViewPropertyAnimator.composerSpring(
                duration: DiguesMotion.composerHeightResponse,
                damping: DiguesMotion.composerHeightDamping,
                response: DiguesMotion.composerHeightResponse
            )
            animator.addAnimations {
                self.invalidateIntrinsicContentSize()
                self.layoutIfNeeded()
            }
            animator.startAnimation()
        } else {
            invalidateIntrinsicContentSize()
            if window != nil { layoutIfNeeded() }
        }
    }

    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        let cardWidth = cardWidth(forTotalWidth: width)
        let textH = measureTextHeight(forCardWidth: cardWidth)

        var accessoryH: CGFloat = 0
        if isEditShown, let editHeaderView {
            accessoryH +=
                editHeaderView.systemLayoutSizeFitting(
                    CGSize(width: cardWidth, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                ).height
        }
        if currentReplyId != nil, let replyCardView {
            accessoryH +=
                replyCardView.systemLayoutSizeFitting(
                    CGSize(width: cardWidth, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                ).height
        }
        if currentLinkURL != nil {
            if let linkPreviewView {
                let measured =
                    linkPreviewView.systemLayoutSizeFitting(
                        CGSize(width: cardWidth, height: UIView.layoutFittingCompressedSize.height),
                        withHorizontalFittingPriority: .required,
                        verticalFittingPriority: .fittingSizeLevel
                    ).height
                accessoryH += max(LinkAccessoryView.fixedHeight, measured)
            } else {
                accessoryH += LinkAccessoryView.fixedHeight
            }
        }
        return max(Self.buttonSize, textH + accessoryH)
    }

    private func attachAttachBoxIfNeeded(animated: Bool = false) {
        let containerContent = glassContainer.contentView
        guard attachBox.superview == nil else { return }
        UIView.performWithoutAnimation {
            if animated {
                attachBox.alpha = 0
                attachBox.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
            }
            containerContent.insertSubview(attachBox, belowSubview: cardGlassView)
            NSLayoutConstraint.activate([
                attachBox.widthAnchor.constraint(equalToConstant: Self.buttonSize),
                attachBox.heightAnchor.constraint(equalToConstant: Self.buttonSize),
                attachBox.leadingAnchor.constraint(equalTo: containerContent.leadingAnchor),
                attachBox.bottomAnchor.constraint(equalTo: containerContent.bottomAnchor),
            ])
            if animated, window != nil {
                layoutIfNeeded()
            }
        }
    }

    private func layoutInlineButtons(showEmoji: Bool, showCamera: Bool, showDictation: Bool, animated: Bool) {
        // Order from trailing edge inwards: dictation, camera, sticker (same visual order as before).
        let ordered: [(UIView, Bool)] = [
            (dictationButton, showDictation),
            (cameraButton, showCamera),
            (stickerButton, showEmoji),
        ]
        if !animated {
            NSLayoutConstraint.deactivate(inlineButtonConstraints)
            inlineButtonConstraints.removeAll()
            var trailingAnchor = inputRow.trailingAnchor
            var trailingGap = -currentInnerTrailingPadding
            for (button, shown) in ordered {
                if shown {
                    if button.superview !== inputRow { inputRow.addSubview(button) }
                    button.alpha = 1
                    button.transform = .identity
                    button.isUserInteractionEnabled = true
                    inlineButtonConstraints.append(
                        button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: trailingGap))
                    inlineButtonConstraints.append(
                        button.bottomAnchor.constraint(equalTo: inputRow.bottomAnchor, constant: -currentRowLift))
                    trailingAnchor = button.leadingAnchor
                    trailingGap = 0
                } else if button.superview === inputRow {
                    button.removeFromSuperview()
                }
            }
            NSLayoutConstraint.activate(inlineButtonConstraints)
            return
        }

        // Insert newly shown buttons at their target slot without animating their entrance position,
        // while keeping constraint changes for surviving visible buttons animatable by the controls animator.
        var inserted: [UIView] = []
        UIView.performWithoutAnimation {
            for (button, shown) in ordered where shown && button.superview !== inputRow {
                button.alpha = 0
                button.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
                inputRow.addSubview(button)
                inserted.append(button)
            }
        }
        NSLayoutConstraint.deactivate(inlineButtonConstraints)
        inlineButtonConstraints.removeAll()
        var trailingAnchor = inputRow.trailingAnchor
        var trailingGap = -currentInnerTrailingPadding
        for (button, shown) in ordered {
            let present = shown || button.superview === inputRow
            guard present else { continue }
            inlineButtonConstraints.append(button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: trailingGap))
            inlineButtonConstraints.append(
                button.bottomAnchor.constraint(equalTo: inputRow.bottomAnchor, constant: -currentRowLift))
            if shown {
                trailingAnchor = button.leadingAnchor
                trailingGap = 0
            }
        }
        NSLayoutConstraint.activate(inlineButtonConstraints)
        if !inserted.isEmpty {
            // Place newly inserted buttons at their final origin before scaling them in.
            UIView.performWithoutAnimation { inputRow.layoutIfNeeded() }
        }
    }

    // MARK: Single-Animator Coordinated Controls

    private func applyControlsState(
        isEditing: Bool,
        panelActive: Bool,
        showSend: Bool,
        sendEnabled: Bool,
        sendBg: UIColor,
        sendFg: UIColor,
        showExpand: Bool,
        externalTrailingSlot: Bool,
        showEmoji: Bool,
        showCamera: Bool,
        showDictation: Bool,
        showClear: Bool,
        paddingChanged: Bool,
        animated: Bool
    ) {
        let needsLayout =
            currentCardLeadingHidden != panelActive
            || currentExternalTrailing != externalTrailingSlot
            || currentEmojiShown != showEmoji
            || currentCameraShown != showCamera
            || currentDictationShown != showDictation
            || paddingChanged

        let sendHiding = currentSendShown && !showSend
        let anythingChanged =
            needsLayout
            || currentIsEditing != isEditing
            || currentSendShown != showSend
            || currentExpandShown != showExpand
            || currentAttachHidden != panelActive
            || currentPanelActive != panelActive
            || currentClearShown != showClear

        currentSendEnabled = sendEnabled
        guard anythingChanged || !configured else {
            if showSend {
                sendButton.isEnabled = sendEnabled
                sendButton.tintColor = sendBg
                sendButton.configuration?.baseForegroundColor = sendFg
            }
            return
        }

        controlsGeneration += 1
        let generation = controlsGeneration

        let animator: UIViewPropertyAnimator? =
            animated
            ? UIViewPropertyAnimator.composerSpring(
                duration: DiguesMotion.composerControlsResponse,
                damping: DiguesMotion.composerControlsDamping,
                response: DiguesMotion.composerControlsResponse
            )
            : nil

        // Leading attach button (+ <-> x rotation, hide when recording/dictating)
        if !panelActive {
            attachAttachBoxIfNeeded(animated: animator != nil)
        }
        let attachTransform: CGAffineTransform =
            panelActive
            ? CGAffineTransform(scaleX: 0.1, y: 0.1)
            : .identity
        let plusTransform: CGAffineTransform =
            isEditing ? CGAffineTransform(rotationAngle: .pi / 4) : .identity

        layoutInlineButtons(
            showEmoji: showEmoji, showCamera: showCamera, showDictation: showDictation, animated: animator != nil)

        let updateViews = {
            self.attachBox.alpha = panelActive ? 0 : 1
            self.attachBox.transform = attachTransform
            self.attachBox.paperclip.transform = plusTransform

            // Fade wrapper rather than `textView` itself so UITextView keeps first responder and keyboard.
            self.textViewWrapper.alpha = panelActive ? 0 : 1

            Self.applyToggle(self.sendButton, visible: showSend)
            Self.applyToggle(self.expandBox, visible: showExpand)
            Self.applyToggle(self.clearButton, visible: showClear)

            if animator != nil {
                Self.applyInlineToggle(self.stickerButton, visible: showEmoji)
                Self.applyInlineToggle(self.cameraButton, visible: showCamera)
                Self.applyInlineToggle(self.dictationButton, visible: showDictation)
            }

            self.cardLeadingConstraint.constant = panelActive ? 0 : Self.buttonSize + Self.elementGap
            self.cardTrailingConstraint.constant = externalTrailingSlot ? -(Self.buttonSize + Self.elementGap) : 0

            if needsLayout {
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
        }

        // Update Send isEnabled & tint after hide animation finishes so it never flashes grey while shrinking.
        if !sendHiding {
            sendButton.isEnabled = sendEnabled
            sendButton.tintColor = sendBg
            sendButton.configuration?.baseForegroundColor = sendFg
        }

        currentIsEditing = isEditing
        currentSendShown = showSend
        currentExpandShown = showExpand
        currentAttachHidden = panelActive
        currentPanelActive = panelActive
        currentCardLeadingHidden = panelActive
        currentExternalTrailing = externalTrailingSlot
        currentEmojiShown = showEmoji
        currentCameraShown = showCamera
        currentDictationShown = showDictation
        currentClearShown = showClear

        if let animator {
            animator.addAnimations(updateViews)
            animator.addCompletion { [weak self] _ in
                guard let self, self.controlsGeneration == generation else { return }
                if !self.currentSendShown {
                    self.sendButton.isEnabled = self.currentSendEnabled
                }
                if self.currentPanelActive {
                    self.attachBox.removeFromSuperview()
                }
                if !self.currentEmojiShown, self.stickerButton.superview === self.inputRow {
                    self.stickerButton.removeFromSuperview()
                }
                if !self.currentCameraShown, self.cameraButton.superview === self.inputRow {
                    self.cameraButton.removeFromSuperview()
                }
                if !self.currentDictationShown, self.dictationButton.superview === self.inputRow {
                    self.dictationButton.removeFromSuperview()
                }
            }
            animator.startAnimation()
        } else {
            updateViews()
            if sendHiding { sendButton.isEnabled = sendEnabled }
            if panelActive { attachBox.removeFromSuperview() }
        }
    }

    private static func applyToggle(_ view: UIView, visible: Bool) {
        view.alpha = visible ? 1 : 0
        view.transform = visible ? .identity : CGAffineTransform(scaleX: 0.1, y: 0.1)
        view.isUserInteractionEnabled = visible
    }

    private static func applyInlineToggle(_ view: UIView, visible: Bool) {
        guard view.superview != nil else { return }
        view.alpha = visible ? 1 : 0
        view.transform = visible ? .identity : CGAffineTransform(scaleX: 0.1, y: 0.1)
        view.isUserInteractionEnabled = visible
    }

    // MARK: Pre-Laid-Out Clipped Accessory Wrappers (Zero LateFadeIn)

    private func updateAccessories(
        mode: ComposerMode?,
        replyDisabled: Bool,
        linkURL: URL?,
        linkPreview: LinkPreview?,
        theme: DiguesTheme,
        dynamicTypeSize: DynamicTypeSize,
        animated: Bool
    ) {
        let wantsEdit: Bool
        let replyMessage: ChatMessage?
        switch mode {
        case .edit:
            wantsEdit = true
            replyMessage = nil
        case .reply(let message):
            wantsEdit = false
            replyMessage = message
        case nil:
            wantsEdit = false
            replyMessage = nil
        }

        updateEditAccessory(visible: wantsEdit, theme: theme, dynamicTypeSize: dynamicTypeSize, animated: animated)
        updateReplyAccessory(
            message: replyMessage, disabled: replyDisabled, theme: theme, dynamicTypeSize: dynamicTypeSize, animated: animated)
        updateLinkAccessory(
            url: linkURL, preview: linkPreview, theme: theme, dynamicTypeSize: dynamicTypeSize, animated: animated)
    }

    private func accessoryAnimator() -> UIViewPropertyAnimator {
        UIViewPropertyAnimator.composerSpring(
            duration: DiguesMotion.composerAccessoryResponse,
            damping: DiguesMotion.composerAccessoryDamping,
            response: DiguesMotion.composerAccessoryResponse
        )
    }

    private func updateEditAccessory(
        visible: Bool, theme: DiguesTheme, dynamicTypeSize: DynamicTypeSize, animated: Bool
    ) {
        editHeaderView?.apply(theme: theme, dynamicTypeSize: dynamicTypeSize)
        guard visible != isEditShown else { return }
        isEditShown = visible

        if visible {
            let header =
                editHeaderView
                ?? {
                    let v = EditAccessoryView()
                    v.translatesAutoresizingMaskIntoConstraints = false
                    editWrapper.addSubview(v)
                    NSLayoutConstraint.activate([
                        v.bottomAnchor.constraint(equalTo: editWrapper.bottomAnchor),
                        v.leadingAnchor.constraint(equalTo: editWrapper.leadingAnchor),
                        v.trailingAnchor.constraint(equalTo: editWrapper.trailingAnchor),
                    ])
                    editHeaderView = v
                    return v
                }()
            header.apply(theme: theme, dynamicTypeSize: dynamicTypeSize)
            UIView.performWithoutAnimation {
                editWrapper.layoutIfNeeded()
                if animated { header.alpha = 0 }
            }
            let expand = {
                header.alpha = 1
                self.editHeightConstraint.isActive = false
                self.editHeightConstraint = header.topAnchor.constraint(equalTo: self.editWrapper.topAnchor)
                self.editHeightConstraint.isActive = true
                self.layoutIfNeeded()
            }
            if animated {
                let animator = accessoryAnimator()
                animator.addAnimations(expand)
                animator.startAnimation()
            } else {
                expand()
            }
        } else {
            let collapse = {
                self.editHeaderView?.alpha = 0
                self.editHeightConstraint.isActive = false
                self.editHeightConstraint = self.editWrapper.heightAnchor.constraint(equalToConstant: 0)
                self.editHeightConstraint.isActive = true
                self.layoutIfNeeded()
            }
            if animated {
                let animator = accessoryAnimator()
                animator.addAnimations(collapse)
                animator.startAnimation()
            } else {
                collapse()
            }
        }
    }

    private func updateReplyAccessory(
        message: ChatMessage?, disabled: Bool, theme: DiguesTheme, dynamicTypeSize: DynamicTypeSize, animated: Bool
    ) {
        if message == nil, currentReplyId == nil { return }
        if let message, message.id == currentReplyId {
            replyCardView?.configure(message: message, disabled: disabled, theme: theme, dynamicTypeSize: dynamicTypeSize)
            return
        }
        currentReplyId = message?.id

        let oldView = replyCardView
        let oldConstraints = replyConstraints

        if let message {
            let card = ReplyAccessoryView { [weak self] in self?.onCancelAccessory() }
            card.configure(message: message, disabled: disabled, theme: theme, dynamicTypeSize: dynamicTypeSize)
            card.translatesAutoresizingMaskIntoConstraints = false
            replyWrapper.addSubview(card)
            // Pin to bottomAnchor so expanding the wrapper reveals the card upward without clipping the author line.
            NSLayoutConstraint.activate([
                card.bottomAnchor.constraint(equalTo: replyWrapper.bottomAnchor),
                card.leadingAnchor.constraint(equalTo: replyWrapper.leadingAnchor),
                card.trailingAnchor.constraint(equalTo: replyWrapper.trailingAnchor),
            ])
            UIView.performWithoutAnimation {
                replyWrapper.setNeedsLayout()
                replyWrapper.layoutIfNeeded()
                if animated { card.alpha = 0 }
            }
            let newConstraints = [card.topAnchor.constraint(equalTo: replyWrapper.topAnchor)]
            replyCardView = card
            replyConstraints = newConstraints

            let reveal = {
                oldView?.alpha = 0
                card.alpha = 1
                NSLayoutConstraint.deactivate(oldConstraints)
                NSLayoutConstraint.activate(newConstraints)
                self.layoutIfNeeded()
            }
            if animated {
                let animator = accessoryAnimator()
                animator.addAnimations(reveal)
                animator.addCompletion { _ in oldView?.removeFromSuperview() }
                animator.startAnimation()
            } else {
                oldView?.removeFromSuperview()
                reveal()
            }
        } else {
            let newConstraints = [replyWrapper.heightAnchor.constraint(equalToConstant: 0)]
            replyCardView = nil
            replyConstraints = newConstraints

            let collapse = {
                oldView?.alpha = 0
                NSLayoutConstraint.deactivate(oldConstraints)
                NSLayoutConstraint.activate(newConstraints)
                self.layoutIfNeeded()
            }
            if animated {
                let animator = accessoryAnimator()
                animator.addAnimations(collapse)
                animator.addCompletion { _ in oldView?.removeFromSuperview() }
                animator.startAnimation()
            } else {
                oldView?.removeFromSuperview()
                collapse()
            }
        }
    }

    private func updateLinkAccessory(
        url: URL?, preview: LinkPreview?, theme: DiguesTheme, dynamicTypeSize: DynamicTypeSize, animated: Bool
    ) {
        if let url {
            let view =
                linkPreviewView
                ?? {
                    let v = LinkAccessoryView { [weak self] in self?.onDismissLinkPreview() }
                    v.translatesAutoresizingMaskIntoConstraints = false
                    linkWrapper.addSubview(v)
                    NSLayoutConstraint.activate([
                        v.bottomAnchor.constraint(equalTo: linkWrapper.bottomAnchor),
                        v.leadingAnchor.constraint(equalTo: linkWrapper.leadingAnchor),
                        v.trailingAnchor.constraint(equalTo: linkWrapper.trailingAnchor),
                    ])
                    linkPreviewView = v
                    return v
                }()
            view.configure(url: url, preview: preview, theme: theme, dynamicTypeSize: dynamicTypeSize)
            guard currentLinkURL == nil else {
                currentLinkURL = url
                return
            }
            currentLinkURL = url
            UIView.performWithoutAnimation {
                NSLayoutConstraint.deactivate(linkConstraints)
                linkConstraints = [linkWrapper.heightAnchor.constraint(equalToConstant: 0)]
                NSLayoutConstraint.activate(linkConstraints)
                linkWrapper.layoutIfNeeded()
                if animated { view.alpha = 0 }
            }
            let expand = {
                view.alpha = 1
                NSLayoutConstraint.deactivate(self.linkConstraints)
                self.linkConstraints = [view.topAnchor.constraint(equalTo: self.linkWrapper.topAnchor)]
                NSLayoutConstraint.activate(self.linkConstraints)
                self.layoutIfNeeded()
            }
            if animated {
                let animator = accessoryAnimator()
                animator.addAnimations(expand)
                animator.startAnimation()
            } else {
                expand()
            }
        } else {
            guard currentLinkURL != nil, let view = linkPreviewView else { return }
            currentLinkURL = nil
            let collapse = {
                view.alpha = 0
                NSLayoutConstraint.deactivate(self.linkConstraints)
                self.linkConstraints = [self.linkWrapper.heightAnchor.constraint(equalToConstant: 0)]
                NSLayoutConstraint.activate(self.linkConstraints)
                self.layoutIfNeeded()
            }
            if animated {
                let animator = accessoryAnimator()
                animator.addAnimations(collapse)
                animator.startAnimation()
            } else {
                collapse()
            }
        }
    }
}

// MARK: - Native UIKit Accessory Subviews

private final class EditAccessoryView: UIView {
    private let icon = UIImageView(
        image: UIImage(systemName: "pencil", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)))
    private let label = UILabel()
    private let titleMarker = SendSourceMarker.Marker()

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        label.text = String(localized: "Edit Message")
        label.font = DiguesSystemFont.uiFont(size: 15, weight: .semibold)

        titleMarker.kind = .replyTitle
        titleMarker.isUserInteractionEnabled = false
        titleMarker.translatesAutoresizingMaskIntoConstraints = false
        label.addSubview(titleMarker)

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            titleMarker.topAnchor.constraint(equalTo: label.topAnchor),
            titleMarker.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            titleMarker.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            titleMarker.bottomAnchor.constraint(equalTo: label.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(theme: DiguesTheme, dynamicTypeSize: DynamicTypeSize) {
        let color = UIColor(theme.composer.inputText)
        icon.tintColor = color
        label.textColor = color
        label.font = DiguesFont(size: 15, weight: .semibold).uiFont(for: dynamicTypeSize)
    }
}

private final class ReplyAccessoryView: UIView {
    private let card = UIView()
    private let stripe = UIView()
    private let authorLabel = UILabel()
    private let snippetLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let closeCircle = UIView()

    private let replyMarker = SendSourceMarker.Marker()
    private let lineMarker = SendSourceMarker.Marker()
    private let titleMarker = SendSourceMarker.Marker()
    private let textMarker = SendSourceMarker.Marker()

    init(onClose: @escaping () -> Void) {
        super.init(frame: .zero)
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        replyMarker.kind = .reply
        replyMarker.isUserInteractionEnabled = false
        replyMarker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(replyMarker)

        stripe.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stripe)

        lineMarker.kind = .replyLine
        lineMarker.isUserInteractionEnabled = false
        lineMarker.translatesAutoresizingMaskIntoConstraints = false
        stripe.addSubview(lineMarker)

        authorLabel.numberOfLines = 1
        titleMarker.kind = .replyTitle
        titleMarker.isUserInteractionEnabled = false
        titleMarker.translatesAutoresizingMaskIntoConstraints = false
        authorLabel.addSubview(titleMarker)

        snippetLabel.numberOfLines = 2
        textMarker.kind = .replyText
        textMarker.isUserInteractionEnabled = false
        textMarker.translatesAutoresizingMaskIntoConstraints = false
        snippetLabel.addSubview(textMarker)

        let textStack = UIStackView(arrangedSubviews: [authorLabel, snippetLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(textStack)

        closeCircle.layer.cornerRadius = 11
        closeCircle.isUserInteractionEnabled = false
        closeCircle.translatesAutoresizingMaskIntoConstraints = false
        let xmark = UIImageView(
            image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)))
        xmark.translatesAutoresizingMaskIntoConstraints = false
        closeCircle.addSubview(xmark)

        closeButton.accessibilityLabel = String(localized: "Cancel reply")
        closeButton.addAction(UIAction { _ in onClose() }, for: .primaryActionTriggered)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addSubview(closeCircle)
        card.addSubview(closeButton)

        NSLayoutConstraint.activate([
            replyMarker.topAnchor.constraint(equalTo: topAnchor),
            replyMarker.leadingAnchor.constraint(equalTo: leadingAnchor),
            replyMarker.trailingAnchor.constraint(equalTo: trailingAnchor),
            replyMarker.bottomAnchor.constraint(equalTo: bottomAnchor),

            card.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stripe.topAnchor.constraint(equalTo: card.topAnchor),
            stripe.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stripe.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stripe.widthAnchor.constraint(equalToConstant: 4),

            lineMarker.topAnchor.constraint(equalTo: stripe.topAnchor),
            lineMarker.leadingAnchor.constraint(equalTo: stripe.leadingAnchor),
            lineMarker.trailingAnchor.constraint(equalTo: stripe.trailingAnchor),
            lineMarker.bottomAnchor.constraint(equalTo: stripe.bottomAnchor),

            textStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            textStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            textStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            textStack.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),

            closeButton.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
            closeButton.widthAnchor.constraint(equalToConstant: 30),
            closeButton.heightAnchor.constraint(equalToConstant: 30),

            closeCircle.centerXAnchor.constraint(equalTo: closeButton.centerXAnchor),
            closeCircle.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            closeCircle.widthAnchor.constraint(equalToConstant: 22),
            closeCircle.heightAnchor.constraint(equalToConstant: 22),

            xmark.centerXAnchor.constraint(equalTo: closeCircle.centerXAnchor),
            xmark.centerYAnchor.constraint(equalTo: closeCircle.centerYAnchor),

            titleMarker.topAnchor.constraint(equalTo: authorLabel.topAnchor),
            titleMarker.leadingAnchor.constraint(equalTo: authorLabel.leadingAnchor),
            titleMarker.trailingAnchor.constraint(equalTo: authorLabel.trailingAnchor),
            titleMarker.bottomAnchor.constraint(equalTo: authorLabel.bottomAnchor),

            textMarker.topAnchor.constraint(equalTo: snippetLabel.topAnchor),
            textMarker.leadingAnchor.constraint(equalTo: snippetLabel.leadingAnchor),
            textMarker.trailingAnchor.constraint(equalTo: snippetLabel.trailingAnchor),
            textMarker.bottomAnchor.constraint(equalTo: snippetLabel.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(message: ChatMessage, disabled: Bool, theme: DiguesTheme, dynamicTypeSize: DynamicTypeSize) {
        closeButton.isEnabled = !disabled
        authorLabel.font = DiguesTypography.replyAuthor.uiFont(for: dynamicTypeSize)
        snippetLabel.font = DiguesTypography.replySnippet.uiFont(for: dynamicTypeSize)
        let name = message.overrideSenderName ?? message.sender.displayName
        authorLabel.text = name
        snippetLabel.text =
            message.text.isEmpty
            ? (([BubbleContentKind.media, .sticker].contains(BubbleContentKind(message)) ? message.kindName : nil)
                ?? message.fileName ?? message.kindName ?? String(localized: "Message"))
            : MessageMarkup.preview(message.text)

        let textColor = UIColor(theme.composer.inputText)
        authorLabel.textColor = textColor
        snippetLabel.textColor = textColor.withAlphaComponent(0.90)
        card.backgroundColor = theme.isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.06)
        stripe.backgroundColor = theme.isDark ? UIColor.white.withAlphaComponent(0.45) : UIColor.black.withAlphaComponent(0.24)
        closeCircle.backgroundColor =
            theme.isDark ? UIColor.white.withAlphaComponent(0.16) : UIColor.black.withAlphaComponent(0.08)
        closeCircle.subviews.first?.tintColor = textColor.withAlphaComponent(0.85)
    }
}

private final class LinkAccessoryView: UIView {
    static let fixedHeight: CGFloat = 52

    private let bar = UIView()
    private let siteLabel = UILabel()
    private let detailLabel = UILabel()
    private let thumbnail = UIImageView()
    private let closeButton = UIButton(type: .system)

    init(onClose: @escaping () -> Void) {
        super.init(frame: .zero)
        bar.layer.cornerRadius = 1
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)

        siteLabel.numberOfLines = 1
        detailLabel.numberOfLines = 1

        let textStack = UIStackView(arrangedSubviews: [siteLabel, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textStack)

        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 4
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.isHidden = true
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbnail)

        closeButton.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)),
            for: .normal)
        closeButton.accessibilityLabel = String(localized: "Remove link preview")
        closeButton.addAction(UIAction { _ in onClose() }, for: .primaryActionTriggered)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.fixedHeight),

            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            bar.widthAnchor.constraint(equalToConstant: 2),

            textStack.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 8),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: thumbnail.leadingAnchor, constant: -6),

            thumbnail.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            thumbnail.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: 38),
            thumbnail.heightAnchor.constraint(equalToConstant: 38),

            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(url: URL, preview: LinkPreview?, theme: DiguesTheme, dynamicTypeSize: DynamicTypeSize) {
        siteLabel.font = DiguesTypography.replyAuthor.uiFont(for: dynamicTypeSize)
        detailLabel.font = DiguesTypography.replySnippet.uiFont(for: dynamicTypeSize)
        let accent = UIColor(theme.accent)
        let text = UIColor(theme.composer.inputText)
        bar.backgroundColor = accent
        siteLabel.textColor = accent
        detailLabel.textColor = text
        closeButton.tintColor = text.withAlphaComponent(0.7)

        siteLabel.text = preview?.site ?? url.host() ?? url.absoluteString
        let detail: String
        if let preview {
            let title = preview.title == preview.site ? nil : preview.title
            detail = title ?? preview.description ?? preview.title ?? url.absoluteString
        } else {
            detail = url.absoluteString
        }
        detailLabel.text = detail

        if let image = preview?.image {
            thumbnail.image = image
            thumbnail.isHidden = false
        } else {
            thumbnail.image = nil
            thumbnail.isHidden = true
        }
    }
}

private extension UIViewPropertyAnimator {
    static func composerSpring(
        duration: TimeInterval,
        damping: CGFloat,
        response: CGFloat,
        initialVelocity: CGVector = .zero
    ) -> UIViewPropertyAnimator {
        let stiffness = pow(2 * .pi / response, 2)
        let dampingCoeff = 4 * .pi * damping / response
        let timing = UISpringTimingParameters(
            mass: 1,
            stiffness: stiffness,
            damping: dampingCoeff,
            initialVelocity: initialVelocity
        )
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.isUserInteractionEnabled = true
        return animator
    }
}
