import Foundation

struct VoiceCommand: Codable {
    enum Action: String, Codable {
        case start, stop, status
    }

    let action: Action
    let title: String?
    let createdAt: Date
}

struct VoiceCommandReply: Codable {
    let status: String
    let isRecording: Bool
    let isProcessing: Bool
}

enum VoiceIPC {
    static let directory: URL = {
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let current = support.appendingPathComponent("Chota", isDirectory: true)
        let legacy = support.appendingPathComponent("Vorssaint Voice", isDirectory: true)
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        return current
    }()
    static let requests = directory.appendingPathComponent("Requests", isDirectory: true)
    static let replies = directory.appendingPathComponent("Replies", isDirectory: true)
    static let meetings = directory.appendingPathComponent("Meetings", isDirectory: true)

    static func prepare() throws {
        for folder in [directory, requests, replies] {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }

    static func requestURL(_ id: UUID) -> URL {
        requests.appendingPathComponent(id.uuidString + ".json")
    }

    static func replyURL(_ id: UUID) -> URL {
        replies.appendingPathComponent(id.uuidString + ".json")
    }

    static func put<T: Encodable>(_ value: T, at url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    static func get<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
