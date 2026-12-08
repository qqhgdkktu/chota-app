import AppKit
import AVFoundation
import ApplicationServices
import Carbon.HIToolbox
import Combine

@MainActor
final class VoiceDictation: ObservableObject {
    @Published private(set) var status = VoiceCopy.text("Готово к диктовке", "Ready to dictate")
    @Published private(set) var previewText: String?
    @Published private(set) var previewID: UUID?

    var isPreview: Bool { session?.previewID != nil }
    @Published private(set) var isRecording = false
    @Published private(set) var isBusy = false

    private struct Session {
        let id: UUID
        let targetPID: pid_t?
        let focusedElement: AXUIElement?
        let model: VoiceModelSelection
        let previewID: UUID?
    }

    private var session: Session?
    private var capture: DictationCapture?
    private var transcription: Task<String, Error>?

    var shortcutPhase: VoiceDictationKeyGesture.Phase {
        if transcription != nil { return .transcribing }
        return session == nil ? .ready : .capturing
    }

    func start(previewID: UUID? = nil) async {
        guard session == nil, transcription == nil else { return }
        self.previewID = previewID
        previewText = nil
        let targetPID = previewID == nil ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let focusedElement = targetPID.flatMap { Self.focusedElement(in: $0) }
        guard previewID != nil || !Self.secureInputActive(in: focusedElement) else {
            status = VoiceCopy.text("Диктовка недоступна при защищённом вводе.", "Dictation is unavailable while secure input is active.")
            return
        }

        let session = Session(id: UUID(), targetPID: targetPID, focusedElement: focusedElement,
                              model: VoiceModelLibrary.selected, previewID: previewID)
        self.session = session
        isBusy = true

        do {
            try VoiceHandyEngine.verifySetup(for: session.model)
            status = VoiceCopy.text("Подключение микрофона…", "Connecting to microphone…")
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            // Releasing the key or pressing Stop while the macOS permission
            // dialog is open cancels this attempt.
            guard self.session?.id == session.id else { return }
            guard allowed else { throw DictationError.microphonePermission }
            let capture = try DictationCapture()
            try capture.start()
            self.capture = capture
            isRecording = true
            status = VoiceCopy.text("Идёт диктовка…", "Recording dictation…")
        } catch {
            guard self.session?.id == session.id else { return }
            clearSession(status: error.localizedDescription)
        }
    }

    func stop() async {
        guard let task = finishCapture() else { return }
        await task.value
    }

    @discardableResult
    func finishCapture() -> Task<Void, Never>? {
        guard let session, transcription == nil else { return nil }
        guard let capture else {
            clearSession(status: VoiceCopy.text("Готово к диктовке", "Ready to dictate"))
            return nil
        }

        isRecording = false
        self.capture = nil
        do {
            guard try capture.stop() else {
                clearSession(status: VoiceCopy.text("Звук не записан.", "No audio was recorded."))
                return nil
            }
        } catch {
            clearSession(status: error.localizedDescription)
            return nil
        }

        status = VoiceCopy.text("Локальное распознавание…", "Transcribing on your Mac…")
        let task = Task<String, Error> {
            let wave = capture.folder.appendingPathComponent("dictation.wav")
            try await VoiceHandyEngine.convertMicrophoneAudio(capture.file, to: wave)
            try Task.checkCancellation()
            return try await VoiceHandyEngine.transcribe(wave, model: session.model)
        }
        transcription = task

        return Task { await complete(task, session: session) }
    }

    private func complete(_ task: Task<String, Error>, session: Session) async {
        do {
            let text = try await task.value
            guard self.session?.id == session.id else { return }
            if text.isEmpty {
                clearSession(status: VoiceCopy.text("Речь не распознана.", "No speech was recognized."))
            } else if session.previewID != nil {
                previewText = text
                clearSession(status: VoiceCopy.text("Фраза распознана", "Transcription complete"))
            } else {
                clearSession(status: Self.deliver(text, to: session))
            }
        } catch {
            guard self.session?.id == session.id else { return }
            clearSession(status: error.localizedDescription)
        }
    }

    func cancelPreview(_ id: UUID) {
        if session?.previewID == id { cancel() }
        if previewID == id {
            previewID = nil
            previewText = nil
        }
    }

    func cancel() {
        guard session != nil else { return }
        transcription?.cancel()
        if let capture { _ = try? capture.stop() }
        clearSession(status: VoiceCopy.text("Диктовка отменена", "Dictation cancelled"))
    }

    private func clearSession(status: String) {
        capture = nil
        session = nil
        transcription = nil
        isRecording = false
        isBusy = false
        self.status = status
    }

    private static func deliver(_ text: String, to session: Session) -> String {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            return VoiceCopy.text("Не удалось скопировать текст.", "Couldn't copy the transcript.")
        }

        guard let targetPID = session.targetPID,
              targetPID != ProcessInfo.processInfo.processIdentifier,
              targetPID == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let originalField = session.focusedElement,
              let activeField = focusedElement(in: targetPID),
              CFEqual(originalField, activeField),
              !secureInputActive(in: activeField),
              let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return VoiceCopy.text("Текст скопирован. Нажми ⌘V для вставки.", "Copied. Press ⌘V to paste.")
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(targetPID)
        keyUp.postToPid(targetPID)
        return VoiceCopy.text("Текст передан для вставки.", "Transcript sent to the focused field.")
    }

    private static func secureInputActive(in element: AXUIElement?) -> Bool {
        if IsSecureEventInputEnabled() { return true }
        guard let element else { return false }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        return subrole as? String == kAXSecureTextFieldSubrole
    }

    private static func focusedElement(in pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var focus: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focus) == .success,
              let focus,
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        let element = focus as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        return element
    }
}

private enum DictationError: LocalizedError {
    case microphonePermission
    case microphoneUnavailable

    var errorDescription: String? {
        switch self {
        case .microphonePermission: VoiceCopy.text("Разреши доступ к микрофону в системных настройках конфиденциальности.", "Allow microphone access in System Settings → Privacy & Security.")
        case .microphoneUnavailable: VoiceCopy.text("Микрофон недоступен.", "The microphone is unavailable.")
        }
    }
}

@MainActor
private final class DictationCapture {
    let folder: URL
    let file: URL
    private let engine = AVAudioEngine()
    private var writer: DictationFileWriter?

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("VorssaintVoice-\(UUID())")
        file = folder.appendingPathComponent("mic.caf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw DictationError.microphoneUnavailable
        }
        let file = try AVAudioFile(forWriting: file, settings: format.settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        let writer = DictationFileWriter(file)
        let bufferSize = AVAudioFrameCount(format.sampleRate * 0.12)
        input.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in
            writer.write { try $0.write(from: buffer) }
        }
        do {
            try engine.start()
            self.writer = writer
        } catch {
            input.removeTap(onBus: 0)
            _ = try? writer.close()
            throw error
        }
    }

    func stop() throws -> Bool {
        guard let writer else { return false }
        self.writer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return try writer.close()
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// The tap's audio thread writes until the main thread removes the tap. Closing
/// the file under this lock also waits for the last in-flight write to finish.
private final class DictationFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var failure: Error?

    init(_ file: AVAudioFile) {
        self.file = file
    }

    func write(_ append: (AVAudioFile) throws -> Void) {
        lock.withLock {
            guard let file, failure == nil else { return }
            do {
                try append(file)
            } catch {
                failure = error
            }
        }
    }

    func close() throws -> Bool {
        try lock.withLock {
            let frames = file?.framePosition ?? 0
            file = nil
            if let failure { throw failure }
            return frames > 0
        }
    }
}
