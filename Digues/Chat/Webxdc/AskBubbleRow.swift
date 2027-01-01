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
            let cancelAction = NativeCardAction(
                id: "cancel",
                title: String(localized: "Cancel"),
                role: .muted,
                isEnabled: canInteract
            ) {
                let seq = snapshot.seq
                Task {
                    await AskStore.shared.dismiss(
                        accountId: actions.accountId, messageId: message.id, expectedSeq: seq)
                }
            }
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
                actionRows: [NativeCardActionRow([cancelAction, answerAction])],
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
                rows.append(NativeCardActionRow([makeAction(opt)], style: .list))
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
            rows.append(NativeCardActionRow([noteAction], style: .inputPrompt))
        }

        if snapshot.kind == .question && rows.contains(where: { $0.style == .list }) {
            let cancelAction = NativeCardAction(
                id: "cancel",
                title: String(localized: "Cancel"),
                role: .muted,
                isEnabled: canInteract
            ) {
                let seq = snapshot.seq
                Task {
                    await AskStore.shared.dismiss(
                        accountId: actions.accountId, messageId: message.id, expectedSeq: seq)
                }
            }
            rows.append(NativeCardActionRow([cancelAction], style: .buttons))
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
            outcome = NativeCardOutcome(
                symbolName: "checkmark",
                text: text,
                tone: .positive,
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
    private var submitErrorText: String?
    private var currentStep = 0
    private var stepperTitleView: AskNavStepperView?
    private var headerView: AskQuestionHeaderView?

    private var isSteppedBatch: Bool {
        items.count > 1 && !isReadOnly
    }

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
            } else if case .answer(let opts, let text, _) = pendingAction {
                selectedByQuestionId["_single"] = Set(opts)
                if let text, !text.isEmpty { textByQuestionId["_single"] = text }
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
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.onDismiss() }
        )

        if isSteppedBatch {
            let stepper = AskNavStepperView(
                onPrev: { [weak self] in
                    guard let self else { return }
                    self.jumpToStep(max(0, self.currentStep - 1))
                },
                onNext: { [weak self] in
                    guard let self else { return }
                    self.jumpToStep(min(self.items.count - 1, self.currentStep + 1))
                }
            )
            navigationItem.titleView = stepper
            stepperTitleView = stepper
        } else {
            title = nil
        }

        let header = AskQuestionHeaderView()
        tableView.tableHeaderView = header
        headerView = header

        if !isReadOnly {
            updateNavigationAction()
        }
        refreshHeaderAndStepper()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutQuestionHeader()
    }

    private func layoutQuestionHeader() {
        guard let header = headerView else { return }
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let targetSize = header.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let h = ceil(targetSize.height)
        if abs(header.frame.width - width) > 0.5 || abs(header.frame.height - h) > 0.5 {
            header.frame = CGRect(x: 0, y: 0, width: width, height: h)
            tableView.tableHeaderView = header
        }
    }

    private func isQuestionAnswered(_ item: QuestionItem) -> Bool {
        let selected = selectedByQuestionId[item.id] ?? []
        let note = (textByQuestionId[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if note.unicodeScalars.count > AskReducer.maxAnswerTextCodePoints { return false }
        return !selected.isEmpty || (item.allowFreeText && !note.isEmpty)
    }

    private func canSubmit() -> Bool {
        guard !isReadOnly, !isSubmitting else { return false }
        return items.allSatisfy(isQuestionAnswered)
    }

    private func updateNavigationAction() {
        if isSteppedBatch && currentStep < items.count - 1 {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: String(localized: "Next"),
                style: .prominent,
                target: self,
                action: #selector(handleNextStep)
            )
            navigationItem.rightBarButtonItem?.isEnabled = !isSubmitting
        } else {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: String(localized: "Send"),
                style: .prominent,
                target: self,
                action: #selector(handleSubmit)
            )
            navigationItem.rightBarButtonItem?.isEnabled = canSubmit()
        }
    }

    private func updateSubmitEnabled() {
        updateNavigationAction()
        refreshHeaderAndStepper()
    }

    private func refreshHeaderAndStepper() {
        if isSteppedBatch {
            let item = activeQuestion
            stepperTitleView?.update(
                currentStep: currentStep,
                totalSteps: items.count,
                isCurrentAnswered: isQuestionAnswered(item)
            )
            headerView?.configure(
                title: item.title ?? snapshot.title,
                subtitle: item.prompt.isEmpty ? nil : item.prompt
            )
        } else {
            let singlePrompt = items.count == 1 ? items[0].prompt : snapshot.prompt
            headerView?.configure(
                title: snapshot.title ?? String(localized: "Answer"),
                subtitle: singlePrompt.isEmpty ? nil : singlePrompt
            )
        }
        layoutQuestionHeader()
    }

    @objc private func handleNextStep() {
        jumpToStep(min(items.count - 1, currentStep + 1))
    }

    private func jumpToStep(_ index: Int) {
        guard isSteppedBatch, index >= 0, index < items.count, index != currentStep else { return }
        view.endEditing(true)
        currentStep = index
        submitErrorText = nil
        DiguesHaptics.tap()
        tableView.reloadData()
        updateSubmitEnabled()
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
    }

    @objc private func handleSubmit() {
        guard canSubmit() else { return }
        isSubmitting = true
        submitErrorText = nil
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
                let ok = await AskStore.shared.submitBatchAnswer(
                    accountId: accountId, messageId: messageId, expectedSeq: snapshot.seq, answers: batchAnswers)
                self.isSubmitting = false
                if ok || AskStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot?.state != .open {
                    self.onDismiss()
                } else {
                    self.submitErrorText =
                        AskStore.shared.errorMessage(accountId: accountId, messageId: messageId)
                        ?? String(localized: "Could not send message.")
                    self.updateSubmitEnabled()
                    self.tableView.reloadData()
                }
            }
        } else {
            let item = items[0]
            let selectedSet = selectedByQuestionId[item.id] ?? []
            let ordered = item.options.map(\.id).filter { selectedSet.contains($0) }
            let note = (textByQuestionId[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            Task { [weak self] in
                guard let self else { return }
                let ok = await AskStore.shared.submitAnswer(
                    accountId: accountId, messageId: messageId, expectedSeq: snapshot.seq,
                    options: ordered, text: note.isEmpty ? nil : note)
                self.isSubmitting = false
                if ok || AskStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot?.state != .open {
                    self.onDismiss()
                } else {
                    self.submitErrorText =
                        AskStore.shared.errorMessage(accountId: accountId, messageId: messageId)
                        ?? String(localized: "Could not send message.")
                    self.updateSubmitEnabled()
                    self.tableView.reloadData()
                }
            }
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let lastSection = numberOfSections(in: tableView) - 1
        return section == lastSection ? submitErrorText : nil
    }

    private var activeQuestion: QuestionItem {
        items[isSteppedBatch ? currentStep : 0]
    }

    private var usesSeparateNoteSection: Bool {
        if isSteppedBatch {
            return activeQuestion.allowFreeText
        }
        return items.count == 1 && items[0].allowFreeText
            && (!isReadOnly || !(textByQuestionId[items[0].id] ?? "").isEmpty)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        if isSteppedBatch {
            return usesSeparateNoteSection ? 2 : 1
        }
        return usesSeparateNoteSection ? 2 : items.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if usesSeparateNoteSection && section == 1 {
            return 1
        }
        let item = isSteppedBatch ? activeQuestion : items[section]
        let hasDetails = item.details != nil ? 1 : 0
        let hasInlineFreeText =
            !usesSeparateNoteSection && item.allowFreeText
            && (!isReadOnly || !(textByQuestionId[item.id] ?? "").isEmpty)
        return hasDetails + item.options.count + (hasInlineFreeText ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if isSteppedBatch || items.count == 1 {
            // Single-question and stepped batch titles/prompts live in the multi-line tableHeaderView.
            return nil
        }
        let item = items[section]
        if let title = item.title, !title.isEmpty {
            return item.prompt.isEmpty ? title : "\(title) · \(item.prompt)"
        }
        return item.prompt.isEmpty ? nil : item.prompt
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if usesSeparateNoteSection && indexPath.section == 1 {
            return makeFreeTextCell(for: activeQuestion.id)
        }
        let item = isSteppedBatch ? activeQuestion : items[indexPath.section]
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
            let cell = AskOptionTableCell()
            let isSelected = (selectedByQuestionId[item.id] ?? []).contains(opt.id)
            cell.configure(option: opt, isSelected: isSelected, isReadOnly: isReadOnly)
            return cell
        }

        return makeFreeTextCell(for: item.id)
    }

    private func makeFreeTextCell(for questionId: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if isReadOnly {
            var cfg = cell.defaultContentConfiguration()
            cfg.text = textByQuestionId[questionId] ?? ""
            cfg.textProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell
        }
        let tf = UITextField()
        tf.placeholder = String(localized: "Additional notes…")
        tf.text = textByQuestionId[questionId] ?? ""
        tf.clearButtonMode = .whileEditing
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.addAction(
            UIAction { [weak self, weak tf] _ in
                self?.textByQuestionId[questionId] = tf?.text ?? ""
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
        if usesSeparateNoteSection && indexPath.section == 1 { return }
        let item = isSteppedBatch ? activeQuestion : items[indexPath.section]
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
        DiguesHaptics.tap()

        // Update visible option cells in place so text width never shifts and UITextField never loses focus.
        for idx in 0..<item.options.count {
            let ip = IndexPath(row: offset + idx, section: indexPath.section)
            if let cell = tableView.cellForRow(at: ip) as? AskOptionTableCell {
                cell.setSelectedOption(selected.contains(item.options[idx].id), animated: true)
            }
        }
        updateSubmitEnabled()
    }
}

/// Fixed-geometry option cell for `AskSheetViewController` (zero reflow when toggling selection).
private final class AskOptionTableCell: UITableViewCell {
    private let iconView = UIImageView()
    private let textStack = UIStackView()
    private let titleLabel = UILabel()
    private let descriptionLabel = UILabel()
    private var isDestructive = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconView)

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(textStack)

        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(titleLabel)

        descriptionLabel.numberOfLines = 0
        descriptionLabel.lineBreakMode = .byWordWrapping
        descriptionLabel.adjustsFontForContentSizeCategory = true
        textStack.addArrangedSubview(descriptionLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])
    }

    func configure(option: AskOption, isSelected: Bool, isReadOnly: Bool) {
        selectionStyle = isReadOnly ? .none : .default
        isDestructive = !isReadOnly && option.style == .destructive
        titleLabel.font = UIFontMetrics(forTextStyle: .callout).scaledFont(
            for: .systemFont(ofSize: 16, weight: .semibold))
        titleLabel.text = option.label
        titleLabel.textColor = isDestructive ? .systemRed : .label

        if let desc = option.description, !desc.isEmpty {
            descriptionLabel.isHidden = false
            descriptionLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
                for: .systemFont(ofSize: 13.5, weight: .regular))
            descriptionLabel.text = desc
            descriptionLabel.textColor = .secondaryLabel
        } else {
            descriptionLabel.isHidden = true
            descriptionLabel.text = nil
        }

        setSelectedOption(isSelected, animated: false)
    }

    func setSelectedOption(_ selected: Bool, animated: Bool) {
        let symbol = selected ? "checkmark.circle.fill" : "circle"
        let weight: UIImage.SymbolWeight = selected ? .semibold : .light
        let cfg = UIImage.SymbolConfiguration(pointSize: 19, weight: weight)
        iconView.image = UIImage(systemName: symbol, withConfiguration: cfg)
        iconView.tintColor = selected ? nil : .tertiaryLabel
    }
}

/// Compact T3 Code-style navigation stepper (`<  1 / 3  >`) for batch `AskSheetViewController`.
private final class AskNavStepperView: UIView {
    private let prevButton = UIButton(type: .system)
    private let countLabel = UILabel()
    private let checkIcon = UIImageView()
    private let nextButton = UIButton(type: .system)

    init(onPrev: @escaping () -> Void, onNext: @escaping () -> Void) {
        super.init(frame: .zero)

        let chevCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        prevButton.setImage(UIImage(systemName: "chevron.backward", withConfiguration: chevCfg), for: .normal)
        prevButton.addAction(UIAction { _ in onPrev() }, for: .touchUpInside)
        prevButton.accessibilityLabel = String(localized: "Back")

        nextButton.setImage(UIImage(systemName: "chevron.forward", withConfiguration: chevCfg), for: .normal)
        nextButton.addAction(UIAction { _ in onNext() }, for: .touchUpInside)
        nextButton.accessibilityLabel = String(localized: "Next")

        countLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        countLabel.textColor = .label

        let checkCfg = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        checkIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: checkCfg)
        checkIcon.tintColor = .systemGreen
        checkIcon.isHidden = true

        let centerStack = UIStackView(arrangedSubviews: [countLabel, checkIcon])
        centerStack.axis = .horizontal
        centerStack.alignment = .center
        centerStack.spacing = 4

        let stack = UIStackView(arrangedSubviews: [prevButton, centerStack, nextButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            prevButton.widthAnchor.constraint(equalToConstant: 32),
            prevButton.heightAnchor.constraint(equalToConstant: 32),
            nextButton.widthAnchor.constraint(equalToConstant: 32),
            nextButton.heightAnchor.constraint(equalToConstant: 32),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(currentStep: Int, totalSteps: Int, isCurrentAnswered: Bool) {
        countLabel.text = "\(currentStep + 1) / \(totalSteps)"
        checkIcon.isHidden = !isCurrentAnswered
        prevButton.isEnabled = currentStep > 0
        nextButton.isEnabled = currentStep < totalSteps - 1
    }
}

/// Multi-line question title and prompt header placed below the navigation bar so long text never truncates.
private final class AskQuestionHeaderView: UIView {
    private let stack = UIStackView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(
            for: .systemFont(ofSize: 20, weight: .bold))
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(titleLabel)

        subtitleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .regular))
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 0
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String?, subtitle: String?) {
        if let title, !title.isEmpty {
            titleLabel.isHidden = false
            titleLabel.text = title
        } else {
            titleLabel.isHidden = true
            titleLabel.text = nil
        }
        if let subtitle, !subtitle.isEmpty {
            subtitleLabel.isHidden = false
            subtitleLabel.text = subtitle
        } else {
            subtitleLabel.isHidden = true
            subtitleLabel.text = nil
        }
    }
}
