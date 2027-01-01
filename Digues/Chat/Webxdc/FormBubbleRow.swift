import Chatmail
import SwiftUI
import UIKit

/// Native inline chat card (`A1` + `H1`) for `webxdc-native` `form` v1.
/// Keeps a minimal bubble in the chat feed and opens pure UIKit `.insetGrouped` sheets for editing and viewing answers.
struct FormBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: FormReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    @Environment(\.chatActions) private var actions
    @State private var showEditSheet = false
    @State private var showSummarySheet = false
    @State private var expiredTick = false

    var body: some View {
        if let snapshot = state.snapshot {
            let isExpiredNow: Bool = {
                guard snapshot.state == .open, let exp = snapshot.expiresAt else { return false }
                return expiredTick || Int(Date().timeIntervalSince1970) >= exp
            }()
            let isTerminal = snapshot.state.isTerminal || isExpiredNow

            NativeHairlineCardHost(
                model: cardModel(for: snapshot, isTerminal: isTerminal, isExpiredNow: isExpiredNow),
                maxWidth: maxWidth
            )
            .transaction { $0.animation = nil }
            .task(id: snapshot.expiresAt) {
                expiredTick = false
                guard snapshot.state == .open, let exp = snapshot.expiresAt else { return }
                let remaining = Double(exp) - Date().timeIntervalSince1970
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                expiredTick = true
            }
            .sheet(isPresented: $showEditSheet) {
                NativeUIKitSheetPresenter {
                    FormSheetViewController(
                        accountId: actions.accountId,
                        messageId: message.id,
                        snapshot: snapshot,
                        onDismiss: { showEditSheet = false }
                    )
                }
            }
            .sheet(isPresented: $showSummarySheet) {
                NativeUIKitSheetPresenter {
                    FormSummarySheetViewController(
                        snapshot: snapshot,
                        onDismiss: { showSummarySheet = false }
                    )
                }
            }
        }
    }

    private func cardModel(
        for snapshot: FormSnapshot, isTerminal: Bool, isExpiredNow: Bool
    ) -> NativeHairlineCardModel {
        let heading = snapshot.title ?? String(localized: "Form")

        if snapshot.state == .submitted {
            let hasValues = !(snapshot.values?.isEmpty ?? true)
            let outcome = NativeCardOutcome(
                symbolName: "checkmark",
                text: String(localized: "Submitted"),
                tone: .positive,
                showsDisclosure: hasValues
            )
            return NativeHairlineCardModel(
                title: heading,
                outcome: outcome,
                onTapCard: hasValues ? { showSummarySheet = true } : nil
            )
        }

        if isTerminal {
            let outcome: NativeCardOutcome =
                if isExpiredNow || snapshot.state == .expired {
                    NativeCardOutcome(symbolName: "clock", text: String(localized: "Expired"), tone: .neutral)
                } else {
                    NativeCardOutcome(symbolName: "minus.circle", text: String(localized: "Cancelled"), tone: .neutral)
                }
            return NativeHairlineCardModel(title: heading, outcome: outcome)
        }

        let errorText: String? =
            if let err = snapshot.error {
                err
            } else if snapshot.fields.contains(where: { $0.error != nil }) {
                String(localized: "Please check highlighted fields")
            } else {
                nil
            }

        let isPending = state.pendingAction != nil
        let canAct = !isPending && actions.canSend()
        let cancelAction = NativeCardAction(
            id: "cancel",
            title: String(localized: "Cancel"),
            role: .muted,
            isEnabled: canAct
        ) {
            let seq = snapshot.seq
            Task {
                await FormStore.shared.dismiss(
                    accountId: actions.accountId, messageId: message.id, expectedSeq: seq)
            }
        }
        let fillAction = NativeCardAction(
            id: "fill",
            title: isPending ? String(localized: "Sending…") : (snapshot.submitLabel ?? String(localized: "Fill in")),
            role: .primary,
            isEnabled: canAct
        ) {
            showEditSheet = true
        }

        return NativeHairlineCardModel(
            title: heading,
            body: snapshot.prompt,
            errorText: errorText,
            actionRows: [NativeCardActionRow([cancelAction, fillAction])],
            prefersFullWidth: true
        )
    }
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
            case .date(let withTime, _, _, let def):
                if let def {
                    self.values[field.id] = .date(def)
                } else if field.required {
                    self.values[field.id] = .date(Self.dateFormatter(withTime: withTime).string(from: Date()))
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = snapshot.title ?? String(localized: "Form")
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.handleCancel() }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Send"),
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

    private func handleCancel() {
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
                let alert = UIAlertController(
                    title: nil,
                    message: String(localized: "Could not send message."),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
                self.present(alert, animated: true)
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
        // Toggles show their label inside the row itself, so never duplicate it in the section header.
        if case .toggle = field.kind { return nil }
        return field.required ? "\(field.label) *" : field.label
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let field = snapshot.fields[section]
        if let err = field.error { return err }
        return field.hint
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let field = snapshot.fields[indexPath.section]
        switch field.kind {
        case .text(_, let maxLen, let hint, _):
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let tf = UITextField()
            tf.placeholder = field.hint ?? field.label
            if case .text(let s) = values[field.id] { tf.text = s }
            tf.clearButtonMode = .whileEditing
            switch hint {
            case .email:
                tf.keyboardType = .emailAddress
                tf.autocapitalizationType = .none
            case .url:
                tf.keyboardType = .URL
                tf.autocapitalizationType = .none
            case .phone:
                tf.keyboardType = .phonePad
            case nil:
                break
            }
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.addAction(
                UIAction { [weak self, weak tf] _ in
                    guard let self, let text = tf?.text else { return }
                    let trimmed = String(text.prefix(maxLen))
                    if trimmed != text { tf?.text = trimmed }
                    self.values[field.id] = .text(trimmed)
                    self.updateSubmitEnabled()
                },
                for: .editingChanged
            )
            cell.contentView.addSubview(tf)
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                tf.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
                tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
            ])
            return cell

        case .number(let minVal, let maxVal, _, _):
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let tf = UITextField()
            tf.keyboardType = (minVal ?? 0) < 0 ? .numbersAndPunctuation : .decimalPad
            var placeholderParts: [String] = []
            if let minVal { placeholderParts.append("≥ \(FormValue.number(minVal).displayText)") }
            if let maxVal { placeholderParts.append("≤ \(FormValue.number(maxVal).displayText)") }
            tf.placeholder = placeholderParts.isEmpty ? "0" : placeholderParts.joined(separator: ", ")
            if case .number(let n) = values[field.id] { tf.text = FormValue.number(n).displayText }
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.addAction(
                UIAction { [weak self, weak tf] _ in
                    guard let self else { return }
                    let raw = (tf?.text ?? "").replacingOccurrences(of: ",", with: ".")
                    if let parsed = Double(raw), parsed.isFinite {
                        self.values[field.id] = .number(parsed)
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
                tf.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
                tf.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
            ])
            return cell

        case .toggle:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            var config = cell.defaultContentConfiguration()
            config.text = field.label
            cell.contentConfiguration = config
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
            return cell

        case .choice(let options, _, _):
            let opt = options[indexPath.row]
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            var config = cell.defaultContentConfiguration()
            config.text = opt.label
            config.secondaryText = opt.description
            cell.contentConfiguration = config
            let selected: Set<String> = {
                if case .choice(let arr) = values[field.id] { return Set(arr) }
                return []
            }()
            cell.accessoryType = selected.contains(opt.id) ? .checkmark : .none
            return cell

        case .date(let withTime, _, _, _):
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let picker = UIDatePicker()
            picker.datePickerMode = withTime ? .dateAndTime : .date
            picker.preferredDatePickerStyle = .compact
            picker.translatesAutoresizingMaskIntoConstraints = false
            let fmt = Self.dateFormatter(withTime: withTime)
            if case .date(let str) = values[field.id], let d = fmt.date(from: str) {
                picker.date = d
            }
            picker.addAction(
                UIAction { [weak self, weak picker] _ in
                    guard let self, let picker else { return }
                    self.values[field.id] = .date(fmt.string(from: picker.date))
                    self.updateSubmitEnabled()
                },
                for: .valueChanged
            )
            cell.contentView.addSubview(picker)
            NSLayoutConstraint.activate([
                picker.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                picker.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 6),
                picker.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -6),
            ])
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let field = snapshot.fields[indexPath.section]
        guard case .choice(let options, let selection, _) = field.kind else { return }
        let opt = options[indexPath.row]
        var current: [String] = {
            if case .choice(let arr) = values[field.id] { return arr }
            return []
        }()
        if selection == .single {
            current = [opt.id]
        } else if let idx = current.firstIndex(of: opt.id) {
            current.remove(at: idx)
        } else {
            current.append(opt.id)
        }
        values[field.id] = .choice(current)
        tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
        updateSubmitEnabled()
    }

    private static func dateFormatter(withTime: Bool) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = withTime ? TimeZone(secondsFromGMT: 0) : TimeZone.current
        f.dateFormat = withTime ? "yyyy-MM-dd'T'HH:mm:ss'Z'" : "yyyy-MM-dd"
        return f
    }
}

/// Pure UIKit read-only sheet displaying submitted `form` v1 answers when tapping the collapsed card.
final class FormSummarySheetViewController: UITableViewController {
    private let snapshot: FormSnapshot
    private let onDismiss: () -> Void
    private let rows: [(label: String, value: String)]

    init(snapshot: FormSnapshot, onDismiss: @escaping () -> Void) {
        self.snapshot = snapshot
        self.onDismiss = onDismiss
        let values = snapshot.values ?? [:]
        self.rows = snapshot.fields.compactMap { field in
            guard let val = values[field.id] else { return nil }
            return (field.label, val.displayText)
        }
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = snapshot.title ?? String(localized: "Form")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.onDismiss() }
        )
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.selectionStyle = .none
        var cfg = cell.defaultContentConfiguration()
        cfg.text = rows[indexPath.row].label
        cfg.secondaryText = rows[indexPath.row].value
        cell.contentConfiguration = cfg
        return cell
    }
}
