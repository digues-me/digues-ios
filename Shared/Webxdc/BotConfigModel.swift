import Foundation

struct BotConfigDocument: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let rev: String
    let editable: Bool
    let content: String
}

struct BotConfigRoutine: Sendable, Equatable, Identifiable {
    let id: String
    let label: String
    let schedule: String?
    let enabled: Bool
    let canRunNow: Bool
    let canDelete: Bool

    init(
        id: String,
        label: String,
        schedule: String?,
        enabled: Bool,
        canRunNow: Bool,
        canDelete: Bool = false
    ) {
        self.id = id
        self.label = label
        self.schedule = schedule
        self.enabled = enabled
        self.canRunNow = canRunNow
        self.canDelete = canDelete
    }
}

enum BotConfigSettingValue: Sendable, Equatable {
    case toggle(Bool)
    case select(value: String, options: [String])
}

struct BotConfigSetting: Sendable, Equatable, Identifiable {
    let id: String
    let label: String
    let value: BotConfigSettingValue
}

struct BotConfigCommand: Sendable, Equatable, Hashable, Identifiable {
    let name: String
    let description: String
    let args: String?
    let options: [String]

    var id: String { name.lowercased() }
}

enum BotConfigCardState: String, Sendable, Equatable {
    case open
    case closed
}

struct BotConfigSnapshot: Sendable, Equatable {
    let seq: Int
    let state: BotConfigCardState
    let title: String
    let notice: String?
    let documents: [BotConfigDocument]
    let routines: [BotConfigRoutine]
    let settings: [BotConfigSetting]
    let commands: [BotConfigCommand]

    init(
        seq: Int,
        state: BotConfigCardState,
        title: String,
        notice: String?,
        documents: [BotConfigDocument],
        routines: [BotConfigRoutine],
        settings: [BotConfigSetting],
        commands: [BotConfigCommand] = []
    ) {
        self.seq = seq
        self.state = state
        self.title = title
        self.notice = notice
        self.documents = documents
        self.routines = routines
        self.settings = settings
        self.commands = commands
    }
}

enum BotConfigPendingAction: Sendable, Equatable {
    case updateDocument(seq: Int, id: String, baseRev: String, content: String)
    case toggleRoutine(seq: Int, id: String, enabled: Bool)
    case runRoutine(seq: Int, id: String)
    case deleteRoutine(seq: Int, id: String)
    case setSettingBool(seq: Int, id: String, value: Bool)
    case setSettingString(seq: Int, id: String, value: String)
    case close(seq: Int)
}

struct BotConfigReducedState: Sendable, Equatable {
    var snapshot: BotConfigSnapshot?
    var pendingAction: BotConfigPendingAction?

    nonisolated static let empty = BotConfigReducedState(snapshot: nil, pendingAction: nil)
}

enum BotConfigReducer {
    nonisolated static let version = 1
    nonisolated static let maxUpdateBytes = 8_192
    nonisolated static let maxDocuments = 8
    nonisolated static let maxRoutines = 12
    nonisolated static let maxSettings = 12
    nonisolated static let maxCommands = 20
    nonisolated static let maxCommandOptions = 16
    nonisolated static let maxDocContentCodePoints = 4_000

    nonisolated static func decodeAndReduce(json: String) -> BotConfigReducedState {
        guard let data = json.data(using: .utf8),
            let array = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return .empty }
        return reduce(array)
    }

    nonisolated static func reduce(_ updates: [Any]) -> BotConfigReducedState {
        var snapshot: BotConfigSnapshot?
        var pendingAction: BotConfigPendingAction?

        for item in updates {
            guard let obj = item as? [String: Any],
                let payload = obj["payload"] as? [String: Any]
            else { continue }
            if let current = snapshot, current.state == .closed { break }

            if payload["action"] is String {
                guard let current = snapshot, current.state == .open, pendingAction == nil else { continue }
                if let valid = validateAction(payload, snapshot: current) {
                    pendingAction = valid
                }
                continue
            }

            guard let candidate = parseSnapshot(payload) else { continue }
            if let current = snapshot, candidate.seq <= current.seq { continue }
            snapshot = candidate
            pendingAction = nil
        }

        return BotConfigReducedState(snapshot: snapshot, pendingAction: pendingAction)
    }

    nonisolated static func parseSnapshot(_ raw: [String: Any]) -> BotConfigSnapshot? {
        guard strictInt(raw["v"]) == version,
            let seq = strictInt(raw["seq"]), seq >= 1,
            let rawState = raw["state"] as? String,
            let state = BotConfigCardState(rawValue: rawState),
            let title = sanitize(raw["title"], min: 1, max: 80, multiline: false)
        else { return nil }

        let notice: String?
        if isAbsent(raw["notice"]) {
            notice = nil
        } else {
            guard let clean = sanitize(raw["notice"], min: 1, max: 200, multiline: false) else { return nil }
            notice = clean
        }

        var documents: [BotConfigDocument] = []
        if !isAbsent(raw["documents"]) {
            guard let arr = raw["documents"] as? [Any], arr.count <= maxDocuments else { return nil }
            var seen: Set<String> = []
            for entry in arr {
                guard let d = entry as? [String: Any],
                    let id = d["id"] as? String, AskReducer.isValidId(id), seen.insert(id).inserted,
                    let name = sanitize(d["name"], min: 1, max: 60, multiline: false),
                    let rev = sanitize(d["rev"], min: 1, max: 32, multiline: false),
                    let content = sanitize(d["content"], min: 0, max: maxDocContentCodePoints, multiline: true)
                else { return nil }
                let editable: Bool
                if isAbsent(d["editable"]) {
                    editable = false
                } else if let b = strictBool(d["editable"]) {
                    editable = b
                } else {
                    return nil
                }
                documents.append(BotConfigDocument(id: id, name: name, rev: rev, editable: editable, content: content))
            }
        }

        var routines: [BotConfigRoutine] = []
        if !isAbsent(raw["routines"]) {
            guard let arr = raw["routines"] as? [Any], arr.count <= maxRoutines else { return nil }
            var seen: Set<String> = []
            for entry in arr {
                guard let r = entry as? [String: Any],
                    let id = r["id"] as? String, AskReducer.isValidId(id), seen.insert(id).inserted,
                    let label = sanitize(r["label"], min: 1, max: 60, multiline: false),
                    let enabled = strictBool(r["enabled"])
                else { return nil }
                let schedule: String?
                if isAbsent(r["schedule"]) {
                    schedule = nil
                } else {
                    guard let s = sanitize(r["schedule"], min: 1, max: 60, multiline: false) else { return nil }
                    schedule = s
                }
                let canRunNow: Bool
                if isAbsent(r["canRunNow"]) {
                    canRunNow = false
                } else if let b = strictBool(r["canRunNow"]) {
                    canRunNow = b
                } else {
                    return nil
                }
                let canDelete: Bool
                if isAbsent(r["canDelete"]) {
                    canDelete = false
                } else if let b = strictBool(r["canDelete"]) {
                    canDelete = b
                } else {
                    return nil
                }
                routines.append(
                    BotConfigRoutine(
                        id: id, label: label, schedule: schedule, enabled: enabled, canRunNow: canRunNow,
                        canDelete: canDelete))
            }
        }

        var settings: [BotConfigSetting] = []
        if !isAbsent(raw["settings"]) {
            guard let arr = raw["settings"] as? [Any], arr.count <= maxSettings else { return nil }
            var seen: Set<String> = []
            for entry in arr {
                guard let s = entry as? [String: Any],
                    let id = s["id"] as? String, AskReducer.isValidId(id), seen.insert(id).inserted,
                    let label = sanitize(s["label"], min: 1, max: 60, multiline: false),
                    let kind = s["kind"] as? String
                else { return nil }
                if kind == "toggle" {
                    guard let val = strictBool(s["value"]), isAbsent(s["options"]) else { return nil }
                    settings.append(BotConfigSetting(id: id, label: label, value: .toggle(val)))
                } else if kind == "select" {
                    guard let rawOpts = s["options"] as? [Any], (2...8).contains(rawOpts.count) else { return nil }
                    var opts: [String] = []
                    var optSet: Set<String> = []
                    for o in rawOpts {
                        guard let clean = sanitize(o, min: 1, max: 40, multiline: false),
                            optSet.insert(clean).inserted
                        else { return nil }
                        opts.append(clean)
                    }
                    guard let val = sanitize(s["value"], min: 1, max: 40, multiline: false), optSet.contains(val) else {
                        return nil
                    }
                    settings.append(BotConfigSetting(id: id, label: label, value: .select(value: val, options: opts)))
                } else {
                    return nil
                }
            }
        }

        var commands: [BotConfigCommand] = []
        if !isAbsent(raw["commands"]) {
            guard let arr = raw["commands"] as? [Any], arr.count <= maxCommands else { return nil }
            var seen: Set<String> = []
            for entry in arr {
                guard let c = entry as? [String: Any],
                    let name = c["name"] as? String, AskReducer.isValidId(name),
                    seen.insert(name.lowercased()).inserted
                else { return nil }

                let description: String
                if isAbsent(c["description"]) {
                    description = ""
                } else {
                    guard let desc = sanitize(c["description"], min: 0, max: 100, multiline: false) else { return nil }
                    description = desc
                }

                let args: String?
                if isAbsent(c["args"]) {
                    args = nil
                } else {
                    guard let cleanedArgs = sanitize(c["args"], min: 1, max: 60, multiline: false) else { return nil }
                    args = cleanedArgs
                }

                var options: [String] = []
                if !isAbsent(c["options"]) {
                    guard let rawOpts = c["options"] as? [Any], rawOpts.count <= maxCommandOptions else { return nil }
                    var optSet: Set<String> = []
                    for o in rawOpts {
                        guard let clean = sanitize(o, min: 1, max: 40, multiline: false),
                            optSet.insert(clean.lowercased()).inserted
                        else { return nil }
                        options.append(clean)
                    }
                }

                commands.append(
                    BotConfigCommand(name: name, description: description, args: args, options: options))
            }
        }

        return BotConfigSnapshot(
            seq: seq,
            state: state,
            title: title,
            notice: notice,
            documents: documents,
            routines: routines,
            settings: settings,
            commands: commands
        )
    }

    nonisolated static func validateAction(_ raw: [String: Any], snapshot: BotConfigSnapshot) -> BotConfigPendingAction? {
        guard snapshot.state == .open,
            strictInt(raw["v"]) == version,
            strictInt(raw["seq"]) == snapshot.seq,
            let action = raw["action"] as? String
        else { return nil }

        if action == "close" {
            return .close(seq: snapshot.seq)
        }
        guard let id = raw["id"] as? String, AskReducer.isValidId(id) else { return nil }

        switch action {
        case "update_document":
            guard let doc = snapshot.documents.first(where: { $0.id == id }), doc.editable,
                let baseRev = sanitize(raw["baseRev"], min: 1, max: 32, multiline: false),
                let content = sanitize(raw["content"], min: 0, max: maxDocContentCodePoints, multiline: true)
            else { return nil }
            return .updateDocument(seq: snapshot.seq, id: id, baseRev: baseRev, content: content)
        case "toggle_routine":
            guard snapshot.routines.contains(where: { $0.id == id }),
                let enabled = strictBool(raw["enabled"])
            else { return nil }
            return .toggleRoutine(seq: snapshot.seq, id: id, enabled: enabled)
        case "run_routine":
            guard let routine = snapshot.routines.first(where: { $0.id == id }), routine.canRunNow else { return nil }
            return .runRoutine(seq: snapshot.seq, id: id)
        case "delete_routine":
            guard let routine = snapshot.routines.first(where: { $0.id == id }), routine.canDelete else { return nil }
            return .deleteRoutine(seq: snapshot.seq, id: id)
        case "set_setting":
            guard let setting = snapshot.settings.first(where: { $0.id == id }) else { return nil }
            switch setting.value {
            case .toggle:
                guard let b = strictBool(raw["value"]) else { return nil }
                return .setSettingBool(seq: snapshot.seq, id: id, value: b)
            case .select(_, let options):
                guard let str = raw["value"] as? String, options.contains(str) else { return nil }
                return .setSettingString(seq: snapshot.seq, id: id, value: str)
            }
        default:
            return nil
        }
    }

    nonisolated static func encodeAction(
        _ action: BotConfigPendingAction, summary: String, snapshot: BotConfigSnapshot
    ) -> String? {
        let actionSeq: Int
        var payload: [String: Any] = ["v": version]
        switch action {
        case .updateDocument(let seq, let id, let baseRev, let content):
            actionSeq = seq
            payload["action"] = "update_document"
            payload["id"] = id
            payload["baseRev"] = baseRev
            payload["content"] = content
        case .toggleRoutine(let seq, let id, let enabled):
            actionSeq = seq
            payload["action"] = "toggle_routine"
            payload["id"] = id
            payload["enabled"] = enabled
        case .runRoutine(let seq, let id):
            actionSeq = seq
            payload["action"] = "run_routine"
            payload["id"] = id
        case .deleteRoutine(let seq, let id):
            actionSeq = seq
            payload["action"] = "delete_routine"
            payload["id"] = id
        case .setSettingBool(let seq, let id, let value):
            actionSeq = seq
            payload["action"] = "set_setting"
            payload["id"] = id
            payload["value"] = value
        case .setSettingString(let seq, let id, let value):
            actionSeq = seq
            payload["action"] = "set_setting"
            payload["id"] = id
            payload["value"] = value
        case .close(let seq):
            actionSeq = seq
            payload["action"] = "close"
        }
        guard actionSeq == snapshot.seq else { return nil }
        payload["seq"] = actionSeq

        guard validateAction(payload, snapshot: snapshot) != nil else { return nil }
        let envelope: [String: Any] = [
            "payload": payload,
            "summary": summary,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope),
            data.count <= maxUpdateBytes,
            let json = String(data: data, encoding: .utf8)
        else { return nil }
        return json
    }

    private nonisolated static func isAbsent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    private nonisolated static func strictInt(_ value: Any?) -> Int? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(),
            num.doubleValue == Double(num.intValue)
        else { return nil }
        return num.intValue
    }

    private nonisolated static func strictBool(_ value: Any?) -> Bool? {
        guard let num = value as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    private nonisolated static func sanitize(_ value: Any?, min: Int, max: Int, multiline: Bool) -> String? {
        guard let str = value as? String else { return nil }
        let normalized =
            multiline ? str.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : str
        var scalars = String.UnicodeScalarView()
        for scalar in normalized.unicodeScalars {
            let v = scalar.value
            if multiline && (v == 0x0A || v == 0x09) {
                scalars.append(scalar)
                continue
            }
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 { continue }
            if v == 0x061C || v == 0x200E || v == 0x200F || (v >= 0x202A && v <= 0x202E)
                || (v >= 0x2066 && v <= 0x2069)
            {
                continue
            }
            scalars.append(scalar)
        }
        let cleaned = multiline ? String(scalars) : String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        let count = cleaned.unicodeScalars.count
        guard count >= min, count <= max else { return nil }
        return cleaned
    }
}
