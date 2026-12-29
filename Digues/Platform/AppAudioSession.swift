import AVFoundation

/// Keeps the app's default `AVAudioSession` in `.ambient` so silent media (such as bot-avatar loops)
/// never interrupts background music from other apps, while foreground audio features opt into `.playback`/`.record`
/// and restore `.ambient` when they finish.
enum AppAudioSession {
    /// Configures the shared audio session as mixable `.ambient` without activating it.
    static func configureAmbient(_ session: AVAudioSession = .sharedInstance()) {
        try? session.setCategory(.ambient, mode: .default)
    }

    /// Switches away from iOS's default `.soloAmbient` without disturbing an active `.playback`/`.record`/call session.
    static func ensureAmbientIfSoloAmbient(_ session: AVAudioSession = .sharedInstance()) {
        guard session.category == .soloAmbient else { return }
        configureAmbient(session)
    }

    /// True while a foreground audio owner currently holds the shared audio session.
    @MainActor static var hasActiveForegroundAudio: Bool {
        VoicePlayback.shared.playing || VoicePlayback.shared.recording || MessageSpeech.shared.usesAppAudioSession
    }

    /// Notifies other apps to resume playback, then restores `.ambient` so the next silent player won't interrupt them.
    /// Skips cleanup when another foreground audio owner is still active.
    @MainActor static func deactivateAndRestoreAmbient(_ session: AVAudioSession = .sharedInstance()) {
        guard !hasActiveForegroundAudio else { return }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        configureAmbient(session)
    }
}
