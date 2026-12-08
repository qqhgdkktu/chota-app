import Carbon.HIToolbox

enum VoiceDictationTriggerTests {
    static func run(_ suite: TestSuite) {
        let paste = GlobalShortcut(keyCode: Int64(kVK_ANSI_V), modifiers: .command)
        let copy = GlobalShortcut(keyCode: Int64(kVK_ANSI_C), modifiers: .command)
        let custom = GlobalShortcut(keyCode: Int64(kVK_ANSI_V), modifiers: [.control, .option])
        suite.expect(!VoiceDictationShortcut.canRegister(paste) && !VoiceDictationShortcut.canRegister(copy),
                     "dictation never registers the standard paste or copy shortcuts")
        suite.expect(VoiceDictationShortcut.canRegister(custom)
                         && VoiceDictationShortcut.canRegister(VoiceDictationShortcut.fallback),
                     "the default and a custom chord using an editing key remain valid")

        var toggle = VoiceDictationKeyGesture()
        suite.expect(toggle.receive(pressed: true, mode: .toggle, phase: .ready) == .start,
                     "press-to-toggle starts recording on the first press")
        suite.expect(toggle.receive(pressed: true, mode: .toggle, phase: .capturing) == nil,
                     "keyboard repeat does not end a toggle recording")
        suite.expect(toggle.receive(pressed: false, mode: .toggle, phase: .capturing) == nil,
                     "releasing the combination keeps toggle recording active")
        suite.expect(toggle.receive(pressed: true, mode: .toggle, phase: .capturing) == .stop,
                     "the next press finishes toggle recording")
        suite.expect(toggle.receive(pressed: false, mode: .toggle, phase: .transcribing) == nil
                         && toggle.receive(pressed: true, mode: .toggle, phase: .transcribing) == nil,
                     "the shortcut leaves in-flight transcription alone")

        var hold = VoiceDictationKeyGesture()
        suite.expect(hold.receive(pressed: false, mode: .hold, phase: .capturing) == nil,
                     "a stray release does not end an existing recording")
        suite.expect(hold.receive(pressed: true, mode: .hold, phase: .ready) == .start
                         && hold.receive(pressed: false, mode: .hold, phase: .capturing) == .stop,
                     "hold mode stops the recording started by its own press")
        suite.expect(hold.receive(pressed: true, mode: .hold, phase: .capturing) == nil
                         && hold.receive(pressed: false, mode: .hold, phase: .capturing) == nil,
                     "hold mode does not interrupt a recording started manually")
    }
}
