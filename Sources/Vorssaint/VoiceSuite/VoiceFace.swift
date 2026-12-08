import AppKit
import Combine
import ServiceManagement

/// Controls the bundled RecognizeMe login item. Enrollment and Keychain access
/// are performed exclusively by the helper, in its own application identity.
@MainActor
final class VoiceFace: ObservableObject {
    nonisolated static let helperIdentifier = "dev.mikita.vorssaint-voice.recognizeme"
    private static let standaloneIdentifier = "ryo.RecognizeMe"

    @Published private(set) var status = ""
    @Published private(set) var isRunning = false
    @Published private(set) var launchAtLogin = false

    nonisolated private static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Chota Face Unlock.app")
    }

    nonisolated static var isAvailable: Bool {
        Bundle(url: helperURL)?.bundleIdentifier == helperIdentifier
    }

    private var loginItem: SMAppService {
        SMAppService.loginItem(identifier: Self.helperIdentifier)
    }

    private var helperProcesses: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.helperIdentifier)
            .filter { !$0.isTerminated && $0.bundleURL?.standardizedFileURL == Self.helperURL.standardizedFileURL }
    }

    private var standaloneIsRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.standaloneIdentifier)
            .contains { !$0.isTerminated }
    }

    init() {
        refresh()
    }

    func refresh() {
        guard Self.isAvailable else {
            isRunning = false
            launchAtLogin = false
            status = VoiceCopy.text("Компонент разблокировки отсутствует в этой сборке.", "Face unlock is unavailable in this build.")
            return
        }

        isRunning = !helperProcesses.isEmpty
        let loginStatus = loginItem.status
        launchAtLogin = loginStatus == .enabled || loginStatus == .requiresApproval
        if standaloneIsRunning {
            status = VoiceCopy.text("Уже работает другая служба разблокировки по лицу.", "Another face-unlock service is running.")
        } else if loginStatus == .requiresApproval {
            status = VoiceCopy.text("Подтверди запуск в системных настройках объектов входа.", "Approve face unlock in macOS Login Items.")
        } else {
            status = isRunning ? VoiceCopy.text("Компонент запущен. Для настройки открой регистрацию лица.", "Face unlock is running. Open setup to change enrollment.")
                : VoiceCopy.text("Разблокировка по лицу выключена.", "Face unlock is off.")
        }
    }

    func openSetup() async {
        guard Self.isAvailable, !standaloneIsRunning else {
            refresh()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--open-setup"]
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: Self.helperURL, configuration: configuration)
            refresh()
        } catch {
            status = VoiceCopy.text("Не удалось открыть настройки распознавания лица. \(error.localizedDescription)", "Couldn't open face unlock setup. \(error.localizedDescription)")
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard Self.isAvailable, !enabled || !standaloneIsRunning else {
            refresh()
            return
        }
        do {
            if enabled && [.notRegistered, .notFound].contains(loginItem.status) {
                try loginItem.register()
            } else if !enabled && [.enabled, .requiresApproval].contains(loginItem.status) {
                try loginItem.unregister()
            }
            refresh()
        } catch {
            status = VoiceCopy.text("Не удалось изменить запуск при входе. \(error.localizedDescription)", "Couldn't change launch at login. \(error.localizedDescription)")
        }
    }

    func stop() {
        setLaunchAtLogin(false)
        for process in helperProcesses {
            _ = process.terminate()
        }
        if !launchAtLogin {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.refresh()
            }
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
