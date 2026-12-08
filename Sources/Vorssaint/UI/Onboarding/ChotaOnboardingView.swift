#if VORSSAINT_VOICE
import SwiftUI

struct ChotaOnboardingView: View {
    static let completionKey = "chotaOnboardingCompleted"

    @ObservedObject private var l10n = L10n.shared
    @ObservedObject var dictation: VoiceDictation
    @ObservedObject private var shortcuts = VoiceSuiteController.shared
    let finish: (SettingsPage?) -> Void

    @State private var page: Page = .welcome
    @State private var sampleID: UUID?

    private enum Page: Int, CaseIterable {
        case welcome, dictation, tools
    }

    private func tr(_ ru: String, _ en: String) -> String { l10n.language == .ru ? ru : en }
    private var runningSample: Bool { sampleID != nil && dictation.isPreview }
    private var hasSample: Bool {
        guard let sampleID else { return false }
        return sampleID == dictation.previewID
    }
    private var sampleText: String? { hasSample ? dictation.previewText : nil }
    private var sampleStatus: String? { hasSample ? dictation.status : nil }
    private var guideLanguage: Binding<AppLanguage> {
        Binding(get: { l10n.language == .ru ? .ru : .enUS },
                set: { l10n.language = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Chota", systemImage: "waveform")
                    .font(.headline.weight(.semibold))
                Spacer()
                Picker(tr("Язык", "Language"), selection: guideLanguage) {
                    Text("Русский").tag(AppLanguage.ru)
                    Text("English").tag(AppLanguage.enUS)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(tr("Язык", "Language"))
                .frame(width: 174)
            }
            .padding(.bottom, 20)

            HStack(alignment: .top, spacing: 26) {
                overview
                    .frame(width: 212)
                VStack(alignment: .leading, spacing: 11) {
                    switch page {
                    case .welcome: welcome
                    case .dictation: tryDictation
                    case .tools: tools
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 284)

            Divider().padding(.top, 16).padding(.bottom, 13)
            HStack(spacing: 10) {
                Button(tr("Закрыть", "Close")) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if page != .welcome {
                    Button(tr("Назад", "Back")) { move(to: Page(rawValue: page.rawValue - 1) ?? .welcome) }
                }
                Button(primaryTitle) {
                    if page == .tools { finish(nil) }
                    else { move(to: Page(rawValue: page.rawValue + 1) ?? .tools) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .tint(page == .dictation && runningSample ? .secondary : .accentColor)
                .disabled(page == .dictation && runningSample)
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 720)
        .onDisappear { endSample() }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "waveform")
                .font(.system(size: 45, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.mint)
                .accessibilityHidden(true)
                .padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 11) {
                step(.welcome, tr("Знакомство", "Meet Chota"), "sparkles")
                step(.dictation, tr("Первая диктовка", "First dictation"), "mic")
                step(.tools, tr("Инструменты", "Your tools"), "square.grid.2x2")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .frame(height: 256)
        .background(
            LinearGradient(colors: [Color(red: 0.09, green: 0.18, blue: 0.23),
                                    Color(red: 0.08, green: 0.27, blue: 0.29)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 19)
        )
        .environment(\.colorScheme, .dark)
    }

    private func step(_ step: Page, _ label: String, _ icon: String) -> some View {
        Label(label, systemImage: step.rawValue < page.rawValue ? "checkmark.circle.fill" : icon)
            .font(.callout.weight(page == step ? .semibold : .regular))
            .foregroundStyle(page == step ? .white : Color.white.opacity(0.73))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(page == step ? Color.white.opacity(0.13) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .accessibilityAddTraits(page == step ? .isSelected : [])
    }

    private var welcome: some View {
        Group {
            title(tr("Говори. Chota напишет.", "Speak. Chota types."))
            subtitle(tr("Диктуй в любом приложении, расшифровывай встречи и переводи текст прямо на Mac.",
                        "Dictate in any app, transcribe meetings, and translate text right on your Mac."))
            VStack(alignment: .leading, spacing: 10) {
                Label(tr("Распознавание речи на устройстве", "On-device speech recognition"), systemImage: "waveform")
                Label(tr("При первом тесте macOS попросит доступ к микрофону.",
                         "macOS asks for microphone access on your first test."), systemImage: "mic.badge.plus")
            }
            .font(.callout)
            .padding(.top, 6)
        }
    }

    private var tryDictation: some View {
        Group {
            title(tr("Попробуй диктовку", "Try dictation"))
            subtitle(tr("Нажми «Записать», скажи одну фразу и останови запись.",
                        "Click Record, say one sentence, then stop the recording."))
            HStack(spacing: 10) {
                Button {
                    if runningSample {
                        Task { await dictation.stop() }
                    } else {
                        let id = UUID()
                        sampleID = id
                        Task { await dictation.start(previewID: id) }
                    }
                } label: {
                    if runningSample {
                        Label(tr("Остановить", "Stop"), systemImage: "stop.fill")
                    } else {
                        Label(tr("Записать", "Record"), systemImage: "mic.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(dictation.isBusy && !(runningSample && dictation.isRecording))

                if runningSample && !dictation.isRecording {
                    ProgressView().controlSize(.small)
                }
            }
            ScrollView {
                Text(sampleText ?? sampleStatus ?? tr("Здесь появится распознанный текст.",
                                                    "Your transcript will appear here."))
                    .foregroundStyle(sampleText == nil ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 57)
            .padding(11)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
            if shortcuts.shortcutActive {
                Text(shortcuts.dictationMode.shortcutHint(shortcuts.shortcut, language: l10n.language))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var tools: some View {
        Group {
            title(tr("Всё под рукой", "Everything in reach"))
            subtitle(tr("Открой Chota значком волны в строке меню. Эти инструменты также есть в настройках.",
                        "Open Chota from the waveform icon in the menu bar. Find these tools in Settings, too."))
            VStack(spacing: 7) {
                tool(.voice(.dictation), tr("Диктовка", "Dictation"), "mic")
                tool(.voice(.meetings), tr("Встречи", "Meeting recording"), "person.2.wave.2")
                tool(.voice(.translation), tr("Переводчик", "Translator"), "character.bubble")
                tool(.notch, "Dynamic Island", "rectangle.topthird.inset.filled")
            }
        }
    }

    private func tool(_ destination: SettingsPage, _ label: String, _ icon: String) -> some View {
        Button {
            finish(destination)
        } label: {
            HStack {
                Label(label, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var primaryTitle: String {
        switch page {
        case .welcome: tr("Попробовать диктовку", "Try dictation")
        case .dictation: tr("Дальше", "Continue")
        case .tools: tr("Готово", "Done")
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 29, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    private func subtitle(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func move(to next: Page) {
        endSample()
        page = next
    }

    private func endSample() {
        if let sampleID { dictation.cancelPreview(sampleID) }
    }
}
#endif
