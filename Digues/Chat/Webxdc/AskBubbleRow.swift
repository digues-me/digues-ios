import Chatmail
import SwiftUI
import UIKit

/// Native inline card (`A1` + `H1`) for `webxdc-native` `ask` v1 messages.
/// Simple single-select approvals/questions render edge-to-edge hairline actions inline;
/// multi-select, batch multi-question wizards, command details, and resolved inspections open pure UIKit sheets.
struct AskBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: AskReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    @Environment(\.chatActions) private var actions
    @State private var showingAskSheet = false
    @State private var showingDetailsSheet = false

    var body: some View {
        if let snapshot = state.snapshot {
            NativeHairlineCardHost(
                model: cardModel(for: snapshot),
                maxWidth: maxWidth
            )
            .transaction { $0.animation = nil }
            .sheet(isPresented: $showingAskSheet) {
                NativeUIKitSheetPresenter {
                    AskSheetViewController(
                        accountId: actions.accountId,
                        messageId: message.id,
                        snapshot: snapshot,
                        pendingAction: state.pendingAction,
                        canSend: actions.canSend(),
                        onDismiss: { showingAskSheet = false }
                    )
                }
            }
            .sheet(isPresented: $showingDetailsSheet) {
                NativeUIKitSheetPresenter {
                    NativeCardDetailSheetViewController(
                        title: snapshot.title ?? String(localized: "Details"),
                        details: snapshot.details ?? "",
                        onDismiss: { showingDetailsSheet = false }
                    )
                }
            }
        }
    }

    private func cardModel(for snapshot: AskSnapshot) -> NativeHairlineCardModel {
        let isResolved = snapshot.state != .open || state.pendingAction != nil
        if isResolved {
            return resolvedModel(for: snapshot)
        }

        let opensSheet =
            snapshot.questions != nil
            || snapshot.selection == .multiple
            || snapshot.options.count > 3

        let canInteract = actions.canSend() && snapshot.state == .open && state.pendingAction == nil
        let errorText = AskStore.shared.errorMessage(accountId: actions.accountId, messageId: message.id)

        let title = snapshot.title ?? (snapshot.prompt.isEmpty ? nil : snapshot.prompt)
        let body: String? =
            if snapshot.title != nil, !snapshot.prompt.isEmpty {
                snapshot.prompt
            } else if let questions = snapshot.questions, !questions.isEmpty {
                questions.compactMap { $0.title ?? ($0.prompt.isEmpty ? nil : $0.prompt) }
                    .prefix(3)
                    .joined(separator: " · ")
            } else {
                nil
            }

        if opensSheet {
            let answerAction = NativeCardAction(
                id: "answer",
                title: String(localized: "Answer"),
                role: .primary,
                isEnabled: canInteract
            ) {
                showingAskSheet = true
            }
            return NativeHairlineCardModel(
                title: title,
                body: body,
                codePreview: snapshot.details,
                onTapCodePreview: snapshot.details != nil ? { showingDetailsSheet = true } : nil,
                errorText: errorText,
                actionRows: [NativeCardActionRow([answerAction])],
                prefersFullWidth: true
            )
        }

        let actionRows = inlineActionRows(for: snapshot, canInteract: canInteract)
        let hasLongContent =
            body != nil || snapshot.details != nil || snapshot.options.contains { $0.label.count > 16 || $0.description != nil }

        return NativeHairlineCardModel(
            title: title,
            body: body,
            codePreview: snapshot.details,
            onTapCodePreview: snapshot.details != nil ? { showingDetailsSheet = true } : nil,
            errorText: errorText,
            actionRows: actionRows,
            prefersFullWidth: hasLongContent
        )
    }

    private func inlineActionRows(for snapshot: AskSnapshot, canInteract: Bool) -> [NativeCardActionRow] {
        let options = snapshot.options
        var rows: [NativeCardActionRow] = []

        func makeAction(_ opt: AskOption, roleOverride: NativeCardActionRole? = nil) -> NativeCardAction {
            let role: NativeCardActionRole =
                roleOverride
                ?? {
                    switch opt.style {
                    case .primary: .primary
                    case .destructive: .destructive
                    case .default: .default
                    }
                }()
            return NativeCardAction(
                id: opt.id,
                title: opt.label,
                subtitle: opt.description,
                role: role,
                isEnabled: canInteract
            ) {
                let seq = snapshot.seq
                Task {
                    await AskStore.shared.submitAnswer(
                        accountId: actions.accountId,
                        messageId: message.id,
                        expectedSeq: seq,
                        options: [opt.id],
                        text: nil
                    )
                }
            }
        }

        if options.count == 2,
            options.allSatisfy({ $0.label.count <= 18 && $0.description == nil })
        {
            // Place destructive/secondary on the left, primary on the right (standard iOS alert order).
            if options[0].style == .primary && options[1].style != .primary {
                rows.append(NativeCardActionRow([makeAction(options[1]), makeAction(options[0])]))
            } else {
                rows.append(NativeCardActionRow([makeAction(options[0]), makeAction(options[1])]))
            }
        } else if options.count == 3,
            let primary = options.first(where: { $0.style == .primary }),
            let destructive = options.first(where: { $0.style == .destructive }),
            let secondary = options.first(where: { $0.id != primary.id && $0.id != destructive.id }),
            primary.label.count <= 18, destructive.label.count <= 18,
            primary.description == nil, destructive.description == nil
        {
            rows.append(NativeCardActionRow([makeAction(destructive), makeAction(primary)]))
            rows.append(NativeCardActionRow([makeAction(secondary, roleOverride: .muted)]))
        } else {
            for opt in options {
                rows.append(NativeCardActionRow([makeAction(opt)]))
            }
        }

        if snapshot.allowFreeText {
            let noteAction = NativeCardAction(
                id: "free-text",
                title: String(localized: "Additional notes…"),
                role: .muted,
                isEnabled: canInteract
            ) {
                showingAskSheet = true
            }
            rows.append(NativeCardActionRow([noteAction]))
        }

        return rows
    }

    private func resolvedModel(for snapshot: AskSnapshot) -> NativeHairlineCardModel {
        let heading: String
        if let title = snapshot.title, !title.isEmpty {
            heading = title
        } else if !snapshot.prompt.isEmpty {
            heading = snapshot.prompt
        } else {
            heading = snapshot.questions?.first?.prompt ?? ""
        }

        let outcome: NativeCardOutcome
        if case .dismiss = state.pendingAction {
            outcome = NativeCardOutcome(
                symbolName: "minus.circle", text: String(localized: "Cancelled"), tone: .neutral)
        } else if snapshot.state == .cancelled {
            outcome = NativeCardOutcome(
                symbolName: "minus.circle", text: String(localized: "Cancelled"), tone: .neutral)
        } else if snapshot.state == .expired {
            outcome = NativeCardOutcome(
                symbolName: "clock", text: String(localized: "Expired"), tone: .neutral)
        } else if let questions = snapshot.questions {
            let answers =
                snapshot.answers
                ?? {
                    if case .batchAnswer(_, let list) = state.pendingAction { return list }
                    return []
                }()
            let byId = Dictionary(uniqueKeysWithValues: answers.map { ($0.id, $0) })
            let summaries: [String] = questions.compactMap { q in
                guard let a = byId[q.id] else { return nil }
                let labels = a.options.map { id in q.options.first { $0.id == id }?.label ?? id }
                let parts = [labels.joined(separator: ", "), a.text ?? ""].filter { !$0.isEmpty }
                return parts.isEmpty ? nil : parts.joined(separator: " — ")
            }
            let joined = summaries.joined(separator: " · ")
            outcome = NativeCardOutcome(
                symbolName: "checkmark",
                text: joined.isEmpty ? String(localized: "Answered") : joined,
                tone: .positive,
                showsDisclosure: true
            )
        } else {
            let optionIds: [String] =
                snapshot.answer?.options
                ?? {
                    if case .answer(let opts, _, _) = state.pendingAction { return opts }
                    return []
                }()
            let freeText: String? =
                snapshot.answer?.text
                ?? {
                    if case .answer(_, let text, _) = state.pendingAction { return text }
                    return nil
                }()
            let chosenOpts = optionIds.compactMap { id in snapshot.options.first { $0.id == id } }
            let labels = chosenOpts.map(\.label).joined(separator: ", ")
            let parts = [labels, freeText ?? ""].filter { !$0.isEmpty }
            let text = parts.isEmpty ? String(localized: "Answered") : parts.joined(separator: " — ")
            let isDestructive = chosenOpts.count == 1 && chosenOpts[0].style == .destructive
            outcome = NativeCardOutcome(
                symbolName: isDestructive ? "xmark" : "checkmark",
                text: text,
                tone: isDestructive ? .destructive : .positive,
                showsDisclosure: snapshot.details != nil || !snapshot.prompt.isEmpty
            )
        }

        let canInspect = outcome.showsDisclosure
        return NativeHairlineCardModel(
            title: heading,
            outcome: outcome,
            onTapCard: canInspect ? { showingAskSheet = true } : nil
        )
    }
}

/// Pure UIKit `.insetGrouped` sheet for `ask` v1 multi-select, batch wizards, free-text answers, and resolved inspection.
final class AskSheetViewController: UITableViewController {
    private let accountId: Int
    private let messageId: Int
    private let snapshot: AskSnapshot
    private let pendingAction: AskPendingAction?
    private let canSend: Bool
    private let onDismiss: () -> Void

    private let isReadOnly: Bool
    private var selectedByQuestionId: [String: Set<String>] = [:]
    private var textByQuestionId: [String: String] = [:]
    private var isSubmitting = false

    private struct QuestionItem {
        let id: String
        let title: String?
        let prompt: String
        let details: String?
        let selection: AskSelection
        let options: [AskOption]
        let allowFreeText: Bool
    }

    private let items: [QuestionItem]

    init(
        accountId: Int,
        messageId: Int,
        snapshot: AskSnapshot,
        pendingAction: AskPendingAction?,
        canSend: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.accountId = accountId
        self.messageId = messageId
        self.snapshot = snapshot
        self.pendingAction = pendingAction
        self.canSend = canSend
        self.onDismiss = onDismiss
        self.isReadOnly = snapshot.state != .open || pendingAction != nil || !canSend

        if let questions = snapshot.questions {
            self.items = questions.map {
                QuestionItem(
                    id: $0.id, title: $0.title, prompt: $0.prompt, details: $0.details,
                    selection: $0.selection, options: $0.options, allowFreeText: $0.allowFreeText)
            }
            if let answers = snapshot.answers {
                for ans in answers {
                    selectedByQuestionId[ans.id] = Set(ans.options)
                    if let t = ans.text { textByQuestionId[ans.id] = t }
                }
            }
        } else {
            self.items = [
                QuestionItem(
                    id: "_single",
                    title: nil,
                    prompt: snapshot.prompt,
                    details: snapshot.details,
                    selection: snapshot.selection,
                    options: snapshot.options,
                    allowFreeText: snapshot.allowFreeText
                )
            ]
            if let ans = snapshot.answer {
                selectedByQuestionId["_single"] = Set(ans.options)
                if let t = ans.text { textByQuestionId["_single"] = t }
            } else {
                let draft = AskStore.shared.draft(accountId: accountId, messageId: messageId, seq: snapshot.seq)
                selectedByQuestionId["_single"] = draft.selectedOptions
                if !draft.freeText.isEmpty { textByQuestionId["_single"] = draft.freeText }
            }
        }

        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = snapshot.title ?? String(localized: "Answer")
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.onDismiss() }
        )

        if !isReadOnly {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: String(localized: "Send"),
                style: .prominent,
                target: self,
                action: #selector(handleSubmit)
            )
            updateSubmitEnabled()
        }
    }

    private func canSubmit() -> Bool {
        guard !isReadOnly, !isSubmitting else { return false }
        return items.allSatisfy { item in
            let selected = selectedByQuestionId[item.id] ?? []
            let note = (textByQuestionId[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if note.unicodeScalars.count > AskReducer.maxAnswerTextCodePoints { return false }
            return !selected.isEmpty || (item.allowFreeText && !note.isEmpty)
        }
    }

    private func updateSubmitEnabled() {
        navigationItem.rightBarButtonItem?.isEnabled = canSubmit()
    }

    @objc private func handleSubmit() {
        guard canSubmit() else { return }
        isSubmitting = true
        updateSubmitEnabled()

        if snapshot.questions != nil {
            let batchAnswers: [AskBatchAnswer] = items.map { item in
                let selectedSet = selectedByQuestionId[item.id] ?? []
                let ordered = item.options.map(\.id).filter { selectedSet.contains($0) }
                let note = (textByQuestionId[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return AskBatchAnswer(id: item.id, options: ordered, text: note.isEmpty ? nil : note)
            }
            Task { [weak self] in
                guard let self else { return }
                await AskStore.shared.submitBatchAnswer(
                    accountId: accountId, messageId: messageId, expectedSeq: snapshot.seq, answers: batchAnswers)
                self.isSubmitting = false
                self.onDismiss()
            }
        } else {
            let item = items[0]
            let selectedSet = selectedByQuestionId[item.id] ?? []
            let ordered = item.options.map(\.id).filter { selectedSet.contains($0) }
            let note = (textByQuestionId[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            Task { [weak self] in
                guard let self else { return }
                await AskStore.shared.submitAnswer(
                    accountId: accountId, messageId: messageId, expectedSeq: snapshot.seq,
                    options: ordered, text: note.isEmpty ? nil : note)
                self.isSubmitting = false
                self.onDismiss()
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        items.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let item = items[section]
        let hasDetails = item.details != nil ? 1 : 0
        let hasFreeText = (item.allowFreeText && (!isReadOnly || !(textByQuestionId[item.id] ?? "").isEmpty)) ? 1 : 0
        return hasDetails + item.options.count + hasFreeText
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let item = items[section]
        if let title = item.title, !title.isEmpty {
            return item.prompt.isEmpty ? title : "\(title) · \(item.prompt)"
        }
        return item.prompt.isEmpty ? nil : item.prompt
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = items[indexPath.section]
        let hasDetails = item.details != nil
        var row = indexPath.row

        if hasDetails {
            if row == 0 {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = .none
                var cfg = cell.defaultContentConfiguration()
                cfg.text = item.details
                cfg.textProperties.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
                    for: .monospacedSystemFont(ofSize: 12.5, weight: .regular))
                cfg.textProperties.numberOfLines = 0
                cell.contentConfiguration = cfg
                return cell
            }
            row -= 1
        }

        if row < item.options.count {
            let opt = item.options[row]
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.selectionStyle = isReadOnly ? .none : .default
            var cfg = cell.defaultContentConfiguration()
            cfg.text = opt.label
            cfg.secondaryText = opt.description
            if opt.style == .destructive {
                cfg.textProperties.color = .systemRed
            }
            cell.contentConfiguration = cfg
            let isSelected = (selectedByQuestionId[item.id] ?? []).contains(opt.id)
            cell.accessoryType = isSelected ? .checkmark : .none
            return cell
        }

        // Free-text note row
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let tf = UITextField()
        tf.placeholder = String(localized: "Additional notes…")
        tf.text = textByQuestionId[item.id] ?? ""
        tf.isEnabled = !isReadOnly
        tf.clearButtonMode = .whileEditing
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.addAction(
            UIAction { [weak self, weak tf] _ in
                self?.textByQuestionId[item.id] = tf?.text ?? ""
                self?.updateSubmitEnabled()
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
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !isReadOnly else { return }
        let item = items[indexPath.section]
        let offset = item.details != nil ? 1 : 0
        let optIndex = indexPath.row - offset
        guard optIndex >= 0, optIndex < item.options.count else { return }

        let opt = item.options[optIndex]
        var selected = selectedByQuestionId[item.id] ?? []
        if item.selection == .single {
            selected = [opt.id]
        } else if selected.contains(opt.id) {
            selected.remove(opt.id)
        } else {
            selected.insert(opt.id)
        }
        selectedByQuestionId[item.id] = selected
        tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
        updateSubmitEnabled()
    }
}
