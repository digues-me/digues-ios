import QuartzCore
import UIKit

/// Single shared display-link clock for all animated stickers on screen.
/// Batches every `layer.contents` swap into one `CATransaction` per vsync and pauses offscreen or backgrounded players.
@MainActor final class StickerDisplayClock: NSObject {
    static let shared = StickerDisplayClock()

    private final class Entry {
        weak var player: LottieFramesPlayer?
        var visible = true

        init(_ player: LottieFramesPlayer) {
            self.player = player
        }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var link: CADisplayLink?
    private var activeRange: CAFrameRateRange?
    private var appActive = true
    private var isTicking = false
    private var pendingLinkUpdate = false
    private var lastVisibilityCheck: CFTimeInterval = 0
    private var needsVisibilityCheck = false

    var hasActiveLinkForTesting: Bool { link != nil }

    /// Pure target frame rate range for the active players' requested rates.
    nonisolated static func frameRateRange(maxRequestedFPS: Double, anyVisible: Bool = true) -> CAFrameRateRange {
        guard anyVisible else {
            return CAFrameRateRange(minimum: 5, maximum: 10, preferred: 5)
        }
        if maxRequestedFPS > 30 {
            return CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        return CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
    }

    /// Visibility is checked every tick when idling offscreen, immediately when requested (e.g. scroll), or every 100 ms.
    nonisolated static func shouldCheckVisibility(
        elapsedSinceLastCheck: CFTimeInterval, anyVisible: Bool, forced: Bool
    ) -> Bool {
        forced || !anyVisible || elapsedSinceLastCheck >= 0.1
    }

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(handleResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(
            self, selector: #selector(handleBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        // Power and thermal changes are posted on a background queue.
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleEnvironmentChange() }
            }
        }
    }

    @discardableResult
    func register(_ player: LottieFramesPlayer) -> Bool {
        let id = ObjectIdentifier(player)
        let visible = Self.isVisibleOnScreen(player)
        if let entry = entries[id] {
            entry.player = player
            entry.visible = visible
        } else {
            let entry = Entry(player)
            entry.visible = visible
            entries[id] = entry
        }
        if isTicking {
            pendingLinkUpdate = true
        } else {
            updateLink()
        }
        return visible
    }

    func unregister(_ player: LottieFramesPlayer) {
        entries.removeValue(forKey: ObjectIdentifier(player))
        if isTicking {
            pendingLinkUpdate = true
        } else {
            updateLink()
        }
    }

    /// Prompts an immediate visibility pass (e.g. from scroll) so stickers entering the viewport resume on the next vsync.
    func setNeedsVisibilityCheck() {
        needsVisibilityCheck = true
        guard !isTicking, appActive, !entries.isEmpty else { return }
        // When the link is idling at 5 Hz with no visible stickers, wake it immediately on scroll instead of waiting 200 ms.
        let idling = (activeRange?.preferred ?? 60) < 30
        let now = CACurrentMediaTime()
        guard idling, now - lastVisibilityCheck >= 1.0 / 30.0 else { return }
        lastVisibilityCheck = now
        needsVisibilityCheck = false
        var changed = false
        for entry in Array(entries.values) {
            guard let player = entry.player else {
                changed = true
                continue
            }
            let nowVisible = Self.isVisibleOnScreen(player)
            if nowVisible != entry.visible {
                entry.visible = nowVisible
                changed = true
                if nowVisible {
                    player.resumeFromOffscreen(at: now)
                } else {
                    player.pauseForOffscreen(at: now)
                }
            }
        }
        if changed { updateLink() }
    }

    @objc private func handleResignActive() {
        appActive = false
        stopLink()
    }

    @objc private func handleBecomeActive() {
        appActive = true
        updateLink()
    }

    private func handleEnvironmentChange() {
        for entry in entries.values {
            entry.player?.refreshPowerTier()
        }
        if isTicking {
            pendingLinkUpdate = true
        } else {
            updateLink()
        }
    }

    private func updateLink() {
        pruneDead()
        guard appActive, !entries.isEmpty else {
            stopLink()
            return
        }
        var maxFPS: Double = 30
        var anyVisible = false
        for entry in entries.values {
            guard entry.visible, let player = entry.player else { continue }
            anyVisible = true
            maxFPS = max(maxFPS, player.targetFPS)
        }
        let range = Self.frameRateRange(maxRequestedFPS: maxFPS, anyVisible: anyVisible)
        if let link {
            if activeRange != range {
                link.preferredFrameRateRange = range
                activeRange = range
            }
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = range
        link.add(to: .main, forMode: .common)
        self.link = link
        activeRange = range
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        activeRange = nil
    }

    private func pruneDead() {
        entries = entries.filter { $0.value.player != nil }
    }

    @objc private func tick(_ link: CADisplayLink) {
        step(at: link.targetTimestamp)
    }

    func step(at timestamp: CFTimeInterval) {
        let anyCurrentlyVisible = entries.values.contains { $0.visible && $0.player != nil }
        let checkVisibility = Self.shouldCheckVisibility(
            elapsedSinceLastCheck: timestamp - lastVisibilityCheck,
            anyVisible: anyCurrentlyVisible,
            forced: needsVisibilityCheck)
        if checkVisibility {
            lastVisibilityCheck = timestamp
            needsVisibilityCheck = false
        }

        var needsLinkUpdate = false
        isTicking = true
        pendingLinkUpdate = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in Array(entries.values) {
            guard let player = entry.player else {
                needsLinkUpdate = true
                continue
            }
            if checkVisibility {
                let nowVisible = Self.isVisibleOnScreen(player)
                if nowVisible != entry.visible {
                    entry.visible = nowVisible
                    needsLinkUpdate = true
                    if nowVisible {
                        player.resumeFromOffscreen(at: timestamp)
                    } else {
                        player.pauseForOffscreen(at: timestamp)
                    }
                }
            }
            guard entry.visible else { continue }
            player.present(at: timestamp)
        }
        CATransaction.commit()

        isTicking = false
        if needsLinkUpdate || pendingLinkUpdate {
            pendingLinkUpdate = false
            updateLink()
        }
    }

    private static func isVisibleOnScreen(_ view: UIView) -> Bool {
        guard let window = view.window, !view.isHidden, view.alpha > 0.01, !view.bounds.isEmpty else { return false }
        var visibleRect = view.convert(view.bounds, to: window).intersection(window.bounds)
        guard !visibleRect.isNull, !visibleRect.isEmpty else { return false }
        var current = view.superview
        while let ancestor = current, ancestor !== window {
            if ancestor.isHidden || ancestor.alpha <= 0.01 { return false }
            if ancestor.clipsToBounds {
                let clipRect = ancestor.convert(ancestor.bounds, to: window)
                visibleRect = visibleRect.intersection(clipRect)
                if visibleRect.isNull || visibleRect.isEmpty { return false }
            }
            current = ancestor.superview
        }
        return true
    }
}
