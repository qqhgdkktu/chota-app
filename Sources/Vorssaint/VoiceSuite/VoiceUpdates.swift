import Foundation
import Combine

@MainActor
final class VoiceUpdates: ObservableObject {
    enum Result {
        case idle, current, available(String, URL), noRelease, failed
    }

    private struct Release: Decodable {
        let tag_name: String
        let html_url: URL
    }

    @Published private(set) var result: Result = .idle
    @Published private(set) var checking = false

    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }

        do {
            let url = URL(string: "https://api.github.com/repos/qqhgdkktu/chota-app/releases/latest")!
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 404 {
                result = .noRelease
                return
            }
            guard status == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(Release.self, from: data)
            let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
            result = AppInfo.version.compare(version, options: .numeric) == .orderedAscending
                ? .available(version, release.html_url) : .current
        } catch {
            result = .failed
        }
    }
}
