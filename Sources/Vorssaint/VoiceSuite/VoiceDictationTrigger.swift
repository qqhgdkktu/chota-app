import Carbon.HIToolbox

enum VoiceDictationShortcut {
    static let fallback = GlobalShortcut(keyCode: Int64(kVK_Space), modifiers: [.control, .option])

    static func canRegister(_ shortcut: GlobalShortcut) -> Bool {
        guard shortcut.isValid, !shortcut.isStandardPasteCommand else { return false }
        let editingKeys = [kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_X, kVK_ANSI_Z]
        if shortcut.modifiers == .command && editingKeys.contains(Int(shortcut.keyCode)) {
            return false
        }
        let shiftedEditingKeys = [kVK_ANSI_V, kVK_ANSI_Z]
        return shortcut.modifiers != [.command, .shift] || !shiftedEditingKeys.contains(Int(shortcut.keyCode))
    }
}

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
