import AVFAudio
import SwiftUI

struct ComposerBar: View {
    @Binding var mode: ComposerMode?
    let isSearching: Bool
    let keyboardPresented: Bool
    let keyboardHold: KeyboardHold?
    let allowsLinkPreviews: Bool
    /// The text, the reply or edit, and whether the user removed the link preview.
    /// Text, mode, whether the typed link's preview was removed, and the preview to send with the text.
    let onSendText: (String, ComposerMode?, Bool, LinkPreview?) async -> Bool
    /// Each gets the typed text, which goes out as the caption; `captionSent` hands it back once it went.
    let onAttach: (String) -> Void
    let onSendVoice: (URL) async -> Bool
    /// The sticker's file and the name it is sent under.
    let stickerFlight: StickerFlight?
    let onSendSticker: (URL, String) async -> Bool
    let onSendInline: (InlineResult, InlineQuery.Kind) async -> Bool
    let onPasteMedia: ([NSItemProvider], String) -> Void
    @Binding var captionSent: String?
    @Binding var insertedCommand: String?
    @Binding var emojiSuggestionQuery: String?
    @Binding var emojiStickerEvent: EmojiStickerSendEvent?
    /// How far the expanded sticker panel lifts the composer, up to the status bar; 0 while it has the keyboard's height.
    @Binding var panelLift: CGFloat
    /// Holds the chat's keyboard room for the sticker panel (true), or lets it go (false): to the system keyboard when
    /// the field keeps the focus (second argument), else the room slides away.
    let holdKeyboardRoom: (Bool, Bool) -> Void
    /// Sticker files seen in this profile's chats, for the panel.
    let aboveMinimizedApp: Bool
    let loadChatStickers: () async -> [String]
    let onLeave: (String, ComposerMode?) -> Void
    /// Newest message in the chat. When given, sent text stays in the field until that message lands, so the
    /// bubble takes off from the field in the same frame; without it the field clears on success.
    var newestMessageId: Int?
    /// A group's members, offered after `@`.
    let mentions: MentionRoster
    /// The chat's bot commands, offered after `/`.
    let botCommands: [BotCommand]
    /// Orders `@` suggestions by usage frequency.
    let rankSuggestions: ([ComposerSuggestion]) -> [ComposerSuggestion]
    let onCamera: ((String) -> Void)?
    let onActivity: (PresenceKind) -> Void
    let onDoubleTapEditBlockedChanged: (Bool) -> Void

    @Environment(\.diguesTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion
    private var reduceMotion: Bool { systemReducesMotion || !PowerSaving.shared.allows(.interfaceEffects) }
    @Environment(\.hairline) private var hairline
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.composerPanelDock) private var dock
    @State private var focused = false
    /// The bar's top in the window, without the panel's lift.
    @State private var top: CGFloat = 0
    @State private var height: CGFloat = 0
    /// A reply loaded with the chat shows in the first frame; a later one fades in.
    @State private var appeared = false
    @State private var hasSelection = false
    @State private var keyboard = ComposerKeyboard.text
    @State private var text: String
    @State private var beforeEdit = ""
    @State private var sendingText = false
    /// True while an immediate send dismisses the reply bar without a separate accessory height animation.
    @State private var clearingSentReply = false
    @State private var sendingInline: InlineQuery?
    @State private var recording = VoiceRecording()
    @State private var dictation = VoiceDictation()
    @State private var discardedAt: Date?
    @AppStorage(LinkPreviewStore.sendEnabledKey) private var sendsLinkPreviews = true
    /// The link the panel shows, and its preview once loaded (nil while loading).
    @State private var linkPreviewURL: URL?
    @State private var linkPreview: LinkPreview?
    @State private var dismissedLinkURL: URL?
    @State private var showsStickerSettings = false
    @State private var chatStickers: [String] = []
    @State private var mention: MentionRoster.Query?
    @State private var mentionInsert: MentionInsert?

    /// `draft` only seeds a new composer, so the field has it from the first frame and typed text is never replaced.
    init(
        mode: Binding<ComposerMode?>, draft: String = "", isSearching: Bool = false,
        keyboardPresented: Bool = false,
        keyboardHold: KeyboardHold? = nil,
        allowsLinkPreviews: Bool = true,
        onSendText: @escaping (String, ComposerMode?, Bool, LinkPreview?) async -> Bool,
        onAttach: @escaping (String) -> Void, onSendVoice: @escaping (URL) async -> Bool,
        stickerFlight: StickerFlight? = nil,
        onSendSticker: @escaping (URL, String) async -> Bool = { _, _ in false },
        onSendInline: @escaping (InlineResult, InlineQuery.Kind) async -> Bool = { _, _ in false },
        onPasteMedia: @escaping ([NSItemProvider], String) -> Void = { _, _ in },
        captionSent: Binding<String?> = .constant(nil), insertedCommand: Binding<String?> = .constant(nil),
        emojiSuggestionQuery: Binding<String?> = .constant(nil),
        emojiStickerEvent: Binding<EmojiStickerSendEvent?> = .constant(nil),
        panelLift: Binding<CGFloat> = .constant(0),
        holdKeyboardRoom: @escaping (Bool, Bool) -> Void = { _, _ in },
        loadChatStickers: @escaping () async -> [String] = { [] },
        newestMessageId: Int? = nil, aboveMinimizedApp: Bool = false, mentions: MentionRoster = MentionRoster(),
        botCommands: [BotCommand] = [],
        rankSuggestions: @escaping ([ComposerSuggestion]) -> [ComposerSuggestion] = { $0 },
        recording: VoiceRecording = VoiceRecording(),
        dictation: VoiceDictation = VoiceDictation(),
        onCamera: ((String) -> Void)? = nil,
        onActivity: @escaping (PresenceKind) -> Void = { _ in },
        onDoubleTapEditBlockedChanged: @escaping (Bool) -> Void = { _ in },
        onLeave: @escaping (String, ComposerMode?) -> Void = { _, _ in }
    ) {
        self.aboveMinimizedApp = aboveMinimizedApp
        self.isSearching = isSearching
        self.keyboardPresented = keyboardPresented
        self.keyboardHold = keyboardHold
        self.allowsLinkPreviews = allowsLinkPreviews
        _mode = mode
        self.onLeave = onLeave
        _text = State(initialValue: draft)
        let isEditingMode = if case .edit = mode.wrappedValue { true } else { false }
        let sendsPreviews =
            allowsLinkPreviews && !isEditingMode
            && (UserDefaults.standard.object(forKey: LinkPreviewStore.sendEnabledKey) as? Bool ?? true)
        if sendsPreviews, !MessageLinks.isBotCommand(draft),
            let url = MessageLinks.firstWebURL(in: draft),
            let hit = LinkPreviewStore.warm(url), hit.imageFile != nil
        {
            _linkPreviewURL = State(initialValue: url)
            _linkPreview = State(initialValue: hit)
        }
        _recording = State(initialValue: recording)
        _dictation = State(initialValue: dictation)
        self.onSendText = onSendText
        self.onAttach = onAttach
        self.onSendVoice = onSendVoice
        self.stickerFlight = stickerFlight
        self.onSendSticker = onSendSticker
        self.onSendInline = onSendInline
        self.onPasteMedia = onPasteMedia
        _captionSent = captionSent
        _insertedCommand = insertedCommand
        _emojiSuggestionQuery = emojiSuggestionQuery
        _emojiStickerEvent = emojiStickerEvent
        _panelLift = panelLift
        self.holdKeyboardRoom = holdKeyboardRoom
        self.loadChatStickers = loadChatStickers
        self.newestMessageId = newestMessageId
        self.mentions = mentions
        self.botCommands = botCommands
        self.rankSuggestions = rankSuggestions
        self.onCamera = onCamera
        self.onActivity = onActivity
        self.onDoubleTapEditBlockedChanged = onDoubleTapEditBlockedChanged
    }

    private var isKeyboardPresented: Bool { keyboardHold?.isPresented ?? keyboardPresented }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isEditing: Bool { if case .edit = mode { true } else { false } }
    private var isEditUnchanged: Bool { Self.isEditUnchanged(trimmed, mode: mode) }
    private var blocksDoubleTapEdit: Bool {
        Self.blocksDoubleTapEdit(
            isEditing: isEditing, isEditUnchanged: isEditUnchanged,
            recordingPhase: recording.phase, dictationPhase: dictation.phase)
    }

    nonisolated static func isEditUnchanged(_ trimmed: String, mode: ComposerMode?) -> Bool {
        guard case .edit(let message) = mode else { return false }
        return trimmed == message.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func blocksDoubleTapEdit(
        isEditing: Bool, isEditUnchanged: Bool, recordingPhase: VoiceRecording.Phase, dictationPhase: VoiceDictation.Phase
    ) -> Bool {
        (isEditing && !isEditUnchanged) || recordingPhase != .idle || dictationPhase != .idle
    }
    private var recordingVisible: Bool { recording.phase != .idle && recording.phase != .arming }
    private var dictationActive: Bool { dictation.phase != .idle }
    private var panelActive: Bool { recordingVisible || dictationActive }
    private var voicePreview: Bool { recording.phase == .preview || recording.phase == .sending }
    /// Whether the card holds the send button when no dictation covers it.
    private var typedSend: Bool { voicePreview || (!recordingVisible && (!trimmed.isEmpty || isEditing)) }
    private var showSend: Bool { !dictationActive && typedSend }
    /// While the panel is up, the expand button takes the microphone's place.
    private var panelShown: Bool { focused && keyboard == .panel && !isEditing }
    private var reservesVoiceSlot: Bool { ComposerSettings.shared.showVoiceMessage || recording.phase != .idle }
    private var hideOuterMic: Bool { !reservesVoiceSlot || showSend || dictationActive || panelShown }
    /// Stays on under a dictation, so the hidden field keeps its width and the card its height.
    private var showDictationButton: Bool {
        TranscriptionSettings.shared.dictationEnabled && !isEditing && !recordingVisible && inlineQuery == nil
    }
    private var showEmojiToggle: Bool {
        panelShown || (ComposerSettings.shared.showStickers && !typedSend)
    }
    private var showCameraButton: Bool {
        ComposerSettings.shared.showCamera && onCamera != nil && !showSend && !panelActive
    }
    private var showsExternalSend: Bool { showSend && inlineQuery == nil }
    private var externalTrailingButton: Bool {
        showsExternalSend || dictationActive || panelShown
    }
    private var innerTrailingPadding: CGFloat {
        if showSend && inlineQuery != nil {
            return Self.sendSlotWidth
        }
        return ComposerSettings.innerTrailingPadding(
            showVoiceMessage: !externalTrailingButton && reservesVoiceSlot,
            showDictation: showDictationButton,
            showCamera: showCameraButton,
            showStickers: showEmojiToggle
        )
    }
    private var effectiveSendsLinkPreviews: Bool { sendsLinkPreviews && allowsLinkPreviews }

    /// Only a link whose preview will be sent shows a panel.
    private var typedURL: URL? {
        effectiveSendsLinkPreviews && !isEditing && !MessageLinks.isBotCommand(text)
            ? MessageLinks.firstWebURL(in: text) : nil
    }
    /// `@gif …` / `@pic …` typed as a new message.
    private var inlineQuery: InlineQuery? { isEditing || panelActive ? nil : InlineQuery.parse(text) }
    /// The searches offered while `@` and the start of a name are typed.
    private var inlineSuggestions: [InlineQuery.Kind] {
        isEditing || panelActive ? [] : InlineQuery.suggestions(for: text)
    }
    /// Ensures a cached `@query` still matches `text` at its range (e.g. after a programmatic text replacement).
    static func activeMention(_ mention: MentionRoster.Query?, in text: String) -> MentionRoster.Query? {
        guard let mention, MentionRoster.query(in: text, caret: NSMaxRange(mention.range)) == mention else { return nil }
        return mention
    }

    /// Matching searches and members, ranked by usage frequency; `/` lists commands and argument options in the bot's own order.
    private var suggestions: [ComposerSuggestion] {
        if isEditing || panelActive { return [] }
        let commandOptions = BotCommands.optionSuggestions(for: text, in: botCommands)
        if !commandOptions.isEmpty { return commandOptions.map(ComposerSuggestion.commandOption) }
        let commands = BotCommands.suggestions(for: text, in: botCommands)
        if !commands.isEmpty { return commands.map(ComposerSuggestion.command) }
        let members = Self.activeMention(mention, in: text).map { mentions.suggestions(for: $0.text) } ?? []
        let all = inlineSuggestions.map(ComposerSuggestion.search) + members.map(ComposerSuggestion.member)
        return all.count > 1 ? rankSuggestions(all) : all
    }
    /// The strip stays on the query whose result is being sent until the message lands, then fades.
    private var stripQuery: InlineQuery? { inlineQuery ?? sendingInline }
    /// A single emoji in the field triggers the inline sticker suggestion sheet.
    private var activeEmojiQuery: String? {
        guard !isEditing, !panelActive, !isSearching, sendingInline == nil else { return nil }
        return EmojiStickerQuery.extract(from: text, hasSelection: hasSelection)
    }

    static func dismissesKeyboard(translation: CGSize, predictedEnd: CGSize, hasSelection: Bool) -> Bool {
        !hasSelection && translation.height > 20 && predictedEnd.height - translation.height > 40
            && translation.height > abs(translation.width) * 1.5
    }

    private var controls: some View {
        let keyboardPresented = isKeyboardPresented
        let insets = DiguesMetrics.Composer.insets(
            keyboardPresented: keyboardPresented,
            safeBottom: aboveMinimizedApp ? 0 : UIApplication.shared.activeWindow?.safeAreaInsets.bottom ?? 0)
        let editing = isEditing
        let sendEnabled = !(recording.phase == .sending || (isEditing && (sendingText || trimmed.isEmpty || isEditUnchanged)))
        let sendLabel =
            voicePreview
            ? String(localized: "Send voice message")
            : isEditing ? String(localized: "Save edit") : String(localized: "Send")
        let activityBinding = Binding<String>(
            get: { text },
            set: { newValue in
                let changed = newValue != text
                text = newValue
                if changed, !editing {
                    if InlineQuery.parse(newValue)?.kind == .gif {
                        onActivity(.choosingGif)
                    } else {
                        onActivity(newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .typing)
                    }
                }
            }
        )
        let activeLinkURL =
            (!panelActive && typedURL != nil && typedURL != dismissedLinkURL) ? linkPreviewURL : nil
        let hint = inlineQuery.flatMap { $0.query.isEmpty ? InlineSearch.placeholder(for: $0.kind) : nil }
        return ComposerInputBarRepresentable(
            text: activityBinding,
            focused: $focused,
            keyboard: $keyboard,
            hasSelection: $hasSelection,
            mention: $mention,
            mode: mode,
            linkPreviewURL: activeLinkURL,
            linkPreview: linkPreview,
            mentionInsert: mentionInsert,
            theme: theme,
            dynamicTypeSize: dynamicTypeSize,
            reduceMotion: reduceMotion,
            isEditing: isEditing,
            replyDisabled: recording.phase == .sending,
            panelActive: panelActive,
            panelShown: panelShown,
            panelExpanded: panelLift > 0,
            showEmojiToggle: showEmojiToggle,
            showCameraButton: showCameraButton,
            showDictationButton: showDictationButton,
            showClearButton: showSend && inlineQuery != nil,
            showsExternalSend: showsExternalSend,
            sendEnabled: sendEnabled,
            sendLabel: sendLabel,
            externalTrailingSlot: externalTrailingButton,
            innerTrailingPadding: innerTrailingPadding,
            inlineSearch: !isEditing && !panelActive,
            mentions: mentions,
            stickerPanel: StickerPanel(
                theme: theme, stickerFlight: stickerFlight, emojiOnly: isEditing, chatStickers: chatStickers,
                onSend: sendSticker, onSendGif: sendGif, onSearchGifs: searchGifs,
                onSettings: { showsStickerSettings = true }, onKeyboard: { keyboard = .text }),
            discardedAt: discardedAt,
            inlineHint: hint,
            onAttach: {
                DiguesHaptics.impact(.light)
                if isEditing {
                    self.mode = nil
                } else {
                    onAttach(text)
                }
            },
            onCancelAccessory: { self.mode = nil },
            onDismissLinkPreview: { dismissedLinkURL = typedURL },
            onToggleEmoji: {
                DiguesHaptics.impact(.light)
                if keyboard == .text { holdKeyboardRoom(true, true) }
                keyboard = keyboard == .text ? .panel : .text
                focused = true
            },
            onCamera: {
                DiguesHaptics.impact(.light)
                onCamera?(isEditing ? "" : text)
            },
            onDictation: { dictation.start() },
            onClearInline: {
                mention = nil
                withTransaction(Transaction(animation: nil)) { text = "" }
            },
            onSend: {
                if voicePreview { sendVoice() } else { sendText() }
            },
            onExpand: { expandPanel(panelLift == 0) },
            onPasteMedia: isEditing ? nil : { onPasteMedia($0, text) }
        )
        // Voice recording & dictation panels overlay the central glass pill when active.
        .overlay(alignment: .bottom) {
            if recordingVisible {
                RecordingPanel(recording: recording, keyboardPresented: keyboardPresented)
                    .frame(minHeight: fieldRow)
                    .clipShape(RoundedRectangle(cornerRadius: floor(fieldRow / 2), style: .continuous))
                    .padding(.trailing, externalTrailingButton ? 40 + DiguesMetrics.Composer.elementGap : 40)
                    .disabled(recording.phase == .sending)
            } else if dictationActive {
                DictationPanel(
                    dictation: dictation, onCancel: dictation.cancel, onInsert: { finishDictation(.insert) }
                )
                .frame(minHeight: fieldRow)
                .clipShape(RoundedRectangle(cornerRadius: floor(fieldRow / 2), style: .continuous))
                .padding(.trailing, externalTrailingButton ? 40 + DiguesMetrics.Composer.elementGap : 40)
            }
        }
        // Over the history, so it doesn't move; it leaves at once when a search is picked.
        .background(alignment: .top) { InlineSuggestionPanel(items: suggestions, onPick: pick, onFill: fill) }
        // The keyboard itself can't be swiped by an app, so a downward flick on the bar just above it closes it.
        // A selection handle can flick just as fast as a finger swiping the bar.
        .simultaneousGesture(
            DragGesture(minimumDistance: 12).onEnded { drag in
                // Expanded, a drag down on the composer collapses the panel instead.
                guard focused, !panelActive, panelLift == 0,
                    Self.dismissesKeyboard(
                        translation: drag.translation, predictedEnd: drag.predictedEndTranslation, hasSelection: hasSelection)
                else { return }
                focused = false
            }
        )
        .modifier(
            ComposerTrailingButtonsModifier(
                recording: recording,
                dictation: dictation,
                keyboardPresented: keyboardPresented,
                showSend: showSend,
                hideOuterMic: hideOuterMic,
                dictationActive: dictationActive,
                reduceMotion: reduceMotion,
                sendVoice: sendVoice,
                finishDictation: { finishDictation($0) }
            )
        )
        .padding(.horizontal, insets.horizontal)
        // Over the history, 8pt above the bar, so the history doesn't move when results come and go.
        .overlay(alignment: .top) {
            if let stripQuery {
                InlineResultsStrip(query: stripQuery) { sendInline($0, query: stripQuery) }
                    .padding(.horizontal, DiguesMetrics.Composer.horizontalEdgeInset)
                    .composerTouchArea()
                    .offset(y: -(InlineResultsStrip.height + 8))
                    .allowsHitTesting(sendingInline == nil)
                    .transition(.opacity)
            }
        }
        .animation(
            reduceMotion ? nil : suggestions.isEmpty ? .easeOut(duration: 0.15) : .spring(duration: 0.4),
            value: suggestions
        )
        .padding(.bottom, insets.bottom)
        .animation(reduceMotion ? nil : DiguesMotion.panelExpansion, value: keyboardPresented)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isSearching { controls }
        }
        .modifier(geometryModifier)
        .modifier(draftObserversModifier)
        .modifier(lifecycleModifier)
        .modifier(interruptionAndAlertsModifier)
        .onChange(of: blocksDoubleTapEdit, initial: true) { _, blocked in
            onDoubleTapEditBlockedChanged(blocked)
        }
        .onDisappear { onDoubleTapEditBlockedChanged(false) }
    }

    private var geometryModifier: ComposerGeometryModifier {
        ComposerGeometryModifier(
            panelLift: $panelLift,
            top: $top,
            height: $height,
            discardedAt: $discardedAt,
            mention: $mention,
            focused: $focused,
            keyboard: $keyboard,
            recordingPhase: recording.phase,
            isSearching: isSearching,
            onExpandPanel: expandPanel,
            onInterruptRecording: interruptRecording,
            onCancelDictation: dictation.cancel,
            onActivity: onActivity
        )
    }

    private var draftObserversModifier: ComposerDraftObserversModifier {
        ComposerDraftObserversModifier(
            mode: $mode,
            text: $text,
            beforeEdit: $beforeEdit,
            mention: $mention,
            clearingSentReply: $clearingSentReply,
            captionSent: $captionSent,
            emojiSuggestionQuery: $emojiSuggestionQuery,
            focused: $focused,
            keyboard: $keyboard,
            linkPreviewURL: linkPreviewURL,
            typedURL: typedURL,
            newestMessageId: newestMessageId,
            activeEmojiQuery: activeEmojiQuery,
            reduceMotion: reduceMotion,
            dock: dock,
            onDiscardRecording: recording.discard,
            onCancelDictation: dictation.cancel,
            onAnimateAccessoryHeight: animateAccessoryHeight,
            onLoadLinkPreview: loadLinkPreview
        )
    }

    private var lifecycleModifier: ComposerLifecycleModifier {
        ComposerLifecycleModifier(
            text: $text,
            mention: $mention,
            focused: $focused,
            keyboard: $keyboard,
            panelLift: $panelLift,
            appeared: $appeared,
            emojiStickerEvent: $emojiStickerEvent,
            insertedCommand: $insertedCommand,
            showsStickerSettings: $showsStickerSettings,
            chatStickers: $chatStickers,
            panelShown: panelShown,
            dock: dock,
            isEditing: { isEditing },
            onExpandPanel: expandPanel,
            onHoldKeyboardRoom: holdKeyboardRoom,
            onLoadChatStickers: loadChatStickers,
            onActivity: onActivity
        )
    }

    private var interruptionAndAlertsModifier: ComposerInterruptionAndAlertsModifier {
        ComposerInterruptionAndAlertsModifier(
            text: $text,
            mode: $mode,
            panelLift: $panelLift,
            scenePhase: scenePhase,
            recording: recording,
            dictation: dictation,
            isEditing: { isEditing },
            beforeEdit: { beforeEdit },
            onHoldKeyboardRoom: holdKeyboardRoom,
            onInterruptRecording: interruptRecording,
            onInterruptDictation: interruptDictation,
            onApplyDictation: { applyDictation($0, destination: $1) },
            onLeave: onLeave,
            onClearEmojiSuggestion: { emojiSuggestionQuery = nil }
        )
    }

    private struct ComposerTrailingButtonsModifier: ViewModifier {
        let recording: VoiceRecording
        let dictation: VoiceDictation
        let keyboardPresented: Bool
        let showSend: Bool
        let hideOuterMic: Bool
        let dictationActive: Bool
        let reduceMotion: Bool
        let sendVoice: () -> Void
        let finishDictation: (VoiceDictation.Destination) -> Void

        func body(content: Content) -> some View {
            content
                .overlay(alignment: .bottomTrailing) {
                    RecordingMicrophone(recording: recording, keyboardPresented: keyboardPresented, send: sendVoice)
                        .opacity(hideOuterMic ? 0 : 1)
                        .scaleEffect(hideOuterMic ? 0.1 : 1)
                        .animation(
                            reduceMotion ? nil : DiguesMotion.composerControls, value: hideOuterMic
                        )
                        .allowsHitTesting(!hideOuterMic)
                        .accessibilityHidden(hideOuterMic)
                }
                .overlay(alignment: .bottomTrailing) {
                    if dictationActive {
                        DictationSendButton(dictation: dictation) { finishDictation(.send) }
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.1).combined(with: .opacity))
                    }
                }
        }
    }

    private struct ComposerGeometryModifier: ViewModifier {
        @Binding var panelLift: CGFloat
        @Binding var top: CGFloat
        @Binding var height: CGFloat
        @Binding var discardedAt: Date?
        @Binding var mention: MentionRoster.Query?
        @Binding var focused: Bool
        @Binding var keyboard: ComposerKeyboard
        let recordingPhase: VoiceRecording.Phase
        let isSearching: Bool
        let onExpandPanel: (Bool) -> Void
        let onInterruptRecording: () -> Void
        let onCancelDictation: () -> Void
        let onActivity: (PresenceKind) -> Void

        func body(content: Content) -> some View {
            content
                // The rest position: while expanded, the composer sits under the status bar.
                .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).minY
                } action: {
                    if panelLift == 0 { top = $0 }
                }
                // A rotation changes the room above the composer; the panel collapses instead of keeping a stale lift.
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: { _ in
                    if panelLift > 0 { onExpandPanel(false) }
                }
                // A taller field grows the composer upward; the expanded panel gives up that room at once, so the
                // composer stays under the status bar.
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { new in
                    let grown = new - height
                    height = new
                    guard panelLift > 0, grown != 0 else { return }
                    panelLift = max(0, panelLift - grown)
                }
                .onChange(of: recordingPhase) { old, new in
                    if new == .holding || new == .locked {
                        onActivity(.recordingVoice)
                    } else if old == .holding || old == .locked {
                        onActivity(.idle)
                    }
                    if (old == .locked || old == .holding) && new == .idle {
                        discardedAt = .now
                    } else if new == .arming {
                        discardedAt = nil
                    }
                }
                .task(id: discardedAt) {
                    guard discardedAt != nil else { return }
                    do { try await Task.sleep(for: .seconds(1.0)) } catch { return }
                    discardedAt = nil
                }
                .onChange(of: isSearching) {
                    if isSearching {
                        focused = false
                        keyboard = .text
                        mention = nil
                        onInterruptRecording()
                        onCancelDictation()
                    }
                }
        }
    }

    private struct ComposerDraftObserversModifier: ViewModifier {
        @Binding var mode: ComposerMode?
        @Binding var text: String
        @Binding var beforeEdit: String
        @Binding var mention: MentionRoster.Query?
        @Binding var clearingSentReply: Bool
        @Binding var captionSent: String?
        @Binding var emojiSuggestionQuery: String?
        @Binding var focused: Bool
        @Binding var keyboard: ComposerKeyboard
        let linkPreviewURL: URL?
        let typedURL: URL?
        let newestMessageId: Int?
        let activeEmojiQuery: String?
        let reduceMotion: Bool
        let dock: ComposerPanelDock?
        let onDiscardRecording: () -> Void
        let onCancelDictation: () -> Void
        let onAnimateAccessoryHeight: () -> Void
        let onLoadLinkPreview: () async -> Void

        func body(content: Content) -> some View {
            content
                .animation(reduceMotion ? nil : DiguesMotion.composerAccessory, value: mode)
                .onChange(of: mode, initial: true) { old, new in
                    if clearingSentReply {
                        clearingSentReply = false
                    } else {
                        onAnimateAccessoryHeight()
                    }
                    mention = nil
                    if case .edit = old, case .edit = new {
                        text = new?.message.text ?? ""
                    } else if case .edit(let message) = new {
                        beforeEdit = text
                        text = message.text
                    } else if case .edit = old {
                        text = beforeEdit
                    }
                    if new != nil {
                        onDiscardRecording()
                        onCancelDictation()
                        if case .edit = new { keyboard = .text }
                        focused = true
                    }
                }
                .animation(reduceMotion ? nil : DiguesMotion.composerAccessory, value: linkPreviewURL)
                .onChange(of: linkPreviewURL) { _, _ in onAnimateAccessoryHeight() }
                .task(id: typedURL) { await onLoadLinkPreview() }
                .onChange(of: captionSent) { _, sent in
                    guard let sent else { return }
                    captionSent = nil
                    if text == sent, !sent.isEmpty {
                        mention = nil
                        dock?.clearNextHeightAnimation()
                        withTransaction(Transaction(animation: nil)) { text = "" }
                    }
                }
                .onChange(of: activeEmojiQuery, initial: true) { _, query in
                    emojiSuggestionQuery = query
                }
        }
    }

    private struct ComposerLifecycleModifier: ViewModifier {
        @Binding var text: String
        @Binding var mention: MentionRoster.Query?
        @Binding var focused: Bool
        @Binding var keyboard: ComposerKeyboard
        @Binding var panelLift: CGFloat
        @Binding var appeared: Bool
        @Binding var emojiStickerEvent: EmojiStickerSendEvent?
        @Binding var insertedCommand: String?
        @Binding var showsStickerSettings: Bool
        @Binding var chatStickers: [String]
        let panelShown: Bool
        let dock: ComposerPanelDock?
        let isEditing: () -> Bool
        let onExpandPanel: (Bool) -> Void
        let onHoldKeyboardRoom: (Bool, Bool) -> Void
        let onLoadChatStickers: () async -> [String]
        let onActivity: (PresenceKind) -> Void
        @AppStorage(ComposerPanelTab.storageKey) private var panelTab = ComposerPanelTab.stickers

        private func publishPanelActivity() {
            guard !isEditing() else {
                onActivity(.idle)
                return
            }
            if panelShown {
                switch panelTab {
                case .stickers: onActivity(.choosingSticker)
                case .gifs: onActivity(.choosingGif)
                case .emoji: onActivity(.idle)
                }
            } else if InlineQuery.parse(text)?.kind == .gif {
                onActivity(.choosingGif)
            } else {
                onActivity(.idle)
            }
        }

        func body(content: Content) -> some View {
            content
                .onChange(of: emojiStickerEvent) { _, event in
                    guard let event else { return }
                    emojiStickerEvent = nil
                    switch event {
                    case .clear(let sent):
                        if EmojiStickerQuery.extract(from: text) == sent {
                            mention = nil
                            dock?.clearNextHeightAnimation()
                            withTransaction(Transaction(animation: nil)) { text = "" }
                        }
                    case .restore(let draft):
                        if text.isEmpty {
                            dock?.clearNextHeightAnimation()
                            withTransaction(Transaction(animation: nil)) { text = draft }
                        }
                    }
                }
                .onChange(of: insertedCommand) { _, command in
                    guard let command else { return }
                    insertedCommand = nil
                    if isEditing() { return }
                    mention = nil
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        text = command + " "
                    } else if text.last?.isWhitespace == true {
                        text += command + " "
                    } else {
                        text += " " + command + " "
                    }
                    keyboard = .text
                    focused = true
                }
                .onChange(of: panelShown) {
                    publishPanelActivity()
                    if panelShown, chatStickers.isEmpty {
                        Task {
                            await StickerLibrary.shared.reload().value
                            await StickerLibrary.shared.warmPanel()
                            chatStickers = await onLoadChatStickers()
                        }
                    }
                    guard !panelShown, panelLift > 0 else { return }
                    onExpandPanel(false)
                }
                .onChange(of: panelTab) {
                    guard panelShown else { return }
                    publishPanelActivity()
                }
                // On the same slide as the collapse button: the room slides away under it.
                .onChange(of: focused && keyboard == .panel) { _, open in if !open { onHoldKeyboardRoom(false, focused) } }
                .onAppear { appeared = true }
                // Defer sticker panel warmup until after the chat push animation settles so it never competes with first paint.
                .task {
                    do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                    await StickerLibrary.shared.reload().value
                    await StickerLibrary.shared.warmPanel()
                    if chatStickers.isEmpty {
                        chatStickers = await onLoadChatStickers()
                    }
                }
                .sheet(isPresented: $showsStickerSettings) {
                    NavigationStack { StickerSettingsView(isSheet: true) }
                }
        }
    }

    private struct ComposerInterruptionAndAlertsModifier: ViewModifier {
        @Binding var text: String
        @Binding var mode: ComposerMode?
        @Binding var panelLift: CGFloat
        let scenePhase: ScenePhase
        let recording: VoiceRecording
        let dictation: VoiceDictation
        let isEditing: () -> Bool
        let beforeEdit: () -> String
        let onHoldKeyboardRoom: (Bool, Bool) -> Void
        let onInterruptRecording: () -> Void
        let onInterruptDictation: () -> Void
        let onApplyDictation: @MainActor @Sendable (String, VoiceDictation.Destination) -> Void
        let onLeave: (String, ComposerMode?) -> Void
        let onClearEmojiSuggestion: () -> Void

        func body(content: Content) -> some View {
            content
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        onInterruptRecording()
                        onInterruptDictation()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
                    if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                        == AVAudioSession.InterruptionType.began.rawValue
                    {
                        onInterruptRecording()
                        onInterruptDictation()
                    }
                }
                .onDisappear {
                    onClearEmojiSuggestion()
                    recording.discard()
                    dictation.cancel()
                    dictation.discardFailed()
                    onHoldKeyboardRoom(false, false)
                    panelLift = 0
                    // An edit isn't a draft: keep what was typed before it began.
                    let editing = isEditing()
                    onLeave(editing ? beforeEdit() : text, editing ? nil : mode)
                }
                .alert(
                    "Voice message",
                    isPresented: Binding(get: { recording.error != nil }, set: { if !$0 { recording.error = nil } })
                ) {
                    Button("OK") { recording.error = nil }
                } message: {
                    Text(recording.error ?? "")
                }
                .alert(
                    "Voice Dictation",
                    isPresented: Binding(get: { dictation.error != nil }, set: { if !$0 { dictation.error = nil } })
                ) {
                    if dictation.canRetry {
                        Button("Discard", role: .cancel) { dictation.discardFailed() }
                        Button("Try Again") { dictation.retry(onResult: onApplyDictation) }
                    } else {
                        Button("OK") { dictation.error = nil }
                    }
                } message: {
                    Text(dictation.error ?? "")
                }
        }
    }

    /// One line of the field: the send button fills it and the icons inside the field stay centred on it.
    private var fieldRow: CGFloat {
        ComposerTextView.singleLineHeight(ComposerTextView.font(dynamicTypeSize))
    }

    /// The send or clear button's slot inside the card (40 + 2 × 3).
    static let sendSlotWidth: CGFloat = DiguesMetrics.Composer.buttonSize + DiguesMetrics.Composer.elementGap

    private func finishDictation(_ destination: VoiceDictation.Destination, focusAfterInsert: Bool = true) {
        dictation.finish(destination) { spoken, destination in
            applyDictation(spoken, destination: destination, focusAfterInsert: focusAfterInsert)
        }
    }

    /// Adds the transcription to the draft and either leaves it in the field or sends it straight away.
    private func applyDictation(_ spoken: String, destination: VoiceDictation.Destination, focusAfterInsert: Bool = true) {
        let trimmedSpoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSpoken.isEmpty else { return }
        if text.isEmpty {
            text = trimmedSpoken
        } else if text.last?.isWhitespace == true || text.last?.isNewline == true {
            text += trimmedSpoken
        } else {
            text += " " + trimmedSpoken
        }
        if destination == .send {
            sendText()
        } else if focusAfterInsert {
            focused = true
        }
    }

    /// The composer rides the panel's top edge up to the status bar and back, on the panel's own curve.
    private func expandPanel(_ expanded: Bool) {
        let lift = expanded ? max(0, top - (UIApplication.shared.activeWindow?.safeAreaInsets.top ?? 0)) : 0
        guard lift != panelLift else { return }
        // No SwiftUI animation: the composer and the panel slide on Core Animation, from the same transaction.
        var transaction = Transaction(animation: nil)
        transaction.panelSlide = !reduceMotion
        withTransaction(transaction) { panelLift = lift }
    }

    /// While a link is typed by hand the panel keeps the previous one until typing pauses, so it doesn't flicker.
    private func loadLinkPreview() async {
        guard let url = typedURL else {
            linkPreviewURL = nil
            linkPreview = nil
            return
        }
        guard url != linkPreviewURL, url != dismissedLinkURL else { return }
        if let hit = LinkPreviewStore.cached(url), hit.imageFile != nil {
            linkPreviewURL = url
            linkPreview = hit
            return
        }
        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        linkPreviewURL = url
        linkPreview = nil
        let loaded = await LinkPreviewStore.load(url)
        guard !Task.isCancelled, linkPreviewURL == url else { return }
        // Only a picture is sent: without one the message goes as plain text, so the panel leaves.
        if let loaded, loaded.imageFile != nil { linkPreview = loaded } else { linkPreviewURL = nil }
    }

    private func interruptRecording() {
        if recording.phase == .arming {
            recording.discard()
        } else if recording.phase == .holding || recording.phase == .locked {
            recording.finish()
        }
    }

    /// Saves spoken audio into the field on backgrounding or audio interruption, and lets an active transcription finish.
    private func interruptDictation() {
        if dictation.phase == .starting {
            dictation.cancel()
        } else if dictation.phase == .recording {
            finishDictation(.insert, focusAfterInsert: false)
        }
    }

    private func sendText() {
        let (draft, message, context) = (text, trimmed, mode)
        let isEdit = if case .edit = context { true } else { false }
        // Edits stay gated while in flight; normal sends clear immediately so consecutive messages aren't dropped.
        guard !(isEdit && sendingText), !message.isEmpty, !isEditUnchanged else { return }
        DiguesHaptics.impact(.light)
        let hidesLinkPreview = typedURL != nil && typedURL == dismissedLinkURL
        // Only a loaded preview with a picture goes along; one still loading isn't waited for.
        let preview = effectiveSendsLinkPreviews && !isEdit && !hidesLinkPreview && linkPreviewURL == typedURL ? linkPreview : nil
        if isEdit { sendingText = true }
        // Clear inline immediately: Send shrinks, pill morphs, and the list inserts natively.
        // shortcut: if the user leaves the chat before a rare core send failure, the cleared draft isn't saved.
        if !isEdit {
            if !reduceMotion {
                dock?.animateNextHeight(.spring(duration: DiguesMotion.composerHeightResponse), window: 0.25)
            }
            mention = nil
            dismissedLinkURL = nil
            if case .reply = mode {
                clearingSentReply = true
                mode = nil
            }
            text = ""
        }
        Task {
            let success = await onSendText(message, context, hidesLinkPreview, preview?.imageFile == nil ? nil : preview)
            if isEdit { sendingText = false }
            if success {
                if isEdit, mode == context { mode = nil }
            } else {
                DiguesHaptics.error()
                // Nothing was sent: restore the draft without overwriting an active edit or dropping concurrent failures.
                if !isEdit, !isEditing {
                    if text.isEmpty {
                        withTransaction(Transaction(animation: nil)) { text = draft }
                        if mode == nil { mode = context }
                    } else if mode == nil {
                        withTransaction(Transaction(animation: nil)) { text = "\(draft)\n\(text)" }
                    }
                }
            }
        }
    }

    private func animateAccessoryHeight() {
        guard appeared, !reduceMotion else { return }
        dock?.animateNextHeight(.spring(duration: DiguesMotion.composerAccessoryResponse), window: 0.3)
    }

    private func sendSticker(_ file: URL, name: String) {
        let context = mode
        expandPanel(false)
        let launch = stickerFlight?.latestLaunch(for: file.path)
        Task {
            guard await onSendSticker(file, name) else {
                if let launch { stickerFlight?.cancel(launch) }
                return
            }
            if case .reply = context, mode == context { mode = nil }
        }
    }

    /// A GIF from the panel goes as it is; the typed text stays in the field.
    private func sendGif(_ result: InlineResult) {
        let context = mode
        expandPanel(false)
        Task { if await onSendInline(result, .gif), case .reply = context, mode == context { mode = nil } }
    }

    /// The panel's GIF search is the composer's `@gif` search; a typed message is never replaced by it.
    private func searchGifs() {
        keyboard = .text
        guard trimmed.isEmpty else { return }
        pickSuggestion(.gif)
    }

    /// The query leaves the field at once and the strip stays until the message lands, then fades; a failed send gives
    /// the query back.
    private func sendInline(_ result: InlineResult, query: InlineQuery) {
        guard !sendingText else { return }
        let (typed, context) = (text, mode)
        sendingText = true
        sendingInline = query
        mention = nil
        withTransaction(Transaction(animation: nil)) { text = "" }
        Task {
            let sent = await onSendInline(result, query.kind)
            sendingText = false
            // The new row rises behind the strip for a beat before the strip fades.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15).delay(0.1)) { sendingInline = nil }
            if sent {
                if case .reply = context, mode == context { mode = nil }
            } else if text.isEmpty {
                withTransaction(Transaction(animation: nil)) { text = typed }
            }
        }
    }

    private func pick(_ suggestion: ComposerSuggestion) {
        switch suggestion {
        case .search(let kind):
            DiguesHaptics.tap()
            pickSuggestion(kind)
        case .member(let member):
            guard let mention = Self.activeMention(mention, in: text) else { return }
            DiguesHaptics.tap()
            mentionInsert = MentionInsert(range: mention.range, text: "@\(member.token) ")
        case .command(let command):
            mention = nil
            if !command.options.isEmpty || command.args != nil {
                DiguesHaptics.tap()
                withTransaction(Transaction(animation: nil)) { text = "/\(command.name) " }
            } else {
                withTransaction(Transaction(animation: nil)) { text = "/\(command.name)" }
                sendText()
            }
        case .commandOption(let option):
            mention = nil
            withTransaction(Transaction(animation: nil)) { text = "/\(option.command.name) \(option.value)" }
            sendText()
        }
    }

    /// The command in the field with a space, for its arguments.
    private func fill(_ command: BotCommand) {
        DiguesHaptics.tap()
        mention = nil
        withTransaction(Transaction(animation: nil)) { text = "/\(command.name) " }
    }

    /// `@gif ` in the field, without animating the list away: it goes in the same frame, as the query starts.
    private func pickSuggestion(_ kind: InlineQuery.Kind) {
        mention = nil
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { text = "@\(kind.rawValue) " }
    }

    private func sendVoice() {
        let context = mode
        Task { if await recording.send(using: onSendVoice), mode == context { mode = nil } }
    }
}
