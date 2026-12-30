import SwiftTerm
import SwiftUI
import UIKit

/// Thin SwiftUI bridge presenting the pure UIKit full-screen terminal controller.
struct TerminalViewerPresenter: UIViewControllerRepresentable {
    let accountId: Int
    let messageId: Int
    let initialMode: TerminalMode
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = TerminalViewController(
            accountId: accountId,
            messageId: messageId,
            initialMode: initialMode,
            onDismiss: onDismiss
        )
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .fullScreen
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

/// Pure UIKit full-screen terminal modeled on T3 Code's mobile terminal UX, powered by SwiftTerm.
/// Enforces read-only guard (no keyboard or query replies in `view` mode), multiline paste confirmation,
/// OSC 52 ignore, and a privacy cover when backgrounded.
final class TerminalViewController: UIViewController, TerminalViewDelegate {
    private let accountId: Int
    private let messageId: Int
    private let initialMode: TerminalMode
    private let onDismiss: () -> Void

    private var terminalView: TerminalView!
    private var modeBanner: UIView!
    private var modeLabel: UILabel!
    private var takeControlButton: UIButton!
    private var showKeyboardButton: UIButton!
    private var privacyCover: UIView!

    private var ctrlSticky = false
    private var altSticky = false
    private var ctrlButton: UIButton?
    private var altButton: UIButton?
    private var fontSize: CGFloat = 13
    private var lastReportedCols = 0
    private var lastReportedRows = 0
    private var observeTask: Task<Void, Never>?

    init(accountId: Int, messageId: Int, initialMode: TerminalMode, onDismiss: @escaping () -> Void) {
        self.accountId = accountId
        self.messageId = messageId
        self.initialMode = initialMode
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var currentSnapshot: TerminalSnapshot? {
        TerminalStore.shared.state(accountId: accountId, messageId: messageId)?.snapshot
    }

    private var isInControl: Bool {
        guard let snap = currentSnapshot else { return false }
        return snap.state == .active && snap.mode == .control && snap.sid == TerminalStore.shared.activeSid
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)

        configureNavigationBar()
        configureTerminalView()
        configureModeBanner()
        configureShowKeyboardButton()
        configurePrivacyCover()
        registerLifecycleObservers()
        bindStoreCallbacks()
        updateUIForSnapshot()

        let cols = currentSnapshot?.cols ?? 80
        let rows = currentSnapshot?.rows ?? 24
        Task { [weak self] in
            guard let self else { return }
            await TerminalStore.shared.startLiveSession(
                accountId: accountId,
                messageId: messageId,
                mode: initialMode,
                cols: cols,
                rows: rows
            )
            self.updateUIForSnapshot()
        }
    }

    deinit {
        observeTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private func configureNavigationBar() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1)
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Back"),
            style: .plain,
            target: self,
            action: #selector(handleBack)
        )

        let fontUp = UIAction(title: String(localized: "Larger text"), image: UIImage(systemName: "textformat.size.larger")) {
            [weak self] _ in
            self?.adjustFontSize(delta: 1)
        }
        let fontDown = UIAction(title: String(localized: "Smaller text"), image: UIImage(systemName: "textformat.size.smaller")) {
            [weak self] _ in
            self?.adjustFontSize(delta: -1)
        }
        let redraw = UIAction(title: String(localized: "Redraw screen"), image: UIImage(systemName: "arrow.clockwise")) { _ in
            TerminalStore.shared.requestRedraw()
        }
        let closeSession = UIAction(
            title: String(localized: "Close terminal"),
            image: UIImage(systemName: "xmark.circle"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.confirmCloseSession()
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [fontUp, fontDown, redraw, closeSession])
        )
    }

    private func configureTerminalView() {
        terminalView = TerminalView(frame: .zero)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.terminalDelegate = self
        terminalView.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        terminalView.nativeBackgroundColor = UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        terminalView.nativeForegroundColor = UIColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1)
        try? terminalView.setUseMetal(true)
        terminalView.inputAccessoryView = buildKeyAccessoryBar()
        view.addSubview(terminalView)
    }

    private func configureModeBanner() {
        modeBanner = UIView()
        modeBanner.translatesAutoresizingMaskIntoConstraints = false
        modeBanner.backgroundColor = UIColor(red: 0.15, green: 0.15, blue: 0.18, alpha: 1)

        modeLabel = UILabel()
        modeLabel.translatesAutoresizingMaskIntoConstraints = false
        modeLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        modeLabel.textColor = UIColor(white: 0.82, alpha: 1)

        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .mini
        cfg.title = String(localized: "Take control")
        takeControlButton = UIButton(
            configuration: cfg,
            primaryAction: UIAction { [weak self] _ in
                self?.requestControl()
            })
        takeControlButton.translatesAutoresizingMaskIntoConstraints = false

        modeBanner.addSubview(modeLabel)
        modeBanner.addSubview(takeControlButton)
        view.addSubview(modeBanner)

        NSLayoutConstraint.activate([
            modeBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            modeBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            modeBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            modeBanner.heightAnchor.constraint(equalToConstant: 36),

            modeLabel.leadingAnchor.constraint(equalTo: modeBanner.leadingAnchor, constant: 14),
            modeLabel.centerYAnchor.constraint(equalTo: modeBanner.centerYAnchor),

            takeControlButton.trailingAnchor.constraint(equalTo: modeBanner.trailingAnchor, constant: -12),
            takeControlButton.centerYAnchor.constraint(equalTo: modeBanner.centerYAnchor),
            takeControlButton.leadingAnchor.constraint(greaterThanOrEqualTo: modeLabel.trailingAnchor, constant: 8),

            terminalView.topAnchor.constraint(equalTo: modeBanner.bottomAnchor),
            terminalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    private func configureShowKeyboardButton() {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(systemName: "keyboard")
        cfg.baseBackgroundColor = UIColor(red: 0.20, green: 0.22, blue: 0.28, alpha: 0.92)
        cfg.baseForegroundColor = .white
        showKeyboardButton = UIButton(
            configuration: cfg,
            primaryAction: UIAction { [weak self] _ in
                guard let self, self.isInControl else { return }
                _ = self.terminalView.becomeFirstResponder()
            })
        showKeyboardButton.translatesAutoresizingMaskIntoConstraints = false
        showKeyboardButton.accessibilityLabel = String(localized: "Show keyboard")
        view.addSubview(showKeyboardButton)

        NSLayoutConstraint.activate([
            showKeyboardButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            showKeyboardButton.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -14),
        ])
    }

    private func configurePrivacyCover() {
        privacyCover = UIView()
        privacyCover.translatesAutoresizingMaskIntoConstraints = false
        privacyCover.backgroundColor = UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        privacyCover.isHidden = true
        view.addSubview(privacyCover)
        NSLayoutConstraint.activate([
            privacyCover.topAnchor.constraint(equalTo: view.topAnchor),
            privacyCover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            privacyCover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            privacyCover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func buildKeyAccessoryBar() -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center

        let ctrlBtn = makeKeyButton("Ctrl") { [weak self] in
            guard let self else { return }
            self.ctrlSticky.toggle()
            self.refreshModifierButtons()
        }
        self.ctrlButton = ctrlBtn
        stack.addArrangedSubview(ctrlBtn)

        let altBtn = makeKeyButton("Alt") { [weak self] in
            guard let self else { return }
            self.altSticky.toggle()
            self.refreshModifierButtons()
        }
        self.altButton = altBtn
        stack.addArrangedSubview(altBtn)

        let keys: [(String, Data)] = [
            ("Esc", Data([0x1B])),
            ("Tab", Data([0x09])),
            ("↑", Data("\u{1B}[A".utf8)),
            ("↓", Data("\u{1B}[B".utf8)),
            ("←", Data("\u{1B}[D".utf8)),
            ("→", Data("\u{1B}[C".utf8)),
            ("^C", Data([0x03])),
            ("^D", Data([0x04])),
            ("~", Data("~".utf8)),
            ("|", Data("|".utf8)),
            ("/", Data("/".utf8)),
            ("-", Data("-".utf8)),
        ]
        for (label, bytes) in keys {
            stack.addArrangedSubview(
                makeKeyButton(label) { [weak self] in
                    self?.sendTransformedInput(bytes)
                })
        }

        stack.addArrangedSubview(
            makeKeyButton(String(localized: "Paste")) { [weak self] in
                self?.handleExplicitPaste()
            })

        stack.addArrangedSubview(
            makeKeyButton("⌄") { [weak self] in
                _ = self?.terminalView.resignFirstResponder()
            })

        scroll.addSubview(stack)
        bar.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -6),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.heightAnchor),
        ])
        return bar
    }

    private func makeKeyButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .medium
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        cfg.baseBackgroundColor = UIColor.secondarySystemBackground
        cfg.baseForegroundColor = UIColor.label
        cfg.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .medium)])
        )
        let btn = UIButton(configuration: cfg, primaryAction: UIAction { _ in action() })
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }

    private func refreshModifierButtons() {
        ctrlButton?.configuration?.baseBackgroundColor = ctrlSticky ? .tintColor : .secondarySystemBackground
        ctrlButton?.configuration?.baseForegroundColor = ctrlSticky ? .white : .label
        altButton?.configuration?.baseBackgroundColor = altSticky ? .tintColor : .secondarySystemBackground
        altButton?.configuration?.baseForegroundColor = altSticky ? .white : .label
    }

    private func sendTransformedInput(_ data: Data) {
        guard isInControl else { return }
        var payload = data
        if ctrlSticky, payload.count == 1, let byte = payload.first {
            let upper = (byte >= 97 && byte <= 122) ? byte - 32 : byte
            if upper >= 64 && upper <= 95 {
                payload = Data([upper - 64])
            }
            ctrlSticky = false
            refreshModifierButtons()
        } else if altSticky {
            var prefixed = Data([0x1B])
            prefixed.append(payload)
            payload = prefixed
            altSticky = false
            refreshModifierButtons()
        }
        TerminalStore.shared.sendInput(payload)
    }

    private func handleExplicitPaste() {
        guard isInControl, let raw = UIPasteboard.general.string, !raw.isEmpty else { return }
        // Strip bracketed-paste end sequence per spec §6.
        let sanitized = raw.replacingOccurrences(of: "\u{1B}[201~", with: "")
        let isMultiline = sanitized.contains("\n") || sanitized.contains("\r")
        if isMultiline {
            let alert = UIAlertController(
                title: String(localized: "Paste multiple lines?"),
                message: String(localized: "This text contains line breaks that may execute commands immediately."),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(
                UIAlertAction(title: String(localized: "Paste"), style: .default) { _ in
                    let normalized = sanitized.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(
                        of: "\n", with: "\r")
                    TerminalStore.shared.sendInput(Data(normalized.utf8))
                })
            present(alert, animated: true)
        } else {
            TerminalStore.shared.sendInput(Data(sanitized.utf8))
        }
    }

    private func adjustFontSize(delta: CGFloat) {
        fontSize = max(8, min(20, fontSize + delta))
        terminalView.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    private func requestControl() {
        guard let sid = TerminalStore.shared.activeSid else { return }
        Task { [weak self] in
            guard let self else { return }
            await TerminalStore.shared.sendAction(
                .requestControl(sid: sid),
                accountId: accountId,
                messageId: messageId
            )
            self.updateUIForSnapshot()
        }
    }

    private func confirmCloseSession() {
        let alert = UIAlertController(
            title: String(localized: "Close terminal?"),
            message: String(localized: "This stops the running process and closes the session."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(
            UIAlertAction(title: String(localized: "Close"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                TerminalStore.shared.stopLiveSession(sendDisconnect: false)
                Task {
                    await TerminalStore.shared.sendAction(.dismiss, accountId: self.accountId, messageId: self.messageId)
                    self.onDismiss()
                }
            })
        present(alert, animated: true)
    }

    @objc private func handleBack() {
        TerminalStore.shared.stopLiveSession(sendDisconnect: true)
        onDismiss()
    }

    private func bindStoreCallbacks() {
        TerminalStore.shared.onOutputData = { [weak self] data in
            guard let self else { return }
            self.terminalView.feed(byteArray: ArraySlice(data))
            self.updateUIForSnapshot()
        }
        TerminalStore.shared.onReset = { [weak self] _, _ in
            guard let self else { return }
            // Send RIS / clear screen before incoming redraw bytes.
            self.terminalView.feed(byteArray: ArraySlice("\u{1B}[H\u{1B}[2J".utf8))
            self.updateUIForSnapshot()
        }
        TerminalStore.shared.onSizeChanged = { [weak self] _, _ in
            self?.updateUIForSnapshot()
        }
    }

    private func registerLifecycleObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleWillResignActive() {
        privacyCover.isHidden = false
        _ = terminalView.resignFirstResponder()
    }

    @objc private func handleDidBecomeActive() {
        privacyCover.isHidden = true
        if TerminalStore.shared.activeSid != nil {
            TerminalStore.shared.requestRedraw()
        }
        updateUIForSnapshot()
    }

    private func updateUIForSnapshot() {
        let snap = currentSnapshot
        title = snap?.title ?? String(localized: "Terminal")
        let control = isInControl
        showKeyboardButton.isHidden = !control
        if !control {
            _ = terminalView.resignFirstResponder()
        }
        if let snap {
            if snap.state.isTerminal {
                modeLabel.text = snap.exitCode.map { String(localized: "Exited \($0)") } ?? String(localized: "Session closed")
                takeControlButton.isHidden = true
            } else if control {
                modeLabel.text = String(localized: "Control active")
                takeControlButton.isHidden = true
            } else {
                modeLabel.text = String(localized: "View only")
                takeControlButton.isHidden = !(snap.allowControl && snap.state == .active)
            }
        } else {
            modeLabel.text = String(localized: "Connecting…")
            takeControlButton.isHidden = true
        }
    }

    // MARK: - TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // Spec §6: drop all keyboard input and emulator query replies (DA/DSR/OSC) while in view-only mode.
        guard isInControl else { return }
        sendTransformedInput(Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols != lastReportedCols || newRows != lastReportedRows else { return }
        lastReportedCols = newCols
        lastReportedRows = newRows
        TerminalStore.shared.sendResize(cols: newCols, rows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        // Spec §6: never open OSC 8 links automatically; confirm with full URL.
        guard let url = URL(string: link), url.scheme == "http" || url.scheme == "https" else { return }
        let alert = UIAlertController(
            title: String(localized: "Open link?"),
            message: url.absoluteString,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(
            UIAlertAction(title: String(localized: "Open"), style: .default) { _ in
                UIApplication.shared.open(url)
            })
        present(alert, animated: true)
    }
    func clipboardCopy(source: TerminalView, content: Data) {
        // Spec §6: ignore remote OSC 52 clipboard writes.
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
