import Foundation

struct VoiceSettingsStrings {
    let localRecognition: String
    let recordMeeting: String
    let codex: String
    let faceRecognition: String
    let translator: String
}

extension FeatureStrings {
    static func voiceSettings(_ language: AppLanguage) -> VoiceSettingsStrings {
        if language == .ru {
            return VoiceSettingsStrings(localRecognition: "Локальное распознавание",
                                        recordMeeting: "Запись встречи", codex: "Codex",
                                        faceRecognition: "Распознавание лица", translator: "Переводчик")
        }
        return VoiceSettingsStrings(localRecognition: "Local recognition",
                                    recordMeeting: "Meeting recording", codex: "Codex",
                                    faceRecognition: "Face recognition", translator: "Translator")
    }
}

enum VoiceCopy {
    static func text(_ russian: String, _ english: String, language: AppLanguage? = nil) -> String {
        let preferred = language ?? UserDefaults.standard.string(forKey: DefaultsKey.language)
            .flatMap(AppLanguage.init(rawValue:)) ?? .systemDefault
        return preferred == .ru ? russian : english
    }
}
