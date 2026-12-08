import AVFoundation
import Foundation

enum MeetingTrack: String, Codable, CaseIterable, Sendable {
    case microphone = "microphone"
    case system = "system"

    var label: String {
        switch self {
        case .microphone: return VoiceCopy.text("Микрофон", "Microphone")
        case .system: return VoiceCopy.text("Системный звук", "System audio")
        }
    }
}

struct MeetingChunk: Codable, Sendable {
    let file: String
    let track: MeetingTrack
    let startFrame: Int
    let frameCount: Int
    let hasSignal: Bool

    var startSeconds: Double { Double(startFrame) / Double(MeetingTrackWriter.sampleRate) }
    var endSeconds: Double { Double(startFrame + frameCount) / Double(MeetingTrackWriter.sampleRate) }

    static func recover(in directory: URL) throws -> [MeetingChunk] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try files.compactMap { file in
            guard file.pathExtension == "wav" else { return nil }
            let name = file.deletingPathExtension().lastPathComponent.split(separator: "-")
            guard name.count == 2, let track = MeetingTrack(rawValue: String(name[0])),
                  let index = Int(name[1]), index >= 0, index <= Int.max / MeetingTrackWriter.framesPerChunk else {
                return nil
            }
            // Chunks are atomically installed at their final paths and bounded to 20 seconds.
            let data = try Data(contentsOf: file)
            guard data.count > 44, data.count <= 44 + 2 * MeetingTrackWriter.framesPerChunk,
                  (data.count - 44).isMultiple(of: 2), data.starts(with: Data("RIFF".utf8)) else { return nil }
            let audible = data.withUnsafeBytes { bytes in
                stride(from: 44, to: bytes.count, by: 2).contains {
                    abs(Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)))) > 32
                }
            }
            return MeetingChunk(file: file.lastPathComponent, track: track,
                                startFrame: index * MeetingTrackWriter.framesPerChunk,
                                frameCount: (data.count - 44) / 2, hasSignal: audible)
        }
    }
}

struct MeetingTrackResult: Sendable {
    let track: MeetingTrack
    let chunks: [MeetingChunk]
    let warning: String?
}

/// One serial writer per source. Host timestamps place both sources on a common
/// timeline. When a callback has no host time, it continues from its preceding buffer.
/// Memory is bounded to one 20 s block per source plus a capped callback backlog.
final class MeetingTrackWriter: @unchecked Sendable {
    static let sampleRate = 16_000
    static let framesPerChunk = 20 * sampleRate

    private let directory: URL
    private let track: MeetingTrack
    private let epoch: Double
    private let queue: DispatchQueue
    private let pendingSlots = DispatchSemaphore(value: 32)
    private let droppedLock = NSLock()
    private var droppedBuffers = 0

    // Access only on queue.
    private var chunkIndex = 0
    private var values: [Int16] = []
    private var nextFrame = 0
    private var chunks: [MeetingChunk] = []
    private var error: String?
    private var closed = false

    init(directory: URL, track: MeetingTrack, epoch: Double) {
        self.directory = directory
        self.track = track
        self.epoch = epoch
        self.queue = DispatchQueue(label: "VorssaintVoice.MeetingWriter.\(track.rawValue)", qos: .userInitiated)
    }

    func submit(_ samples: [Float], sampleRate: Double, hostTime: UInt64?) {
        guard !samples.isEmpty, sampleRate.isFinite, (8_000...384_000).contains(sampleRate) else { return }
        guard pendingSlots.wait(timeout: .now()) == .success else {
            droppedLock.withLock { droppedBuffers += 1 }
            return
        }
        queue.async {
            defer { self.pendingSlots.signal() }
            guard !self.closed, self.error == nil else { return }
            do {
                try self.append(samples, sampleRate: sampleRate, hostTime: hostTime)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func finish() -> MeetingTrackResult {
        queue.sync {
            if !closed {
                closed = true
                if error == nil {
                    do { try flush() } catch { self.error = error.localizedDescription }
                }
            }
            let dropped = droppedLock.withLock { droppedBuffers }
            var warnings: [String] = []
            if let error { warnings.append(error) }
            if dropped > 0 { warnings.append(VoiceCopy.text("Пропущено аудиобуферов при перегрузке: \(dropped).", "Audio buffers dropped under load: \(dropped).")) }
            return MeetingTrackResult(track: track, chunks: chunks,
                                      warning: warnings.isEmpty ? nil : warnings.joined(separator: " "))
        }
    }

    private func append(_ samples: [Float], sampleRate: Double, hostTime: UInt64?) throws {
        let scale = Double(Self.sampleRate) / sampleRate
        let hostFrame = hostTime.map {
            Int(((AVAudioTime.seconds(forHostTime: $0) - epoch) * Double(Self.sampleRate)).rounded())
        } ?? nextFrame
        // Smooth changes smaller than 2 ms while keeping rank order and all material gaps.
        let start = abs(hostFrame - nextFrame) <= 32 ? nextFrame : hostFrame
        let end = start + Int((Double(samples.count) * scale).rounded())
        var frame = max(start, nextFrame)
        guard end > frame else { return }

        while frame < end {
            let index = frame / Self.framesPerChunk
            if index != chunkIndex {
                try flush()
                chunkIndex = index
            }
            let offset = frame % Self.framesPerChunk
            if values.count < offset {
                values.append(contentsOf: repeatElement(0, count: offset - values.count))
            }

            let segmentEnd = min(end, (index + 1) * Self.framesPerChunk)
            while frame < segmentEnd {
                let inputStart = min(Int(Double(frame - start) / scale), samples.count - 1)
                let inputEnd = min(max(inputStart + 1, Int(Double(frame + 1 - start) / scale)), samples.count)
                // Average each covered interval when downsampling.
                let average = samples[inputStart..<inputEnd].reduce(0, +) / Float(inputEnd - inputStart)
                let clamped = average.isFinite ? min(max(average, -1), 1) : 0
                values.append(Int16(clamped * Float(Int16.max)))
                frame += 1
            }
            if values.count == Self.framesPerChunk { try flush() }
        }
        nextFrame = end
    }

    private func flush() throws {
        guard !values.isEmpty else { return }
        let name = "\(track.rawValue)-\(String(format: "%06d", chunkIndex)).wav"
        try Self.makeWave(samples: values).write(to: directory.appendingPathComponent(name), options: .atomic)
        chunks.append(MeetingChunk(file: name, track: track,
                                   startFrame: chunkIndex * Self.framesPerChunk, frameCount: values.count,
                                   hasSignal: values.contains { abs(Int($0)) > 32 }))
        values.removeAll(keepingCapacity: true)
    }

    static func makeWave(samples: [Int16]) -> Data {
        var wave = Data(capacity: 44 + samples.count * MemoryLayout<Int16>.size)
        let bytes = UInt32(samples.count * MemoryLayout<Int16>.size)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { wave.append(contentsOf: $0) }
        }
        wave.append(contentsOf: "RIFF".utf8)
        append(bytes + 36)
        wave.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))                 // PCM format block length
        append(UInt16(1))                  // PCM
        append(UInt16(1))                  // Mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))     // Bytes per second
        append(UInt16(2))                  // Bytes per frame
        append(UInt16(16))                 // Bits per sample
        wave.append(contentsOf: "data".utf8)
        append(bytes)
        // The supported Arm64 Mac runtime stores Int16 in little endian.
        samples.withUnsafeBytes { wave.append(contentsOf: $0) }
        return wave
    }
}
