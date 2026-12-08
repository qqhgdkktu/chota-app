enum VoiceDictationMode: String, CaseIterable {
    case toggle, hold
}

struct VoiceDictationKeyGesture {
    enum Phase { case ready, capturing, transcribing }
    enum Action: Equatable { case start, stop }

    private var keyDown = false
    private var startedHold = false

    mutating func receive(pressed: Bool, mode: VoiceDictationMode, phase: Phase) -> Action? {
        guard keyDown != pressed else { return nil } // Ignore repeats and unmatched releases.
        keyDown = pressed

        if pressed {
            switch (mode, phase) {
            case (.hold, .ready):
                startedHold = true
                return .start
            case (.toggle, .ready):
                return .start
            case (.toggle, .capturing):
                return .stop
            default:
                return nil
            }
        }

        let stopHold = startedHold && phase == .capturing
        startedHold = false
        return stopHold ? .stop : nil
    }
}
