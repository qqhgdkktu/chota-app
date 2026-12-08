import SwiftUI
import Translation

struct VoiceTranslationView: View {
    var compact = false

    var body: some View {
        if #available(macOS 15.0, *) {
            LocalTranslationForm(compact: compact)
        } else {
            Text(VoiceCopy.text("Для локального перевода нужна macOS 15 или новее.", "Offline translation requires macOS 15 or later."))
                .foregroundStyle(.secondary)
        }
    }
}

@available(macOS 15.0, *)
private struct LocalTranslationForm: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var translator = VoiceTranslator.shared
    @State private var languages: [String] = []
    @State private var nativeConfig: TranslationSession.Configuration?
    @State private var nativeJob: NativeJob?
    @State private var availability: LanguageAvailability.Status?
    var compact: Bool

    private struct NativeJob {
        let id: UUID
        let text: String?
    }

    private struct LanguagePair: Equatable {
        let source: String
        let target: String
    }

    private var pair: LanguagePair { .init(source: translator.source, target: translator.target) }
    private var isTranslateDisabled: Bool {
        translator.busy || availability == .unsupported || languages.isEmpty
            || pair.source == pair.target || translator.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if compact {
                ScrollView { form.padding(2) }
            } else {
                form
            }
        }
        .translationTask(nativeConfig) { session in
            guard let job = nativeJob else { return }
            do {
                if let text = job.text {
                    let result = try await session.translate(text)
                    availability = .installed
                    translator.finish(job.id, text: result.targetText)
                } else {
                    try await session.prepareTranslation()
                    availability = .installed
                    translator.finish(job.id, status: VoiceCopy.text("Языковые модели скачаны.", "Language packs downloaded."))
                }
            } catch is CancellationError {
                translator.finish(job.id)
            } catch {
                translator.finish(job.id, status: error.localizedDescription)
            }
        }
        .task {
            languages = await Self.appleLanguageIDs()
            updatePair()
        }
        .task(id: pair) {
            let selectedPair = pair
            availability = nil
            let status = await Self.available(selectedPair)
            if !Task.isCancelled && pair == selectedPair { availability = status }
        }
        .onChange(of: translator.input) { _, _ in translator.clearResult() }
        .onChange(of: pair) { _, _ in translator.clearResult() }
        .onDisappear {
            if let job = nativeJob { translator.finish(job.id) }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            if !languages.isEmpty {
                HStack(spacing: 6) {
                    languagePicker(VoiceCopy.text("Исходный язык", "Source language"), selection: $translator.source)
                    Button {
                        let source = translator.source
                        translator.source = translator.target
                        translator.target = source
                    } label: { Image(systemName: "arrow.left.arrow.right") }
                    .help(VoiceCopy.text("Поменять языки местами", "Swap languages"))
                    .accessibilityLabel(VoiceCopy.text("Поменять языки местами", "Swap languages"))
                    .disabled(translator.busy)
                    languagePicker(VoiceCopy.text("Язык перевода", "Target language"), selection: $translator.target)
                }
            }

            HStack {
                switch availability {
                case .installed:
                    Label(VoiceCopy.text("Языки загружены", "Languages downloaded"), systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                case .supported:
                    Button(VoiceCopy.text("Скачать языки", "Download languages")) { request(text: nil) }.disabled(translator.busy)
                case .unsupported:
                    Text(VoiceCopy.text("Эта пара языков недоступна.", "This language pair isn't supported.")).foregroundStyle(.secondary)
                case nil:
                    ProgressView().controlSize(.small)
                @unknown default:
                    EmptyView()
                }
                Spacer()
            }
            .font(.caption)

            TextEditor(text: $translator.input)
                .font(.system(size: compact ? 12 : 14))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: compact ? 55 : 114)
                .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    if translator.input.isEmpty {
                        Text(VoiceCopy.text("Введи или вставь текст", "Type or paste text"))
                            .font(.system(size: compact ? 12 : 14))
                            .foregroundStyle(.secondary)
                            .padding(9)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(VoiceCopy.text("Текст для перевода", "Text to translate"))
                .disabled(translator.busy)

            HStack {
                Button(VoiceCopy.text("Перевести", "Translate")) {
                    request(text: translator.input.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTranslateDisabled)
                if translator.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(VoiceCopy.text("Скопировать", "Copy")) { translator.copy() }.disabled(translator.result.isEmpty || translator.busy)
            }

            if !translator.result.isEmpty {
                Text(translator.result)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
            }
            if let status = translator.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .controlSize(compact ? .small : .regular)
    }

    private func languagePicker(_ title: String, selection: Binding<String>) -> some View {
        let locale = Locale(identifier: l10n.language == .ru ? "ru" : "en")
        let labels = languages.map { (id: $0, name: VoiceTranslator.languageName($0, in: locale)) }
        return Picker(title, selection: selection) {
            ForEach(labels.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                    id: \.id) { language in
                Text(language.name).tag(language.id)
            }
        }
        .labelsHidden()
        .accessibilityLabel(title)
        .disabled(translator.busy)
    }

    nonisolated private static func appleLanguageIDs() async -> [String] {
        let available = await LanguageAvailability().supportedLanguages
        return Array(Set(available.map(\.minimalIdentifier))).sorted()
    }

    nonisolated private static func available(_ pair: LanguagePair) async -> LanguageAvailability.Status {
        let source = Locale.Language(identifier: pair.source)
        let target = Locale.Language(identifier: pair.target)
        if #available(macOS 26.4, *) {
            return await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: target)
        }
        return await LanguageAvailability().status(from: source, to: target)
    }

    private func updatePair() {
        guard let first = languages.first else { return }
        if !languages.contains(translator.source) {
            translator.source = languages.contains("ru") ? "ru" : first
        }
        if !languages.contains(translator.target) || translator.target == translator.source {
            translator.target = languages.first { $0 == "en" && $0 != translator.source }
                ?? languages.first { $0 != translator.source } ?? first
        }
    }

    private func request(text: String?) {
        guard !languages.isEmpty, translator.source != translator.target,
              let id = translator.begin() else { return }
        nativeJob = NativeJob(id: id, text: text)
        let source = Locale.Language(identifier: translator.source)
        let target = Locale.Language(identifier: translator.target)
        if nativeConfig?.source == source, nativeConfig?.target == target {
            nativeConfig?.invalidate()
        } else if #available(macOS 26.4, *) {
            nativeConfig = .init(source: source, target: target, preferredStrategy: .lowLatency)
        } else {
            nativeConfig = .init(source: source, target: target)
        }
    }
}
