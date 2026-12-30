import AVFAudio
import CryptoKit
import Foundation
import Synchronization

struct VoiceEnvelope: Codable, Sendable {
    let peaks: [Float]
    let duration: Double
}

/// Core's blob paths are immutable. Deduplicate in-flight decodes per URL while running PCM decoding off-actor
/// in parallel and persisting computed envelopes in `Caches/VoiceWaveforms` across launches.
actor VoiceWaveforms {
    static let shared = VoiceWaveforms()
    /// Readable without awaiting, so a bubble whose file was decoded before shows its duration and waveform
    /// in its first frame instead of 0:00 and a dotted line.
    private static let cache = Mutex<[URL: VoiceEnvelope]>([:])
    private static let diskDirectory = URL.cachesDirectory.appending(path: "VoiceWaveforms", directoryHint: .isDirectory)
    private var insertionOrder: [URL] = []
    private var inFlight: [URL: Task<VoiceEnvelope, Error>] = [:]

    nonisolated static func cached(_ url: URL) -> VoiceEnvelope? { cache.withLock { $0[url] } }

    /// A made-up waveform for a message with no audio behind it (the appearance preview).
    nonisolated static func seed(_ envelope: VoiceEnvelope, for url: URL) { cache.withLock { $0[url] = envelope } }

    func envelope(_ url: URL) async throws -> VoiceEnvelope {
        if let existing = Self.cached(url) { return existing }
        if let running = inFlight[url] { return try await running.value }
        let task = Task { try await Self.loadOrDecode(url) }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let result = try await task.value
        let evicted = insertionOrder.count == 256 ? insertionOrder.removeFirst() : nil
        Self.cache.withLock { cache in
            if let evicted { cache.removeValue(forKey: evicted) }
            cache[url] = result
        }
        insertionOrder.append(url)
        return result
    }

    @concurrent private nonisolated static func loadOrDecode(_ url: URL) async throws -> VoiceEnvelope {
        let cacheFile = diskCacheURL(for: url)
        if let cacheFile, let data = try? Data(contentsOf: cacheFile),
            let decoded = try? JSONDecoder().decode(VoiceEnvelope.self, from: data),
            decoded.peaks.count == 128, decoded.duration > 0
        {
            return decoded
        }
        let result = try decodePCM(url)
        if let cacheFile, let encoded = try? JSONEncoder().encode(result) {
            try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
            try? encoded.write(to: cacheFile, options: .atomic)
        }
        return result
    }

    private nonisolated static func diskCacheURL(for url: URL) -> URL? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
            let size = values.fileSize
        else { return nil }
        let mtime = Int64(values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let digest = SHA256.hash(data: Data("\(url.path)|\(size)|\(mtime)".utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appending(path: "\(name).json")
    }

    private nonisolated static func decodePCM(_ url: URL) throws -> VoiceEnvelope {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let frames = file.length
        guard frames > 0, format.sampleRate > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var peaks = Array(repeating: Float.zero, count: 128)
        var offset: Int64 = 0
        while offset < frames {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for i in 0..<Int(buffer.frameLength) {
                let bin = min(127, Int((offset + Int64(i)) * 128 / frames))
                for channel in 0..<Int(format.channelCount) {
                    peaks[bin] = max(peaks[bin], abs(channels[channel][i]))
                }
            }
            offset += Int64(buffer.frameLength)
        }
        let scale = max(0.001, peaks.sorted()[121])
        return VoiceEnvelope(peaks: peaks.map { min(1, $0 / scale) }, duration: Double(frames) / format.sampleRate)
    }
}
