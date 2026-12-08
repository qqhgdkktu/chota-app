import AVFoundation
import Combine
import Foundation

@MainActor
final class VoiceMeetings: ObservableObject {
    @Published private(set) var status = VoiceCopy.text("Готово к записи встречи", "Ready to record a meeting")
    @Published private(set) var isRecording = false
    @Published private(set) var isProcessing = false

    nonisolated static var storageDirectory: URL {
        VoiceIPC.meetings
    }

    private var capture: MeetingAudioCapture?
    private var meeting: MeetingManifest?
    private var starting = false

    func start(title: String? = nil) async {
        guard !isRecording, !isProcessing, !starting else { return }
        starting = true
        defer { starting = false }
        status = VoiceCopy.text("Подготовка записи…", "Preparing recording…")

        do {
            try await ensureMicrophoneAccess()
            let suppliedTitle = title?.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let manifest = MeetingManifest(
                id: UUID(), title: suppliedTitle.isEmpty ? VoiceCopy.text("Встреча", "Meeting") : String(suppliedTitle.prefix(160)),
                startedAt: .now, state: .recording
            )
            try Self.prepareDirectory(for: manifest)
            try manifest.save()
            let recorder = MeetingAudioCapture(directory: manifest.directory)
            do {
                try recorder.start { [weak self] in
                    Task { @MainActor in
                        guard self?.meeting?.id == manifest.id else { return }
                        await self?.finish(warning: VoiceCopy.text("Вход или выход аудио изменился. Запись сохранена до смены устройства.", "The audio input or output changed. The recording was saved up to that point."))
                    }
                }
            } catch {
                var failed = manifest
                failed.stoppedAt = .now
                failed.state = .failed
                failed.error = error.localizedDescription
                try failed.save()
                throw error
            }
            capture = recorder
            meeting = manifest
            isRecording = true
            status = VoiceCopy.text("Идёт запись встречи", "Recording meeting")
        } catch {
            status = error.localizedDescription
        }
    }

    func stop() async {
        await finish()
    }

    func retryLatest() async {
        guard !isRecording, !isProcessing, !starting else { return }
        do {
            let folders = try FileManager.default.contentsOfDirectory(at: Self.storageDirectory,
                                                                     includingPropertiesForKeys: nil)
            let candidates = folders.compactMap { try? MeetingManifest.load(from: $0) }
                .filter { $0.state != .ready }
                .sorted { $0.startedAt > $1.startedAt }
            for var manifest in candidates {
                guard let chunks = try? MeetingChunk.recover(in: manifest.directory), !chunks.isEmpty else { continue }
                if manifest.state == .recording {
                    manifest.warnings.append(VoiceCopy.text("Встреча восстановлена из сохранённых частей незавершённой записи.", "Recovered the meeting from saved audio segments."))
                }
                manifest.chunks = Self.sorted(chunks)
                manifest.state = .captured
                manifest.error = nil
                try manifest.save()
                enqueueTranscript(for: manifest)
                return
            }
            status = VoiceCopy.text("Нет встреч с записью для повторной расшифровки.", "There are no recordings to retry.")
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            status = VoiceCopy.text("Нет сохранённых встреч.", "No recordings yet.")
        } catch {
            status = error.localizedDescription
        }
    }

    private func finish(warning: String? = nil) async {
        guard let capture, var manifest = meeting, isRecording else { return }
        isRecording = false
        isProcessing = true
        status = VoiceCopy.text("Сохранение записи…", "Saving recording…")
        self.capture = nil
        meeting = nil

        manifest.stoppedAt = .now
        if let warning { manifest.warnings.append(warning) }
        let tracks = await capture.stop()
        manifest.chunks = Self.sorted(tracks.flatMap(\.chunks))
        for track in tracks {
            if let warning = track.warning {
                manifest.warnings.append("\(track.track.label): \(warning)")
            }
        }
        let audibleSystem = manifest.chunks.contains { $0.track == .system && $0.hasSignal }
        if !audibleSystem {
            manifest.warnings.append(VoiceCopy.text("На дорожке системного звука тишина. Если в звонке говорили собеседники, проверь разрешение на запись системного звука.", "The system track is silent. If others spoke on the call, check system audio recording permission."))
        }
        do {
            guard !manifest.chunks.isEmpty else { throw MeetingCaptureError.noAudio }
            manifest.state = .captured
            try manifest.save()
            enqueueTranscript(for: manifest)
        } catch {
            manifest.error = error.localizedDescription
            manifest.state = .failed
            try? manifest.save()
            status = error.localizedDescription
            isProcessing = false
        }
    }

    private func enqueueTranscript(for manifest: MeetingManifest) {
        isProcessing = true
        status = VoiceCopy.text("Локальная расшифровка встречи…", "Transcribing the meeting on your Mac…")
        Task { await process(manifest) }
    }

    private func process(_ recorded: MeetingManifest) async {
        defer { isProcessing = false }
        var manifest = recorded
        do {
            manifest.state = .transcribing
            try manifest.save()
            let audible = manifest.chunks.filter(\.hasSignal)
            let model = VoiceModelLibrary.selected
            var paragraphs: [String] = [
                "# \(manifest.title)",
                VoiceCopy.text("Начало: \(manifest.startedAt.formatted(date: .abbreviated, time: .shortened))", "Started: \(manifest.startedAt.formatted(date: .abbreviated, time: .shortened))"),
                VoiceCopy.text("Подписи обозначают источник звука. Время указано для записанного фрагмента.", "Labels identify the audio track. Times refer to the recorded segment.")
            ]
            if !manifest.warnings.isEmpty {
                paragraphs.append(manifest.warnings.map { "> \($0)" }.joined(separator: "\n"))
            }

            var count = 0
            var failures = 0
            for (index, chunk) in audible.enumerated() {
                status = VoiceCopy.text("Расшифровка части \(index + 1) из \(audible.count)…", "Transcribing part \(index + 1) of \(audible.count)…")
                let heading = "**\(Self.timestamp(chunk.startSeconds))–\(Self.timestamp(chunk.endSeconds)) · \(chunk.track.label)**"
                do {
                    let file = manifest.directory.appendingPathComponent(chunk.file)
                    let text = try await VoiceHandyEngine.transcribe(file, model: model).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        count += 1
                        let quote = text.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
                        paragraphs.append("\(heading)\n\n\(quote)")
                    }
                } catch {
                    failures += 1
                    paragraphs.append(VoiceCopy.text("\(heading)\n\n> Расшифровка этой части не удалась.", "\(heading)\n\n> Transcription failed for this segment."))
                    if manifest.error == nil { manifest.error = error.localizedDescription }
                }
            }
            if failures == 0 && count == 0 {
                paragraphs.append(VoiceCopy.text("Речь не распознана.", "No speech was recognized."))
            }
            let transcript = manifest.directory.appendingPathComponent("transcript.md")
            try (paragraphs.joined(separator: "\n\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
            manifest.state = failures == 0 ? .ready : .failed
            try manifest.save()
            if let error = manifest.error {
                status = VoiceCopy.text("Запись сохранена. \(error)", "Recording saved. \(error)")
            } else if manifest.warnings.isEmpty {
                status = VoiceCopy.text("Расшифровка встречи готова", "Meeting transcript ready")
            } else {
                status = VoiceCopy.text("Расшифровка сохранена с предупреждением", "Transcript saved with warnings")
            }
        } catch {
            manifest.state = .failed
            manifest.error = error.localizedDescription
            try? manifest.save()
            status = VoiceCopy.text("Запись сохранена. \(error.localizedDescription)", "Recording saved. \(error.localizedDescription)")
        }
    }

    private func ensureMicrophoneAccess() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) { return }
            throw MeetingCaptureError.microphoneDenied
        default:
            throw MeetingCaptureError.microphoneDenied
        }
    }

    private static func prepareDirectory(for manifest: MeetingManifest) throws {
        let manager = FileManager.default
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try manager.createDirectory(at: VoiceIPC.directory, withIntermediateDirectories: true, attributes: permissions)
        try manager.createDirectory(at: storageDirectory, withIntermediateDirectories: true, attributes: permissions)
        try manager.createDirectory(at: manifest.directory, withIntermediateDirectories: false, attributes: permissions)
    }

    private static func sorted(_ chunks: [MeetingChunk]) -> [MeetingChunk] {
        chunks.sorted { ($0.startFrame, $0.track.rawValue) < ($1.startFrame, $1.track.rawValue) }
    }

    private static func timestamp(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}

private struct MeetingManifest: Codable {
    enum State: String, Codable {
        case recording, captured, transcribing, ready, failed
    }

    let id: UUID
    let title: String
    let startedAt: Date
    var state: State
    var stoppedAt: Date?
    var error: String?
    var warnings: [String] = []
    var chunks: [MeetingChunk] = []

    var directory: URL {
        VoiceMeetings.storageDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: directory.appendingPathComponent("meeting.json"), options: .atomic)
    }

    static func load(from directory: URL) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent("meeting.json")))
    }
}
