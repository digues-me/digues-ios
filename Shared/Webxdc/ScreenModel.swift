import Foundation

enum ScreenState: String, Sendable, Equatable {
    case waiting
    case active
    case released
    case cancelled
    case expired

    nonisolated var isTerminal: Bool {
        switch self {
        case .released, .cancelled, .expired: true
        case .waiting, .active: false
        }
    }
}

enum ScreenIntent: String, Sendable, Equatable {
    case intervention
    case watch
}

enum ScreenMode: String, Sendable, Equatable {
    case view
    case control
}

enum ScreenAutomationState: String, Sendable, Equatable {
    case running
    case paused
}

enum ScreenTargetKind: String, Sendable, Equatable {
    case browserTab = "browser-tab"
    case desktop
    case simulator
}

struct ScreenTarget: Sendable, Equatable {
    let id: String
    let kind: ScreenTargetKind
    let label: String?
}

struct ScreenViewport: Sendable, Equatable {
    let width: Int
    let height: Int
    let revision: Int
}

struct ScreenSnapshot: Sendable, Equatable {
    let v: Int
    let seq: Int
    let state: ScreenState
    let intent: ScreenIntent
    let mode: ScreenMode
    let allowControl: Bool
    let automation: ScreenAutomationState
    let sid: String?
    let target: ScreenTarget
    let title: String?
    let reason: String
    let viewport: ScreenViewport
    let taskId: String?
    let expiresAt: Int
}

enum ScreenAction: Sendable, Equatable {
    case connect(sid: String, mode: ScreenMode)
    case requestControl(sid: String)
    case returnControl(sid: String)
    case disconnect(sid: String)
    case release(sid: String)
    case dismiss
}

struct ScreenReducedState: Sendable, Equatable {
    let snapshot: ScreenSnapshot?
    let pendingAction: ScreenAction?

    nonisolated static let empty = ScreenReducedState(snapshot: nil, pendingAction: nil)
}

struct ScreenFocusRect: Sendable, Equatable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

struct ScreenRealtimeMeta: Sendable, Equatable {
    let gen: Int
    let width: Int
    let height: Int
    let origin: String?
    let focus: ScreenFocusRect?
}

enum ScreenModel {
    nonisolated static func isValidSid(_ value: String) -> Bool {
        value.count == 32
            && value.utf8.allSatisfy { b in
                (b >= 48 && b <= 57) || (b >= 97 && b <= 102)
            }
    }

    nonisolated static func sanitizeSingleLine(_ raw: Any?, maxCodePoints: Int) -> String? {
        guard let str = raw as? String else { return nil }
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(str.unicodeScalars.count)
        for s in str.unicodeScalars {
            let v = s.value
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 { continue }
            if v == 0x061C || v == 0x200E || v == 0x200F || (v >= 0x202A && v <= 0x202E)
                || (v >= 0x2066 && v <= 0x2069)
            {
                continue
            }
            scalars.append(s)
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        let count = cleaned.unicodeScalars.count
        guard count >= 1, count <= maxCodePoints else { return nil }
        return cleaned
    }

    nonisolated static func parseSnapshot(_ payload: [String: Any]) -> ScreenSnapshot? {
        guard let v = intValue(payload["v"]), v == 1 else { return nil }
        if let action = payload["action"], !(action is NSNull) { return nil }
        guard let seq = intValue(payload["seq"]), seq >= 1 else { return nil }
        guard let stateRaw = payload["state"] as? String, let state = ScreenState(rawValue: stateRaw) else {
            return nil
        }

        let intent: ScreenIntent
        if let rawIntent = payload["intent"], !(rawIntent is NSNull) {
            guard let s = rawIntent as? String, let parsed = ScreenIntent(rawValue: s) else { return nil }
            intent = parsed
        } else {
            intent = .intervention
        }

        guard let modeRaw = payload["mode"] as? String, let mode = ScreenMode(rawValue: modeRaw) else {
            return nil
        }

        let allowControl: Bool
        if let rawAllow = payload["allowControl"], !(rawAllow is NSNull) {
            guard let b = boolValue(rawAllow) else { return nil }
            allowControl = b
        } else {
            allowControl = false
        }
        if mode == .control && !allowControl { return nil }

        let automation: ScreenAutomationState
        if let rawAuto = payload["automation"], !(rawAuto is NSNull) {
            guard let s = rawAuto as? String, let parsed = ScreenAutomationState(rawValue: s) else { return nil }
            automation = parsed
        } else {
            automation = (mode == .control || intent == .intervention) ? .paused : .running
        }
        if mode == .control && automation != .paused { return nil }

        let sid: String?
        if state == .active {
            guard let s = payload["sid"] as? String, isValidSid(s) else { return nil }
            sid = s
        } else if let rawSid = payload["sid"], !(rawSid is NSNull) {
            return nil
        } else {
            sid = nil
        }

        guard let targetObj = payload["target"] as? [String: Any],
            let targetId = targetObj["id"] as? String, (1...64).contains(targetId.count),
            let kindRaw = targetObj["kind"] as? String, let kind = ScreenTargetKind(rawValue: kindRaw)
        else { return nil }
        let targetLabel: String?
        if let rawLabel = targetObj["label"], !(rawLabel is NSNull) {
            guard let cleaned = sanitizeSingleLine(rawLabel, maxCodePoints: 80) else { return nil }
            targetLabel = cleaned
        } else {
            targetLabel = nil
        }
        let target = ScreenTarget(id: targetId, kind: kind, label: targetLabel)

        let title: String?
        if let rawTitle = payload["title"], !(rawTitle is NSNull) {
            guard let cleaned = sanitizeSingleLine(rawTitle, maxCodePoints: 80) else { return nil }
            title = cleaned
        } else {
            title = nil
        }

        guard let reason = sanitizeSingleLine(payload["reason"], maxCodePoints: 240) else { return nil }

        guard let vpObj = payload["viewport"] as? [String: Any],
            let width = intValue(vpObj["width"]), (160...7680).contains(width),
            let height = intValue(vpObj["height"]), (160...7680).contains(height)
        else { return nil }
        let revision: Int
        if let rawRev = vpObj["revision"], !(rawRev is NSNull) {
            guard let r = intValue(rawRev), r >= 1 else { return nil }
            revision = r
        } else {
            revision = 1
        }
        let viewport = ScreenViewport(width: width, height: height, revision: revision)

        let taskId: String?
        if let rawTask = payload["taskId"], !(rawTask is NSNull) {
            guard let s = rawTask as? String, (1...64).contains(s.count) else { return nil }
            taskId = s
        } else {
            taskId = nil
        }

        guard let expiresAt = intValue(payload["expiresAt"]), expiresAt >= 1 else { return nil }

        return ScreenSnapshot(
            v: 1,
            seq: seq,
            state: state,
            intent: intent,
            mode: mode,
            allowControl: allowControl,
            automation: automation,
            sid: sid,
            target: target,
            title: title,
            reason: reason,
            viewport: viewport,
            taskId: taskId,
            expiresAt: expiresAt
        )
    }

    nonisolated static func parseAction(_ payload: [String: Any]) -> ScreenAction? {
        guard let v = intValue(payload["v"]), v == 1 else { return nil }
        if let seq = payload["seq"], !(seq is NSNull) { return nil }
        guard let action = payload["action"] as? String else { return nil }

        switch action {
        case "connect":
            guard let sid = payload["sid"] as? String, isValidSid(sid),
                let modeRaw = payload["mode"] as? String, let mode = ScreenMode(rawValue: modeRaw)
            else { return nil }
            return .connect(sid: sid, mode: mode)
        case "requestControl":
            guard let sid = payload["sid"] as? String, isValidSid(sid), isAbsent(payload["mode"]) else { return nil }
            return .requestControl(sid: sid)
        case "returnControl":
            guard let sid = payload["sid"] as? String, isValidSid(sid), isAbsent(payload["mode"]) else { return nil }
            return .returnControl(sid: sid)
        case "disconnect":
            guard let sid = payload["sid"] as? String, isValidSid(sid), isAbsent(payload["mode"]) else { return nil }
            return .disconnect(sid: sid)
        case "release":
            guard let sid = payload["sid"] as? String, isValidSid(sid), isAbsent(payload["mode"]) else { return nil }
            return .release(sid: sid)
        case "dismiss":
            guard isAbsent(payload["sid"]), isAbsent(payload["mode"]) else { return nil }
            return .dismiss
        default:
            return nil
        }
    }

    nonisolated static func reduce(
        _ updates: [[String: Any]],
        initial: ScreenReducedState = .empty
    ) -> ScreenReducedState {
        var snapshot = initial.snapshot
        var pending = initial.pendingAction

        for update in updates {
            guard let payload = update["payload"] as? [String: Any],
                let v = intValue(payload["v"]), v == 1
            else { continue }
            if let current = snapshot, current.state.isTerminal { continue }

            if let seqVal = payload["seq"], !(seqVal is NSNull) {
                guard let next = parseSnapshot(payload) else { continue }
                if let current = snapshot, next.seq <= current.seq { continue }
                snapshot = next
                pending = nil
                continue
            }

            if let actionVal = payload["action"], !(actionVal is NSNull) {
                guard let current = snapshot, pending == nil,
                    let parsed = parseAction(payload),
                    isActionAllowed(parsed, for: current)
                else { continue }
                pending = parsed
            }
        }

        return ScreenReducedState(snapshot: snapshot, pendingAction: pending)
    }

    nonisolated static func parseRealtimeMeta(_ data: Data) -> ScreenRealtimeMeta? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            obj["t"] as? String == "meta",
            let gen = intValue(obj["gen"]), gen >= 1,
            let w = intValue(obj["w"]), (160...7680).contains(w),
            let h = intValue(obj["h"]), (160...7680).contains(h)
        else { return nil }

        let origin = sanitizeSingleLine(obj["origin"], maxCodePoints: 120)
        var focus: ScreenFocusRect?
        if let f = obj["focus"] as? [String: Any],
            let x = doubleValue(f["x"]), (0...1).contains(x),
            let y = doubleValue(f["y"]), (0...1).contains(y),
            let fw = doubleValue(f["w"]), (0...1).contains(fw),
            let fh = doubleValue(f["h"]), (0...1).contains(fh)
        {
            focus = ScreenFocusRect(x: x, y: y, w: fw, h: fh)
        }
        return ScreenRealtimeMeta(gen: gen, width: w, height: h, origin: origin, focus: focus)
    }

    nonisolated static func actionEnvelope(_ action: ScreenAction) -> (payload: [String: Any], summary: String) {
        switch action {
        case let .connect(sid, mode):
            return (
                ["v": 1, "action": "connect", "sid": sid, "mode": mode.rawValue],
                mode == .control ? "Requested control" : "Connected"
            )
        case let .requestControl(sid):
            return (["v": 1, "action": "requestControl", "sid": sid], "Requested control")
        case let .returnControl(sid):
            return (["v": 1, "action": "returnControl", "sid": sid], "Control returned")
        case let .disconnect(sid):
            return (["v": 1, "action": "disconnect", "sid": sid], "Disconnected")
        case let .release(sid):
            return (["v": 1, "action": "release", "sid": sid], "Session ended")
        case .dismiss:
            return (["v": 1, "action": "dismiss"], "Dismissed")
        }
    }

    private nonisolated static func isActionAllowed(_ action: ScreenAction, for snapshot: ScreenSnapshot) -> Bool {
        guard !snapshot.state.isTerminal else { return false }
        switch action {
        case let .connect(_, mode):
            if mode == .control && !snapshot.allowControl { return false }
            return snapshot.state == .waiting || snapshot.state == .active
        case let .requestControl(sid):
            return snapshot.state == .active && snapshot.allowControl && snapshot.mode == .view && snapshot.sid == sid
        case let .returnControl(sid):
            return snapshot.mode == .control && (snapshot.sid == nil || snapshot.sid == sid)
        case let .disconnect(sid):
            return snapshot.state == .active && snapshot.sid == sid
        case let .release(sid):
            return snapshot.sid == nil || snapshot.sid == sid
        case .dismiss:
            return true
        }
    }

    private nonisolated static func isAbsent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    private nonisolated static func boolValue(_ raw: Any?) -> Bool? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    private nonisolated static func intValue(_ raw: Any?) -> Int? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        guard d.isFinite, floor(d) == d else { return nil }
        return num.intValue
    }

    private nonisolated static func doubleValue(_ raw: Any?) -> Double? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }
}
