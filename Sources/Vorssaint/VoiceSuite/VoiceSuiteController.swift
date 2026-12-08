import AppKit
import Carbon
import Combine

@MainActor
final class VoiceSuiteController: ObservableObject {
    static let shared = VoiceSuiteController()

    let dictation = VoiceDictation()
    let models = VoiceModels()
    let meetings = VoiceMeetings()
    let face = VoiceFace()
    let updates = VoiceUpdates()
    static let defaultShortcut = VoiceDictationShortcut.fallback
    @Published private(set) var shortcut: GlobalShortcut = {
        let saved = GlobalShortcut.saved(for: DefaultsKey.chotaDictationShortcut, fallback: VoiceDictationShortcut.fallback)
        return VoiceDictationShortcut.canRegister(saved) ? saved : VoiceDictationShortcut.fallback
    }()
    @Published private(set) var shortcutActive = false
    @Published private(set) var dictationMode =
        UserDefaults.standard.string(forKey: DefaultsKey.chotaDictationMode)
            .flatMap(VoiceDictationMode.init(rawValue:)) ?? .toggle

    private var hotKey: EventHotKeyRef?
    private var hotKeyID: UInt32 = 0
    private var gesture = VoiceDictationKeyGesture()
    private var pendingStart: Task<Void, Never>?
    private var startID: UUID?
    private var events: EventHandlerRef?
    private var commandSource: DispatchSourceFileSystemObject?
    private var captureObservation: AnyCancellable?
    private var sessionObservation: AnyCancellable?
    private var handlingCommand = false

    var hasActiveMeeting: Bool { meetings.isRecording }

    func start(onCaptureChange: @escaping (Bool, Bool) -> Void) {
        guard captureObservation == nil else { return }
        captureObservation = dictation.$isRecording.combineLatest(meetings.$isRecording)
            .sink { onCaptureChange($0, $1) }
        let workspace = NSWorkspace.shared.notificationCenter
        sessionObservation = workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.screensDidSleepNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.shortcutPhase == .capturing else { return }
                self.pendingStart?.cancel()
                self.startID = nil
                self.pendingStart = nil
                self.gesture = VoiceDictationKeyGesture()
                self.dictation.cancel()
            }

        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == 0x5653_5643 else {
                return OSStatus(eventNotHandledErr)
            }
            let owner = Unmanaged<VoiceSuiteController>.fromOpaque(userData).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated { owner.receiveHotKey(id: key.id, pressed: pressed) }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &events)
        resumeShortcut()
        watchCommands()
    }

    /// Register the candidate first so an occupied key leaves the old shortcut intact.
    func setShortcut(_ candidate: GlobalShortcut) -> Bool {
        guard VoiceDictationShortcut.canRegister(candidate), !dictation.isBusy, pendingStart == nil else { return false }
        if candidate == shortcut && shortcutActive { return true }
        guard !ShortcutCapture.isCapturing, registerShortcut(candidate) else { return false }
        shortcut = candidate
        UserDefaults.standard.set(candidate.storageValue, forKey: DefaultsKey.chotaDictationShortcut)
        return true
    }

    func setDictationMode(_ mode: VoiceDictationMode) {
        guard mode != dictationMode, !dictation.isBusy, pendingStart == nil else { return }
        dictationMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKey.chotaDictationMode)
    }

    func suspendShortcut() {
        // A recorder opens while another window holds the key only if the
        // user moves focus. Finish that held recording before losing key-up.
        if gesture.receive(pressed: false, mode: dictationMode, phase: shortcutPhase) == .stop {
            stopShortcutSession()
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        shortcutActive = false
    }

    func resumeShortcut() {
        guard hotKey == nil, !ShortcutCapture.isCapturing else { return }
        _ = registerShortcut(shortcut)
    }

    private func registerShortcut(_ candidate: GlobalShortcut) -> Bool {
        guard events != nil else { return false }
        let nextID = hotKeyID &+ 1
        let key = EventHotKeyID(signature: 0x5653_5643, id: nextID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(candidate.carbonKeyCode, candidate.carbonModifiers, key,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = ref
        hotKeyID = nextID
        gesture = VoiceDictationKeyGesture()
        shortcutActive = true
        return true
    }

    private var shortcutPhase: VoiceDictationKeyGesture.Phase {
        pendingStart == nil ? dictation.shortcutPhase : .capturing
    }

    private func receiveHotKey(id: UInt32, pressed: Bool) {
        guard id == hotKeyID, shortcutActive, !ShortcutCapture.isCapturing else { return }
        if dictation.isPreview {
            // Track key-up in the practice view too without changing its recording.
            _ = gesture.receive(pressed: pressed, mode: dictationMode, phase: .transcribing)
            return
        }
        switch gesture.receive(pressed: pressed, mode: dictationMode, phase: shortcutPhase) {
        case .start:
            let id = UUID()
            startID = id
            pendingStart = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await dictation.start()
                guard startID == id else { return }
                startID = nil
                pendingStart = nil
            }
        case .stop:
            stopShortcutSession()
        case nil:
            break
        }
    }

    private func stopShortcutSession() {
        pendingStart?.cancel()
        startID = nil
        pendingStart = nil
        // Change capture state before the next key event. Only recognition
        // itself continues asynchronously.
        dictation.finishCapture()
    }

    private func watchCommands() {
        guard (try? VoiceIPC.prepare()) != nil else { return }
        let descriptor = open(VoiceIPC.requests.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            if source.data.contains(.delete) || source.data.contains(.rename) {
                source.cancel()
                self.commandSource = nil
                self.watchCommands()
            } else {
                Task { await self.drainCommands() }
            }
        }
        source.setCancelHandler { close(descriptor) }
        commandSource = source
        source.activate()
        Task { await drainCommands() } // The CLI can write a request before launching the app.
    }

    private func drainCommands() async {
        guard !handlingCommand else { return }
        handlingCommand = true
        defer { handlingCommand = false }
        while await receiveCommand() {}
    }

    private func receiveCommand() async -> Bool {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(at: VoiceIPC.requests, includingPropertiesForKeys: nil),
              let request = files.filter({ $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil })
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first,
              let id = UUID(uuidString: request.deletingPathExtension().lastPathComponent) else { return false }
        let command = try? VoiceIPC.get(VoiceCommand.self, at: request)
        guard (try? fileManager.removeItem(at: request)) != nil else { return false }
        guard let command, abs(command.createdAt.timeIntervalSinceNow) < 30 else { return true }
        switch command.action {
        case .start:
            if !meetings.isRecording { await meetings.start(title: command.title) }
        case .stop:
            if meetings.isRecording { await meetings.stop() }
        case .status:
            break
        }
        let reply = VoiceCommandReply(
            status: meetings.status, isRecording: meetings.isRecording, isProcessing: meetings.isProcessing
        )
        if abs(command.createdAt.timeIntervalSinceNow) < 30 {
            try? VoiceIPC.put(reply, at: VoiceIPC.replyURL(id))
        }
        return true
    }
}

extension VoiceDictationMode {
    func shortcutHint(_ shortcut: GlobalShortcut, language: AppLanguage) -> String {
        let label = shortcut.displayString
        let russianLabel = label.replacingOccurrences(of: "Space", with: "Пробел")
        switch self {
        case .toggle:
            return VoiceCopy.text("Нажми \(russianLabel), чтобы начать. Нажми ещё раз, чтобы закончить.",
                                  "Press \(label) to start. Press it again to finish.", language: language)
        case .hold:
            return VoiceCopy.text("Удерживай \(russianLabel), пока говоришь. Отпусти, чтобы закончить.",
                                  "Hold \(label) while you speak. Release to finish.", language: language)
        }
    }
}
