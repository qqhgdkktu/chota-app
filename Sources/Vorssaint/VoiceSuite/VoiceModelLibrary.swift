import Combine
import CryptoKit
import Foundation

struct VoiceModelSelection: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let filename: String

    static let bundled = VoiceModelSelection(
        id: "handy-computer/gigaam-v3-e2e-rnnt-gguf/gigaam-v3-e2e-rnnt-Q8_0.gguf",
        name: "GigaAM v3 E2E-RNN-T",
        filename: "gigaam-v3-e2e-rnnt-Q8_0.gguf"
    )
}

struct VoiceModel: Decodable, Identifiable, Sendable {
    struct Source: Decodable, Sendable {
        struct HuggingFace: Decodable, Sendable {
            let repoID: String
            let revision: String
            enum CodingKeys: String, CodingKey { case repoID = "repo_id", revision }
        }
        struct Direct: Decodable, Sendable {
            let url: URL
            let sha256: String
        }
        let huggingFace: HuggingFace?
        let direct: Direct?
        enum CodingKeys: String, CodingKey { case huggingFace = "HuggingFace", direct = "Url" }
    }

    let id: String
    let name: String
    let filename: String
    let description: String
    let sizeMB: Int
    let languages: [String]
    let isCustom: Bool
    let isRecommended: Bool
    let source: Source?

    enum CodingKeys: String, CodingKey {
        case id, name, filename, description, source
        case sizeMB = "size_mb", languages = "supported_languages", isCustom = "is_custom", isRecommended = "is_recommended"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        filename = try container.decode(String.self, forKey: .filename)
        description = try container.decode(String.self, forKey: .description)
        sizeMB = try container.decode(Int.self, forKey: .sizeMB)
        languages = try container.decode([String].self, forKey: .languages)
        isCustom = try container.decode(Bool.self, forKey: .isCustom)
        isRecommended = try container.decode(Bool.self, forKey: .isRecommended)
        // The helper uses a unit enum (a JSON string) for a local file.
        source = try? container.decode(Source.self, forKey: .source)
    }

    var selection: VoiceModelSelection { .init(id: id, name: name, filename: filename) }

    var downloadURL: URL? {
        if let source = source?.direct, source.url.scheme == "https" { return source.url }
        guard let source = source?.huggingFace,
              source.repoID.split(separator: "/").count == 2,
              source.repoID.split(separator: "/").allSatisfy({ VoiceModelLibrary.safeComponent(String($0)) }),
              VoiceModelLibrary.safeComponent(source.revision),
              VoiceModelLibrary.safeComponent(filename) else { return nil }
        return URL(string: "https://huggingface.co")?
            .appendingPathComponent(source.repoID)
            .appendingPathComponent("resolve")
            .appendingPathComponent(source.revision)
            .appendingPathComponent(filename)
    }
}

enum VoiceModelLibrary {
    static let folder = VoiceIPC.directory.appendingPathComponent("Speech Models", isDirectory: true)
    private static let key = "deskVoiceSpeechModel"

    static func safeComponent(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\")
            && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static var selected: VoiceModelSelection {
        guard let data = UserDefaults.standard.data(forKey: key),
              let model = try? JSONDecoder().decode(VoiceModelSelection.self, from: data),
              isInstalled(model) else { return .bundled }
        return model
    }

    static func select(_ model: VoiceModelSelection) throws {
        guard isInstalled(model) else { throw VoiceModelError.missing }
        UserDefaults.standard.set(try JSONEncoder().encode(model), forKey: key)
    }

    static func localFile(_ filename: String) -> URL? {
        guard safeComponent(filename) else { return nil }
        let file = folder.appendingPathComponent(filename)
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
            .map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true else { return nil }
        return file
    }

    static func isInstalled(_ model: VoiceModelSelection) -> Bool {
        model.id == VoiceModelSelection.bundled.id || localFile(model.filename) != nil
    }

    static var files: [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return contents.compactMap { localFile($0.lastPathComponent) }
    }

    static func stage(_ source: URL, filename: String, checksum: String?) throws -> URL {
        guard safeComponent(filename) else { throw VoiceModelError.invalidFile }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) > 1024 else { throw VoiceModelError.invalidFile }
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let header = try file.read(upToCount: 4) ?? Data()
        guard [Data("GGUF".utf8), Data("lmgg".utf8), Data("ggml".utf8)].contains(header) else {
            throw VoiceModelError.invalidFile
        }
        if let checksum {
            try file.seek(toOffset: 0)
            var hash = SHA256()
            while let block = try file.read(upToCount: 4 * 1024 * 1024), !block.isEmpty {
                hash.update(data: block)
                try Task.checkCancellation()
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == checksum.lowercased() else {
                throw VoiceModelError.invalidChecksum
            }
        }
        // Keep pending files beside the final library so publishing is an atomic rename.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let staging = folder.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let fileURL = staging.appendingPathComponent(filename)
        do {
            try FileManager.default.copyItem(at: source, to: fileURL)
            return fileURL
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    static func publish(_ staged: URL) throws {
        try FileManager.default.moveItem(at: staged, to: folder.appendingPathComponent(staged.lastPathComponent))
    }
}

enum VoiceModelError: LocalizedError {
    case missing, invalidFile, invalidChecksum, unsupported, network(Int)

    var errorDescription: String? {
        switch self {
        case .missing: VoiceCopy.text("Сначала скачай или импортируй модель.", "Download or import a model first.")
        case .invalidFile: VoiceCopy.text("Нужен файл модели распознавания GGUF или Whisper GGML (.bin).", "Choose a GGUF or Whisper GGML (.bin) speech model.")
        case .invalidChecksum: VoiceCopy.text("Контрольная сумма файла не совпала. Попробуй скачать ещё раз.", "The model checksum didn't match. Try downloading it again.")
        case .unsupported: VoiceCopy.text("Handy не смог загрузить эту модель распознавания.", "Chota couldn't load this speech model.")
        case .network(let status): VoiceCopy.text("Сервер загрузки вернул HTTP \(status).", "The download server returned HTTP \(status).")
        }
    }
}

@MainActor
final class VoiceModels: ObservableObject {
    @Published private(set) var catalog: [VoiceModel] = []
    @Published private(set) var installedNames = Set<String>()
    @Published private(set) var selected = VoiceModelLibrary.selected
    @Published private(set) var transfer: String?
    @Published private(set) var progress: Double?
    @Published private(set) var message: String?
    @Published private(set) var isLoading = false
    private var operation: Task<Void, Never>?

    func refresh() async {
        guard !isLoading, operation == nil else { return }
        let names = Self.readInstalledNames()
        guard catalog.isEmpty || names != installedNames else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await loadCatalog()
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
    }

    private func loadCatalog() async throws {
        catalog = try await VoiceHandyEngine.catalog()
        installedNames = Self.readInstalledNames()
        selected = VoiceModelLibrary.selected
    }

    private static func readInstalledNames() -> Set<String> {
        Set(VoiceModelLibrary.files.map(\.lastPathComponent))
    }

    func isInstalled(_ model: VoiceModel) -> Bool {
        model.id == VoiceModelSelection.bundled.id || installedNames.contains(model.filename)
    }

    func choose(_ model: VoiceModelSelection) {
        do {
            try VoiceModelLibrary.select(model)
            selected = model
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    func download(_ model: VoiceModel) {
        guard !VoiceModelLibrary.isInstalled(model.selection), let url = model.downloadURL else { return }
        perform(title: model.name) { [self] in
            let meter = VoiceModelDownloadProgress { [weak self] fraction in
                Task { @MainActor in
                    guard self?.transfer == model.name else { return }
                    self?.progress = fraction
                }
            }
            let (temporary, response) = try await URLSession.shared.download(from: url, delegate: meter)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                throw VoiceModelError.network((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            guard response.url?.scheme == "https" else { throw URLError(.secureConnectionFailed) }
            let request = Task.detached(priority: .utility) {
                try VoiceModelLibrary.stage(temporary, filename: model.filename, checksum: model.source?.direct?.sha256)
            }
            let staged = try await request.value
            defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
            try Task.checkCancellation()
            try await VoiceHandyEngine.validateImport(staged)
            try Task.checkCancellation()
            try VoiceModelLibrary.publish(staged)
        }
    }

    func importModel(from url: URL) {
        perform(title: url.lastPathComponent) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()
            guard ["gguf", "bin"].contains(ext) else { throw VoiceModelError.invalidFile }
            var name = url.deletingPathExtension().lastPathComponent
            if !VoiceModelLibrary.safeComponent(name) { name = "Speech model" }
            let inventory = self.catalog.isEmpty ? try await VoiceHandyEngine.catalog() : self.catalog
            let reserved = Set(inventory.map { $0.filename.lowercased() } + VoiceModelLibrary.files.map {
                $0.lastPathComponent.lowercased()
            } + [VoiceModelSelection.bundled.filename.lowercased()])
            var candidate = name + "." + ext
            var number = 2
            while reserved.contains(candidate.lowercased()) {
                candidate = name + " " + String(number) + "." + ext
                number += 1
            }
            let filename = candidate
            let request = Task.detached(priority: .utility) {
                try VoiceModelLibrary.stage(url, filename: filename, checksum: nil)
            }
            let staged = try await request.value
            defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
            try Task.checkCancellation()
            try await VoiceHandyEngine.validateImport(staged)
            try Task.checkCancellation()
            try VoiceModelLibrary.publish(staged)
        }
    }

    func importFailed(_ error: Error) { message = error.localizedDescription }
    func cancel() { operation?.cancel() }

    private func perform(title: String, work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil, !isLoading else { return }
        transfer = title
        progress = nil
        message = nil
        operation = Task {
            defer {
                transfer = nil
                progress = nil
                operation = nil
            }
            do {
                try await work()
                try await loadCatalog()
                message = VoiceCopy.text("Модель доступна для выбора.", "Model ready to use.")
            } catch is CancellationError {
                message = VoiceCopy.text("Операция отменена.", "Operation cancelled.")
            } catch let error as URLError where error.code == .cancelled {
                message = VoiceCopy.text("Операция отменена.", "Operation cancelled.")
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private final class VoiceModelDownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    private let update: @Sendable (Double) -> Void

    init(update: @escaping @Sendable (Double) -> Void) { self.update = update }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        update(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }
}
