#if os(iOS)
    import SwiftUI
    import UIKit
    @preconcurrency import WebRTC

    /// SwiftUI bridge that presents the pure UIKit `ScreenViewerViewController` full-screen.
    struct ScreenViewerPresenter: UIViewControllerRepresentable {
        let accountId: Int
        let messageId: Int
        let initialMode: ScreenMode
        let onDismiss: () -> Void

        func makeUIViewController(context: Context) -> ScreenViewerViewController {
            ScreenViewerViewController(
                accountId: accountId,
                messageId: messageId,
                initialMode: initialMode,
                onDismiss: onDismiss
            )
        }

        func updateUIViewController(_ uiViewController: ScreenViewerViewController, context: Context) {}
    }

    /// Pure UIKit full-screen remote screen viewer & controller for `screen` v1.
    /// Renders decoded `CGImage` frames directly into a `CALayer` inside a zoomable `UIScrollView`,
    /// blanks the surface on `willResignActive`, and provides Touch + optional Trackpad input,
    /// floating keyboard with shortcut bar, `UIPasteControl`, and one-tap "Return control".
    @MainActor final class ScreenViewerViewController: UIViewController, UIScrollViewDelegate, UITextFieldDelegate {
        private let accountId: Int
        private let messageId: Int
        private let initialMode: ScreenMode
        private let onDismiss: () -> Void

        private let scrollView = UIScrollView()
        private let canvasView = UIView()
        private let imageLayer = CALayer()
        private let videoView = RTCMTLVideoView()
        private weak var attachedVideoTrack: RTCVideoTrack?
        private let privacyCurtain = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))

        private let topBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
        private let originLabel = UILabel()
        private let statusLabel = UILabel()
        private let modeButton = UIButton(type: .system)
        private let trackpadButton = UIButton(type: .system)
        private let closeButton = UIButton(type: .system)

        private let bottomBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
        private let noticeLabel = UILabel()
        private let keyboardButton = UIButton(type: .system)
        private let handBackButton = UIButton(type: .system)
        private let endButton = UIButton(type: .system)

        private let hiddenField = HiddenRemoteTextField()
        private let cursorDot = UIView()

        private var trackpadMode = false
        private var virtualCursor = CGPoint(x: 0.5, y: 0.5)
        private var observationTask: Task<Void, Never>?
        private var resignObserver: NSObjectProtocol?
        private var activeObserver: NSObjectProtocol?
        private var keyboardObserver: NSObjectProtocol?
        private var currentKeyboardHeight: CGFloat = 0

        init(accountId: Int, messageId: Int, initialMode: ScreenMode, onDismiss: @escaping () -> Void) {
            self.accountId = accountId
            self.messageId = messageId
            self.initialMode = initialMode
            self.onDismiss = onDismiss
            super.init(nibName: nil, bundle: nil)
            modalPresentationStyle = .fullScreen
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
        override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            setupScrollAndCanvas()
            setupTopBar()
            setupBottomBar()
            setupHiddenKeyboard()
            setupGestures()
            setupPrivacyCurtain()
            setupNotifications()

            Task {
                await ScreenStore.shared.startLiveSession(
                    accountId: accountId, messageId: messageId, mode: initialMode)
            }
            startObservingStore()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            layoutCanvas()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            observationTask?.cancel()
            observationTask = nil
        }

        isolated deinit {
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
            if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
        }

        private func setupScrollAndCanvas() {
            scrollView.delegate = self
            scrollView.minimumZoomScale = 1.0
            scrollView.maximumZoomScale = 4.0
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.backgroundColor = .black
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(scrollView)
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: view.topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])

            imageLayer.contentsGravity = .resizeAspect
            imageLayer.magnificationFilter = .linear
            canvasView.layer.addSublayer(imageLayer)
            videoView.videoContentMode = .scaleAspectFit
            videoView.isUserInteractionEnabled = false
            videoView.isHidden = true
            canvasView.addSubview(videoView)
            scrollView.addSubview(canvasView)

            cursorDot.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.9)
            cursorDot.layer.borderColor = UIColor.white.cgColor
            cursorDot.layer.borderWidth = 2
            cursorDot.layer.cornerRadius = 7
            cursorDot.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
            cursorDot.isHidden = true
            cursorDot.isUserInteractionEnabled = false
            canvasView.addSubview(cursorDot)
        }

        private func layoutCanvas() {
            let bounds = scrollView.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }
            let snap = ScreenStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot
            let vpW = CGFloat(ScreenStore.shared.activeMeta?.width ?? snap?.viewport.width ?? 1280)
            let vpH = CGFloat(ScreenStore.shared.activeMeta?.height ?? snap?.viewport.height ?? 800)
            let aspect = vpW / max(1, vpH)
            let fitW = min(bounds.width, bounds.height * aspect)
            let fitH = fitW / max(0.1, aspect)

            if scrollView.zoomScale == 1.0 {
                canvasView.frame = CGRect(
                    x: (bounds.width - fitW) / 2,
                    y: (bounds.height - fitH) / 2,
                    width: fitW,
                    height: fitH
                )
                imageLayer.frame = canvasView.bounds
                videoView.frame = canvasView.bounds
                scrollView.contentSize = canvasView.frame.size
            }
            updateCursorDotPosition()
        }

        private func setupTopBar() {
            topBar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(topBar)

            originLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            originLabel.textColor = .white
            originLabel.backgroundColor = UIColor.white.withAlphaComponent(0.14)
            originLabel.layer.cornerRadius = 6
            originLabel.layer.masksToBounds = true
            originLabel.isHidden = true

            statusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            statusLabel.textColor = .white
            statusLabel.text = String(localized: "Connecting…")

            modeButton.setTitle(String(localized: "Control"), for: .normal)
            modeButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            modeButton.tintColor = .systemBlue
            modeButton.addTarget(self, action: #selector(toggleModeTapped), for: .touchUpInside)

            trackpadButton.setImage(UIImage(systemName: "hand.point.up.left"), for: .normal)
            trackpadButton.tintColor = .white
            trackpadButton.accessibilityLabel = String(localized: "Toggle trackpad mode")
            trackpadButton.addTarget(self, action: #selector(toggleTrackpadTapped), for: .touchUpInside)

            closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            closeButton.tintColor = .white
            closeButton.accessibilityLabel = String(localized: "Close viewer")
            closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

            let stack = UIStackView(arrangedSubviews: [
                originLabel, statusLabel, UIView(), trackpadButton, modeButton, closeButton,
            ])
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 10
            stack.translatesAutoresizingMaskIntoConstraints = false
            topBar.contentView.addSubview(stack)

            NSLayoutConstraint.activate([
                topBar.topAnchor.constraint(equalTo: view.topAnchor),
                topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
                stack.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8),
                stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            ])
        }

        private func setupBottomBar() {
            bottomBar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(bottomBar)

            noticeLabel.font = .systemFont(ofSize: 11, weight: .regular)
            noticeLabel.textColor = UIColor.white.withAlphaComponent(0.75)
            noticeLabel.text = String(localized: "Everything you type goes to this bot")
            noticeLabel.textAlignment = .center

            keyboardButton.setImage(UIImage(systemName: "keyboard"), for: .normal)
            keyboardButton.tintColor = .white
            keyboardButton.accessibilityLabel = String(localized: "Show keyboard")
            keyboardButton.addTarget(self, action: #selector(toggleKeyboardTapped), for: .touchUpInside)

            var handBackCfg = UIButton.Configuration.filled()
            handBackCfg.title = String(localized: "Return control")
            handBackCfg.baseBackgroundColor = .systemBlue
            handBackCfg.baseForegroundColor = .white
            handBackCfg.cornerStyle = .medium
            handBackButton.configuration = handBackCfg
            handBackButton.addTarget(self, action: #selector(returnControlTapped), for: .touchUpInside)

            var endCfg = UIButton.Configuration.tinted()
            endCfg.title = String(localized: "End")
            endCfg.baseForegroundColor = .white
            endCfg.baseBackgroundColor = UIColor.white.withAlphaComponent(0.16)
            endCfg.cornerStyle = .medium
            endButton.configuration = endCfg
            endButton.addTarget(self, action: #selector(endSessionTapped), for: .touchUpInside)

            let row = UIStackView(arrangedSubviews: [keyboardButton, handBackButton, endButton])
            row.axis = .horizontal
            row.spacing = 10
            row.alignment = .center

            let vbox = UIStackView(arrangedSubviews: [noticeLabel, row])
            vbox.axis = .vertical
            vbox.spacing = 6
            vbox.translatesAutoresizingMaskIntoConstraints = false
            bottomBar.contentView.addSubview(vbox)

            NSLayoutConstraint.activate([
                bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                vbox.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 8),
                vbox.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
                vbox.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                vbox.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                keyboardButton.widthAnchor.constraint(equalToConstant: 44),
                keyboardButton.heightAnchor.constraint(equalToConstant: 44),
            ])
        }

        private func setupHiddenKeyboard() {
            hiddenField.delegate = self
            hiddenField.autocorrectionType = .no
            hiddenField.autocapitalizationType = .none
            hiddenField.smartQuotesType = .no
            hiddenField.smartDashesType = .no
            hiddenField.spellCheckingType = .no
            hiddenField.textContentType = nil
            hiddenField.frame = CGRect(x: -100, y: -100, width: 1, height: 1)
            hiddenField.onDeleteBackward = {
                ScreenStore.shared.sendInput(["t": "key", "k": "Backspace", "phase": "press"])
            }

            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 44))
            let pasteConfig = UIPasteControl.Configuration()
            pasteConfig.displayMode = .iconAndLabel
            let pasteControl = UIPasteControl(configuration: pasteConfig)
            pasteControl.target = self
            pasteControl.sizeToFit()

            bar.items = [
                UIBarButtonItem(title: "Tab", style: .plain, target: self, action: #selector(sendTabKey)),
                UIBarButtonItem(title: "Esc", style: .plain, target: self, action: #selector(sendEscKey)),
                UIBarButtonItem(title: "Enter", style: .plain, target: self, action: #selector(sendEnterKey)),
                UIBarButtonItem(customView: pasteControl),
                UIBarButtonItem.flexibleSpace(),
                UIBarButtonItem(
                    title: String(localized: "Done"), style: .prominent, target: self, action: #selector(hideKeyboardTapped)),
            ]
            hiddenField.inputAccessoryView = bar
            view.addSubview(hiddenField)
        }

        private func setupGestures() {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            tap.require(toFail: doubleTap)

            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            longPress.minimumPressDuration = 0.4

            let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
            twoFingerPan.minimumNumberOfTouches = 2
            twoFingerPan.maximumNumberOfTouches = 2

            let trackpadPan = UIPanGestureRecognizer(target: self, action: #selector(handleTrackpadPan(_:)))
            trackpadPan.minimumNumberOfTouches = 1
            trackpadPan.maximumNumberOfTouches = 1

            canvasView.addGestureRecognizer(tap)
            canvasView.addGestureRecognizer(doubleTap)
            canvasView.addGestureRecognizer(longPress)
            canvasView.addGestureRecognizer(twoFingerPan)
            canvasView.addGestureRecognizer(trackpadPan)
        }

        private func setupPrivacyCurtain() {
            privacyCurtain.translatesAutoresizingMaskIntoConstraints = false
            privacyCurtain.isHidden = true
            view.addSubview(privacyCurtain)
            NSLayoutConstraint.activate([
                privacyCurtain.topAnchor.constraint(equalTo: view.topAnchor),
                privacyCurtain.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                privacyCurtain.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                privacyCurtain.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }

        private func setupNotifications() {
            resignObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.imageLayer.contents = nil
                    if let prev = self?.attachedVideoTrack, let vv = self?.videoView {
                        prev.remove(vv)
                        self?.attachedVideoTrack = nil
                    }
                    self?.videoView.isHidden = true
                    ScreenStore.shared.clearFrameForPrivacy()
                    self?.privacyCurtain.isHidden = false
                }
            }
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.privacyCurtain.isHidden = false
                    if let frame = ScreenStore.shared.activeFrame {
                        self?.imageLayer.contents = frame
                    }
                    self?.privacyCurtain.isHidden = true
                }
            }
            keyboardObserver = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
            ) { [weak self] note in
                let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let overlap = max(0, self.view.bounds.maxY - endFrame.minY)
                    self.currentKeyboardHeight = overlap
                    self.autoPanForFocusedInput()
                }
            }
        }

        private func startObservingStore() {
            observationTask?.cancel()
            observationTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.refreshUI()
                    await withCheckedContinuation { cont in
                        withObservationTracking {
                            _ = ScreenStore.shared.revision
                            _ = ScreenStore.shared.frameRevision
                        } onChange: {
                            cont.resume()
                        }
                    }
                }
            }
        }

        private func refreshUI() {
            let store = ScreenStore.shared
            let snap = store.state(accountId: accountId, messageId: messageId)?.snapshot
            if let track = store.activeVideoTrack, privacyCurtain.isHidden {
                if attachedVideoTrack !== track {
                    attachedVideoTrack?.remove(videoView)
                    track.add(videoView)
                    attachedVideoTrack = track
                }
                videoView.isHidden = false
            } else {
                if let prev = attachedVideoTrack {
                    prev.remove(videoView)
                    attachedVideoTrack = nil
                }
                videoView.isHidden = true
                if let frame = store.activeFrame, privacyCurtain.isHidden {
                    imageLayer.contents = frame
                }
            }
            if let origin = store.activeMeta?.origin, !origin.isEmpty {
                originLabel.text = "  \(origin)  "
                originLabel.isHidden = false
            }
            autoPanForFocusedInput()

            guard let snap else { return }
            let isControl = snap.state == .active && snap.mode == .control
            statusLabel.text =
                snap.state == .active
                ? (isControl ? String(localized: "In control") : String(localized: "Watching live"))
                : String(localized: "Connecting…")

            modeButton.isHidden = !snap.allowControl || snap.state != .active
            modeButton.setTitle(
                isControl ? String(localized: "Watch") : String(localized: "Take control"),
                for: .normal
            )
            handBackButton.isHidden = !isControl
            keyboardButton.isHidden = !isControl
            trackpadButton.isHidden = !isControl
            noticeLabel.isHidden = !isControl
            cursorDot.isHidden = !(isControl && trackpadMode)

            if snap.state.isTerminal {
                dismissViewer(sendBye: false)
            }
        }

        private func autoPanForFocusedInput() {
            guard currentKeyboardHeight > 0, let focus = ScreenStore.shared.activeMeta?.focus else { return }
            let targetY = canvasView.frame.minY + CGFloat(focus.y + focus.h) * canvasView.frame.height
            let visibleBottom = view.bounds.height - currentKeyboardHeight - 56
            if targetY > visibleBottom {
                let offsetY = targetY - visibleBottom
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: offsetY), animated: true)
            }
        }

        private func normalizedPoint(from recognizer: UIGestureRecognizer) -> CGPoint? {
            guard canvasView.bounds.width > 0, canvasView.bounds.height > 0 else { return nil }
            let pt = recognizer.location(in: canvasView)
            let x = min(1, max(0, pt.x / canvasView.bounds.width))
            let y = min(1, max(0, pt.y / canvasView.bounds.height))
            return CGPoint(x: x, y: y)
        }

        private func updateCursorDotPosition() {
            guard !cursorDot.isHidden else { return }
            cursorDot.center = CGPoint(
                x: virtualCursor.x * canvasView.bounds.width,
                y: virtualCursor.y * canvasView.bounds.height
            )
        }

        // MARK: - UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvasView }

        // MARK: - Gestures

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            let pt = trackpadMode ? virtualCursor : normalizedPoint(from: recognizer)
            guard let pt else { return }
            ScreenStore.shared.sendInput([
                "t": "click", "x": Double(pt.x), "y": Double(pt.y), "button": "left", "count": 1,
            ])
        }

        @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            let pt = trackpadMode ? virtualCursor : normalizedPoint(from: recognizer)
            guard let pt else { return }
            ScreenStore.shared.sendInput([
                "t": "click", "x": Double(pt.x), "y": Double(pt.y), "button": "left", "count": 2,
            ])
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let pt = trackpadMode ? virtualCursor : normalizedPoint(from: recognizer) else { return }
            switch recognizer.state {
            case .began:
                ScreenStore.shared.sendInput(["t": "down", "x": Double(pt.x), "y": Double(pt.y), "button": "left"])
            case .changed:
                ScreenStore.shared.sendInput(["t": "move", "x": Double(pt.x), "y": Double(pt.y)])
            case .ended, .cancelled:
                ScreenStore.shared.sendInput(["t": "up", "x": Double(pt.x), "y": Double(pt.y), "button": "left"])
            default:
                break
            }
        }

        @objc private func handleTwoFingerScroll(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .changed, let pt = normalizedPoint(from: recognizer) else { return }
            let delta = recognizer.translation(in: canvasView)
            recognizer.setTranslation(.zero, in: canvasView)
            ScreenStore.shared.sendInput([
                "t": "wheel", "x": Double(pt.x), "y": Double(pt.y), "dx": Double(-delta.x), "dy": Double(-delta.y),
            ])
        }

        @objc private func handleTrackpadPan(_ recognizer: UIPanGestureRecognizer) {
            guard trackpadMode, recognizer.state == .changed, canvasView.bounds.width > 0, canvasView.bounds.height > 0
            else { return }
            let delta = recognizer.translation(in: canvasView)
            recognizer.setTranslation(.zero, in: canvasView)
            virtualCursor.x = min(1, max(0, virtualCursor.x + delta.x / canvasView.bounds.width))
            virtualCursor.y = min(1, max(0, virtualCursor.y + delta.y / canvasView.bounds.height))
            updateCursorDotPosition()
            ScreenStore.shared.sendInput(["t": "move", "x": Double(virtualCursor.x), "y": Double(virtualCursor.y)])
        }

        // MARK: - Controls & Paste

        override func paste(itemProviders: [NSItemProvider]) {
            for provider in itemProviders where provider.canLoadObject(ofClass: String.self) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text, !text.isEmpty else { return }
                    Task { @MainActor in
                        ScreenStore.shared.sendInput(["t": "text", "s": String(text.prefix(1000))])
                    }
                }
                break
            }
        }

        @objc private func toggleModeTapped() {
            guard let snap = ScreenStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot,
                let sid = ScreenStore.shared.activeSid
            else { return }
            if snap.mode == .control {
                returnControlTapped()
            } else if snap.allowControl {
                Task {
                    await ScreenStore.shared.sendAction(.requestControl(sid: sid), accountId: accountId, messageId: messageId)
                    await ScreenStore.shared.sendRealtimeJSON(["t": "mode", "mode": "control"])
                }
            }
        }

        @objc private func toggleTrackpadTapped() {
            trackpadMode.toggle()
            scrollView.isScrollEnabled = !trackpadMode
            cursorDot.isHidden = !trackpadMode
            trackpadButton.tintColor = trackpadMode ? .systemBlue : .white
            updateCursorDotPosition()
        }

        @objc private func toggleKeyboardTapped() {
            if hiddenField.isFirstResponder {
                hiddenField.resignFirstResponder()
            } else {
                hiddenField.becomeFirstResponder()
            }
        }

        @objc private func hideKeyboardTapped() {
            hiddenField.resignFirstResponder()
        }

        @objc private func sendTabKey() { ScreenStore.shared.sendInput(["t": "key", "k": "Tab", "phase": "press"]) }
        @objc private func sendEscKey() { ScreenStore.shared.sendInput(["t": "key", "k": "Escape", "phase": "press"]) }
        @objc private func sendEnterKey() { ScreenStore.shared.sendInput(["t": "key", "k": "Enter", "phase": "press"]) }

        @objc private func returnControlTapped() {
            guard
                let sid = ScreenStore.shared.activeSid
                    ?? ScreenStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot?.sid
            else { return }
            hiddenField.resignFirstResponder()
            Task {
                await ScreenStore.shared.sendAction(.returnControl(sid: sid), accountId: accountId, messageId: messageId)
                await ScreenStore.shared.sendRealtimeJSON(["t": "mode", "mode": "view"])
            }
        }

        @objc private func endSessionTapped() {
            guard
                let sid = ScreenStore.shared.activeSid
                    ?? ScreenStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot?.sid
            else {
                dismissViewer(sendBye: true)
                return
            }
            Task {
                await ScreenStore.shared.sendAction(.release(sid: sid), accountId: accountId, messageId: messageId)
                dismissViewer(sendBye: true)
            }
        }

        @objc private func closeTapped() {
            dismissViewer(sendBye: true)
        }

        private func dismissViewer(sendBye: Bool) {
            hiddenField.resignFirstResponder()
            ScreenStore.shared.stopLiveSession(sendBye: sendBye)
            onDismiss()
        }

        // MARK: - UITextFieldDelegate

        func textField(
            _ textField: UITextField,
            shouldChangeCharactersIn range: NSRange,
            replacementString string: String
        ) -> Bool {
            if !string.isEmpty {
                ScreenStore.shared.sendInput(["t": "text", "s": String(string.prefix(1000))])
            }
            return false
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            ScreenStore.shared.sendInput(["t": "key", "k": "Enter", "phase": "press"])
            return false
        }
    }

    private final class HiddenRemoteTextField: UITextField {
        var onDeleteBackward: (() -> Void)?

        override func deleteBackward() {
            onDeleteBackward?()
            super.deleteBackward()
        }
    }
#endif
