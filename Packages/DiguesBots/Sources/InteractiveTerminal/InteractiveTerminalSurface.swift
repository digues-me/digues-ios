import SwiftTerm
import UIKit

/// Pure UIKit terminal emulator surface isolating `SwiftTerm` behind a callback boundary.
/// Instantiated only when the user opens a live terminal viewer.
@MainActor
public final class InteractiveTerminalSurface: UIView, TerminalViewDelegate {
    public var onSendInput: ((Data) -> Void)?
    public var onSizeChanged: ((Int, Int) -> Void)?
    public var onRequestOpenLink: ((URL) -> Void)?

    private let terminalView: TerminalView
    private var lastReportedCols = 0
    private var lastReportedRows = 0

    public init(fontSize: CGFloat = 13) {
        terminalView = TerminalView(frame: .zero)
        super.init(frame: .zero)

        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.terminalDelegate = self
        terminalView.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        terminalView.nativeBackgroundColor = UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        terminalView.nativeForegroundColor = UIColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1)
        try? terminalView.setUseMetal(true)
        addSubview(terminalView)

        NSLayoutConstraint.activate([
            terminalView.topAnchor.constraint(equalTo: topAnchor),
            terminalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func setFontSize(_ fontSize: CGFloat) {
        terminalView.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    public func setInputAccessoryView(_ accessoryView: UIView?) {
        terminalView.inputAccessoryView = accessoryView
    }

    public func feed(_ data: Data) {
        terminalView.feed(byteArray: ArraySlice(data))
    }

    public func clearScreen() {
        terminalView.feed(byteArray: ArraySlice("\u{1B}[H\u{1B}[2J".utf8))
    }

    @discardableResult
    public func focusKeyboard() -> Bool {
        terminalView.becomeFirstResponder()
    }

    @discardableResult
    public func dismissKeyboard() -> Bool {
        terminalView.resignFirstResponder()
    }

    // MARK: - TerminalViewDelegate

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onSendInput?(Data(data))
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols != lastReportedCols || newRows != lastReportedRows else { return }
        lastReportedCols = newCols
        lastReportedRows = newRows
        onSizeChanged?(newCols, newRows)
    }

    public func setTerminalTitle(source: TerminalView, title: String) {}
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public func scrolled(source: TerminalView, position: Double) {}

    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        // Spec §6: never open OSC 8 links automatically; forward http/https URLs to host for confirmation.
        guard let url = URL(string: link), url.scheme == "http" || url.scheme == "https" else { return }
        onRequestOpenLink?(url)
    }

    public func clipboardCopy(source: TerminalView, content: Data) {
        // Spec §6: ignore remote OSC 52 clipboard writes.
    }

    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
