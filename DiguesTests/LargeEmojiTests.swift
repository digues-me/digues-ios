import Chatmail
import Foundation
import Testing

@testable import Digues

struct LargeEmojiTests {
    @Test(arguments: ["😀", "👍🏽", "👨‍👩‍👧", "🇨🇦", "❤️", "1️⃣", "😀 😂", "😀😂🥲", " 🎉\n"])
    func oneToThreeEmojiOnly(text: String) {
        #expect(BubbleContentKind.isLargeEmoji(text))
    }

    @Test(arguments: ["", "a", "1", "#", "😀😂🥲🎉", "ok 👍", "©", "😀."])
    func everythingElseIsNotLarge(text: String) {
        #expect(!BubbleContentKind.isLargeEmoji(text))
    }

    @Test func largeEmojiKeepsItsKindWhenReacted() throws {
        let reacted = try makeMessage(text: "🎉", hasReactions: true)
        #expect(BubbleContentKind(reacted, showsLargeEmoji: true) == .emoji)

        let forwarded = try makeMessage(text: "🎉", isForwarded: true)
        #expect(BubbleContentKind(forwarded, showsLargeEmoji: true) == .text)
    }

    private func makeMessage(text: String, hasReactions: Bool = false, isForwarded: Bool = false) throws -> ChatMessage {
        var dict: [String: Any] = [
            "id": 1,
            "chatId": 1,
            "fromId": 1,
            "text": text,
            "timestamp": 1_700_000_000,
            "sortTimestamp": 1_700_000_000,
            "receivedTimestamp": 1_700_000_000,
            "state": 26,
            "isInfo": false,
            "isForwarded": isForwarded,
            "systemMessageType": "Unknown",
            "viewType": "Text",
            "dimensionsWidth": 0,
            "dimensionsHeight": 0,
            "sender": [
                "id": 1,
                "address": "me@example.invalid",
                "displayName": "Me",
                "color": "#0088cc",
            ],
        ]
        if hasReactions {
            dict["reactions"] = [
                "reactions": [["emoji": "❤️", "count": 1, "isFromSelf": true]]
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: dict)
        return try JSONDecoder().decode(ChatMessage.self, from: data)
    }
}

struct AvatarInitialsTests {
    @Test(arguments: [
        ("🎉 Festa Aniversari", "🎉"),
        ("🚀Bot", "🚀"),
        ("Marc Güell", "MG"),
        ("SegfaultXavi", "SX"),
        ("Socat", "S"),
        ("marc_dev", "MD"),
        ("jordi.p", "JP"),
        ("pol-bcn", "PB"),
        ("HTTPServer", "H"),
        ("@socat", "S"),
        ("(Xavi)", "X"),
        ("Xavi 99", "X"),
        ("Àlex", "À"),
        ("Festa 🎉", "F"),
        ("ßeta", "ß"),
        ("محمد علي", "م"),
        ("王 小明", "王"),
        ("alice@example.org", "A"),
        ("alice.smith@example.org", "AS"),
        ("ab3kx9qz@nine.testrun.org", "A"),
        ("", ""),
    ])
    func semanticInitials(name: String, expected: String) {
        #expect(DiguesAvatarPalette.initials(for: name) == expected)
    }
}

struct AvatarPaletteTests {
    @Test func bottomStopMaintainsReadableContrastWithWhiteAcrossAllHues() {
        func relativeLuminance(_ hex: UInt32) -> Double {
            func linear(_ byte: UInt32) -> Double {
                let c = Double(byte & 0xFF) / 255.0
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex)
        }

        for degree in 0..<360 {
            let pair = DiguesAvatarPalette.gradientHex(forHueDegrees: Double(degree))
            let contrast = (1.0 + 0.05) / (relativeLuminance(pair.bottom) + 0.05)
            #expect(contrast >= 4.0, "Hue \(degree) bottom contrast \(contrast) below 4.0")
        }
    }

    @Test func groupPaletteSeparatesCollidingMembersAndPreservesNonCollidingMembersOnLowIdJoin() throws {
        let initial: [GroupAvatarPalette.Member] = [
            .init(id: 101, coreColor: "#ad9661", displayName: "SegfaultXavi"),
            .init(id: 102, coreColor: "#aa9961", displayName: "Socat"),
            .init(id: 103, coreColor: "#2a9ef1", displayName: "Marc"),
        ]
        let before = GroupAvatarPalette(members: initial)
        let h1 = try #require(before.hue(for: 101))
        let h2 = try #require(before.hue(for: 102))
        let h3 = try #require(before.hue(for: 103))

        #expect(DiguesAvatarPalette.angularDistance(h1, h2) >= 42)
        #expect(DiguesAvatarPalette.angularDistance(h1, h3) >= 42)
        #expect(DiguesAvatarPalette.angularDistance(h2, h3) >= 42)
        #expect(before.hue(forDisplayName: "Socat", coreColor: "#aa9961") == h2)

        // A lower-id contact joining with a distinct hue must not recolour non-colliding members.
        let after = GroupAvatarPalette(
            members: initial + [.init(id: 20, coreColor: "#d64575", displayName: "Laia")]
        )
        #expect(after.hue(for: 101) == h1)
        #expect(after.hue(for: 103) == h3)
    }

    @Test func groupPaletteSeparatesFourteenMembersWithSameCoreColor() throws {
        let members = (10..<24).map { GroupAvatarPalette.Member(id: $0, coreColor: "#ad9661") }
        let palette = GroupAvatarPalette(members: members)
        let hues = try members.map { try #require(palette.hue(for: $0.id)) }
        for i in hues.indices {
            for j in (i + 1)..<hues.count {
                #expect(DiguesAvatarPalette.angularDistance(hues[i], hues[j]) >= 22.0)
            }
        }
    }
}
