import Chatmail
import SwiftUI
import UIKit

/// Native inline card (`A1` + `H1`) for `webxdc-native` `secret` v1 messages.
/// Inputs live in `SecretSheetViewController` (pure UIKit `.insetGrouped` sheet), never inside the chat bubble.
struct SecretBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: SecretReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    @Environment(\.chatActions) private var actions
    @State private var showingSheet = false
    @State private var expiredTick = false

    var body: some View {
        if let snapshot = state.snapshot {
            let isExpiredNow =
                snapshot.state == .open
                && (expiredTick || Int(Date().timeIntervalSince1970) >= snapshot.expiresAt)
            let isTerminal = snapshot.state != .open || isExpiredNow

            NativeHairlineCardHost(
                model: cardModel(for: snapshot, isTerminal: isTerminal, isExpiredNow: isExpiredNow),
                maxWidth: maxWidth
            )
            .transaction { $0.animation = nil }
            .task(id: snapshot.expiresAt) {
                expiredTick = false
                guard snapshot.state == .open else { return }
                let remaining = Double(snapshot.expiresAt) - Date().timeIntervalSince1970
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                expiredTick = true
            }
            .sheet(isPresented: $showingSheet) {
                NativeUIKitSheetPresenter {
                    SecretSheetViewController(
                        accountId: actions.accountId,
                        messageId: message.id,
                        snapshot: snapshot,
                        onDismiss: { showingSheet = false }
                    )
                }
            }
        }
    }

    private func cardModel(
        for snapshot: SecretSnapshot, isTerminal: Bool, isExpiredNow: Bool
    ) -> NativeHairlineCardModel {
        let heading =
            snapshot.title
            ?? snapshot.prompt.split(separator: "\n").first.map(String.init)
            ?? String(localized: "Secret")

        if isTerminal {
            let outcome: NativeCardOutcome
            if snapshot.state == .received {
                outcome = NativeCardOutcome(
                    symbolName: "checkmark", text: String(localized: "Saved securely"), tone: .positive)
            } else if snapshot.state == .cancelled {
                outcome = NativeCardOutcome(
                    symbolName: "minus.circle", text: String(localized: "Declined"), tone: .neutral)
            } else if snapshot.state == .expired || isExpiredNow {
                outcome = NativeCardOutcome(
                    symbolName: "clock", text: String(localized: "Expired"), tone: .neutral)
            } else {
                outcome = NativeCardOutcome(
                    symbolName: "lock.fill", text: String(localized: "Closed"), tone: .neutral)
            }
            return NativeHairlineCardModel(title: heading, outcome: outcome)
        }

        let isPending = state.pendingAction != nil
        let canAct = actions.canSend() && !isPending
        let hostMeta = snapshot.allowedHosts.isEmpty ? nil : snapshot.allowedHosts.joined(separator: ", ")
        let errorText =
            snapshot.error ?? SecretStore.shared.errorMessage(accountId: actions.accountId, messageId: message.id)

        let declineAction = NativeCardAction(
            id: "decline",
            title: state.pendingAction == .dismiss
                ? String(localized: "Declining…") : String(localized: "Decline"),
            role: .muted,
            isEnabled: canAct
        ) {
            Task {
                await SecretStore.shared.dismiss(
                    accountId: actions.accountId, messageId: message.id, expectedSeq: snapshot.seq)
            }
        }

        let enterAction = NativeCardAction(
            id: "enter",
            title: state.pendingAction == .submit
                ? String(localized: "Sending…") : String(localized: "Enter"),
            role: .primary,
            isEnabled: canAct
        ) {
            showingSheet = true
        }

        return NativeHairlineCardModel(
            title: heading,
            body: snapshot.prompt,
            metadata: hostMeta,
            errorText: errorText,
            actionRows: [NativeCardActionRow([declineAction, enterAction])],
            prefersFullWidth: true
        )
    }
}

/// Pure UIKit `.insetGrouped` sheet for entering `secret` v1 credentials outside the chat bubble.
final class SecretSheetViewController: UITableViewController, UITextFieldDelegate {
    private let accountId: Int
    private let messageId: Int
    private let snapshot: SecretSnapshot
    private let onDismiss: () -> Void

    private var values: [String: String] = [:]
    private var revealedFields: Set<String> = []
    private var isSubmitting = false
    private var errorText: String?

    private enum SectionKind {
        case url(URL)
        case field(SecretField)
    }

    private var sections: [SectionKind] = []

    init(accountId: Int, messageId: Int, snapshot: SecretSnapshot, onDismiss: @escaping () -> Void) {
        self.accountId = accountId
        self.messageId = messageId
        self.snapshot = snapshot
        self.onDismiss = onDismiss
        self.errorText = snapshot.error ?? SecretStore.shared.errorMessage(accountId: accountId, messageId: messageId)
        super.init(style: .insetGrouped)

        if let url = snapshot.url {
            sections.append(.url(url))
        }
        for field in snapshot.fields {
            sections.append(.field(field))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = snapshot.title ?? String(localized: "Secret request")
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in
                self?.values.removeAll()
                self?.onDismiss()
            }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Send"),
            style: .prominent,
            target: self,
            action: #selector(handleSubmit)
        )
        updateSubmitEnabled()
    }

    private func canSubmit() -> Bool {
        guard !isSubmitting else { return false }
        var hasAny = false
        for field in snapshot.fields {
            let trimmed = (values[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !field.optional && trimmed.isEmpty { return false }
            if !trimmed.isEmpty { hasAny = true }
        }
        return hasAny
    }

    private func updateSubmitEnabled() {
        navigationItem.rightBarButtonItem?.isEnabled = canSubmit()
    }

    @objc private func handleSubmit() {
        guard canSubmit() else { return }
        isSubmitting = true
        updateSubmitEnabled()
        let payload = values
        Task { [weak self] in
            guard let self else { return }
            let ok = await SecretStore.shared.submit(
                accountId: accountId,
                messageId: messageId,
                expectedSeq: snapshot.seq,
                values: payload
            )
            self.isSubmitting = false
            if ok {
                self.values.removeAll()
                self.onDismiss()
            } else {
                self.errorText = SecretStore.shared.errorMessage(accountId: accountId, messageId: messageId)
                self.updateSubmitEnabled()
                self.tableView.reloadData()
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .url:
            return nil
        case .field(let field):
            return field.optional ? field.label : "\(field.label) *"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == sections.count - 1 else { return nil }
        var lines: [String] = []
        if let errorText, !errorText.isEmpty {
            lines.append(errorText)
        }
        if !snapshot.allowedHosts.isEmpty {
            lines.append(String(localized: "Allowed for: \(snapshot.allowedHosts.joined(separator: ", "))"))
        }
        lines.append(privacyNote(for: snapshot.retention))
        return lines.joined(separator: "\n")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section] {
        case .url(let url):
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = url.host ?? url.absoluteString
            content.image = UIImage(systemName: "arrow.up.right.square")
            content.textProperties.color = view.tintColor
            cell.contentConfiguration = content
            return cell

        case .field(let field):
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none

            let tf = UITextField()
            tf.placeholder = field.placeholder
            tf.text = values[field.id] ?? ""
            tf.isSecureTextEntry = field.kind == .secret && !revealedFields.contains(field.id)
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
            tf.spellCheckingType = .no
            tf.textContentType = textContentType(for: field.autocomplete)
            tf.clearButtonMode = field.kind == .text ? .whileEditing : .never
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.addAction(
                UIAction { [weak self, weak tf] _ in
                    self?.values[field.id] = tf?.text ?? ""
                    self?.updateSubmitEnabled()
                },
                for: .editingChanged
            )
            cell.contentView.addSubview(tf)

            if field.kind == .secret {
                let eye = UIButton(type: .system)
                let isRevealed = revealedFields.contains(field.id)
                eye.setImage(UIImage(systemName: isRevealed ? "eye.slash" : "eye"), for: .normal)
                eye.tintColor = .secondaryLabel
                eye.accessibilityLabel = isRevealed ? String(localized: "Hide") : String(localized: "Show")
                eye.translatesAutoresizingMaskIntoConstraints = false
                eye.addAction(
                    UIAction { [weak self, weak tf, weak eye] _ in
                        guard let self else { return }
                        if self.revealedFields.contains(field.id) {
                            self.revealedFields.remove(field.id)
                        } else {
                            self.revealedFields.insert(field.id)
                        }
                        let nowRevealed = self.revealedFields.contains(field.id)
                        tf?.isSecureTextEntry = !nowRevealed
                        eye?.setImage(UIImage(systemName: nowRevealed ? "eye.slash" : "eye"), for: .normal)
                        eye?.accessibilityLabel = nowRevealed ? String(localized: "Hide") : String(localized: "Show")
                    },
                    for: .touchUpInside
                )
                cell.contentView.addSubview(eye)
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
                    tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
                    eye.leadingAnchor.constraint(equalTo: tf.trailingAnchor, constant: 4),
                    eye.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    eye.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                    eye.widthAnchor.constraint(equalToConstant: 44),
                    eye.heightAnchor.constraint(equalToConstant: 44),
                ])
            } else {
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    tf.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
                    tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
                ])
            }
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .url(let url) = sections[indexPath.section] {
            UIApplication.shared.open(url)
        }
    }

    private func textContentType(for autocomplete: SecretAutocomplete) -> UITextContentType? {
        switch autocomplete {
        case .off: nil
        case .username: .username
        case .password: .password
        case .oneTimeCode: .oneTimeCode
        }
    }

    private func privacyNote(for retention: SecretRetention) -> String {
        switch retention {
        case .ephemeral: String(localized: "Sealed for this bot · Cleared after use")
        case .task: String(localized: "Sealed for this bot · Cleared when task ends")
        case .vault: String(localized: "Sealed for this bot · Saved to vault")
        }
    }
}
