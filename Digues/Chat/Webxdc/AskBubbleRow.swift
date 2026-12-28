import Chatmail
import SwiftUI
import UIKit

/// Native inline card rendered inside a chat bubble for `webxdc-native` `ask` v1 messages.
struct AskBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let state: AskReducedState
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    static func minimumWidth(for maxWidth: CGFloat) -> CGFloat { min(260, max(0, maxWidth)) }

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions

    private var isOutgoing: Bool { message.isOutgoing }
    private var primaryText: Color { isOutgoing ? theme.bubbles.outgoingText : theme.bubbles.incomingText }
    private var secondaryText: Color { isOutgoing ? theme.bubbles.outgoingSecondaryText : theme.bubbles.incomingSecondaryText }
    private var accent: Color { isOutgoing ? theme.bubbles.outgoingAccentControl : theme.bubbles.incomingAccentText }
    private var accentInk: Color {
        accent == Color(hex: 0xFFFFFF) ? theme.bubbles.outgoingFill : DiguesTheme.textColor(over: [accent])
    }

    var body: some View {
        if let snapshot = state.snapshot {
            Group {
                if let questions = snapshot.questions {
                    AskMultiCard(
                        messageId: message.id,
                        accountId: actions.accountId,
                        canSend: actions.canSend(),
                        snapshot: snapshot,
                        questions: questions,
                        pendingAction: state.pendingAction,
                        primaryText: primaryText,
                        secondaryText: secondaryText,
                        accent: accent,
                        accentInk: accentInk,
                        showsMeta: showsMeta,
                        meta: meta
                    )
                } else {
                    AskCardBody(
                        messageId: message.id,
                        accountId: actions.accountId,
                        canSend: actions.canSend(),
                        snapshot: snapshot,
                        pendingAction: state.pendingAction,
                        primaryText: primaryText,
                        secondaryText: secondaryText,
                        accent: accent,
                        accentInk: accentInk,
                        showsMeta: showsMeta,
                        meta: meta
                    )
                }
            }
            .padding(.horizontal, 5)
            .frame(minWidth: Self.minimumWidth(for: maxWidth))
        }
    }
}

private struct AskCardBody<Meta: View>: View {
    let messageId: Int
    let accountId: Int
    let canSend: Bool
    let snapshot: AskSnapshot
    let pendingAction: AskPendingAction?
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let showsMeta: Bool
    let meta: Meta

    private var store: AskStore { .shared }
    private var draft: AskDraft { store.draft(accountId: accountId, messageId: messageId, seq: snapshot.seq) }
    private var errorText: String? { store.errorMessage(accountId: accountId, messageId: messageId) }
    private var isInteractive: Bool { canSend && snapshot.state == .open && pendingAction == nil }
    private var trimmedFreeText: String { draft.freeText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sanitizedNoteCount: Int {
        if trimmedFreeText.isEmpty { return 0 }
        return AskTextSanitizer.sanitize(draft.freeText, maxCodePoints: Int.max, multiline: true)?.unicodeScalars.count
            ?? 0
    }
    private var isNoteTooLong: Bool { sanitizedNoteCount > AskReducer.maxAnswerTextCodePoints }

    private var selectedIds: Set<String> {
        if let answer = snapshot.answer { return Set(answer.options) }
        if case .answer(let options, _, _) = pendingAction { return Set(options) }
        return []
    }

    private var submittedText: String? {
        if let text = snapshot.answer?.text { return text }
        if case .answer(_, let text, _) = pendingAction { return text }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AskHeaderSection(snapshot: snapshot, primaryText: primaryText, secondaryText: secondaryText)

            if snapshot.selection == .single {
                AskSingleOptionsSection(
                    snapshot: snapshot,
                    isInteractive: isInteractive && !isNoteTooLong,
                    selectedIds: selectedIds,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent,
                    accentInk: accentInk
                ) { optionId in
                    submit(options: [optionId], text: snapshot.allowFreeText && !trimmedFreeText.isEmpty ? draft.freeText : nil)
                }
                .padding(.top, 12)
            } else {
                AskMultiOptionsSection(
                    snapshot: snapshot,
                    selectedMulti: draft.selectedOptions,
                    isInteractive: isInteractive,
                    selectedIds: selectedIds,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent,
                    accentInk: accentInk
                ) { optionId in
                    var updated = draft
                    if updated.selectedOptions.contains(optionId) {
                        updated.selectedOptions.remove(optionId)
                    } else {
                        updated.selectedOptions.insert(optionId)
                    }
                    store.setDraft(updated, accountId: accountId, messageId: messageId)
                }
                .padding(.top, 10)
            }

            if let submittedText {
                AskSubmittedTextBlock(text: submittedText, primaryText: primaryText, accent: accent)
                    .padding(.top, 10)
            } else if snapshot.allowFreeText, isInteractive {
                AskFreeTextSection(
                    text: Binding(
                        get: { draft.freeText },
                        set: { newValue in
                            var updated = draft
                            updated.freeText = newValue
                            store.setDraft(updated, accountId: accountId, messageId: messageId)
                        }
                    ),
                    isSingle: snapshot.selection == .single,
                    canSendStandalone: snapshot.selection == .single && !trimmedFreeText.isEmpty && !isNoteTooLong,
                    overLimitCount: isNoteTooLong ? sanitizedNoteCount : nil,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent,
                    accentInk: accentInk
                ) {
                    submit(options: [], text: draft.freeText)
                }
                .padding(.top, 10)
            }

            if snapshot.selection == .multiple, isInteractive {
                let ordered = snapshot.options.map(\.id).filter { draft.selectedOptions.contains($0) }
                let canSubmit = !isNoteTooLong && (!ordered.isEmpty || (snapshot.allowFreeText && !trimmedFreeText.isEmpty))
                AskMultiSubmitButton(canSubmit: canSubmit, secondaryText: secondaryText, accent: accent, accentInk: accentInk) {
                    submit(options: ordered, text: snapshot.allowFreeText && !trimmedFreeText.isEmpty ? draft.freeText : nil)
                }
                .padding(.top, 8)
            }

            if let errorText {
                Text(verbatim: errorText)
                    .font(DiguesFont(size: 13))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            AskFooterSection(
                snapshot: snapshot,
                pendingAction: pendingAction,
                secondaryText: secondaryText,
                showsMeta: showsMeta,
                meta: meta
            )
        }
    }

    private func submit(options: [String], text: String?) {
        DiguesHaptics.tap()
        let seq = snapshot.seq
        Task {
            await store.submitAnswer(
                accountId: accountId, messageId: messageId, expectedSeq: seq, options: options, text: text)
        }
    }
}

private struct AskHeaderSection: View {
    let snapshot: AskSnapshot
    let primaryText: Color
    let secondaryText: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = snapshot.title {
                Text(verbatim: title)
                    .font(DiguesTypography.messageBold())
                    .foregroundStyle(primaryText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: snapshot.prompt)
                    .font(DiguesTypography.messageBody())
                    .foregroundStyle(primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            } else {
                Text(verbatim: snapshot.prompt)
                    .font(DiguesTypography.messageBold())
                    .foregroundStyle(primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let details = snapshot.details {
                Text(verbatim: details)
                    .font(DiguesFont(size: 14))
                    .foregroundStyle(primaryText.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(secondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 10)
            }
        }
    }
}

private struct AskSingleOptionsSection: View {
    let snapshot: AskSnapshot
    let isInteractive: Bool
    let selectedIds: Set<String>
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let onSelect: (String) -> Void

    var body: some View {
        let leading = snapshot.options.contains { $0.description != nil }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(snapshot.options) { option in
                AskSingleOptionButton(
                    option: option,
                    isSelected: selectedIds.contains(option.id),
                    isInteractive: isInteractive,
                    isDimmed: !isInteractive && !selectedIds.contains(option.id),
                    leadingAligned: leading,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent,
                    accentInk: accentInk
                ) {
                    onSelect(option.id)
                }
            }
        }
    }
}

private struct AskMultiOptionsSection: View {
    let snapshot: AskSnapshot
    let selectedMulti: Set<String>
    let isInteractive: Bool
    let selectedIds: Set<String>
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let onToggle: (String) -> Void

    var body: some View {
        let dividerColor = secondaryText.opacity(0.24)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(snapshot.options.enumerated()), id: \.element.id) { index, option in
                let isChecked = isInteractive ? selectedMulti.contains(option.id) : selectedIds.contains(option.id)
                AskMultiOptionRow(
                    option: option,
                    isChecked: isChecked,
                    isInteractive: isInteractive,
                    isDimmed: !isInteractive && !isChecked,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent,
                    accentInk: accentInk
                ) {
                    DiguesHaptics.tap()
                    onToggle(option.id)
                }
                if index < snapshot.options.count - 1 {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(height: 0.5)
                        .padding(.leading, 32)
                }
            }
        }
    }
}

private struct AskFreeTextSection: View {
    @Binding var text: String
    let isSingle: Bool
    let canSendStandalone: Bool
    let overLimitCount: Int?
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let onSendStandalone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(String(localized: "Additional notes…"), text: $text, axis: .vertical)
                    .font(DiguesFont(size: 15))
                    .foregroundStyle(primaryText)
                    .lineLimit(1...4)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(secondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .submitLabel(isSingle ? .send : .return)
                    .onSubmit {
                        if canSendStandalone { onSendStandalone() }
                    }

                if isSingle {
                    Button(action: onSendStandalone) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(canSendStandalone ? accentInk : secondaryText)
                            .frame(width: 34, height: 34)
                            .background(canSendStandalone ? accent : secondaryText.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.pressDim)
                    .disabled(!canSendStandalone)
                    .accessibilityLabel("Send reply")
                }
            }
            if let overLimitCount {
                Text(verbatim: "\(overLimitCount)/\(AskReducer.maxAnswerTextCodePoints)")
                    .font(DiguesFont(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.red)
            }
        }
    }
}

private struct AskMultiSubmitButton: View {
    let canSubmit: Bool
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Send")
                .font(DiguesFont(size: 15, weight: .semibold))
                .foregroundStyle(canSubmit ? accentInk : secondaryText)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(
                    canSubmit ? accent : secondaryText.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.pressDim)
        .disabled(!canSubmit)
    }
}

private struct AskSubmittedTextBlock: View {
    let text: String
    let primaryText: Color
    let accent: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(DiguesFont(size: 14))
                .foregroundStyle(primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct AskFooterSection<Meta: View>: View {
    let snapshot: AskSnapshot
    let pendingAction: AskPendingAction?
    let secondaryText: Color
    let showsMeta: Bool
    let meta: Meta

    private var statusText: LocalizedStringKey? {
        if pendingAction != nil {
            return "Sent"
        }
        switch snapshot.state {
        case .open: return nil
        case .answered: return "Answered"
        case .cancelled: return "Cancelled"
        case .expired: return "Expired"
        }
    }

    var body: some View {
        if statusText != nil || showsMeta {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let statusText {
                    Text(statusText)
                        .font(DiguesFont(size: 13))
                        .foregroundStyle(secondaryText)
                }
                Spacer(minLength: 0)
                if showsMeta {
                    meta
                }
            }
            .padding(.top, 8)
        }
    }
}

private struct AskSingleOptionButton: View {
    let option: AskOption
    let isSelected: Bool
    let isInteractive: Bool
    let isDimmed: Bool
    let leadingAligned: Bool
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let action: () -> Void

    private var fillColor: Color {
        if isSelected {
            return option.style == .destructive ? Color.red.opacity(0.18) : accent.opacity(0.18)
        }
        switch option.style {
        case .primary: return accent
        case .destructive: return Color.red.opacity(0.12)
        case .default: return secondaryText.opacity(0.12)
        }
    }

    private var labelColor: Color {
        if isSelected {
            return option.style == .destructive ? Color.red : accent
        }
        switch option.style {
        case .primary: return accentInk
        case .destructive: return Color.red
        case .default: return primaryText
        }
    }

    private var descriptionColor: Color {
        if !isSelected && option.style == .primary {
            return accentInk.opacity(0.8)
        }
        return secondaryText
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !leadingAligned { Spacer(minLength: 0) }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(labelColor)
                        .accessibilityHidden(true)
                }
                VStack(alignment: leadingAligned ? .leading : .center, spacing: 2) {
                    Text(verbatim: option.label)
                        .font(DiguesFont(size: 15, weight: .semibold))
                        .foregroundStyle(labelColor)
                        .multilineTextAlignment(leadingAligned ? .leading : .center)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.description {
                        Text(verbatim: description)
                            .font(DiguesFont(size: 13))
                            .foregroundStyle(descriptionColor)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(fillColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(isDimmed ? 0.45 : 1)
        }
        .buttonStyle(.pressDim)
        .disabled(!isInteractive)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct AskMultiOptionRow: View {
    let option: AskOption
    let isChecked: Bool
    let isInteractive: Bool
    let isDimmed: Bool
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let action: () -> Void

    private let controlSize: CGFloat = 22

    var body: some View {
        Button(action: action) {
            HStack(alignment: option.description == nil ? .center : .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isChecked ? accent : secondaryText.opacity(0.6), lineWidth: 1.5)
                        .frame(width: controlSize, height: controlSize)
                    if isChecked {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(accent)
                            .frame(width: controlSize, height: controlSize)
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(accentInk)
                    }
                }
                .padding(.top, option.description == nil ? 0 : 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: option.label)
                        .font(DiguesTypography.messageBody())
                        .foregroundStyle(primaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.description {
                        Text(verbatim: description)
                            .font(DiguesFont(size: 13))
                            .foregroundStyle(secondaryText)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .opacity(isDimmed ? 0.45 : 1)
        }
        .buttonStyle(.pressDim)
        .disabled(!isInteractive)
        .accessibilityAddTraits(isChecked ? [.isSelected] : [])
    }
}

// MARK: - Multi-question batch card (2..4 questions, fixed bottom ‹ 1/N › pager)

private struct AskMultiCard<Meta: View>: View {
    let messageId: Int
    let accountId: Int
    let canSend: Bool
    let snapshot: AskSnapshot
    let questions: [AskBatchQuestion]
    let pendingAction: AskPendingAction?
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let showsMeta: Bool
    let meta: Meta

    @State private var isAdvancing = false
    @State private var advanceTask: Task<Void, Never>?

    private var store: AskStore { .shared }
    private var draft: AskDraft { store.draft(accountId: accountId, messageId: messageId, seq: snapshot.seq) }
    private var errorText: String? { store.errorMessage(accountId: accountId, messageId: messageId) }
    private var isInteractive: Bool { canSend && snapshot.state == .open && pendingAction == nil }

    private var submittedAnswers: [AskBatchAnswer]? {
        if let answers = snapshot.answers { return answers }
        if case .batchAnswer(_, let answers) = pendingAction { return answers }
        return nil
    }

    private var activePage: Int {
        min(max(0, draft.currentPage), max(0, questions.count - 1))
    }

    private func sanitizedTextCount(for questionId: String) -> Int {
        let raw = draft.batchTexts[questionId] ?? ""
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return 0 }
        return AskTextSanitizer.sanitize(raw, maxCodePoints: Int.max, multiline: true)?.unicodeScalars.count ?? 0
    }

    private func isQuestionAnswered(_ q: AskBatchQuestion) -> Bool {
        let opts = draft.batchOptions[q.id] ?? []
        let textCount = sanitizedTextCount(for: q.id)
        if textCount > AskReducer.maxBatchAnswerTextCodePoints { return false }
        return !opts.isEmpty || (q.allowFreeText && textCount > 0)
    }

    private var allAnswered: Bool {
        questions.allSatisfy { isQuestionAnswered($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = snapshot.title {
                Text(verbatim: title)
                    .font(DiguesTypography.messageBold())
                    .foregroundStyle(primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }

            if let submittedAnswers {
                AskBatchSummaryList(
                    questions: questions,
                    answers: submittedAnswers,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent
                )
            } else if isInteractive {
                // ZStack reserves the tallest page height so paging never shifts chat history layout.
                ZStack(alignment: .topLeading) {
                    ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                        let isCurrent = index == activePage
                        AskBatchQuestionPage(
                            question: question,
                            selectedOptions: draft.batchOptions[question.id] ?? [],
                            freeText: Binding(
                                get: { draft.batchTexts[question.id] ?? "" },
                                set: { newValue in
                                    var updated = draft
                                    updated.batchTexts[question.id] = newValue
                                    store.setDraft(updated, accountId: accountId, messageId: messageId)
                                }
                            ),
                            textOverLimitCount: {
                                let c = sanitizedTextCount(for: question.id)
                                return c > AskReducer.maxBatchAnswerTextCodePoints ? c : nil
                            }(),
                            isInteractive: isCurrent && !isAdvancing,
                            primaryText: primaryText,
                            secondaryText: secondaryText,
                            accent: accent,
                            accentInk: accentInk,
                            onSelectSingle: { optionId in
                                handleSingleTap(question: question, optionId: optionId)
                            },
                            onToggleMulti: { optionId in
                                var updated = draft
                                var set = updated.batchOptions[question.id] ?? []
                                if set.contains(optionId) {
                                    set.remove(optionId)
                                } else {
                                    set.insert(optionId)
                                }
                                updated.batchOptions[question.id] = set
                                store.setDraft(updated, accountId: accountId, messageId: messageId)
                            }
                        )
                        .opacity(isCurrent ? 1 : 0)
                        .allowsHitTesting(isCurrent)
                        .accessibilityHidden(!isCurrent)
                    }
                }

                AskBatchPagerBar(
                    currentPage: activePage,
                    totalPages: questions.count,
                    allAnswered: allAnswered,
                    primaryText: primaryText,
                    secondaryText: secondaryText,
                    accent: accent,
                    accentInk: accentInk,
                    onPrevious: { goToPage(activePage - 1) },
                    onNextPage: { goToPage(activePage + 1) },
                    onPrimaryAction: { handlePrimaryButton() }
                )
                .padding(.top, 12)
            }

            if let errorText {
                Text(verbatim: errorText)
                    .font(DiguesFont(size: 13))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            AskFooterSection(
                snapshot: snapshot,
                pendingAction: pendingAction,
                secondaryText: secondaryText,
                showsMeta: showsMeta,
                meta: meta
            )
        }
        .onChange(of: snapshot.seq) { _, _ in
            advanceTask?.cancel()
            advanceTask = nil
            isAdvancing = false
        }
        .onDisappear {
            advanceTask?.cancel()
            advanceTask = nil
        }
    }

    private func goToPage(_ target: Int) {
        let clamped = min(max(0, target), max(0, questions.count - 1))
        guard clamped != activePage else { return }
        DiguesHaptics.tap()
        var updated = draft
        updated.currentPage = clamped
        store.setDraft(updated, accountId: accountId, messageId: messageId)
    }

    private func handleSingleTap(question: AskBatchQuestion, optionId: String) {
        let wasAnswered = isQuestionAnswered(question)
        var updated = draft
        let existing = updated.batchOptions[question.id] ?? []
        if question.allowFreeText && existing.contains(optionId) {
            // Allow deselecting when free text is enabled so the user can submit text-only.
            updated.batchOptions[question.id] = []
            DiguesHaptics.tap()
            store.setDraft(updated, accountId: accountId, messageId: messageId)
            return
        }

        updated.batchOptions[question.id] = [optionId]
        DiguesHaptics.tap()
        store.setDraft(updated, accountId: accountId, messageId: messageId)

        let shouldAutoAdvance =
            !question.allowFreeText
            && !wasAnswered
            && !UIAccessibility.isVoiceOverRunning
            && activePage < questions.count - 1
        guard shouldAutoAdvance else { return }

        isAdvancing = true
        advanceTask?.cancel()
        let nextPage = activePage + 1
        let expectedSeq = snapshot.seq
        advanceTask = Task {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled, snapshot.seq == expectedSeq else {
                isAdvancing = false
                return
            }
            var nextDraft = store.draft(accountId: accountId, messageId: messageId, seq: expectedSeq)
            nextDraft.currentPage = nextPage
            store.setDraft(nextDraft, accountId: accountId, messageId: messageId)
            isAdvancing = false
        }
    }

    private func handlePrimaryButton() {
        if let firstMissing = questions.firstIndex(where: { !isQuestionAnswered($0) }) {
            // If current page is answered and a later page is missing, advance forward first.
            if let nextMissing = questions.indices.first(where: { $0 > activePage && !isQuestionAnswered(questions[$0]) }) {
                goToPage(nextMissing)
            } else {
                goToPage(firstMissing)
            }
            return
        }

        DiguesHaptics.tap()
        let builtAnswers: [AskBatchAnswer] = questions.map { q in
            let selected = draft.batchOptions[q.id] ?? []
            let ordered = q.options.map(\.id).filter { selected.contains($0) }
            let rawText = draft.batchTexts[q.id] ?? ""
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            return AskBatchAnswer(
                id: q.id,
                options: ordered,
                text: q.allowFreeText && !trimmed.isEmpty ? rawText : nil
            )
        }
        let seq = snapshot.seq
        Task {
            await store.submitBatchAnswer(
                accountId: accountId, messageId: messageId, expectedSeq: seq, answers: builtAnswers)
        }
    }
}

private struct AskBatchQuestionPage: View {
    let question: AskBatchQuestion
    let selectedOptions: Set<String>
    @Binding var freeText: String
    let textOverLimitCount: Int?
    let isInteractive: Bool
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let onSelectSingle: (String) -> Void
    let onToggleMulti: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = question.title {
                Text(verbatim: title)
                    .font(DiguesFont(size: 14, weight: .semibold))
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 2)
            }

            Text(verbatim: question.prompt)
                .font(DiguesTypography.messageBody())
                .foregroundStyle(primaryText)
                .fixedSize(horizontal: false, vertical: true)

            if let details = question.details {
                Text(verbatim: details)
                    .font(DiguesFont(size: 14))
                    .foregroundStyle(primaryText.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(secondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 8)
            }

            if question.selection == .single {
                let leading = question.options.contains { $0.description != nil }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(question.options) { option in
                        AskSingleOptionButton(
                            option: option,
                            isSelected: selectedOptions.contains(option.id),
                            isInteractive: isInteractive,
                            isDimmed: false,
                            leadingAligned: leading,
                            primaryText: primaryText,
                            secondaryText: secondaryText,
                            accent: accent,
                            accentInk: accentInk
                        ) {
                            onSelectSingle(option.id)
                        }
                    }
                }
                .padding(.top, 10)
            } else {
                let dividerColor = secondaryText.opacity(0.24)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                        AskMultiOptionRow(
                            option: option,
                            isChecked: selectedOptions.contains(option.id),
                            isInteractive: isInteractive,
                            isDimmed: false,
                            primaryText: primaryText,
                            secondaryText: secondaryText,
                            accent: accent,
                            accentInk: accentInk
                        ) {
                            DiguesHaptics.tap()
                            onToggleMulti(option.id)
                        }
                        if index < question.options.count - 1 {
                            Rectangle()
                                .fill(dividerColor)
                                .frame(height: 0.5)
                                .padding(.leading, 32)
                        }
                    }
                }
                .padding(.top, 8)
            }

            if question.allowFreeText {
                VStack(alignment: .leading, spacing: 4) {
                    TextField(String(localized: "Additional notes…"), text: $freeText, axis: .vertical)
                        .font(DiguesFont(size: 15))
                        .foregroundStyle(primaryText)
                        .lineLimit(1...3)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            secondaryText.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .submitLabel(.return)

                    if let textOverLimitCount {
                        Text(verbatim: "\(textOverLimitCount)/\(AskReducer.maxBatchAnswerTextCodePoints)")
                            .font(DiguesFont(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.red)
                    }
                }
                .padding(.top, 10)
            }
        }
    }
}

private struct AskBatchPagerBar: View {
    let currentPage: Int
    let totalPages: Int
    let allAnswered: Bool
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentInk: Color
    let onPrevious: () -> Void
    let onNextPage: () -> Void
    let onPrimaryAction: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button(action: onPrevious) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(currentPage > 0 ? primaryText : secondaryText.opacity(0.4))
                        .frame(width: 32, height: 32)
                        .background(secondaryText.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.pressDim)
                .disabled(currentPage <= 0)
                .accessibilityLabel("Previous question")

                Text(verbatim: "\(currentPage + 1)/\(totalPages)")
                    .font(DiguesFont(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(secondaryText)
                    .frame(minWidth: 32)

                Button(action: onNextPage) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(currentPage < totalPages - 1 ? primaryText : secondaryText.opacity(0.4))
                        .frame(width: 32, height: 32)
                        .background(secondaryText.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.pressDim)
                .disabled(currentPage >= totalPages - 1)
                .accessibilityLabel("Next question")
            }

            Spacer(minLength: 8)

            Button(action: onPrimaryAction) {
                Text(allAnswered ? LocalizedStringKey("Send") : LocalizedStringKey("Next"))
                    .font(DiguesFont(size: 14, weight: .semibold))
                    .foregroundStyle(allAnswered ? accentInk : primaryText)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(
                        allAnswered ? accent : secondaryText.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.pressDim)
        }
    }
}

private struct AskBatchSummaryList: View {
    let questions: [AskBatchQuestion]
    let answers: [AskBatchAnswer]
    let primaryText: Color
    let secondaryText: Color
    let accent: Color

    private var answersById: [String: AskBatchAnswer] {
        Dictionary(uniqueKeysWithValues: answers.map { ($0.id, $0) })
    }

    var body: some View {
        let lookup = answersById
        VStack(alignment: .leading, spacing: 8) {
            ForEach(questions) { q in
                let answer = lookup[q.id]
                let labels = (answer?.options ?? []).map { id in
                    q.options.first { $0.id == id }?.label ?? id
                }
                let joined = ([labels.joined(separator: ", "), answer?.text ?? ""])
                    .filter { !$0.isEmpty }
                    .joined(separator: " — ")

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: q.title ?? q.prompt)
                        .font(DiguesFont(size: 13))
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(accent)
                            .accessibilityHidden(true)
                        Text(verbatim: joined.isEmpty ? "—" : joined)
                            .font(DiguesFont(size: 14, weight: .medium))
                            .foregroundStyle(primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(secondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}
