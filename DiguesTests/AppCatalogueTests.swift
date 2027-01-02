import Foundation
import Testing

@testable import Digues

struct AppCatalogueTests {
    @Test func decodesTheExportNewestFirstAndSkipsEntriesItCantRead() throws {
        let json = """
            [
              {"app_id": "old", "name": "Calculator", "category": "tool", "date": "2023-08-26T05:20:39Z",
               "description": "Simple Calculator\\nUse it without\\nextra apps.", "size": 66332,
               "icon_relname": "old-icon.png", "cache_relname": "old-1.0.xdc"},
              {"app_id": "broken", "name": "No file"},
              {"app_id": "new", "name": "Poll", "category": "game", "date": "2026-12-01T00:00:00Z",
               "cache_relname": "new-2.0.xdc", "unknown_field": 1}
            ]
            """
        let apps = try #require(AppCatalogue.decode(Data(json.utf8), base: AppCatalogue.diguesBase))
        #expect(apps.map(\.id) == ["new", "old"])
        #expect(apps[0].isGame)
        #expect(apps[1].summary == "Simple Calculator")
        #expect(apps[1].details == "Use it without extra apps.")
        #expect(apps[1].fileURL?.absoluteString == "https://apps.digues.me/old-1.0.xdc")
        #expect(apps[0].iconURL == nil)
    }

    @Test func decodesAppsJsonStoreCatalogAndResolvesSubpaths() throws {
        let json = """
            {
              "apps": [
                {"id": "md-docs", "name": "MD-Docs", "subtitle": "Write markdown together, live",
                 "description": "Collaborative text editor.", "category": "office",
                 "released_at": "2026-12-28T01:34:12Z", "size": 715344,
                 "icon": "apps/md-docs.png", "xdc": "apps/md-docs.xdc"},
                {"id": "broken", "name": "Missing xdc"},
                {"id": "fish", "name": "Fishing", "subtitle": "Fish in 3D",
                 "description": "Relaxing game.", "category": "game",
                 "released": "2026-06-16", "icon": "apps/fish.png", "xdc": "apps/fish.xdc"}
              ]
            }
            """
        let apps = try #require(AppCatalogue.decode(Data(json.utf8), base: AppCatalogue.storeBase))
        #expect(apps.map(\.id) == ["md-docs", "fish"])
        #expect(!apps[0].isGame)
        #expect(apps[1].isGame)
        #expect(apps[0].summary == "Write markdown together, live")
        #expect(apps[0].details == "Collaborative text editor.")
        #expect(apps[0].fileURL?.absoluteString == "https://miniapps.chat/apps/md-docs.xdc")
        #expect(apps[0].iconURL?.absoluteString == "https://miniapps.chat/apps/md-docs.png")
    }

    @Test func resolvesFilesAgainstTheCatalogueTheyCameFrom() throws {
        let json = #"[{"app_id": "a", "name": "A", "icon_relname": "apps/a.png", "cache_relname": "apps/a.xdc"}]"#
        let app = try #require(AppCatalogue.decode(Data(json.utf8), base: AppCatalogue.storeBase)?.first)
        #expect(app.fileURL?.absoluteString == "https://miniapps.chat/apps/a.xdc")
        #expect(app.iconURL?.absoluteString == "https://miniapps.chat/apps/a.png")
    }

    @Test(arguments: [
        "", "../secret.xdc", "apps/../secret.xdc", "apps/./a.xdc", "apps\\a.xdc", "/secret.xdc", "apps//a.xdc",
        "https://evil.com/a.xdc",
    ])
    func rejectsNamesOutsideTheCatalogue(_ relname: String) {
        #expect(AppCatalogue.url(for: relname) == nil)
    }

    @Test(arguments: [
        (" https://apps.example.org ", "https://apps.example.org/"),
        ("https://example.org/apps/xdcget-lock.json?v=2#top", "https://example.org/apps/"),
        ("https://miniapps.chat/apps.json", "https://miniapps.chat/"),
        ("https://example.org/apps/", "https://example.org/apps/"),
    ])
    func readsACatalogueAddress(_ text: String, _ expected: String) {
        #expect(AppCatalogue.address(from: text)?.absoluteString == expected)
    }

    @Test(arguments: ["http://apps.example.org", "apps.example.org", "", "https://"])
    func refusesAnAddressThatIsNotHttps(_ text: String) {
        #expect(AppCatalogue.address(from: text) == nil)
    }

    @Test func checksBothAppsJsonAndXdcgetCatalogs() async throws {
        let base = try #require(URL(string: "https://apps.example.org/"))
        let storeJson = Data(#"{"apps":[{"id":"a","name":"A","xdc":"apps/a.xdc"}]}"#.utf8)
        let lockJson = Data(#"[{"app_id":"a","name":"A","cache_relname":"a.xdc"}]"#.utf8)

        let storeResult = await AppCatalogue.check(base) { url, _ in
            if url.lastPathComponent == "apps.json" { return storeJson }
            throw URLError(.fileDoesNotExist)
        }
        #expect(storeResult == nil)

        let lockResult = await AppCatalogue.check(base) { url, _ in
            if url.lastPathComponent == "xdcget-lock.json" { return lockJson }
            throw URLError(.fileDoesNotExist)
        }
        #expect(lockResult == nil)

        let invalidResult = await AppCatalogue.check(base) { _, _ in Data("{}".utf8) }
        #expect(invalidResult == .notACatalogue)

        let unusablePaths = Data(#"{"apps":[{"id":"a","name":"A","xdc":"../evil.xdc"}]}"#.utf8)
        let unusableResult = await AppCatalogue.check(base) { url, _ in
            if url.lastPathComponent == "apps.json" { return unusablePaths }
            throw URLError(.fileDoesNotExist)
        }
        #expect(unusableResult == .notACatalogue)

        let unreachableResult = await AppCatalogue.check(base) { _, _ in throw URLError(.notConnectedToInternet) }
        #expect(unreachableResult == .unreachable)
    }

    @Test func storeBaseOnlyFetchesAppsJson() async throws {
        let storeBase = try #require(AppCatalogue.storeBase)
        let storeJson = Data(#"{"apps":[{"id":"a","name":"A","xdc":"apps/a.xdc"}]}"#.utf8)
        let requested = LockedBox<[String]>([])
        let result = await AppCatalogue.check(storeBase) { url, _ in
            requested.withLock { $0.append(url.lastPathComponent) }
            return storeJson
        }
        #expect(result == nil)
        #expect(requested.withLock { $0 } == ["apps.json"])
    }
}

private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
