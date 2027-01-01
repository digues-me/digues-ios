import Chatmail
import Foundation

/// Text available from core when a message cannot include its sender record.
struct RecoveredMessage: Equatable, Identifiable {
    let id: Int
    let text: String
    let author: String?
    let outgoing: Bool
}

/// One row of the chat history, with the bubble merge rules already applied.
enum HistoryItem: Identifiable, Equatable {
    case day(Date, firstMessageId: Int)
    case service(id: Int, text: String, systemImage: String? = nil)
    case recovered(RecoveredMessage)
    /// "Unread Messages", above the first message the reader hadn't seen when the chat opened.
    case unread
    /// Ephemeral incoming typing indicator bubble at the newest end of the inverted list.
    case typing(reservesAvatarColumn: Bool = false)
    /// Local marker left after a View Once item or ephemeral message disappears from core.
    case disappeared(DisappearedMarkerGroup, key: Int)
    /// `key` is the id the row was first shown with: a sent message keeps its pending row's id, so its cell stays.
    /// `album`: photos and videos sent together, drawn as one mosaic; the row's message is the last one (caption, date).
    /// `burstPosition` / `hidesBurstFooter`: 3-minute grouping and footer hiding for the Modern bubble presentation.
    case message(
        ChatMessage, position: BubbleMergePosition, showsName: Bool, showsAvatar: Bool, groupColumn: Bool, key: Int,
        album: [ChatMessage] = [], burstPosition: BubbleMergePosition = .standalone, hidesBurstFooter: Bool = false)

    var id: String {
        switch self {
        // Core keeps send order, so the same day can appear twice; key by the message that opens the run.
        case .day(_, let firstMessageId): "day-\(firstMessageId)"
        case .service(let id, _, _): "msg-\(id)"
        case .recovered(let message): "msg-\(message.id)"
        case .disappeared(_, let key): "msg-\(key)"
        case .message(_, _, _, _, _, let key, _, _, _): "msg-\(key)"
        case .unread: "unread"
        case .typing: "typing"
        }
    }

    var messageId: Int? {
        switch self {
        case .day, .unread, .typing: nil
        case .service(let id, _, _): id
        case .recovered(let message): message.id
        case .disappeared(let group, _): group.messageId
        case .message(let message, _, _, _, _, _, _, _, _): message.id
        }
    }

    /// Every message the row draws: all of an album, or its one message.
    var messageIds: [Int] {
        if case .message(_, _, _, _, _, _, let album, _, _) = self, !album.isEmpty { return album.map(\.id) }
        if case .disappeared(let group, _) = self { return group.messageIds }
        return messageId.map { [$0] } ?? []
    }

    static func dateLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "Today")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return String(localized: "Yesterday")
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.wide).day())
        }
        return date.formatted(.dateTime.month(.wide).day().year())
    }

    static func build(
        _ messages: [ChatMessage], isGroup: Bool, rowKeys: [Int: Int] = [:], unreadBoundary: Int? = nil,
        liveStatusAnchorIds: Set<Int> = [], liveStatusPeerName: String = "",
        disappearedMarkers: [DisappearedMarker] = [],
        calendar: Calendar = .current
    ) -> [HistoryItem] {
        let liveIds = Set(messages.map(\.id))
        let visibleMarkers = disappearedMarkers.filter { !liveIds.contains($0.messageId) }
        guard !visibleMarkers.isEmpty else {
            return buildMessagesOnly(
                messages, isGroup: isGroup, rowKeys: rowKeys, unreadBoundary: unreadBoundary,
                liveStatusAnchorIds: liveStatusAnchorIds, liveStatusPeerName: liveStatusPeerName,
                calendar: calendar)
        }
        return buildInterleaved(
            messages: messages, markers: visibleMarkers, isGroup: isGroup, rowKeys: rowKeys,
            unreadBoundary: unreadBoundary, liveStatusAnchorIds: liveStatusAnchorIds,
            liveStatusPeerName: liveStatusPeerName, calendar: calendar)
    }

    private static func buildInterleaved(
        messages: [ChatMessage], markers: [DisappearedMarker], isGroup: Bool, rowKeys: [Int: Int],
        unreadBoundary: Int?, liveStatusAnchorIds: Set<Int>, liveStatusPeerName: String,
        calendar: Calendar
    ) -> [HistoryItem] {
        enum Entry {
            case message(ChatMessage)
            case marker(DisappearedMarker)
            var sortTimestamp: Int64 {
                switch self {
                case .message(let m): m.sortTimestamp
                case .marker(let mk): mk.sortTimestamp
                }
            }
            var tieBreakerId: Int {
                switch self {
                case .message(let m): m.id
                case .marker(let mk): mk.messageId
                }
            }
        }

        let sortedMarkers = markers.sorted { ($0.sortTimestamp, $0.messageId) < ($1.sortTimestamp, $1.messageId) }
        var merged: [Entry] = []
        merged.reserveCapacity(messages.count + sortedMarkers.count)
        var mi = 0
        var ki = 0
        while mi < messages.count && ki < sortedMarkers.count {
            let msg = messages[mi]
            let mk = sortedMarkers[ki]
            if (msg.sortTimestamp, msg.id) <= (mk.sortTimestamp, mk.messageId) {
                merged.append(.message(msg))
                mi += 1
            } else {
                merged.append(.marker(mk))
                ki += 1
            }
        }
        while mi < messages.count {
            merged.append(.message(messages[mi]))
            mi += 1
        }
        while ki < sortedMarkers.count {
            merged.append(.marker(sortedMarkers[ki]))
            ki += 1
        }

        var items: [HistoryItem] = []
        var messageRun: [ChatMessage] = []
        var markerRun: [DisappearedMarker] = []
        var lastDay: Date?

        func flushMessages() {
            guard !messageRun.isEmpty else { return }
            if !items.isEmpty, let boundary = unreadBoundary, messageRun.first?.id == boundary {
                items.append(.unread)
            }
            for item in buildMessagesOnly(
                messageRun, isGroup: isGroup, rowKeys: rowKeys, unreadBoundary: unreadBoundary,
                liveStatusAnchorIds: liveStatusAnchorIds, liveStatusPeerName: liveStatusPeerName,
                calendar: calendar)
            {
                if case .day(let day, _) = item {
                    if day == lastDay { continue }
                    lastDay = day
                }
                items.append(item)
            }
            messageRun.removeAll(keepingCapacity: true)
        }

        func flushMarkers() {
            guard !markerRun.isEmpty else { return }
            for group in DisappearedMarkerGroup.groupRuns(markerRun, calendar: calendar) {
                let day = calendar.startOfDay(for: group.sortDate)
                let key = rowKeys[group.first.messageId] ?? group.first.messageId
                if day != lastDay {
                    items.append(.day(day, firstMessageId: key))
                    lastDay = day
                }
                items.append(.disappeared(group, key: key))
            }
            markerRun.removeAll(keepingCapacity: true)
        }

        for entry in merged {
            switch entry {
            case .message(let msg):
                flushMarkers()
                messageRun.append(msg)
            case .marker(let mk):
                flushMessages()
                markerRun.append(mk)
            }
        }
        flushMessages()
        flushMarkers()
        return items
    }

    private static func buildMessagesOnly(
        _ messages: [ChatMessage], isGroup: Bool, rowKeys: [Int: Int], unreadBoundary: Int?,
        liveStatusAnchorIds: Set<Int>, liveStatusPeerName: String,
        calendar: Calendar
    ) -> [HistoryItem] {
        // Runs of photos and videos sent together become one album row.
        var groups: [[ChatMessage]] = []
        for message in messages {
            if let last = groups.last?.last, groups[groups.count - 1].count < maxAlbumCount, message.id != unreadBoundary,
                joinsAlbum(last, message)
            {
                groups[groups.count - 1].append(message)
            } else {
                groups.append([message])
            }
        }
        var items: [HistoryItem] = []
        for (index, group) in groups.enumerated() {
            guard let first = group.first, let message = group.last else { continue }
            let day = first.sortDate
            // Not above the first row: nothing read would show above it.
            let opensUnread = index > 0 && first.id == unreadBoundary
            if opensUnread { items.append(.unread) }
            if index == 0 || groups[index - 1].last.map({ !calendar.isDate($0.sortDate, inSameDayAs: day) }) == true {
                items.append(.day(calendar.startOfDay(for: day), firstMessageId: rowKeys[first.id] ?? first.id))
            }
            if liveStatusAnchorIds.contains(message.id) {
                items.append(
                    .service(
                        id: message.id,
                        text: LivePresence.serviceText(isOutgoing: message.isOutgoing, peerName: liveStatusPeerName),
                        systemImage: "dot.radiowaves.left.and.right"))
                continue
            }
            if message.isInfo && !message.isLiveLocationStart {
                items.append(
                    .service(
                        id: message.id,
                        text: message.text,
                        systemImage: message.systemMessageType == "ChatProtectionEnabled" ? "lock.fill" : nil))
                continue
            }
            let above = index > 0 && !opensUnread && groups[index - 1].last.map { merges($0, first, calendar) } == true
            let below =
                index + 1 < groups.count
                && groups[index + 1].first.map { $0.id != unreadBoundary && merges(message, $0, calendar) } == true
            let burstAbove =
                index > 0 && !opensUnread && groups[index - 1].last.map { burstMerges($0, first, calendar) } == true
            let nextFirst = index + 1 < groups.count ? groups[index + 1].first : nil
            let burstBelow = nextFirst.map { $0.id != unreadBoundary && burstMerges(message, $0, calendar) } == true
            let incomingGroup = isGroup && !message.isOutgoing
            items.append(
                .message(
                    message, position: .from(hasMergedAbove: above, hasMergedBelow: below),
                    showsName: incomingGroup && !above, showsAvatar: incomingGroup && !below,
                    groupColumn: incomingGroup, key: rowKeys[first.id] ?? first.id,
                    album: group.count > 1 ? group : [],
                    burstPosition: .from(hasMergedAbove: burstAbove, hasMergedBelow: burstBelow),
                    hidesBurstFooter: hidesBurstFooter(
                        message: message, nextMessage: nextFirst, burstBelow: burstBelow, calendar: calendar)))
        }
        return items
    }

    static let maxAlbumCount = 10

    /// Sent one after the other by the same sender: core has no albums, and the app sends each picture as its own
    /// message with the caption on the last one, so only the last may carry text and only the first a quote.
    private static func joinsAlbum(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        let kinds = ["Image", "Video"]
        return kinds.contains(a.viewType) && kinds.contains(b.viewType) && !a.isInfo && !b.isInfo
            && a.fromId == b.fromId && a.text.isEmpty && b.quote == nil
            && (a.isForwarded ?? false) == (b.isForwarded ?? false)
            && abs(b.timestamp - a.timestamp) <= albumTimeWindow
    }

    /// Seconds between two pictures of one album.
    private static let albumTimeWindow: Int64 = 10
    /// Seconds between two messages in a Modern burst cluster (3 minutes).
    private static let burstMergeTimeWindow: TimeInterval = 180

    /// Same sender, same day, both regular non-WebXDC messages, and within a 10-minute window.
    private static func merges(_ a: ChatMessage, _ b: ChatMessage, _ calendar: Calendar) -> Bool {
        !a.isInfo && !b.isInfo && a.viewType != "Webxdc" && b.viewType != "Webxdc"
            && a.fromId == b.fromId && calendar.isDate(a.sortDate, inSameDayAs: b.sortDate)
            && abs(b.date.timeIntervalSince(a.date)) < DiguesMetrics.Bubble.mergeTimeWindow
    }

    /// Modern burst clustering: same sender, same day, regular non-WebXDC messages, no reactions on the earlier message, within 3 minutes.
    private static func burstMerges(_ a: ChatMessage, _ b: ChatMessage, _ calendar: Calendar) -> Bool {
        !a.isInfo && !b.isInfo && a.viewType != "Webxdc" && b.viewType != "Webxdc"
            && a.fromId == b.fromId && calendar.isDate(a.sortDate, inSameDayAs: b.sortDate)
            && (a.reactions?.reactions.isEmpty ?? true)
            && abs(b.date.timeIntervalSince(a.date)) < burstMergeTimeWindow
    }

    /// Intentionally ignores delivery state equality with `nextMessage` so `sent -> delivered -> read` never resizes bubbles.
    private static func hidesBurstFooter(
        message: ChatMessage, nextMessage: ChatMessage?, burstBelow: Bool, calendar: Calendar
    ) -> Bool {
        guard burstBelow, let nextMessage else { return false }
        guard !message.isFailed, !nextMessage.isFailed, !(message.isEdited ?? false) else { return false }
        if message.isOutgoing {
            guard message.id >= 0, MessageDeliveryStatus(coreState: message.state) != .sending else { return false }
        }
        let minuteComponents: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        return calendar.dateComponents(minuteComponents, from: message.date)
            == calendar.dateComponents(minuteComponents, from: nextMessage.date)
    }

    /// False when two versions of the same row only differ in non-layout metadata (e.g. delivery checkmarks moving
    /// from sending -> sent -> delivered -> read), so the list can reconfigure the cell without invalidating layout.
    static func needsRelayout(from previous: HistoryItem, to current: HistoryItem) -> Bool {
        switch (previous, current) {
        case let (.message(l, lp, ln, la, lg, _, lm, lsp, lhf), .message(r, rp, rn, ra, rg, _, rm, rsp, rhf)):
            guard lp == rp, ln == rn, la == ra, lg == rg, lm.count == rm.count, lsp == rsp, lhf == rhf else { return true }
            guard sameLayout(l, r) else { return true }
            return zip(lm, rm).contains { !sameLayout($0, $1) }
        case let (.day(l, _), .day(r, _)):
            return l != r
        case let (.service(_, l, li), .service(_, r, ri)):
            return l != r || li != ri
        case let (.disappeared(l, _), .disappeared(r, _)):
            return l != r
        case (.unread, .unread):
            return false
        default:
            return true
        }
    }

    private static func sameLayout(_ l: ChatMessage, _ r: ChatMessage) -> Bool {
        // Failed state (24) can show an error/retry affordance and change row geometry.
        if (l.state == 24) != (r.state == 24) { return false }
        return l.text == r.text && l.viewType == r.viewType && l.file == r.file
            && l.dimensionsWidth == r.dimensionsWidth && l.dimensionsHeight == r.dimensionsHeight
            && l.quote == r.quote && l.reactions == r.reactions && l.isEdited == r.isEdited
            && l.isForwarded == r.isForwarded && l.sender == r.sender && l.isOutgoing == r.isOutgoing
            && l.timestamp == r.timestamp && l.fileName == r.fileName && l.fileBytes == r.fileBytes
            && l.fileMime == r.fileMime && l.overrideSenderName == r.overrideSenderName
            && l.duration == r.duration && l.downloadState == r.downloadState && l.isInfo == r.isInfo
            && l.error == r.error && l.hasLocation == r.hasLocation
            && l.systemMessageType == r.systemMessageType
    }
}

extension ChatMessage {
    /// Messages the full-screen viewer pages through.
    var isViewerMedia: Bool { ["Image", "Gif", "Video"].contains(viewType) && file != nil }
    var date: Date { Date(timeIntervalSince1970: Double(timestamp)) }
    /// Groups messages by day in the order core sorts them.
    var sortDate: Date { Date(timeIntervalSince1970: Double(sortTimestamp)) }
    /// Opens a live location session; drawn as its map bubble, not as a service line.
    var isLiveLocationStart: Bool { systemMessageType == "LocationStreamingEnabled" }
    /// A place sent as a message, or a live location session.
    var isLocation: Bool { isLiveLocationStart || (viewType == "Text" && hasLocation == true) }
}
