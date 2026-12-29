import Chatmail
import Foundation
import SwiftUI
import Testing

@testable import Digues

@MainActor @Suite(.timeLimit(.minutes(1)))
struct InChatMediaPrefetchTests {
    private static func makeMessage(
        id: Int, viewType: String, downloadState: String = "Available", fileBytes: Int? = 500_000
    ) throws -> ChatMessage {
        var json: [String: Any] = [
            "id": id,
            "chatId": 10,
            "fromId": 2,
            "text": "",
            "timestamp": 1_700_000_000 + id,
            "sortTimestamp": 1_700_000_000 + id,
            "receivedTimestamp": 0,
            "sender": ["id": 2, "displayName": "Peer", "address": "peer@example.org", "color": "#876492"],
            "viewType": viewType,
            "state": 10,
            "isInfo": false,
            "systemMessageType": "Unknown",
            "downloadState": downloadState,
            "dimensionsWidth": 800,
            "dimensionsHeight": 600,
        ]
        if let fileBytes { json["fileBytes"] = fileBytes }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(ChatMessage.self, from: data)
    }

    private static func makeRow(_ message: ChatMessage, album: [ChatMessage] = []) -> HistoryItem {
        .message(
            message, position: .standalone, showsName: false, showsAvatar: false, groupColumn: false,
            key: message.id, album: album)
    }

    @Test(
        arguments: [
            ("Image", "Available", 2_500_000, InChatNetworkKind.cellular, true),
            ("Image", "Available", 4_000_000, InChatNetworkKind.cellular, false),
            ("Image", "Available", 9_000_000, InChatNetworkKind.wifi, true),
            ("Image", "Available", 11_000_000, InChatNetworkKind.wifi, false),
            ("Gif", "Available", 2_500_000, InChatNetworkKind.cellular, true),
            ("Gif", "Available", 4_000_000, InChatNetworkKind.cellular, false),
            ("Sticker", "Available", 200_000, InChatNetworkKind.cellular, true),
            ("Voice", "Available", 1_500_000, InChatNetworkKind.cellular, true),
            ("Audio", "Available", 5_000_000, InChatNetworkKind.cellular, false),
            ("Audio", "Available", 5_000_000, InChatNetworkKind.wifi, true),
            ("Video", "Available", 9_000_000, InChatNetworkKind.wifi, true),
            ("Video", "Available", 11_000_000, InChatNetworkKind.wifi, false),
            ("Video", "Available", 500_000, InChatNetworkKind.cellular, false),
            ("File", "Available", 2_000_000, InChatNetworkKind.wifi, true),
            ("File", "Available", 4_000_000, InChatNetworkKind.wifi, false),
            ("File", "Available", 100_000, InChatNetworkKind.cellular, false),
            ("Image", "Failure", 500_000, InChatNetworkKind.wifi, false),
            ("Image", "InProgress", 500_000, InChatNetworkKind.wifi, false),
            ("Image", "Done", 500_000, InChatNetworkKind.wifi, false),
            ("Webxdc", "Available", 100_000, InChatNetworkKind.wifi, false),
        ] as [(String, String, Int, InChatNetworkKind, Bool)])
    func policyRespectsNetworkAndSizeLimits(
        viewType: String, state: String, bytes: Int, networkKind: InChatNetworkKind, expected: Bool
    ) throws {
        let message = try Self.makeMessage(id: 1, viewType: viewType, downloadState: state, fileBytes: bytes)
        let allowed = InChatMediaPrefetch.shouldPrefetch(
            message,
            network: InChatNetworkState(kind: networkKind, isConstrained: false),
            isEnabled: true,
            powerSavingAllows: true)
        #expect(allowed == expected)
    }

    @Test func unacceptedChatAndUnknownSizeBlockPrefetch() throws {
        let photo = try Self.makeMessage(id: 1, viewType: "Image", fileBytes: 500_000)
        #expect(
            !InChatMediaPrefetch.shouldPrefetch(
                photo, network: .wifi, isEnabled: true, powerSavingAllows: true, isAcceptedChat: false))

        let unknownSize = try Self.makeMessage(id: 2, viewType: "Image", fileBytes: nil)
        #expect(
            !InChatMediaPrefetch.shouldPrefetch(
                unknownSize, network: .wifi, isEnabled: true, powerSavingAllows: true, isAcceptedChat: true))
    }

    @Test func constrainedOrDisabledBlocksPrefetch() throws {
        let photo = try Self.makeMessage(id: 1, viewType: "Image")
        #expect(
            !InChatMediaPrefetch.shouldPrefetch(
                photo, network: InChatNetworkState(kind: .wifi, isConstrained: true), isEnabled: true,
                powerSavingAllows: true))
        #expect(
            !InChatMediaPrefetch.shouldPrefetch(
                photo, network: .wifi, isEnabled: false, powerSavingAllows: true))
        #expect(
            !InChatMediaPrefetch.shouldPrefetch(
                photo, network: .wifi, isEnabled: true, powerSavingAllows: false))
        #expect(
            !InChatMediaPrefetch.shouldPrefetch(
                photo, network: InChatNetworkState(kind: .unavailable, isConstrained: false), isEnabled: true,
                powerSavingAllows: true))
    }

    @Test func windowPicksVisiblePlusNextThreeInScrollDirection() throws {
        let messages = try (0..<7).map { try Self.makeMessage(id: 100 + $0, viewType: "Image") }
        let items = messages.map { Self.makeRow($0) }

        let older = InChatMediaPrefetch.candidates(
            items: items, visibleIndices: [1], scrollingToOlder: true,
            network: .wifi, isEnabled: true, powerSavingAllows: true)
        #expect(older.map(\.id) == [101, 102, 103, 104])

        let newer = InChatMediaPrefetch.candidates(
            items: items, visibleIndices: [5], scrollingToOlder: false,
            network: .wifi, isEnabled: true, powerSavingAllows: true)
        #expect(newer.map(\.id) == [105, 104, 103, 102])
    }

    @Test func darkThemesUseNonBlackMediaPlaceholders() {
        for theme in [DiguesTheme.night, NewDesignThemeFlavour.dark.theme()] {
            #expect(theme.bubbles.incomingMediaPlaceholder.rgbHex != 0x000000)
            #expect(theme.bubbles.outgoingMediaPlaceholder.rgbHex != 0x000000)
        }
    }
}
