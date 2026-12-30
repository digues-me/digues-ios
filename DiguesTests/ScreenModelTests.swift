import Foundation
import Testing

@testable import Digues

struct ScreenModelTests {
    private let sid = "0123456789abcdef0123456789abcdef"

    @Test func handoffReturnControlAndReleaseLifecycle() {
        let updates: [[String: Any]] = [
            [
                "payload": [
                    "v": 1,
                    "seq": 1,
                    "state": "waiting",
                    "intent": "intervention",
                    "mode": "view",
                    "allowControl": true,
                    "automation": "paused",
                    "target": ["id": "tab-1", "kind": "browser-tab", "label": "GitHub"],
                    "title": "Sign in to GitHub",
                    "reason": "2FA prompt requires manual confirmation",
                    "viewport": ["width": 1280, "height": 800],
                    "expiresAt": 1_798_395_600,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "action": "connect",
                    "sid": sid,
                    "mode": "control",
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 2,
                    "state": "active",
                    "intent": "intervention",
                    "mode": "control",
                    "allowControl": true,
                    "automation": "paused",
                    "sid": sid,
                    "target": ["id": "tab-1", "kind": "browser-tab", "label": "GitHub"],
                    "reason": "2FA prompt requires manual confirmation",
                    "viewport": ["width": 1280, "height": 800],
                    "expiresAt": 1_798_395_600,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "action": "returnControl",
                    "sid": sid,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 3,
                    "state": "active",
                    "intent": "intervention",
                    "mode": "view",
                    "allowControl": true,
                    "automation": "running",
                    "sid": sid,
                    "target": ["id": "tab-1", "kind": "browser-tab", "label": "GitHub"],
                    "reason": "2FA prompt requires manual confirmation",
                    "viewport": ["width": 1280, "height": 800],
                    "expiresAt": 1_798_395_600,
                ]
            ],
        ]

        let reduced = ScreenModel.reduce(updates)
        #expect(reduced.snapshot?.seq == 3)
        #expect(reduced.snapshot?.state == .active)
        #expect(reduced.snapshot?.mode == .view)
        #expect(reduced.snapshot?.automation == .running)
        #expect(reduced.pendingAction == nil)
    }

    @Test func terminalStateIgnoresSubsequentSnapshotsAndActions() {
        let updates: [[String: Any]] = [
            [
                "payload": [
                    "v": 1,
                    "seq": 1,
                    "state": "expired",
                    "mode": "view",
                    "allowControl": true,
                    "target": ["id": "tab-1", "kind": "browser-tab"],
                    "reason": "CAPTCHA",
                    "viewport": ["width": 1280, "height": 800],
                    "expiresAt": 1_798_395_600,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "action": "connect",
                    "sid": sid,
                    "mode": "control",
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 2,
                    "state": "active",
                    "mode": "control",
                    "allowControl": true,
                    "automation": "paused",
                    "sid": sid,
                    "target": ["id": "tab-1", "kind": "browser-tab"],
                    "reason": "CAPTCHA",
                    "viewport": ["width": 1280, "height": 800],
                    "expiresAt": 1_798_395_600,
                ]
            ],
        ]

        let reduced = ScreenModel.reduce(updates)
        #expect(reduced.snapshot?.seq == 1)
        #expect(reduced.snapshot?.state == .expired)
        #expect(reduced.pendingAction == nil)
    }

    @Test func decodesJpegRealtimeFrame() throws {
        var bytes = Data([0x04])
        for i in stride(from: 0, to: 32, by: 2) {
            let start = sid.index(sid.startIndex, offsetBy: i)
            let end = sid.index(start, offsetBy: 2)
            bytes.append(try #require(UInt8(sid[start..<end], radix: 16)))
        }
        var seq = UInt32(9).bigEndian
        withUnsafeBytes(of: &seq) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: [0xFF, 0xD8, 0xFF, 0xD9])

        let frame = try #require(WebxdcRealtimeFrame.decodeJpeg(bytes))
        #expect(frame.type == 0x04)
        #expect(frame.sid == sid)
        #expect(frame.seq == 9)
        #expect(frame.body == Data([0xFF, 0xD8, 0xFF, 0xD9]))
    }
}
