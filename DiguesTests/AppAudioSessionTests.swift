import AVFoundation
import Testing

@testable import Digues

@Suite(.serialized)
@MainActor
struct AppAudioSessionTests {
    @Test func configureAmbientSetsAmbientCategory() throws {
        let session = AVAudioSession.sharedInstance()
        defer { AppAudioSession.configureAmbient(session) }
        try session.setCategory(.soloAmbient, mode: .default)

        AppAudioSession.configureAmbient(session)

        #expect(session.category == .ambient)
    }

    @Test func ensureAmbientIfSoloAmbientSwitchesOnlyFromSoloAmbient() throws {
        let session = AVAudioSession.sharedInstance()
        defer { AppAudioSession.configureAmbient(session) }

        try session.setCategory(.soloAmbient, mode: .default)
        AppAudioSession.ensureAmbientIfSoloAmbient(session)
        #expect(session.category == .ambient)

        try session.setCategory(.playback, mode: .spokenAudio)
        AppAudioSession.ensureAmbientIfSoloAmbient(session)
        #expect(session.category == .playback)
    }

    @Test func deactivateAndRestoreAmbientRestoresAmbientAfterPlayback() throws {
        let session = AVAudioSession.sharedInstance()
        defer { AppAudioSession.configureAmbient(session) }

        try session.setCategory(.playback, mode: .default)
        AppAudioSession.deactivateAndRestoreAmbient(session)

        #expect(session.category == .ambient)
    }

    @Test func deactivateAndRestoreAmbientSkipsWhileRecording() throws {
        let session = AVAudioSession.sharedInstance()
        defer {
            VoicePlayback.shared.endRecording()
            AppAudioSession.configureAmbient(session)
        }

        VoicePlayback.shared.beginRecording()
        try session.setCategory(.record, mode: .default)
        AppAudioSession.deactivateAndRestoreAmbient(session)

        #expect(session.category == .record)
    }

    @Test func videoPlaybackPauseRespectsDeactivateFlag() throws {
        let session = AVAudioSession.sharedInstance()
        defer { AppAudioSession.configureAmbient(session) }

        let playback = VideoPlayback(url: URL(fileURLWithPath: "/dev/null"), durationMs: 1000)
        playback.play()
        #expect(session.category == .playback)

        playback.pause(deactivateAudioSession: false)
        #expect(session.category == .playback)

        playback.play()
        playback.pause(deactivateAudioSession: true)
        #expect(session.category == .ambient)
    }

    @Test func configureSilentPlayerMutesAndDisablesExternalPlayback() {
        let player = AVQueuePlayer()
        BotAvatarPlaybackPolicy.configureSilentPlayer(player)

        #expect(player.isMuted)
        #expect(player.volume == 0)
        #expect(!player.preventsDisplaySleepDuringVideoPlayback)
        #expect(!player.allowsExternalPlayback)
        #expect(player.audiovisualBackgroundPlaybackPolicy == .pauses)
        #expect(player.actionAtItemEnd == .none)
    }
}
