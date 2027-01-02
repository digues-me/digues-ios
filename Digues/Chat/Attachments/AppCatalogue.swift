import ImageIO
import Observation
import UIKit

/// The webxdc app catalogue in xdcget's export format or miniapps.chat's apps.json format, with icons and apps beside it.
@MainActor @Observable final class AppCatalogue {
    static let shared = AppCatalogue(cacheDirectory: .cachesDirectory)

    /// Where the catalogue comes from; chosen in Settings → Personalization → Attachment Bar → App Catalog.
    enum Source: String, CaseIterable, Sendable { case digues, store, custom }

    /// Digues's mirror of the xdcget catalogue (app-catalogue/), in the same format as the export it copies.
    nonisolated static let diguesBase = URL(string: "https://apps.digues.me/")
    nonisolated static let storeBase = URL(string: "https://miniapps.chat/")
    private nonisolated static let sourceKey = "appCatalogueSource"
    private nonisolated static let addressKey = "appCatalogueAddress"

    /// The chosen catalogue; a custom one without a saved address falls back to Digues's.
    nonisolated static var base: URL? {
        base(for: Source(rawValue: UserDefaults.standard.string(forKey: sourceKey) ?? "") ?? .digues)
    }

    nonisolated static func base(for source: Source) -> URL? {
        switch source {
        case .store: storeBase
        case .custom: UserDefaults.standard.url(forKey: addressKey) ?? diguesBase
        case .digues: diguesBase
        }
    }

    /// Fetches a URL with at most that many bytes through core, so the profile's proxy applies.
    typealias Fetch = @Sendable (URL, Int) async throws -> Data
    nonisolated static let maxListBytes = 2_000_000
    nonisolated static let maxAppBytes = 30_000_000
    private nonisolated static let maxIconBytes = 1_000_000

    struct App: Decodable, Identifiable, Hashable, Sendable {
        let appId: String
        let name: String
        let description: String?
        let category: String?
        let date: String?
        let size: Int64?
        let iconRelname: String?
        let cacheRelname: String
        /// The catalogue the entry came from; its icon and file are resolved against it.
        var base: URL?

        private enum CodingKeys: String, CodingKey {
            case appId, name, description, category, date, size, iconRelname, cacheRelname
        }

        var id: String { appId }
        var isGame: Bool { category == "game" }
        /// The description's first line is its tagline.
        var summary: String { description?.split(separator: "\n").first.map(String.init) ?? "" }
        var details: String {
            (description?.split(separator: "\n").dropFirst().joined(separator: " ") ?? "")
                .trimmingCharacters(in: .whitespaces)
        }
        var iconURL: URL? { iconRelname.flatMap { AppCatalogue.url(for: $0, in: base) } }
        var fileURL: URL? { AppCatalogue.url(for: cacheRelname, in: base) }
    }

    /// Nil until the cache or the network answers.
    private(set) var apps: [App]?
    private(set) var failed = false
    private(set) var source = Source(rawValue: UserDefaults.standard.string(forKey: sourceKey) ?? "") ?? .digues
    private(set) var customAddress = UserDefaults.standard.url(forKey: addressKey)
    /// Bumped when the source changes, so a list still loading from the old one is dropped.
    @ObservationIgnored private var generation = 0
    /// Bumped when an icon arrives; the icons live in a cache memory pressure can empty.
    private var iconGeneration = 0
    @ObservationIgnored private let icons = NSCache<NSURL, UIImage>()
    /// Icons in flight, and failed ones until the catalogue next loads.
    @ObservationIgnored private var iconRequests: Set<URL> = []
    @ObservationIgnored private var fetched = false
    @ObservationIgnored private let reload = Coalescer()
    @ObservationIgnored private let cacheDirectory: URL
    /// A catalogue browsed without changing the chosen one; nil follows the chosen one.
    @ObservationIgnored private let fixedBase: URL?

    init(cacheDirectory: URL, base: URL? = nil) {
        self.cacheDirectory = cacheDirectory
        fixedBase = base
    }

    /// One cached copy per catalogue address, so switching never shows another catalogue's list.
    /// shortcut: copies of catalogues no longer used stay in Caches, until the system clears them.
    private func cacheFile(for base: URL) -> URL {
        let name = base.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "catalogue"
        return cacheDirectory.appending(path: "app-catalogue-\(name).json")
    }

    /// Switches the catalogue; the App tab loads the new one when it next opens.
    func use(_ next: Source, address: URL? = nil) {
        let defaults = UserDefaults.standard
        defaults.set(next.rawValue, forKey: Self.sourceKey)
        if let address { defaults.set(address, forKey: Self.addressKey) }
        source = next
        customAddress = defaults.url(forKey: Self.addressKey)
        generation += 1
        apps = nil
        failed = false
        fetched = false
        iconRequests.removeAll()
        icons.removeAllObjects()
    }

    /// Shows the last good copy at once, then refreshes it once per launch (or after a failure).
    func load(using fetch: @escaping Fetch) async {
        await reload.run { [self] in
            guard let base = fixedBase ?? Self.base else { return }
            let current = generation
            let cacheFile = cacheFile(for: base)
            if apps == nil {
                let cached = await Self.read(cacheFile, base: base)
                guard current == generation else { return }
                apps = cached
            }
            guard !fetched else { return }
            failed = false
            let fresh = await Self.fetch(from: base, to: cacheFile, using: fetch)
            guard current == generation else { return }
            guard let fresh else {
                // The cached list stays; only an empty screen offers a retry.
                failed = true
                return
            }
            fetched = true
            apps = fresh
            iconRequests.removeAll()
        }.value
    }

    /// An icon that can't be fetched or decoded (SVG) keeps the letter placeholder.
    func icon(for url: URL) -> UIImage? {
        _ = iconGeneration
        return icons.object(forKey: url as NSURL)
    }

    /// Fetches `url` unless it is cached; a failure is retried after the catalogue next loads.
    func loadIcon(_ url: URL, using fetch: Fetch) async {
        guard icons.object(forKey: url as NSURL) == nil, iconRequests.insert(url).inserted else { return }
        guard let data = try? await fetch(url, Self.maxIconBytes) else {
            // A row scrolled away tries again when it comes back.
            if Task.isCancelled { iconRequests.remove(url) }
            return
        }
        guard let icon = await Self.decodeIcon(data) else { return }
        iconRequests.remove(url)
        icons.setObject(icon, forKey: url as NSURL)
        iconGeneration += 1
    }

    /// Decoded at 216 px, the largest icon (72 pt) at 3x.
    @concurrent private static func decodeIcon(_ data: Data) async -> UIImage? {
        ImageThumbnail.cgImage(data: data, maxPixelSize: 216).map(UIImage.init(cgImage:))
    }

    /// A relative path inside the catalogue, never a path out of it.
    nonisolated static func url(for relname: String, in base: URL? = base) -> URL? {
        guard let base, !relname.isEmpty else { return nil }
        let parts = relname.split(separator: "/", omittingEmptySubsequences: false)
        guard
            parts.allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":")
                    && !$0.contains("?") && !$0.contains("#")
            })
        else { return nil }
        return parts.reduce(base) { $0.appending(component: String($1)) }
    }

    /// The catalogue address the user typed, as a base URL: https only, without the list's file name, query or fragment.
    nonisolated static func address(from text: String) -> URL? {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        parts.query = nil
        parts.fragment = nil
        var path = parts.path
        for name in [listName, storeListName] where path.hasSuffix("/" + name) {
            path.removeLast(name.count)
            break
        }
        if !path.hasSuffix("/") { path += "/" }
        parts.path = path
        guard let url = parts.url, LinkPreviewStore.isFetchable(url) else { return nil }
        return url
    }

    enum CheckError: Error { case unreachable, notACatalogue }

    /// Fetches the list at `base` to make sure it is a catalogue before it is saved; nil when it is one.
    @concurrent static func check(_ base: URL, using fetch: Fetch) async -> CheckError? {
        var reached = false
        for name in listNames(for: base) {
            guard !Task.isCancelled else { return .unreachable }
            guard let url = url(for: name, in: base), let data = try? await fetch(url, maxListBytes) else { continue }
            reached = true
            if decode(data, base: base)?.isEmpty == false { return nil }
        }
        return reached ? .notACatalogue : .unreachable
    }

    private nonisolated static let listName = "xdcget-lock.json"
    private nonisolated static let storeListName = "apps.json"

    private nonisolated static func listNames(for base: URL) -> [String] {
        if base == diguesBase { return [listName] }
        if base == storeBase { return [storeListName] }
        return [storeListName, listName]
    }

    /// Newest first; supports xdcget-lock.json arrays and apps.json catalogs; unreadable entries are skipped, not fatal.
    nonisolated static func decode(_ data: Data, base: URL?) -> [App]? {
        struct Entry: Decodable {
            let app: App?
            init(from decoder: any Decoder) throws { app = try? App(from: decoder) }
        }
        struct StoreCatalogue: Decodable {
            struct Entry: Decodable {
                let app: App?
                init(from decoder: any Decoder) throws {
                    struct Raw: Decodable {
                        let id: String
                        let name: String
                        let subtitle: String?
                        let description: String?
                        let category: String?
                        let releasedAt: String?
                        let released: String?
                        let size: Int64?
                        let icon: String?
                        let xdc: String
                    }
                    guard let raw = try? Raw(from: decoder) else {
                        app = nil
                        return
                    }
                    let fullDescription: String? =
                        switch (raw.subtitle, raw.description) {
                        case let (sub?, desc?) where !sub.isEmpty && !desc.isEmpty:
                            (desc == sub || desc.hasPrefix(sub + "\n")) ? desc : "\(sub)\n\(desc)"
                        case let (sub?, _) where !sub.isEmpty: sub
                        case let (_, desc?) where !desc.isEmpty: desc
                        default: nil
                        }
                    app = App(
                        appId: raw.id, name: raw.name, description: fullDescription, category: raw.category,
                        date: raw.releasedAt ?? raw.released, size: raw.size, iconRelname: raw.icon,
                        cacheRelname: raw.xdc, base: nil)
                }
            }
            let apps: [Entry]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded: [App]
        if let entries = try? decoder.decode([Entry].self, from: data) {
            decoded = entries.compactMap(\.app)
        } else if let store = try? decoder.decode(StoreCatalogue.self, from: data) {
            decoded = store.apps.compactMap(\.app)
        } else {
            return nil
        }
        return decoded.compactMap {
            var app = $0
            app.base = base
            guard url(for: app.cacheRelname, in: base ?? diguesBase) != nil else { return nil }
            return app
        }
        .sorted { ($0.date ?? "") > ($1.date ?? "") }
    }

    @concurrent private static func read(_ file: URL, base: URL) async -> [App]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return decode(data, base: base)
    }

    @concurrent private static func fetch(from base: URL, to file: URL, using fetch: Fetch) async -> [App]? {
        for name in listNames(for: base) {
            guard !Task.isCancelled else { return nil }
            guard let url = url(for: name, in: base), let data = try? await fetch(url, maxListBytes),
                let apps = decode(data, base: base), !apps.isEmpty
            else { continue }
            // shortcut: a failed cache write only costs the offline copy, until the next launch writes it.
            try? data.write(to: file, options: .atomic)
            return apps
        }
        return nil
    }
}
