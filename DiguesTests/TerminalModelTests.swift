import Foundation
import Testing

@testable import Digues

struct TerminalModelTests {
    @Test func reduceTerminalLifecycleAndGuards() {
        let sid = "0123456789abcdef0123456789abcdef"
        let updates: [[String: Any]] = [
            [
                "payload": [
                    "v": 1,
                    "seq": 1,
                    "state": "waiting",
                    "mode": "view",
                    "allowControl": true,
                    "title": "Build",
                    "shell": "zsh",
                    "cwd": "~/projects/digues",
                    "transport": "iroh",
                    "expiresAt": 1_798_395_600,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "action": "connect",
                    "sid": sid,
                    "mode": "view",
                    "cols": 120,
                    "rows": 34,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 2,
                    "state": "active",
                    "mode": "control",
                    "allowControl": true,
                    "sid": sid,
                    "title": "Build",
                    "transport": "iroh",
                    "expiresAt": 1_798_395_600,
                ]
            ],
            [
                "payload": [
                    "v": 1,
                    "seq": 3,
                    "state": "closed",
                    "mode": "view",
                    "allowControl": true,
                    "title": "Build",
                    "transport": "iroh",
                    "exitCode": 0,
                    "expiresAt": 1_798_395_600,
                ]
            ],
        ]

        let reduced = TerminalModel.reduce(updates)
        #expect(reduced.snapshot?.seq == 3)
        #expect(reduced.snapshot?.state == .closed)
        #expect(reduced.snapshot?.exitCode == 0)
        #expect(reduced.pendingAction == nil)
    }

    @Test func realtimeFrameEncodesAndDecodesTerminalInput() throws {
        let sid = "0123456789abcdef0123456789abcdef"
        let body = Data("ls -la\r".utf8)
        let encoded = try #require(WebxdcRealtimeFrame.encodeTerminalInput(sidHex: sid, seq: 7, body: body))
        let decoded = try #require(WebxdcRealtimeFrame.decodeTerminalInput(encoded))
        #expect(decoded.type == WebxdcRealtimeFrame.terminalInputType)
        #expect(decoded.sid == sid)
        #expect(decoded.seq == 7)
        #expect(decoded.body == body)
        #expect(WebxdcRealtimeFrame.decodeTerminalOutput(encoded) == nil)
    }
}
