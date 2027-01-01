import PhotosUI
import SwiftUI
import UIKit

/// Pure UIKit modal sheet for creating a new Minai subbot (name, optional instructions, optional photo).
@MainActor final class NewSubbotViewController: UIViewController {
    private let parentBotName: String
    private let onDismiss: @MainActor () -> Void
    private let onCreate: @MainActor (String, String, UIImage?) async throws -> Void

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let avatarButton = UIButton(type: .system)
    private let avatarImageView = UIImageView()
    private let avatarPlaceholder = UIImageView()
    private let photoCaptionButton = UIButton(type: .system)
    private let nameField = UITextField()
    private let instructionsTextView = UITextView()
    private let instructionsPlaceholder = UILabel()

    private var selectedImage: UIImage?
    private var photoPickGeneration = 0
    private var createItem: UIBarButtonItem?
    private var isSubmitting = false

    init(
        parentBotName: String,
        onDismiss: @escaping @MainActor () -> Void,
        onCreate: @escaping @MainActor (String, String, UIImage?) async throws -> Void
    ) {
        self.parentBotName = parentBotName
        self.onDismiss = onDismiss
        self.onCreate = onCreate
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = String(localized: "New Subbot")
        navigationItem.largeTitleDisplayMode = .never

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        let create = UIBarButtonItem(
            title: String(localized: "Create"), style: .prominent, target: self, action: #selector(createTapped))
        create.isEnabled = false
        navigationItem.rightBarButtonItem = create
        createItem = create

        configureLayout()
        updateAvatarPreview()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        nameField.becomeFirstResponder()
    }

    private func configureLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 20
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 20),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        ])

        // Avatar picker header
        let avatarStack = UIStackView()
        avatarStack.axis = .vertical
        avatarStack.alignment = .center
        avatarStack.spacing = 8

        avatarButton.translatesAutoresizingMaskIntoConstraints = false
        avatarButton.backgroundColor = .secondarySystemGroupedBackground
        avatarButton.layer.cornerRadius = 42
        avatarButton.layer.cornerCurve = .continuous
        avatarButton.clipsToBounds = true
        avatarButton.accessibilityLabel = String(localized: "Choose Photo")
        avatarButton.addTarget(self, action: #selector(pickPhotoTapped), for: .touchUpInside)

        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true
        avatarImageView.isUserInteractionEnabled = false
        avatarButton.addSubview(avatarImageView)

        avatarPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        avatarPlaceholder.image = UIImage(systemName: "sparkles")
        avatarPlaceholder.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 30, weight: .medium)
        avatarPlaceholder.tintColor = .tintColor
        avatarPlaceholder.contentMode = .scaleAspectFit
        avatarPlaceholder.isUserInteractionEnabled = false
        avatarButton.addSubview(avatarPlaceholder)

        NSLayoutConstraint.activate([
            avatarButton.widthAnchor.constraint(equalToConstant: 84),
            avatarButton.heightAnchor.constraint(equalToConstant: 84),
            avatarImageView.topAnchor.constraint(equalTo: avatarButton.topAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarButton.bottomAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarButton.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarButton.trailingAnchor),
            avatarPlaceholder.centerXAnchor.constraint(equalTo: avatarButton.centerXAnchor),
            avatarPlaceholder.centerYAnchor.constraint(equalTo: avatarButton.centerYAnchor),
        ])

        photoCaptionButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        photoCaptionButton.titleLabel?.adjustsFontForContentSizeCategory = true
        photoCaptionButton.addTarget(self, action: #selector(pickPhotoTapped), for: .touchUpInside)

        avatarStack.addArrangedSubview(avatarButton)
        avatarStack.addArrangedSubview(photoCaptionButton)
        contentStack.addArrangedSubview(avatarStack)

        // Name card
        let nameCard = makeCard()
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.placeholder = String(localized: "Name")
        nameField.font = .preferredFont(forTextStyle: .body)
        nameField.adjustsFontForContentSizeCategory = true
        nameField.autocapitalizationType = .words
        nameField.returnKeyType = .next
        nameField.clearButtonMode = .whileEditing
        nameField.delegate = self
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        nameCard.addSubview(nameField)
        NSLayoutConstraint.activate([
            nameField.topAnchor.constraint(equalTo: nameCard.topAnchor, constant: 12),
            nameField.bottomAnchor.constraint(equalTo: nameCard.bottomAnchor, constant: -12),
            nameField.leadingAnchor.constraint(equalTo: nameCard.leadingAnchor, constant: 16),
            nameField.trailingAnchor.constraint(equalTo: nameCard.trailingAnchor, constant: -16),
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
        ])
        contentStack.addArrangedSubview(nameCard)

        // Instructions card + footer
        let instructionsGroup = UIStackView()
        instructionsGroup.axis = .vertical
        instructionsGroup.spacing = 8

        let instructionsCard = makeCard()
        instructionsTextView.translatesAutoresizingMaskIntoConstraints = false
        instructionsTextView.backgroundColor = .clear
        instructionsTextView.font = .preferredFont(forTextStyle: .body)
        instructionsTextView.adjustsFontForContentSizeCategory = true
        instructionsTextView.textColor = .label
        instructionsTextView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        instructionsTextView.isScrollEnabled = false
        instructionsTextView.delegate = self
        instructionsCard.addSubview(instructionsTextView)

        instructionsPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        instructionsPlaceholder.text = String(localized: "Instructions (optional)")
        instructionsPlaceholder.font = .preferredFont(forTextStyle: .body)
        instructionsPlaceholder.adjustsFontForContentSizeCategory = true
        instructionsPlaceholder.textColor = .placeholderText
        instructionsPlaceholder.isUserInteractionEnabled = false
        instructionsCard.addSubview(instructionsPlaceholder)

        NSLayoutConstraint.activate([
            instructionsTextView.topAnchor.constraint(equalTo: instructionsCard.topAnchor),
            instructionsTextView.bottomAnchor.constraint(equalTo: instructionsCard.bottomAnchor),
            instructionsTextView.leadingAnchor.constraint(equalTo: instructionsCard.leadingAnchor),
            instructionsTextView.trailingAnchor.constraint(equalTo: instructionsCard.trailingAnchor),
            instructionsTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 108),

            instructionsPlaceholder.topAnchor.constraint(equalTo: instructionsCard.topAnchor, constant: 12),
            instructionsPlaceholder.leadingAnchor.constraint(equalTo: instructionsCard.leadingAnchor, constant: 17),
            instructionsPlaceholder.trailingAnchor.constraint(equalTo: instructionsCard.trailingAnchor, constant: -16),
        ])

        let footer = UILabel()
        footer.text = String(
            localized: "Creates a dedicated subbot managed by \(parentBotName) with its own name, avatar, and conversation.")
        footer.font = .preferredFont(forTextStyle: .footnote)
        footer.adjustsFontForContentSizeCategory = true
        footer.textColor = .secondaryLabel
        footer.numberOfLines = 0

        let footerContainer = UIView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerContainer.addSubview(footer)
        NSLayoutConstraint.activate([
            footer.topAnchor.constraint(equalTo: footerContainer.topAnchor),
            footer.bottomAnchor.constraint(equalTo: footerContainer.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -12),
        ])

        instructionsGroup.addArrangedSubview(instructionsCard)
        instructionsGroup.addArrangedSubview(footerContainer)
        contentStack.addArrangedSubview(instructionsGroup)
    }

    private func makeCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        return card
    }

    private func updateAvatarPreview() {
        avatarImageView.image = selectedImage
        avatarImageView.isHidden = selectedImage == nil
        avatarPlaceholder.isHidden = selectedImage != nil
        photoCaptionButton.setTitle(
            selectedImage == nil ? String(localized: "Add Photo") : String(localized: "Change Photo"),
            for: .normal)
    }

    @objc private func nameChanged() {
        let trimmed = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        createItem?.isEnabled = !isSubmitting && !trimmed.isEmpty && trimmed.count <= 80
    }

    @objc private func cancelTapped() {
        onDismiss()
    }

    @objc private func pickPhotoTapped() {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    @objc private func createTapped() {
        guard !isSubmitting else { return }
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { return }
        let instructions = instructionsTextView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let image = selectedImage

        isSubmitting = true
        navigationController?.isModalInPresentation = true
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
        navigationItem.leftBarButtonItem?.isEnabled = false

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.onCreate(name, instructions, image)
                self.navigationController?.isModalInPresentation = false
                self.onDismiss()
            } catch {
                self.isSubmitting = false
                self.navigationController?.isModalInPresentation = false
                self.navigationItem.rightBarButtonItem = self.createItem
                self.navigationItem.leftBarButtonItem?.isEnabled = true
                self.nameChanged()
                let alert = UIAlertController(
                    title: String(localized: "New Subbot"),
                    message: error.localizedDescription,
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
                self.present(alert, animated: true)
            }
        }
    }
}

extension NewSubbotViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        instructionsTextView.becomeFirstResponder()
        return true
    }
}

extension NewSubbotViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        instructionsPlaceholder.isHidden = !textView.text.isEmpty
    }
}

extension NewSubbotViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
        photoPickGeneration &+= 1
        let expectedGen = photoPickGeneration
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            Task { @MainActor [weak self] in
                guard let self, self.photoPickGeneration == expectedGen else { return }
                self.selectedImage = image
                self.updateAvatarPreview()
            }
        }
    }
}

/// Thin `UIViewControllerRepresentable` host so legacy SwiftUI `PeerInfoScreen` can present `NewSubbotViewController`.
struct NewSubbotSheet: UIViewControllerRepresentable {
    let parentBotName: String
    let onDismiss: @MainActor () -> Void
    let onCreate: @MainActor (String, String, UIImage?) async throws -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = NewSubbotViewController(
            parentBotName: parentBotName, onDismiss: onDismiss, onCreate: onCreate)
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}
