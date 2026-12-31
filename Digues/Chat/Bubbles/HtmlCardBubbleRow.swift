import Chatmail
import Observation
import SwiftUI
import UIKit
import WebKit

/// Renders and caches static `webxdc-native` `html` v1 cards offscreen using a strict sandboxed `WKWebView`.
@MainActor @Observable final class HtmlCardSnapshotCache {
    static let shared = HtmlCardSnapshotCache()

    struct CacheKey: Hashable, Sendable {
        let accountId: Int
        let messageId: Int
        let isDark: Bool
        let pixelWidth: Int
        let displayScale: Int
    }

    enum State {
        case loading
        case ready(UIImage, spokenText: String)
        case failed
    }

    private var states: [CacheKey: State] = [:]
    private(set) var revision = 0
    @ObservationIgnored private var inFlight: Set<CacheKey> = []

    private init() {}

    func state(for key: CacheKey) -> State? {
        states[key]
    }

    func forget(accountId: Int) {
        states = states.filter { $0.key.accountId != accountId }
        revision += 1
    }

    func renderIfNeeded(key: CacheKey, file: String, aspectRatio: Double) async {
        if case .ready = states[key] { return }
        if case .failed = states[key] { return }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        states[key] = .loading
        revision += 1
        defer { inFlight.remove(key) }

        let package = await Task.detached(priority: .userInitiated) {
            HtmlCardModel.loadPackage(fromFile: file, aspectRatio: aspectRatio)
        }.value

        guard let package else {
            states[key] = .failed
            revision += 1
            return
        }

        let viewportWidth = HtmlCardModel.viewportWidthPx
        let viewportHeight = HtmlCardModel.reservedHeight(forWidth: viewportWidth, aspectRatio: aspectRatio)
        let image = await HtmlCardOffscreenRenderer.render(
            package: package,
            viewportSize: CGSize(width: viewportWidth, height: viewportHeight),
            isDark: key.isDark
        )
        if let image {
            states[key] = .ready(image, spokenText: package.spokenText)
        } else {
            states[key] = .failed
        }
        revision += 1
    }
}

/// Offscreen one-shot `WKWebView` renderer enforcing `webxdc-native/spec/types/html/v1.md` §1 & §3.
@MainActor private final class HtmlCardOffscreenRenderer: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    private let package: HtmlCardModel.ValidatedPackage
    private var initialLoadCompleted = false
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var webView: WKWebView?

    private static let cspHeader =
        "default-src 'none'; img-src \(HtmlCardModel.scheme): data:; style-src \(HtmlCardModel.scheme): 'unsafe-inline'; font-src \(HtmlCardModel.scheme): data:; script-src 'none'; object-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'; media-src 'none'; connect-src 'none'"

    private init(package: HtmlCardModel.ValidatedPackage) {
        self.package = package
    }

    static func render(
        package: HtmlCardModel.ValidatedPackage,
        viewportSize: CGSize,
        isDark: Bool
    ) async -> UIImage? {
        let renderer = HtmlCardOffscreenRenderer(package: package)
        return await renderer.run(viewportSize: viewportSize, isDark: isDark)
    }

    private func run(viewportSize: CGSize, isDark: Bool) async -> UIImage? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.setURLSchemeHandler(self, forURLScheme: HtmlCardModel.scheme)

        let wv = WKWebView(frame: CGRect(origin: .zero, size: viewportSize), configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.bounces = false
        wv.overrideUserInterfaceStyle = isDark ? .dark : .light
        wv.navigationDelegate = self
        self.webView = wv

        defer {
            wv.stopLoading()
            wv.navigationDelegate = nil
            self.webView = nil
        }

        guard let url = URL(string: "\(HtmlCardModel.scheme)://card/card.html") else { return nil }
        let loaded = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            self.loadContinuation = cont
            wv.load(URLRequest(url: url))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.finishLoad(false)
            }
        }
        guard loaded else { return nil }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(origin: .zero, size: viewportSize)
        return try? await wv.takeSnapshot(configuration: snapConfig)
    }

    private func finishLoad(_ succeeded: Bool) {
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume(returning: succeeded)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard !initialLoadCompleted,
            navigationAction.targetFrame?.isMainFrame == true,
            navigationAction.request.url?.scheme == HtmlCardModel.scheme,
            navigationAction.request.url?.path == "/card.html"
        else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        initialLoadCompleted = true
        finishLoad(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishLoad(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finishLoad(false)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.scheme == HtmlCardModel.scheme else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let rawPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        guard HtmlCardModel.isValidArchivePath(rawPath) else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        let limit = rawPath == "card.html" ? HtmlCardModel.maxHtmlBytes : HtmlCardModel.maxTotalUncompressedBytes
        guard let bytes = package.archive.read(rawPath, limit: limit) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = Self.mimeType(for: rawPath)
        let headers: [String: String] = [
            "Content-Type": mime,
            "Content-Length": "\(bytes.count)",
            "Content-Security-Policy": Self.cspHeader,
            "Cache-Control": "no-store",
        ]
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(bytes)
            urlSchemeTask.didFinish()
        } else {
            urlSchemeTask.didFailWithError(URLError(.cannotDecodeContentData))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static func mimeType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "gif": "image/gif"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        default: "application/octet-stream"
        }
    }
}

/// Native static preview bubble for `webxdc-native` `html` v1 cards.
struct HtmlCardBubbleRow<Meta: View>: View {
    let message: ChatMessage
    let aspectRatio: Double
    let info: WebxdcInfo?
    let maxWidth: CGFloat
    let showsMeta: Bool
    @ViewBuilder let meta: Meta

    @Environment(\.diguesTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var cardWidth: CGFloat {
        min(maxWidth, 320)
    }

    private var cardHeight: CGFloat {
        HtmlCardModel.reservedHeight(forWidth: cardWidth, aspectRatio: aspectRatio)
    }

    private var cacheKey: HtmlCardSnapshotCache.CacheKey {
        HtmlCardSnapshotCache.CacheKey(
            accountId: actions.accountId,
            messageId: message.id,
            isDark: colorScheme == .dark,
            pixelWidth: Int(cardWidth.rounded()),
            displayScale: max(1, Int(displayScale.rounded()))
        )
    }

    private var appName: String {
        info?.title ?? ((message.fileName ?? "") as NSString).deletingPathExtension
    }

    var body: some View {
        let _ = HtmlCardSnapshotCache.shared.revision
        let state = HtmlCardSnapshotCache.shared.state(for: cacheKey)

        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle()
                    .fill(Color.primary.opacity(0.05))
                switch state {
                case .ready(let image, _):
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: cardWidth, height: cardHeight)
                        .clipped()
                case .failed:
                    VStack(spacing: 6) {
                        Image(systemName: "doc.richtext")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(appName)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(12)
                case .loading, .none:
                    ProgressView()
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipped()

            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(appName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if showsMeta {
                    meta
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(message.isOutgoing ? theme.bubbles.outgoingFill : theme.bubbles.incomingFill)
        }
        .frame(width: cardWidth)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            actions.openWebxdc(message)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(for: state))
        .accessibilityHint(String(localized: "Opens the app"))
        .accessibilityAddTraits(.isButton)
        .task(id: cacheKey) {
            guard let file = message.file else { return }
            await HtmlCardSnapshotCache.shared.renderIfNeeded(
                key: cacheKey, file: file, aspectRatio: aspectRatio)
        }
    }

    private func accessibilityText(for state: HtmlCardSnapshotCache.State?) -> String {
        if case .ready(_, let spoken) = state, !spoken.isEmpty {
            return "\(appName): \(spoken)"
        }
        return appName
    }
}
