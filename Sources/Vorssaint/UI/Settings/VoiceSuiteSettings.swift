import SwiftUI

struct VoiceSuiteSettings: View {
    let page: VoiceSettingsPage
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        let suite = VoiceSuiteController.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(page.title(in: l10n.language)).font(.title2.bold())
                switch page {
                case .dictation:
                    VoiceDictationSettings(dictation: suite.dictation, models: suite.models, shortcuts: suite)
                case .models:
                    VoiceModelSettings(models: suite.models)
                case .meetings:
                    VoiceMeetingSettings(meetings: suite.meetings)
                case .translation:
                    VoiceTranslationView()
                case .face:
                    VoiceFaceSettings(face: suite.face)
                case .updates:
                    VoiceUpdateSettings(updates: suite.updates)
                }
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(22)
        }
    }
}

private struct VoiceDictationSettings: View {
    @ObservedObject var dictation: VoiceDictation
    @ObservedObject var models: VoiceModels
    @ObservedObject var shortcuts: VoiceSuiteController
    @ObservedObject private var l10n = L10n.shared
    @State private var changingShortcut = false
    @State private var shortcutError: String?

    private func tr(_ ru: String, _ en: String) -> String { VoiceCopy.text(ru, en, language: l10n.language) }

    var body: some View {
        let text = FeatureStrings.voiceSettings(l10n.language)
        SettingsCard {
            HStack {
                Text(tr("Сочетание для диктовки", "Dictation shortcut"))
                Spacer()
                ShortcutRecorderButton(shortcut: shortcuts.shortcut,
                                       isEnabled: !dictation.isBusy,
                                       waitingTitle: l10n.s.shortcutPressKeys,
                                       notCapturedAction: { shortcutError = l10n.s.shortcutNotCaptured },
                                       recordingChanged: { listening in
                                           changingShortcut = listening
                                           if listening { shortcutError = nil }
                                       },
                                       invalidAction: { shortcutError = l10n.s.shortcutInvalid },
                                       captureAction: saveShortcut)
                    .frame(width: 132)
                    .accessibilityLabel(tr("Изменить сочетание для диктовки", "Change dictation shortcut"))
                    .accessibilityValue(shortcuts.shortcut.displayString)
                Button(l10n.s.shortcutReset) { saveShortcut(VoiceSuiteController.defaultShortcut) }
                    .disabled(dictation.isBusy || shortcuts.shortcut == VoiceSuiteController.defaultShortcut)
            }
            if let shortcutError {
                Text(shortcutError).font(.caption).foregroundStyle(.orange)
            } else if changingShortcut {
                Text(ShortcutRecordingCaption.text(l10n.s, canClear: false))
                    .font(.caption).foregroundStyle(.secondary)
            } else if !shortcuts.shortcutActive {
                Text(tr("Сочетание занято. Выбери другое.", "This shortcut is in use. Choose another."))
                    .font(.caption).foregroundStyle(.orange)
            }

            Picker(tr("Как запускать диктовку", "How to start dictation"), selection: Binding(
                get: { shortcuts.dictationMode }, set: { shortcuts.setDictationMode($0) }
            )) {
                Text(tr("По нажатию", "Press to toggle")).tag(VoiceDictationMode.toggle)
                Text(tr("Удерживать", "Hold to dictate")).tag(VoiceDictationMode.hold)
            }
            .pickerStyle(.segmented)
            .disabled(dictation.isBusy)
            Text(shortcuts.dictationMode.shortcutHint(shortcuts.shortcut, language: l10n.language))
                .font(.caption).foregroundStyle(.secondary)
        }

        SettingsCard {
            SettingsRow(symbol: "mic", title: text.localRecognition) {
                HStack {
                    Button(dictation.isRecording ? VoiceCopy.text("Готово", "Done") : VoiceCopy.text("Начать диктовку", "Start dictation")) {
                        Task {
                            if dictation.isRecording { await dictation.stop() } else { await dictation.start() }
                        }
                    }
                    .disabled(dictation.isBusy && !dictation.isRecording)
                    if dictation.isRecording { Button(VoiceCopy.text("Отмена", "Cancel")) { dictation.cancel() } }
                }
            }
            Text(dictation.status).font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text(models.selected.name)
                Spacer()
                Button(VoiceCopy.text("Модели речи…", "Speech models…")) { SettingsRouter.shared.request(FeatureSettingsDestination(.voice(.models))) }
            }
        }
    }

    private func saveShortcut(_ candidate: GlobalShortcut) {
        guard VoiceDictationShortcut.canRegister(candidate) else {
            shortcutError = tr("Выбери сочетание, которое не используется для редактирования текста.",
                               "Choose a shortcut that isn't used for editing text.")
            return
        }
        if candidate != shortcuts.shortcut {
            if let conflict = GlobalShortcutRole.conflict(for: candidate, excluding: nil) {
                shortcutError = String(format: l10n.s.shortcutConflictFormat, conflict.title(l10n.s))
                return
            }
            if candidate.conflictsWithSystemShortcut {
                shortcutError = String(format: l10n.s.shortcutConflictFormat, "macOS")
                return
            }
        }
        shortcutError = shortcuts.setShortcut(candidate) ? nil
            : tr("Не удалось назначить сочетание. Попробуй другое.", "Couldn’t assign this shortcut. Try another.")
    }

}

private struct VoiceMeetingSettings: View {
    @ObservedObject var meetings: VoiceMeetings
    @State private var copied = false

    var body: some View {
        let text = FeatureStrings.voiceSettings(L10n.shared.language)
        SettingsCard {
            SettingsRow(symbol: "person.2.wave.2", title: text.recordMeeting,
                        caption: VoiceCopy.text("Микрофон и звук звонка. Расшифровка на Mac.", "Record your microphone and call audio. Transcribe on your Mac.")) {
                Button(meetings.isRecording ? VoiceCopy.text("Остановить запись", "Stop recording") : VoiceCopy.text("Начать запись", "Start recording")) {
                    Task {
                        if meetings.isRecording { await meetings.stop() } else { await meetings.start() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(meetings.isRecording ? .red : .accentColor)
                .disabled(meetings.isProcessing)
            }
            Text(meetings.status).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(VoiceCopy.text("Открыть папку встреч", "Open recordings folder")) {
                    try? FileManager.default.createDirectory(at: VoiceIPC.meetings, withIntermediateDirectories: true,
                                                             attributes: [.posixPermissions: 0o700])
                    NSWorkspace.shared.open(VoiceIPC.meetings)
                }
                Button(VoiceCopy.text("Повторить расшифровку", "Retry transcription")) { Task { await meetings.retryLatest() } }
                    .disabled(meetings.isRecording || meetings.isProcessing)
            }
        }
        SettingsCard {
            SettingsRow(symbol: "terminal", title: text.codex, caption: VoiceCopy.text("Управление записью и чтение расшифровок.", "Control recording and read transcripts.")) {
                Button(copied ? VoiceCopy.text("Команда скопирована", "Command copied") : VoiceCopy.text("Скопировать команду подключения", "Copy setup command")) {
                    let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/voice-codex").path
                    let escaped = tool.replacingOccurrences(of: "'", with: "'\\''")
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString("codex mcp add chota -- '\(escaped)' mcp", forType: .string)
                }
            }
        }
    }
}

private struct VoiceFaceSettings: View {
    @ObservedObject var face: VoiceFace

    var body: some View {
        let text = FeatureStrings.voiceSettings(L10n.shared.language)
        SettingsCard {
            SettingsRow(symbol: "faceid", title: text.faceRecognition, caption: face.status) {
                Button(VoiceCopy.text("Настроить", "Set up")) { Task { await face.openSetup() } }
            }
            Divider()
            Toggle(VoiceCopy.text("Запускать при входе", "Launch at login"), isOn: Binding(
                get: { face.launchAtLogin },
                set: { face.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            HStack {
                Button(VoiceCopy.text("Объекты входа macOS", "Open macOS Login Items")) { face.openLoginItemsSettings() }
                if face.isRunning { Button(VoiceCopy.text("Остановить распознавание", "Stop face unlock")) { face.stop() } }
            }
        }
        .onAppear { face.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: LaunchAtLoginSupport.settingsRefreshRequested)) { _ in
            face.refresh()
        }
    }
}

private struct VoiceUpdateSettings: View {
    @ObservedObject var updates: VoiceUpdates
    @ObservedObject private var l10n = L10n.shared

    private func tr(_ ru: String, _ en: String) -> String { VoiceCopy.text(ru, en, language: l10n.language) }

    var body: some View {
        SettingsCard {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chota \(AppInfo.version)").font(.headline)
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("Проверить обновления", "Check for updates")) { Task { await updates.check() } }
                    .disabled(updates.checking)
            }
            if case let .available(_, url) = updates.result {
                Link(tr("Открыть выпуск", "View release"), destination: url)
            }
        }
    }

    private var message: String {
        if updates.checking { return tr("Проверяем GitHub…", "Checking GitHub…") }
        switch updates.result {
        case .idle: return tr("Проверяй новые версии Chota на GitHub.", "Check GitHub for new versions of Chota.")
        case .current: return tr("Установлена последняя версия.", "You're up to date.")
        case .available(let version, _): return tr("Доступна версия \(version).", "Version \(version) is available.")
        case .noRelease: return tr("Готовых выпусков пока нет.", "There are no releases yet.")
        case .failed: return tr("Не удалось проверить обновления. Попробуй ещё раз.", "Couldn't check for updates. Try again.")
        }
    }
}
