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
        let displayScale: Int

        var storageKey: NSString {
            "\(accountId):\(messageId):\(isDark ? 1 : 0):\(displayScale)" as NSString
        }
    }

    enum State {
        case loading
        case ready(UIImage, spokenText: String)
        case failed
    }

    private final class CachedEntry: NSObject {
        let image: UIImage
        let spokenText: String

        init(image: UIImage, spokenText: String) {
            self.image = image
            self.spokenText = spokenText
        }
    }

    private static let maxCacheBytes = 48 * 1024 * 1024
    private static let maxConcurrentRenders = 2
    private static let transientFailureRetryDelay: Duration = .seconds(10)

    @ObservationIgnored private let imageCache: NSCache<NSString, CachedEntry> = {
        let cache = NSCache<NSString, CachedEntry>()
        cache.totalCostLimit = maxCacheBytes
        return cache
    }()
    @ObservationIgnored private var keysByAccount: [Int: Set<CacheKey>] = [:]
    @ObservationIgnored private var generationByAccount: [Int: Int] = [:]
    @ObservationIgnored private var failedAt: [CacheKey: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var inFlight: Set<CacheKey> = []
    @ObservationIgnored private var epochs: [CacheKey: Int] = [:]
    @ObservationIgnored private var clearGeneration = 0
    @ObservationIgnored private var activeRenders = 0
    @ObservationIgnored private var renderWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    @ObservationIgnored private var memoryWarningObserver: (any NSObjectProtocol)?

    private(set) var revision = 0

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearAllCachedImages()
            }
        }
    }

    func state(for key: CacheKey) -> State? {
        if let entry = imageCache.object(forKey: key.storageKey) {
            return .ready(entry.image, spokenText: entry.spokenText)
        }
        if inFlight.contains(key) {
            return .loading
        }
        if failedAt[key] != nil {
            return .failed
        }
        return nil
    }

    func renderEpoch(for key: CacheKey) -> Int {
        epochs[key, default: 0] &+ clearGeneration
    }

    func forget(accountId: Int) {
        generationByAccount[accountId, default: 0] &+= 1
        if let keys = keysByAccount.removeValue(forKey: accountId) {
            for key in keys {
                imageCache.removeObject(forKey: key.storageKey)
                epochs[key, default: 0] &+= 1
            }
        }
        failedAt = failedAt.filter { $0.key.accountId != accountId }
        revision += 1
    }

    private func clearAllCachedImages() {
        imageCache.removeAllObjects()
        keysByAccount.removeAll()
        failedAt.removeAll()
        clearGeneration &+= 1
        revision += 1
    }

    func renderIfNeeded(key: CacheKey, file: String, aspectRatio: Double) async {
        if imageCache.object(forKey: key.storageKey) != nil { return }
        if let lastFail = failedAt[key], (ContinuousClock.now - lastFail) < Self.transientFailureRetryDelay {
            return
        }
        guard !inFlight.contains(key) else { return }

        let accountGen = generationByAccount[key.accountId, default: 0]
        failedAt.removeValue(forKey: key)
        inFlight.insert(key)
        revision += 1
        defer {
            inFlight.remove(key)
            // Bump per-key epoch if cancelled before producing a ready or failed state so another visible row retries.
            if imageCache.object(forKey: key.storageKey) == nil, failedAt[key] == nil {
                epochs[key, default: 0] &+= 1
            }
            revision += 1
        }

        guard await acquireRenderSlot() else { return }
        defer { releaseRenderSlot() }
        guard !Task.isCancelled, generationByAccount[key.accountId, default: 0] == accountGen else { return }

        let package = await Self.loadPackageOffMain(file: file, aspectRatio: aspectRatio)
        guard !Task.isCancelled, generationByAccount[key.accountId, default: 0] == accountGen else { return }

        guard let package else {
            failedAt[key] = .now
            return
        }

        let viewportWidth = HtmlCardModel.viewportWidthPx
        let viewportHeight = HtmlCardModel.reservedHeight(forWidth: viewportWidth, aspectRatio: aspectRatio)
        let image = await HtmlCardOffscreenRenderer.render(
            package: package,
            viewportSize: CGSize(width: viewportWidth, height: viewportHeight),
            isDark: key.isDark
        )
        guard !Task.isCancelled, generationByAccount[key.accountId, default: 0] == accountGen else { return }

        if let image {
            let cost = max(1, Int(image.size.width * image.scale) * Int(image.size.height * image.scale) * 4)
            imageCache.setObject(
                CachedEntry(image: image, spokenText: package.spokenText),
                forKey: key.storageKey,
                cost: cost
            )
            keysByAccount[key.accountId, default: []].insert(key)
            failedAt.removeValue(forKey: key)
        } else {
            failedAt[key] = .now
        }
    }

    private func acquireRenderSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeRenders < Self.maxConcurrentRenders {
            activeRenders += 1
            return true
        }
        let waiterId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    cont.resume(returning: false)
                } else {
                    renderWaiters.append((waiterId, cont))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let idx = self.renderWaiters.firstIndex(where: { $0.id == waiterId }) else { return }
                let waiter = self.renderWaiters.remove(at: idx)
                waiter.continuation.resume(returning: false)
            }
        }
    }

    private func releaseRenderSlot() {
        if !renderWaiters.isEmpty {
            let next = renderWaiters.removeFirst()
            next.continuation.resume(returning: true)
        } else {
            activeRenders = max(0, activeRenders - 1)
        }
    }

    @concurrent private nonisolated static func loadPackageOffMain(
        file: String, aspectRatio: Double
    ) async -> HtmlCardModel.ValidatedPackage? {
        HtmlCardModel.loadPackage(fromFile: file, aspectRatio: aspectRatio)
    }
}

/// Offscreen one-shot `WKWebView` renderer enforcing `webxdc-native/spec/types/html/v1.md` §1 & §3.
@MainActor private final class HtmlCardOffscreenRenderer: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    private let package: HtmlCardModel.ValidatedPackage
    private var initialLoadCompleted = false
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var webView: WKWebView?

    private static let cspHeader =
        "default-src 'none'; img-src \(HtmlCardModel.scheme): data:; style-src \(HtmlCardModel.scheme): 'unsafe-inline'; font-src \(HtmlCardModel.scheme): data:; script-src 'none'; object-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'; media-src 'none'; connect-src 'none'"

    /// Blocks every URL outside the card's custom scheme and inline `data:` (including `blob:`, DNS prefetch, preconnect).
    private static let blockRules = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^\(HtmlCardModel.scheme)://card/"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}}]
        """

    private static var compiledRuleList: WKContentRuleList?

    private init(package: HtmlCardModel.ValidatedPackage) {
        self.package = package
    }

    private static func contentRuleList() async -> WKContentRuleList? {
        if let compiledRuleList { return compiledRuleList }
        let rules = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "HtmlCardBlockAllV1",
            encodedContentRuleList: blockRules
        )
        compiledRuleList = rules
        return rules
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
        guard let ruleList = await Self.contentRuleList() else { return nil }
        guard !Task.isCancelled else { return nil }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.add(ruleList)
        config.setURLSchemeHandler(self, forURLScheme: HtmlCardModel.scheme)

        let wv = WKWebView(frame: CGRect(origin: .zero, size: viewportSize), configuration: config)
        // Preserve WebKit's opaque canvas so cards without an explicit background stay legible in Dark Mode.
        wv.isOpaque = true
        wv.backgroundColor = isDark ? .systemBackground : .white
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.bounces = false
        wv.overrideUserInterfaceStyle = isDark ? .dark : .light
        wv.navigationDelegate = self
        self.webView = wv

        // Host offscreen in the active window so WebKit commits layer trees and propagates appearance traits.
        guard let window = UIApplication.shared.activeWindow else { return nil }
        let container = UIView(
            frame: CGRect(
                x: -viewportSize.width - 100, y: 0,
                width: viewportSize.width, height: viewportSize.height
            )
        )
        container.alpha = 0.01
        container.isUserInteractionEnabled = false
        container.accessibilityElementsHidden = true
        container.addSubview(wv)
        window.addSubview(container)
        let hostContainer = container

        defer {
            timeoutTask?.cancel()
            timeoutTask = nil
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.removeFromSuperview()
            hostContainer.removeFromSuperview()
            self.webView = nil
        }

        guard let url = URL(string: "\(HtmlCardModel.scheme)://card/card.html") else { return nil }
        let loaded = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                self.loadContinuation = cont
                wv.load(URLRequest(url: url))
                self.timeoutTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.finishLoad(false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishLoad(false)
            }
        }
        guard loaded, !Task.isCancelled else { return nil }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(origin: .zero, size: viewportSize)
        snapConfig.snapshotWidth = NSNumber(value: Double(viewportSize.width))
        return try? await wv.takeSnapshot(configuration: snapConfig)
    }

    private func finishLoad(_ succeeded: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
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
            navigationAction.request.url?.host == "card",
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

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoad(false)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
            url.scheme == HtmlCardModel.scheme,
            url.host == "card"
        else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let rawPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        guard HtmlCardModel.isValidArchivePath(rawPath) else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        let bytes: Data
        if rawPath == "card.html" {
            bytes = package.cardHtml
        } else {
            guard let readBytes = package.archive.read(rawPath, limit: HtmlCardModel.maxTotalUncompressedBytes) else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            bytes = readBytes
        }
        let mime = Self.mimeType(for: rawPath)
        let headers: [String: String] = [
            "Content-Type": mime,
            "Content-Length": "\(bytes.count)",
            "Content-Security-Policy": Self.cspHeader,
            "X-Content-Type-Options": "nosniff",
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
    @Environment(\.bubbleCornerRadius) private var bubbleCornerRadius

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
            displayScale: max(1, Int(displayScale.rounded()))
        )
    }

    /// Uses the immutable manifest `name`, never the mutable document title from status updates.
    private var appName: String {
        if let name = info?.name, !name.isEmpty { return name }
        return ((message.fileName ?? "") as NSString).deletingPathExtension
    }

    private var footerColor: Color {
        message.isOutgoing ? theme.bubbles.outgoingFileDescription : theme.bubbles.incomingFileDescription
    }

    private struct RenderTaskID: Equatable {
        let key: HtmlCardSnapshotCache.CacheKey
        let file: String?
        let epoch: Int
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
                            .font(.system(size: 22))
                            .foregroundStyle(footerColor)
                        Text(appName)
                            .font(DiguesTypography.contactSubtitle)
                            .foregroundStyle(footerColor)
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
                    .font(DiguesTypography.bubbleTimestamp())
                    .foregroundStyle(footerColor)
                Text(appName)
                    .font(DiguesTypography.bubbleTimestamp())
                    .foregroundStyle(footerColor)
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
        .clipShape(RoundedRectangle(cornerRadius: max(8, bubbleCornerRadius - 4), style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            actions.openWebxdc(message)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(for: state))
        .accessibilityHint(String(localized: "Opens the app"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            actions.openWebxdc(message)
        }
        .task(
            id: RenderTaskID(
                key: cacheKey,
                file: message.file,
                epoch: HtmlCardSnapshotCache.shared.renderEpoch(for: cacheKey)
            )
        ) {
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
