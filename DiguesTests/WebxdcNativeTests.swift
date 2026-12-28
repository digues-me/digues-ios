import Chatmail
import Foundation
import Synchronization
import Testing
import UIKit

@testable import Digues

struct WebxdcNativeTests {
    @Test func parsesValidManifestAndIgnoresUnknownFields() throws {
        let json = #"{"schema":1,"type":"ask","version":1,"signer_pk":"future-key"}"#
        let manifest = try #require(WebxdcNativeManifest.parse(Data(json.utf8)))
        #expect(manifest == WebxdcNativeManifest(schema: 1, type: "ask", version: 1))
        #expect(WebxdcNativeType.resolve(manifest) == .askV1)
    }

    @Test(arguments: [
        #"{"schema":2,"type":"ask","version":1}"#,
        #"{"schema":true,"type":"ask","version":1}"#,
        #"{"schema":1,"type":"Ask","version":1}"#,
        #"{"schema":1,"type":"1ask","version":1}"#,
        #"{"schema":1,"type":"ask_v1","version":1}"#,
        #"{"schema":1,"type":"ask","version":0}"#,
        #"{"schema":1,"type":"ask","version":1.5}"#,
        #"{"schema":1,"type":"ask","version":9223372036854775808}"#,
        #"{"schema":1,"type":"ask"}"#,
        #"not json"#,
    ])
    func rejectsMalformedManifests(_ json: String) {
        #expect(WebxdcNativeManifest.parse(Data(json.utf8)) == nil)
    }

    @Test func rejectsUTF16AndDeeplyNestedManifestsSafely() throws {
        let utf16 = try #require(#"{"schema":1,"type":"ask","version":1}"#.data(using: .utf16))
        #expect(WebxdcNativeManifest.parse(utf16) == nil)

        // Fits under 1,024 bytes with deep nesting in an unknown field; must not stack-overflow.
        let deep = String(repeating: "[", count: 450) + String(repeating: "]", count: 450)
        let nested = #"{"schema":1,"type":"ask","version":1,"x":\#(deep)}"#
        #expect(Data(nested.utf8).count <= WebxdcNativeManifest.maxBytes)
        let parsed = WebxdcNativeManifest.parse(Data(nested.utf8))
        #expect(parsed == WebxdcNativeManifest(schema: 1, type: "ask", version: 1))
    }

    @Test func rejectsOversizedManifest() {
        let pad = String(repeating: "a", count: WebxdcNativeManifest.maxBytes)
        let json = #"{"schema":1,"type":"ask","version":1,"pad":"\#(pad)"}"#
        #expect(Data(json.utf8).count > WebxdcNativeManifest.maxBytes)
        #expect(WebxdcNativeManifest.parse(Data(json.utf8)) == nil)
    }

    @Test func unsupportedTypeOrVersionFallsBackToNil() throws {
        let newer = try #require(WebxdcNativeManifest.parse(Data(#"{"schema":1,"type":"ask","version":2}"#.utf8)))
        #expect(WebxdcNativeType.resolve(newer) == nil)

        let unknown = try #require(WebxdcNativeManifest.parse(Data(#"{"schema":1,"type":"future-card","version":1}"#.utf8)))
        #expect(WebxdcNativeType.resolve(unknown) == nil)
    }

    @Test func readsNativeJsonFromZipArchive() throws {
        let nativeJSON = Data(#"{"schema":1,"type":"ask","version":1}"#.utf8)
        let zipData = StickerPackInstallTests.zip([
            StickerPackInstallTests.File(name: "native.json", data: nativeJSON),
            StickerPackInstallTests.File(name: "index.html", data: Data("<html></html>".utf8)),
        ])
        let archive = try #require(StickerPackArchive(zipData))
        let manifest = try #require(WebxdcNativeManifest.read(from: archive))
        #expect(WebxdcNativeType.resolve(manifest) == .askV1)

        // Archive without native.json returns nil (normal WebXDC fallback).
        let plainZip = StickerPackInstallTests.zip([
            StickerPackInstallTests.File(name: "index.html", data: Data("<html></html>".utf8))
        ])
        let plainArchive = try #require(StickerPackArchive(plainZip))
        #expect(WebxdcNativeManifest.read(from: plainArchive) == nil)
    }

    @Test func enforcesSingleAuthorityBotTrustBoundary() {
        let allowed = WebxdcNativeTrust.Context(isOutgoing: false, isOneToOneChat: true, isPeerBot: true)
        #expect(WebxdcNativeTrust.allows(.askV1, in: allowed))

        let outgoing = WebxdcNativeTrust.Context(isOutgoing: true, isOneToOneChat: true, isPeerBot: true)
        #expect(!WebxdcNativeTrust.allows(.askV1, in: outgoing))

        let group = WebxdcNativeTrust.Context(isOutgoing: false, isOneToOneChat: false, isPeerBot: true)
        #expect(!WebxdcNativeTrust.allows(.askV1, in: group))

        let human = WebxdcNativeTrust.Context(isOutgoing: false, isOneToOneChat: true, isPeerBot: false)
        #expect(!WebxdcNativeTrust.allows(.askV1, in: human))
    }
}

@MainActor
struct AskStoreTests {
    private final class StubAskCore: CoreClient {
        private struct State {
            var updatesByMsg: [Int: [String]] = [:]
            var failSend = false
            var holdGetUpdates = false
            var heldGetContinuation: CheckedContinuation<Void, Never>?
            var getEnteredContinuation: CheckedContinuation<Void, Never>?
        }

        private let state = Mutex(State())

        func setUpdates(_ updates: [String], for msgId: Int) {
            state.withLock { $0.updatesByMsg[msgId] = updates }
        }

        func setFailSend(_ fail: Bool) {
            state.withLock { $0.failSend = fail }
        }

        func holdNextGetUpdates() {
            state.withLock { $0.holdGetUpdates = true }
        }

        func waitUntilGetUpdatesEntered() async {
            await withCheckedContinuation { cont in
                state.withLock {
                    if $0.heldGetContinuation != nil {
                        cont.resume()
                    } else {
                        $0.getEnteredContinuation = cont
                    }
                }
            }
        }

        func releaseGetUpdates() {
            let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
                s.holdGetUpdates = false
                let c = s.heldGetContinuation
                s.heldGetContinuation = nil
                return c
            }
            cont?.resume()
        }

        func request<T: Decodable & Sendable>(_ method: String, _ params: [any Encodable & Sendable], as type: T.Type)
            async throws -> T
        {
            switch method {
            case "get_webxdc_status_updates":
                let shouldHold = state.withLock { $0.holdGetUpdates }
                if shouldHold {
                    await withCheckedContinuation { cont in
                        let entered = state.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.heldGetContinuation = cont
                            let e = s.getEnteredContinuation
                            s.getEnteredContinuation = nil
                            return e
                        }
                        entered?.resume()
                    }
                }
                let msgId = params[1] as? Int ?? 0
                let items = state.withLock { $0.updatesByMsg[msgId] ?? [] }
                let json = "[\(items.joined(separator: ","))]"
                return json as! T
            case "send_webxdc_status_update":
                let fail = state.withLock { $0.failSend }
                if fail { throw CoreError.invalidResponse }
                let msgId = params[1] as? Int ?? 0
                if let updateJSON = params[2] as? String {
                    state.withLock { $0.updatesByMsg[msgId, default: []].append(updateJSON) }
                }
                return try JSONDecoder().decode(T.self, from: Data("null".utf8))
            default:
                throw CoreError.invalidResponse
            }
        }
    }

    private let openUpdate =
        #"{"payload":{"v":1,"seq":1,"state":"open","prompt":"Ship?","options":[{"id":"yes","label":"Yes"},{"id":"no","label":"No"}],"allowFreeText":true}}"#

    @Test func submitOptimisticallyReconcilesAndRollsBackOnError() async {
        let core = StubAskCore()
        core.setUpdates([openUpdate], for: 10)
        let events = EventDispatcher(client: core)
        let store = AskStore()
        store.attach(client: core, events: events)

        await store.load(accountId: 1, messageId: 10)
        #expect(store.state(accountId: 1, messageId: 10)?.snapshot?.seq == 1)

        // Draft preserved on send error and rolled back cleanly.
        store.setDraft(AskDraft(seq: 1, selectedOptions: ["yes"], freeText: "Go"), accountId: 1, messageId: 10)
        core.setFailSend(true)
        let failed = await store.submitAnswer(accountId: 1, messageId: 10, expectedSeq: 1, options: ["yes"], text: "Go")
        #expect(!failed)
        #expect(store.state(accountId: 1, messageId: 10)?.pendingAction == nil)
        #expect(store.draft(accountId: 1, messageId: 10, seq: 1).freeText == "Go")
        #expect(store.errorMessage(accountId: 1, messageId: 10) != nil)

        // Succeeds when core accepts, clears draft & error.
        core.setFailSend(false)
        let ok = await store.submitAnswer(accountId: 1, messageId: 10, expectedSeq: 1, options: ["yes"], text: "Go")
        #expect(ok)
        #expect(store.state(accountId: 1, messageId: 10)?.pendingAction == .answer(options: ["yes"], text: "Go"))
        #expect(store.draft(accountId: 1, messageId: 10, seq: 1).freeText.isEmpty)
        #expect(store.errorMessage(accountId: 1, messageId: 10) == nil)

        // Rejects stale seq and clears account state on forget.
        store.forget(accountId: 1)
        #expect(store.state(accountId: 1, messageId: 10) == nil)
    }

    @Test func staleReloadDoesNotOverwriteOptimisticSubmission() async {
        let core = StubAskCore()
        core.setUpdates([openUpdate], for: 20)
        let events = EventDispatcher(client: core)
        let store = AskStore()
        store.attach(client: core, events: events)

        await store.load(accountId: 1, messageId: 20)
        #expect(store.state(accountId: 1, messageId: 20)?.pendingAction == nil)

        // Start a reload that blocks inside core before submission.
        core.holdNextGetUpdates()
        let staleReload = Task { await store.load(accountId: 1, messageId: 20) }
        await core.waitUntilGetUpdatesEntered()

        // Submit while the stale reload is in flight.
        let ok = await store.submitAnswer(accountId: 1, messageId: 20, expectedSeq: 1, options: ["yes"])
        #expect(ok)
        #expect(store.state(accountId: 1, messageId: 20)?.pendingAction == .answer(options: ["yes"], text: nil))

        // Release the stale reload; it must NOT clear pendingAction.
        core.releaseGetUpdates()
        await staleReload.value
        #expect(store.state(accountId: 1, messageId: 20)?.pendingAction == .answer(options: ["yes"], text: nil))
    }

    @Test func flippedHistoryCellKeepsContentViewCenteredWhenGrowingDynamically() {
        let cell = HistoryMessageCell(frame: CGRect(x: 0, y: 0, width: 402, height: 126))
        cell.contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
        cell.layoutIfNeeded()

        // Simulate dynamic height growth (e.g. generic WebXDC bubble -> native Ask card).
        cell.bounds = CGRect(x: 0, y: 0, width: 402, height: 335)
        cell.layoutIfNeeded()

        #expect(cell.contentView.bounds == cell.bounds)
        #expect(cell.contentView.center == CGPoint(x: 201, y: 167.5))
        #expect(cell.contentView.transform == CGAffineTransform(scaleX: 1, y: -1))
    }

    @Test(arguments: [
        ("Single", false, true, true),
        ("Single", true, false, false),
        ("Group", false, false, false),
        ("OutBroadcast", false, true, true),
        ("InBroadcast", false, false, true),
        ("InBroadcast", true, false, false),
    ])
    func canSendWebxdcUpdateAllowsAcceptedBroadcastSubscribers(
        chatType: String, isContactRequest: Bool, canSend: Bool, expected: Bool
    ) throws {
        let json = """
            {
              "id": 10, "name": "Test", "profileImage": null, "chatType": "\(chatType)",
              "color": "#4477aa", "archived": false, "pinned": false, "isMuted": false,
              "isSelfTalk": false, "isDeviceChat": false, "isContactRequest": \(isContactRequest),
              "canSend": \(canSend)
            }
            """
        let chat = try JSONDecoder().decode(ChatInfo.self, from: Data(json.utf8))
        #expect(ChatActions.canSendWebxdcUpdate(in: chat) == expected)
    }

    @Test func canSendWebxdcUpdateDefaultsTrueBeforeChatLoads() {
        #expect(ChatActions.canSendWebxdcUpdate(in: nil))
    }
}
