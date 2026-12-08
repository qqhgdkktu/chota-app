import AppKit
import Combine

@MainActor
final class VoiceTranslator: ObservableObject {
    static let shared = VoiceTranslator()

    @Published var source = "ru"
    @Published var target = "en"
    @Published var input = ""
    @Published private(set) var result = ""
    @Published private(set) var status: String?
    @Published private(set) var busy = false
    private var request: UUID?

    static func languageName(_ code: String, in locale: Locale = Locale(identifier: "ru")) -> String {
        locale.localizedString(forIdentifier: code) ?? locale.localizedString(forLanguageCode: code) ?? code
    }

    func begin() -> UUID? {
        guard !busy else { return nil }
        let id = UUID()
        request = id
        busy = true
        status = nil
        return id
    }

    func finish(_ id: UUID, text: String? = nil, status: String? = nil) {
        guard request == id else { return }
        request = nil
        busy = false
        if let text { result = text }
        self.status = status
    }

    func clearResult() {
        result = ""
        if !busy { status = nil }
    }

    func copy() {
        guard !result.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(result, forType: .string) { status = VoiceCopy.text("Перевод скопирован.", "Translation copied.") }
    }
}
