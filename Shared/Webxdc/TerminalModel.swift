import Foundation

enum TerminalState: String, Sendable, Equatable {
    case waiting
    case active
    case closed
    case cancelled
    case expired

    nonisolated var isTerminal: Bool {
        switch self {
        case .closed, .cancelled, .expired: true
        case .waiting, .active: false
        }
    }
}

enum TerminalMode: String, Sendable, Equatable {
    case view
    case control
}

struct TerminalSnapshot: Sendable, Equatable {
    let seq: Int
    let state: TerminalState
    let mode: TerminalMode
    let allowControl: Bool
    let sid: String?
    let title: String?
    let cwd: String?
    let shell: String?
    let cols: Int?
    let rows: Int?
    let transport: String
    let exitCode: Int?
    let idleTimeoutSec: Int?
    let expiresAt: Int?
}

enum TerminalAction: Sendable, Equatable {
    case connect(sid: String, mode: TerminalMode, cols: Int, rows: Int)
    case requestControl(sid: String)
    case returnControl(sid: String)
    case disconnect(sid: String)
    case dismiss
}

struct TerminalReducedState: Sendable, Equatable {
    let snapshot: TerminalSnapshot?
    let pendingAction: TerminalAction?

    nonisolated static let empty = TerminalReducedState(snapshot: nil, pendingAction: nil)
}

enum TerminalRealtimeControl: Sendable, Equatable {
    case ping
    case pong
    case reset(cols: Int, rows: Int)
    case size(cols: Int, rows: Int)
    case ack(n: Int)
    case exit(code: Int)
}

enum TerminalModel {
    nonisolated static let minCols = 2
    nonisolated static let maxCols = 500
    nonisolated static let minRows = 1
    nonisolated static let maxRows = 300

    private nonisolated static func isValidSid(_ value: String) -> Bool {
        value.utf8.count == 32
            && value.utf8.allSatisfy { b in (48...57).contains(b) || (97...102).contains(b) }
    }

    private nonisolated static func asBool(_ value: Any?) -> Bool? {
        guard let num = value as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    private nonisolated static func asInt(_ value: Any?) -> Int? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        guard d.isFinite, d == floor(d) else { return nil }
        return Int(d)
    }

    private nonisolated static func isAbsent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    nonisolated static func parseSnapshot(_ payload: [String: Any]) -> TerminalSnapshot? {
        guard asInt(payload["v"]) == 1, isAbsent(payload["action"]),
            let seq = asInt(payload["seq"]), seq >= 1,
            let rawState = payload["state"] as? String,
            let state = TerminalState(rawValue: rawState),
            let rawMode = payload["mode"] as? String,
            let mode = TerminalMode(rawValue: rawMode),
            let transport = payload["transport"] as? String,
            transport == "iroh"
        else { return nil }

        var allowControl = false
        if !isAbsent(payload["allowControl"]) {
            guard let b = asBool(payload["allowControl"]) else { return nil }
            allowControl = b
        }
        if mode == .control, !allowControl { return nil }

        var sid: String?
        if state == .active {
            guard let s = payload["sid"] as? String, isValidSid(s) else { return nil }
            sid = s
        } else if !isAbsent(payload["sid"]) {
            return nil
        }

        var title: String?
        if !isAbsent(payload["title"]) {
            guard let raw = payload["title"] as? String,
                let cleaned = WebxdcTextSanitizer.sanitize(raw, maxCodePoints: 80)
            else { return nil }
            title = cleaned
        }

        var cwd: String?
        if !isAbsent(payload["cwd"]) {
            guard let raw = payload["cwd"] as? String,
                let cleaned = WebxdcTextSanitizer.sanitize(raw, maxCodePoints: 200)
            else { return nil }
            cwd = cleaned
        }

        var shell: String?
        if !isAbsent(payload["shell"]) {
            guard let raw = payload["shell"] as? String,
                let cleaned = WebxdcTextSanitizer.sanitize(raw, maxCodePoints: 32)
            else { return nil }
            shell = cleaned
        }

        var cols: Int?
        if !isAbsent(payload["cols"]) {
            guard let c = asInt(payload["cols"]), (minCols...maxCols).contains(c) else { return nil }
            cols = c
        }

        var rows: Int?
        if !isAbsent(payload["rows"]) {
            guard let r = asInt(payload["rows"]), (minRows...maxRows).contains(r) else { return nil }
            rows = r
        }

        var exitCode: Int?
        if !isAbsent(payload["exitCode"]) {
            guard state == .closed, let code = asInt(payload["exitCode"]), (-128...255).contains(code) else {
                return nil
            }
            exitCode = code
        }

        var idleTimeoutSec: Int?
        if !isAbsent(payload["idleTimeoutSec"]) {
            guard let sec = asInt(payload["idleTimeoutSec"]), (30...86_400).contains(sec) else { return nil }
            idleTimeoutSec = sec
        }

        var expiresAt: Int?
        if !isAbsent(payload["expiresAt"]) {
            guard let exp = asInt(payload["expiresAt"]), exp >= 1 else { return nil }
            expiresAt = exp
        }
        if allowControl || mode == .control, expiresAt == nil { return nil }

        return TerminalSnapshot(
            seq: seq,
            state: state,
            mode: mode,
            allowControl: allowControl,
            sid: sid,
            title: title,
            cwd: cwd,
            shell: shell,
            cols: cols,
            rows: rows,
            transport: transport,
            exitCode: exitCode,
            idleTimeoutSec: idleTimeoutSec,
            expiresAt: expiresAt
        )
    }

    nonisolated static func parseAction(_ payload: [String: Any]) -> TerminalAction? {
        guard asInt(payload["v"]) == 1, isAbsent(payload["seq"]),
            let action = payload["action"] as? String
        else { return nil }

        switch action {
        case "connect":
            guard let sid = payload["sid"] as? String, isValidSid(sid),
                let rawMode = payload["mode"] as? String, let mode = TerminalMode(rawValue: rawMode),
                let cols = asInt(payload["cols"]), (minCols...maxCols).contains(cols),
                let rows = asInt(payload["rows"]), (minRows...maxRows).contains(rows)
            else { return nil }
            return .connect(sid: sid, mode: mode, cols: cols, rows: rows)

        case "requestControl":
            guard let sid = payload["sid"] as? String, isValidSid(sid),
                isAbsent(payload["mode"]), isAbsent(payload["cols"]), isAbsent(payload["rows"])
            else { return nil }
            return .requestControl(sid: sid)

        case "returnControl":
            guard let sid = payload["sid"] as? String, isValidSid(sid),
                isAbsent(payload["mode"]), isAbsent(payload["cols"]), isAbsent(payload["rows"])
            else { return nil }
            return .returnControl(sid: sid)

        case "disconnect":
            guard let sid = payload["sid"] as? String, isValidSid(sid),
                isAbsent(payload["mode"]), isAbsent(payload["cols"]), isAbsent(payload["rows"])
            else { return nil }
            return .disconnect(sid: sid)

        case "dismiss":
            guard isAbsent(payload["sid"]), isAbsent(payload["mode"]),
                isAbsent(payload["cols"]), isAbsent(payload["rows"])
            else { return nil }
            return .dismiss

        default:
            return nil
        }
    }

    private nonisolated static func isAllowed(_ action: TerminalAction, for snapshot: TerminalSnapshot) -> Bool {
        guard !snapshot.state.isTerminal else { return false }
        switch action {
        case .connect(_, let mode, _, _):
            if mode == .control, !snapshot.allowControl { return false }
            return snapshot.state == .waiting || snapshot.state == .active
        case .requestControl(let sid):
            return snapshot.state == .active && snapshot.allowControl && snapshot.mode == .view && snapshot.sid == sid
        case .returnControl(let sid):
            return snapshot.state == .active && snapshot.mode == .control && snapshot.sid == sid
        case .disconnect(let sid):
            return snapshot.state == .active && snapshot.sid == sid
        case .dismiss:
            return true
        }
    }

    nonisolated static func reduce(
        _ updates: [[String: Any]],
        initial: TerminalReducedState = .empty
    ) -> TerminalReducedState {
        var snapshot = initial.snapshot
        var pendingAction = initial.pendingAction

        for update in updates {
            guard let payload = update["payload"] as? [String: Any], asInt(payload["v"]) == 1 else { continue }
            if let snapshot, snapshot.state.isTerminal { continue }

            if !isAbsent(payload["seq"]) {
                guard let next = parseSnapshot(payload) else { continue }
                if let snapshot, next.seq <= snapshot.seq { continue }
                snapshot = next
                pendingAction = nil
                continue
            }

            if !isAbsent(payload["action"]) {
                guard let snapshot, pendingAction == nil,
                    let action = parseAction(payload),
                    isAllowed(action, for: snapshot)
                else { continue }
                pendingAction = action
            }
        }

        return TerminalReducedState(snapshot: snapshot, pendingAction: pendingAction)
    }

    nonisolated static func parseRealtimeControl(_ body: Data) -> TerminalRealtimeControl? {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let t = obj["t"] as? String
        else { return nil }

        switch t {
        case "ping": return .ping
        case "pong": return .pong
        case "reset":
            guard let cols = asInt(obj["cols"]), (minCols...maxCols).contains(cols),
                let rows = asInt(obj["rows"]), (minRows...maxRows).contains(rows)
            else { return nil }
            return .reset(cols: cols, rows: rows)
        case "size":
            guard let cols = asInt(obj["cols"]), (minCols...maxCols).contains(cols),
                let rows = asInt(obj["rows"]), (minRows...maxRows).contains(rows)
            else { return nil }
            return .size(cols: cols, rows: rows)
        case "ack":
            guard let n = asInt(obj["n"]), n >= 0 else { return nil }
            return .ack(n: n)
        case "exit":
            guard let code = asInt(obj["code"]), (-128...255).contains(code) else { return nil }
            return .exit(code: code)
        default:
            return nil
        }
    }

    nonisolated static func actionEnvelope(_ action: TerminalAction) -> (payload: [String: Any], summary: String) {
        switch action {
        case .connect(let sid, let mode, let cols, let rows):
            return (
                ["v": 1, "action": "connect", "sid": sid, "mode": mode.rawValue, "cols": cols, "rows": rows],
                mode == .control ? "Requested terminal control" : "Connected"
            )
        case .requestControl(let sid):
            return (["v": 1, "action": "requestControl", "sid": sid], "Requested terminal control")
        case .returnControl(let sid):
            return (["v": 1, "action": "returnControl", "sid": sid], "Control returned")
        case .disconnect(let sid):
            return (["v": 1, "action": "disconnect", "sid": sid], "Disconnected")
        case .dismiss:
            return (["v": 1, "action": "dismiss"], "Dismissed")
        }
    }
}
