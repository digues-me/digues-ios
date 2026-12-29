import UIKit

/// One-time bottom sheet explaining double-tap to edit on the user's own messages.
@MainActor
final class DoubleTapToEditSheetController: UIViewController, UISheetPresentationControllerDelegate {
    static let seenKey = "digues.doubleTapToEditSeen"

    private let defaults: UserDefaults
    private var onDismiss: (() -> Void)?
    private var didFinish = false

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    let acknowledgeButton = UIButton(type: .system)

    static func hasSeen(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: seenKey)
    }

    init(defaults: UserDefaults = .standard, onDismiss: @escaping () -> Void) {
        self.defaults = defaults
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let icon = UIImageView(
            image: UIImage(
                systemName: "hand.tap",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
            )
        )
        icon.tintColor = .label
        icon.contentMode = .scaleAspectFit
        icon.setContentCompressionResistancePriority(.required, for: .vertical)

        let titleLabel = UILabel()
        titleLabel.text = String(
            localized: "Double Tap to Edit",
            comment: "Title for the first-time onboarding sheet shown when double-tapping your own message to edit it"
        )
        titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let messageLabel = UILabel()
        messageLabel.text = String(
            localized: "Quickly tap twice on your messages to edit them.",
            comment: "Body text for the first-time double-tap to edit onboarding sheet"
        )
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textColor = .label
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        var buttonConfig = UIButton.Configuration.filled()
        buttonConfig.cornerStyle = .capsule
        buttonConfig.baseBackgroundColor = .tertiarySystemFill
        buttonConfig.baseForegroundColor = .label
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20)
        buttonConfig.title = String(
            localized: "Got it",
            comment: "Dismiss button for the double-tap to edit onboarding sheet"
        )
        buttonConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
            return outgoing
        }
        acknowledgeButton.configuration = buttonConfig
        acknowledgeButton.addAction(
            UIAction { [weak self] _ in
                self?.acknowledge()
            },
            for: .touchUpInside
        )
        acknowledgeButton.translatesAutoresizingMaskIntoConstraints = false
        acknowledgeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true

        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(icon)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(messageLabel)
        contentStack.addArrangedSubview(acknowledgeButton)
        contentStack.setCustomSpacing(16, after: icon)
        contentStack.setCustomSpacing(8, after: titleLabel)
        contentStack.setCustomSpacing(24, after: messageLabel)

        scrollView.alwaysBounceVertical = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        view.addSubview(scrollView)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 28),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -24),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
            acknowledgeButton.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.sheetPresentationController?.invalidateDetents()
        }

        configureSheetPresentation()
    }

    private func configureSheetPresentation() {
        guard let sheet = sheetPresentationController else { return }
        sheet.delegate = self
        sheet.prefersGrabberVisible = false
        sheet.prefersEdgeAttachedInCompactHeight = true
        let fitId = UISheetPresentationController.Detent.Identifier("doubleTapToEditFit")
        sheet.detents = [
            .custom(identifier: fitId) { [weak self] context in
                guard let self else { return 260 }
                let safeWidth = view.safeAreaLayoutGuide.layoutFrame.width
                let availableWidth = safeWidth > 0 ? safeWidth : (view.bounds.width > 0 ? view.bounds.width : 390)
                let width = max(240, availableWidth - 48)
                let fitted = contentStack.systemLayoutSizeFitting(
                    CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                )
                return min(context.maximumDetentValue, ceil(fitted.height) + 44)
            }
        ]
    }

    private func acknowledge() {
        DiguesHaptics.impact(.light)
        dismiss(animated: true) { [weak self] in
            self?.finishIfNeeded()
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finishIfNeeded()
    }

    private func finishIfNeeded() {
        guard !didFinish else { return }
        didFinish = true
        defaults.set(true, forKey: Self.seenKey)
        let completion = onDismiss
        onDismiss = nil
        completion?()
    }
}
