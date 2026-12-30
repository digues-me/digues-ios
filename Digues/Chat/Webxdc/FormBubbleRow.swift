import Chatmail
import SwiftUI
import UIKit

/// Native inline chat card for `webxdc-native` `form` v1.
/// Keeps fixed height in the chat feed and opens a pure UIKit `.insetGrouped` sheet for editing.
struct FormBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: FormReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    static func minimumWidth(for maxWidth: CGFloat) -> CGFloat { min(268, max(0, maxWidth)) }

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions

    @State private var showSheet = false

    private var isOutgoing: Bool { message.isOutgoing }
    private var primaryText: Color { isOutgoing ? theme.bubbles.outgoingText : theme.bubbles.incomingText }
    private var secondaryText: Color { isOutgoing ? theme.bubbles.outgoingSecondaryText : theme.bubbles.incomingSecondaryText }
    private var accent: Color { isOutgoing ? theme.bubbles.outgoingAccentControl : theme.bubbles.incomingAccentText }
    private var accentInk: Color {
        accent == Color(hex: 0xFFFFFF) ? theme.bubbles.outgoingFill : DiguesTheme.textColor(over: [accent])
    }

    var body: some View {
        if let snapshot = state.snapshot {
            let isExpiredNow: Bool = {
                guard snapshot.state == .open, let exp = snapshot.expiresAt else { return false }
                return Int(Date().timeIntervalSince1970) >= exp
            }()
            let isTerminal = snapshot.state.isTerminal || isExpiredNow

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: iconName(for: snapshot.state, isExpiredNow: isExpiredNow))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isTerminal ? secondaryText : accent)
                    Text(snapshot.title ?? String(localized: "Form"))
                        .font(DiguesFont(size: 15, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                if let prompt = snapshot.prompt {
                    Text(prompt)
                        .font(DiguesFont(size: 13.5))
                        .foregroundStyle(secondaryText)
                        .lineLimit(2)
                }

                if snapshot.state == .submitted, let values = snapshot.values {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(snapshot.fields) { field in
                            if let val = values[field.id] {
                                Text("\(field.label): \(val.displayText)")
                                    .font(DiguesFont(size: 13))
                                    .foregroundStyle(secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                } else if !isTerminal {
                    Text(statusLine(snapshot: snapshot))
                        .font(DiguesFont(size: 12.5, weight: .medium))
                        .foregroundStyle(snapshot.hasAnyError ? Color.red : secondaryText)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Button {
                            DiguesHaptics.tap()
                            showSheet = true
                        } label: {
                            Text(snapshot.submitLabel ?? String(localized: "Fill in"))
                                .font(DiguesFont(size: 14, weight: .semibold))
                                .foregroundStyle(accentInk)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(accent, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.pendingAction != nil || !actions.canSend())
                    }
                } else {
                    Text(terminalLabel(snapshot.state, isExpiredNow: isExpiredNow))
                        .font(DiguesFont(size: 12.5, weight: .medium))
                        .foregroundStyle(secondaryText)
                }

                if showsMeta {
                    meta.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(minWidth: Self.minimumWidth(for: maxWidth))
            .transaction { $0.animation = nil }
            .sheet(isPresented: $showSheet) {
                FormSheetPresenter(
                    accountId: actions.accountId,
                    messageId: message.id,
                    snapshot: snapshot,
                    onDismiss: { showSheet = false }
                )
            }
        }
    }

    private func iconName(for state: FormState, isExpiredNow: Bool) -> String {
        if isExpiredNow || state == .expired { return "clock" }
        switch state {
        case .open: return "list.clipboard"
        case .submitted: return "checkmark.circle.fill"
        case .cancelled: return "minus.circle"
        case .expired: return "clock"
        }
    }

    private func statusLine(snapshot: FormSnapshot) -> String {
        if state.pendingAction != nil { return String(localized: "Sending…") }
        if let err = snapshot.error { return err }
        if snapshot.fields.contains(where: { $0.error != nil }) {
            return String(localized: "Please check highlighted fields")
        }
        return String(localized: "\(snapshot.fields.count) fields")
    }

    private func terminalLabel(_ state: FormState, isExpiredNow: Bool) -> String {
        if isExpiredNow || state == .expired { return String(localized: "Expired") }
        switch state {
        case .submitted: return String(localized: "Submitted")
        case .cancelled: return String(localized: "Cancelled")
        case .expired: return String(localized: "Expired")
        case .open: return ""
        }
    }
}

private struct FormSheetPresenter: UIViewControllerRepresentable {
    let accountId: Int
    let messageId: Int
    let snapshot: FormSnapshot
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = FormSheetViewController(
            accountId: accountId,
            messageId: messageId,
            snapshot: snapshot,
            onDismiss: onDismiss
        )
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

/// Pure UIKit `.insetGrouped` sheet for editing `form` v1 fields without layout shift in the chat list.
final class FormSheetViewController: UITableViewController {
    private let accountId: Int
    private let messageId: Int
    private let snapshot: FormSnapshot
    private let onDismiss: () -> Void

    private var values: [String: FormValue] = [:]
    private var isSubmitting = false

    init(accountId: Int, messageId: Int, snapshot: FormSnapshot, onDismiss: @escaping () -> Void) {
        self.accountId = accountId
        self.messageId = messageId
        self.snapshot = snapshot
        self.onDismiss = onDismiss
        super.init(style: .insetGrouped)

        let saved = FormStore.shared.draft(accountId: accountId, messageId: messageId)
        for field in snapshot.fields {
            if let existing = saved?[field.id] {
                self.values[field.id] = existing
                continue
            }
            switch field.kind {
            case .text(_, _, _, let def):
                if let def { self.values[field.id] = .text(def) }
            case .number(_, _, _, let def):
                if let def { self.values[field.id] = .number(def) }
            case .toggle(let def):
                self.values[field.id] = .toggle(def)
            case .choice(_, _, let def):
                if let def { self.values[field.id] = .choice(def) }
            case .date(_, _, _, let def):
                if let def { self.values[field.id] = .date(def) }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = snapshot.title ?? String(localized: "Form")
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Cancel"),
            style: .plain,
            target: self,
            action: #selector(handleCancel)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: snapshot.submitLabel ?? String(localized: "Send"),
            style: .prominent,
            target: self,
            action: #selector(handleSubmit)
        )
        updateSubmitEnabled()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        FormStore.shared.saveDraft(values, accountId: accountId, messageId: messageId)
    }

    private func updateSubmitEnabled() {
        let raw = values.mapValues(\.jsonValue)
        let valid = FormModel.validateValues(raw, against: snapshot.fields) != nil
        navigationItem.rightBarButtonItem?.isEnabled = valid && !isSubmitting
    }

    @objc private func handleCancel() {
        FormStore.shared.saveDraft(values, accountId: accountId, messageId: messageId)
        onDismiss()
    }

    @objc private func handleSubmit() {
        guard !isSubmitting else { return }
        isSubmitting = true
        updateSubmitEnabled()
        let submitted = values
        Task { [weak self] in
            guard let self else { return }
            let ok = await FormStore.shared.submit(
                accountId: accountId, messageId: messageId, expectedSeq: snapshot.seq, values: submitted)
            self.isSubmitting = false
            if ok {
                self.onDismiss()
            } else {
                self.updateSubmitEnabled()
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        snapshot.fields.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let field = snapshot.fields[section]
        if case .choice(let options, _, _) = field.kind {
            return options.count
        }
        return 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let field = snapshot.fields[section]
        return field.required ? "\(field.label) *" : field.label
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let field = snapshot.fields[section]
        if let err = field.error { return err }
        return field.hint
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let field = snapshot.fields[indexPath.section]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.selectionStyle = .none

        switch field.kind {
        case .text(_, _, let inputHint, _):
            let tf = UITextField()
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.textContentType = nil
            tf.isSecureTextEntry = false
            tf.placeholder = field.hint ?? field.label
            switch inputHint {
            case .email: tf.keyboardType = .emailAddress
            case .url: tf.keyboardType = .URL
            case .phone: tf.keyboardType = .phonePad
            case nil: tf.keyboardType = .default
            }
            if case .text(let s) = values[field.id] { tf.text = s }
            tf.addAction(
                UIAction { [weak self, weak tf] _ in
                    guard let self else { return }
                    let trimmed = (tf?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        self.values.removeValue(forKey: field.id)
                    } else {
                        self.values[field.id] = .text(trimmed)
                    }
                    self.updateSubmitEnabled()
                },
                for: .editingChanged
            )
            cell.contentView.addSubview(tf)
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                tf.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
                tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            ])

        case .number:
            let tf = UITextField()
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.keyboardType = .decimalPad
            tf.textContentType = nil
            tf.placeholder = field.label
            if case .number(let n) = values[field.id] {
                if let intVal = Int64(exactly: n) {
                    tf.text = String(intVal)
                } else {
                    tf.text = String(n)
                }
            }
            tf.addAction(
                UIAction { [weak self, weak tf] _ in
                    guard let self else { return }
                    let text = (tf?.text ?? "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
                    if let n = Double(text), n.isFinite {
                        self.values[field.id] = .number(n)
                    } else {
                        self.values.removeValue(forKey: field.id)
                    }
                    self.updateSubmitEnabled()
                },
                for: .editingChanged
            )
            cell.contentView.addSubview(tf)
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                tf.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
                tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            ])

        case .toggle:
            cell.textLabel?.text = field.label
            let sw = UISwitch()
            if case .toggle(let b) = values[field.id] { sw.isOn = b }
            sw.addAction(
                UIAction { [weak self, weak sw] _ in
                    guard let self, let sw else { return }
                    self.values[field.id] = .toggle(sw.isOn)
                    self.updateSubmitEnabled()
                },
                for: .valueChanged
            )
            cell.accessoryView = sw

        case .choice(let options, _, _):
            let option = options[indexPath.row]
            cell.selectionStyle = .default
            cell.textLabel?.text = option.label
            cell.detailTextLabel?.text = option.description
            let selected: [String] = {
                if case .choice(let arr) = values[field.id] { return arr }
                return []
            }()
            cell.accessoryType = selected.contains(option.id) ? .checkmark : .none

        case .date(let withTime, _, _, _):
            let picker = UIDatePicker()
            picker.translatesAutoresizingMaskIntoConstraints = false
            picker.datePickerMode = withTime ? .dateAndTime : .date
            picker.preferredDatePickerStyle = .compact
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = withTime ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd"
            if case .date(let s) = values[field.id], let parsed = formatter.date(from: s) {
                picker.date = parsed
            }
            picker.addAction(
                UIAction { [weak self, weak picker] _ in
                    guard let self, let picker else { return }
                    self.values[field.id] = .date(formatter.string(from: picker.date))
                    self.updateSubmitEnabled()
                },
                for: .valueChanged
            )
            cell.textLabel?.text = field.label
            cell.accessoryView = picker
        }

        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let field = snapshot.fields[indexPath.section]
        guard case .choice(let options, let selection, _) = field.kind else { return }
        let chosen = options[indexPath.row].id
        var current: [String] = {
            if case .choice(let arr) = values[field.id] { return arr }
            return []
        }()
        if selection == .single {
            current = current == [chosen] && !field.required ? [] : [chosen]
        } else if let idx = current.firstIndex(of: chosen) {
            current.remove(at: idx)
        } else {
            current.append(chosen)
        }
        if current.isEmpty {
            values.removeValue(forKey: field.id)
        } else {
            values[field.id] = .choice(current)
        }
        tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
        updateSubmitEnabled()
    }
}
