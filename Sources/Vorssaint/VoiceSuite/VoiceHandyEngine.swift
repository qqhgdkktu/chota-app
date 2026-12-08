import Foundation

/// Runs the embedded headless Handy build with a private portable directory per job.
enum VoiceHandyEngine {
    private static let modelPath = "hub/models--handy-computer--gigaam-v3-e2e-rnnt-gguf/snapshots/f719d70812344f4d0fb8c11c0887b190501a7465/\(VoiceModelSelection.bundled.filename)"

    private enum EngineError: LocalizedError {
        case missingHelper, missingModel, catalogUnavailable, invalidResponse
        case transcriptionFailed(Int32), conversionFailed(Int32)

        var errorDescription: String? {
            switch self {
            case .missingHelper: VoiceCopy.text("Движок распознавания отсутствует.", "The speech engine is missing.")
            case .missingModel: VoiceCopy.text("Встроенная модель GigaAM отсутствует.", "The included GigaAM model is missing.")
            case .catalogUnavailable: VoiceCopy.text("Не удалось прочитать каталог моделей.", "Couldn't read the model catalog.")
            case .transcriptionFailed(let code): VoiceCopy.text("Не удалось распознать речь (код \(code)).", "Could not transcribe audio (exit \(code)).")
            case .invalidResponse: VoiceCopy.text("Не удалось прочитать результат распознавания.", "Couldn't read the transcription result.")
            case .conversionFailed(let code): VoiceCopy.text("Не удалось обработать запись (код \(code)).", "Could not convert the microphone recording (exit \(code)).")
            }
        }
    }

    private struct Result: Decodable { let text: String }

    static func verifySetup(for model: VoiceModelSelection) throws {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw EngineError.missingHelper }
        _ = try files(for: model)
    }

    static func catalog() async throws -> [VoiceModel] {
        try await catalog(files: VoiceModelLibrary.files)
    }

    private static func catalog(files: [URL]) async throws -> [VoiceModel] {
        let (status, data) = try await runHandy(["--list-models", "--json"], files: files)
        guard status == 0 else { throw EngineError.catalogUnavailable }
        return try JSONDecoder().decode([VoiceModel].self, from: data)
    }

    static func transcribe(_ file: URL, model: VoiceModelSelection) async throws -> String {
        try await transcribe(file, id: model.id, files: files(for: model))
    }

    private static func transcribe(_ file: URL, id: String, files: [URL]) async throws -> String {
        let (code, data) = try await runHandy(["--transcribe-file", file.path, "--model=\(id)", "--json"], files: files)
        guard code == 0 else { throw EngineError.transcriptionFailed(code) }
        guard let result = try? JSONDecoder().decode(Result.self, from: data) else { throw EngineError.invalidResponse }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validateImport(_ staged: URL) async throws {
        guard let model = try await catalog(files: [staged]).first(where: { $0.filename == staged.lastPathComponent }) else {
            throw VoiceModelError.unsupported
        }
        let wave = staged.deletingLastPathComponent().appendingPathComponent("validation.wav")
        // A synthetic 16 kHz, mono, 16-bit PCM second exercises the real model loader without a microphone.
        let header = Data([
            0x52, 0x49, 0x46, 0x46, 0x24, 0x7d, 0, 0, 0x57, 0x41, 0x56, 0x45,
            0x66, 0x6d, 0x74, 0x20, 16, 0, 0, 0, 1, 0, 1, 0, 0x80, 0x3e, 0, 0,
            0, 0x7d, 0, 0, 2, 0, 16, 0, 0x64, 0x61, 0x74, 0x61, 0, 0x7d, 0, 0
        ])
        try (header + Data(count: 32_000)).write(to: wave)
        let diagnostics = wave.deletingLastPathComponent().appendingPathComponent("validation.log")
        let (code, data) = try await runHandy(
            ["--transcribe-file", wave.path, "--model=\(model.id)", "--json"], files: [staged],
            diagnostics: diagnostics
        )
        if code == 0, (try? JSONDecoder().decode(Result.self, from: data)) != nil { return }
        // Some decoders (for example Moonshine Tiny) load correctly but report
        // repeated tokens on silence. That is an inference result, not a model-
        // loading error. The real transcription path still returns that error.
        guard code == 1, let log = try? FileHandle(forReadingFrom: diagnostics) else {
            throw VoiceModelError.unsupported
        }
        defer { try? log.close() }
        let length = try log.seekToEnd()
        try log.seek(toOffset: length > 8192 ? length - 8192 : 0)
        let tail = String(decoding: try log.readToEnd() ?? Data(), as: UTF8.self)
        guard tail.split(separator: "\n").contains(where: {
            $0.hasPrefix("error: transcribe failed:") && $0.contains("output repetition:") && $0.hasSuffix("(status 19)")
        }) else { throw VoiceModelError.unsupported }
    }

    static func convertMicrophoneAudio(_ input: URL, to output: URL) async throws {
        let (code, _) = try await VoiceProcess().run(
            URL(fileURLWithPath: "/usr/bin/afconvert"),
            arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", input.path, output.path]
        )
        guard code == 0 else { throw EngineError.conversionFailed(code) }
    }

    private static var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/handy") }
    private static var bundledCache: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("VoiceModels", isDirectory: true)
    }

    private static func files(for model: VoiceModelSelection) throws -> [URL] {
        if model.id == VoiceModelSelection.bundled.id {
            guard let file = bundledCache?.appendingPathComponent(modelPath),
                  FileManager.default.isReadableFile(atPath: file.path) else { throw EngineError.missingModel }
            return []
        }
        guard let file = VoiceModelLibrary.localFile(model.filename) else { throw VoiceModelError.missing }
        return [file]
    }

    private static func runHandy(_ arguments: [String], files: [URL], diagnostics: URL? = nil) async throws -> (Int32, Data) {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw EngineError.missingHelper }
        let manager = FileManager.default
        let workspace = manager.temporaryDirectory.appendingPathComponent("VorssaintVoiceHandy-\(UUID())")
        let models = workspace.appendingPathComponent("Data/models")
        try manager.createDirectory(at: workspace, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: workspace) }
        let executable = workspace.appendingPathComponent("handy")
        // The CLI resolves portable mode beside its executable. A hard link
        // gives it a private path without copying the signed binary on APFS.
        do { try manager.linkItem(at: helper, to: executable) }
        catch { try manager.copyItem(at: helper, to: executable) }
        try Data("Handy Portable Mode".utf8).write(to: workspace.appendingPathComponent("portable"))
        try manager.createDirectory(at: models, withIntermediateDirectories: true)
        for file in files {
            let path = models.appendingPathComponent(file.lastPathComponent)
            // Use links so repeated inference and catalog reads never duplicate GB-sized model files.
            do { try manager.linkItem(at: file, to: path) }
            catch { try manager.createSymbolicLink(at: path, withDestinationURL: file) }
        }

        var environment = ProcessInfo.processInfo.environment
        environment["HF_HOME"] = bundledCache?.path ?? workspace.appendingPathComponent("empty-cache").path
        environment.removeValue(forKey: "HF_HUB_CACHE")
        environment["HF_HUB_OFFLINE"] = "1"
        let errorOutput: FileHandle
        if let diagnostics {
            try Data().write(to: diagnostics)
            errorOutput = try FileHandle(forWritingTo: diagnostics)
        } else {
            errorOutput = .nullDevice
        }
        defer { if diagnostics != nil { try? errorOutput.close() } }
        return try await VoiceProcess().run(executable, arguments: arguments, environment: environment,
                                            errorOutput: errorOutput)
    }
}

/// Process startup and cancellation use the same lock, so cancellation before
/// launch suppresses the child and cancellation in flight stops it.
private final class VoiceProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var running: Process?
    private var cancelled = false

    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        errorOutput: FileHandle = .nullDevice
    ) async throws -> (Int32, Data) {
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try self.runBlocking(executable, arguments: arguments, environment: environment, errorOutput: errorOutput)
            }.value
        } onCancel: {
            self.cancel()
        }
    }

    private func runBlocking(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]?,
        errorOutput: FileHandle
    ) throws -> (Int32, Data) {
        let output = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = FileHandle.nullDevice

        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try process.run()
            running = process
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try lock.withLock {
            running = nil
            if cancelled { throw CancellationError() }
        }
        return (process.terminationStatus, data)
    }

    private func cancel() {
        lock.withLock {
            cancelled = true
            if let running, running.isRunning { running.terminate() }
        }
    }
}
