import Foundation
import Testing

@testable import Digues

struct BotConfigReducerTests {
    @Test func openPendingToggleAndEchoedSeq2() {
        let json = """
            [
              {
                "payload": {
                  "v": 1,
                  "seq": 1,
                  "state": "open",
                  "title": "Minai settings",
                  "documents": [
                    { "id": "soul", "name": "SOUL.md", "rev": "r1", "editable": true, "content": "Be concise." }
                  ],
                  "routines": [
                    { "id": "daily", "label": "Daily check-in", "schedule": "Every 24h", "enabled": false, "canRunNow": true }
                  ],
                  "settings": [
                    { "id": "model", "label": "Model", "kind": "select", "value": "fast", "options": ["fast", "deep"] }
                  ]
                }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "toggle_routine", "id": "daily", "enabled": true }
              },
              {
                "payload": {
                  "v": 1,
                  "seq": 2,
                  "state": "open",
                  "title": "Minai settings",
                  "notice": "Enabled Daily check-in",
                  "documents": [
                    { "id": "soul", "name": "SOUL.md", "rev": "r1", "editable": true, "content": "Be concise." }
                  ],
                  "routines": [
                    { "id": "daily", "label": "Daily check-in", "schedule": "Every 24h", "enabled": true, "canRunNow": true }
                  ],
                  "settings": [
                    { "id": "model", "label": "Model", "kind": "select", "value": "fast", "options": ["fast", "deep"] }
                  ]
                }
              }
            ]
            """

        let reduced = BotConfigReducer.decodeAndReduce(json: json)
        #expect(reduced.snapshot?.seq == 2)
        #expect(reduced.snapshot?.notice == "Enabled Daily check-in")
        #expect(reduced.snapshot?.routines.first?.enabled == true)
        #expect(reduced.pendingAction == nil)
    }

    @Test func staleSeqIgnoredAndValidPendingDocumentKept() {
        let json = """
            [
              {
                "payload": {
                  "v": 1,
                  "seq": 1,
                  "state": "open",
                  "title": "Minai settings",
                  "documents": [
                    { "id": "memory", "name": "MEMORY.md", "rev": "r3", "editable": true, "content": "- Old fact" }
                  ]
                }
              },
              {
                "payload": { "v": 1, "seq": 99, "action": "update_document", "id": "memory", "baseRev": "r3", "content": "- Wrong seq" }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "update_document", "id": "memory", "baseRev": "r3", "content": "- New fact" }
              }
            ]
            """

        let reduced = BotConfigReducer.decodeAndReduce(json: json)
        #expect(reduced.snapshot?.seq == 1)
        #expect(
            reduced.pendingAction
                == .updateDocument(seq: 1, id: "memory", baseRev: "r3", content: "- New fact")
        )
    }

    @Test func invalidEditsAndClosedTerminalDropLaterUpdates() {
        let json = """
            [
              {
                "payload": {
                  "v": 1,
                  "seq": 1,
                  "state": "open",
                  "title": "Minai settings",
                  "documents": [
                    { "id": "rules", "name": "RULES.md", "rev": "r1", "editable": false, "content": "Read only." }
                  ],
                  "routines": [
                    { "id": "nightly", "label": "Nightly", "enabled": false, "canRunNow": false }
                  ]
                }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "update_document", "id": "rules", "baseRev": "r1", "content": "Attempted write" }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "run_routine", "id": "nightly" }
              },
              {
                "payload": { "v": 1, "seq": 2, "state": "closed", "title": "Minai settings" }
              },
              {
                "payload": { "v": 1, "seq": 3, "state": "open", "title": "Reopen attempt" }
              }
            ]
            """

        let reduced = BotConfigReducer.decodeAndReduce(json: json)
        #expect(reduced.snapshot?.seq == 2)
        #expect(reduced.snapshot?.state == .closed)
        #expect(reduced.pendingAction == nil)
    }

    @Test func commandsWithOptionsUpdateAndDropInvalidUpdates() {
        let json = """
            [
              {
                "payload": {
                  "v": 1,
                  "seq": 1,
                  "state": "open",
                  "title": "Minai settings",
                  "commands": [
                    {
                      "name": "model",
                      "description": "Switch active AI model",
                      "args": "<alias|provider/model>",
                      "options": ["gpt", "glimmer"]
                    },
                    {
                      "name": "config",
                      "description": "Open bot settings"
                    }
                  ]
                }
              },
              {
                "payload": {
                  "v": 1,
                  "seq": 2,
                  "state": "open",
                  "title": "Minai settings",
                  "commands": [
                    { "name": "/bad", "description": "Invalid slash" }
                  ]
                }
              },
              {
                "payload": {
                  "v": 1,
                  "seq": 3,
                  "state": "open",
                  "title": "Minai settings",
                  "commands": [
                    {
                      "name": "model",
                      "description": "Switch active AI model",
                      "args": "<alias|provider/model>",
                      "options": ["gpt", "claude"]
                    }
                  ]
                }
              }
            ]
            """

        let reduced = BotConfigReducer.decodeAndReduce(json: json)
        #expect(reduced.snapshot?.seq == 3)
        #expect(
            reduced.snapshot?.commands == [
                BotConfigCommand(
                    name: "model",
                    description: "Switch active AI model",
                    args: "<alias|provider/model>",
                    options: ["gpt", "claude"]
                )
            ])
    }

    @Test func deleteRoutineRequiresCanDeleteAndRoundTrips() {
        let json = """
            [
              {
                "payload": {
                  "v": 1,
                  "seq": 1,
                  "state": "open",
                  "title": "Minai settings",
                  "routines": [
                    { "id": "legacy", "label": "Legacy", "enabled": true, "canRunNow": true },
                    { "id": "removable", "label": "Removable", "enabled": false, "canRunNow": true, "canDelete": true }
                  ]
                }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "delete_routine", "id": "legacy" }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "delete_routine", "id": "missing" }
              },
              {
                "payload": { "v": 1, "seq": 1, "action": "delete_routine", "id": "removable" }
              }
            ]
            """

        let reduced = BotConfigReducer.decodeAndReduce(json: json)
        #expect(reduced.snapshot?.routines.first(where: { $0.id == "legacy" })?.canDelete == false)
        #expect(reduced.snapshot?.routines.first(where: { $0.id == "removable" })?.canDelete == true)
        #expect(reduced.pendingAction == .deleteRoutine(seq: 1, id: "removable"))

        let snapshot = reduced.snapshot!
        #expect(
            BotConfigReducer.encodeAction(.deleteRoutine(seq: 1, id: "legacy"), summary: "Deleted Legacy", snapshot: snapshot)
                == nil)
        let encoded = BotConfigReducer.encodeAction(
            .deleteRoutine(seq: 1, id: "removable"), summary: "Deleted Removable", snapshot: snapshot)
        #expect(encoded != nil)
    }
}
