import AppKit
import Carbon
import Combine

@MainActor
final class VoiceSuiteController: NSObject {
    static let shared = VoiceSuiteController()

    let dictation = VoiceDictation()
    let models = VoiceModels()
    let meetings = VoiceMeetings()
    let face = VoiceFace()
    let updates = VoiceUpdates()
    private var hotKey: EventHotKeyRef?
    private var events: EventHandlerRef?
    private var commandSource: DispatchSourceFileSystemObject?
    private var captureObservation: AnyCancellable?
    private var handlingCommand = false

    var shortcutActive: Bool { hotKey != nil }
    var hasActiveMeeting: Bool { meetings.isRecording }

    func start(onCaptureChange: @escaping (Bool, Bool) -> Void) {
        guard captureObservation == nil else { return }
        captureObservation = dictation.$isRecording.combineLatest(meetings.$isRecording)
            .sink { onCaptureChange($0, $1) }

        let key = EventHotKeyID(signature: 0x5653_5643, id: 1)
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == 0x5653_5643, key.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            let owner = Unmanaged<VoiceSuiteController>.fromOpaque(userData).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            Task { @MainActor in
                guard !owner.dictation.isPreview else { return }
                if pressed {
                    await owner.dictation.start()
                } else {
                    await owner.dictation.stop()
                }
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &events)
        if installed == noErr {
            RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), key,
                                GetApplicationEventTarget(), 0, &hotKey)
        }

        watchCommands()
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
