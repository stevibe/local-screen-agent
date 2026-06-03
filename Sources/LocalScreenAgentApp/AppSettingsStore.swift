import Foundation
import LocalScreenAgentCore

@MainActor
final class AppSettingsStore: ObservableObject {
    @Published private(set) var settings: LocalScreenAgentSettings

    private let settingsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local-screen-agent.json")

    init() {
        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(LocalScreenAgentSettings.self, from: data) {
            settings = decoded
        } else {
            settings = LocalScreenAgentSettings()
            save(settings)
        }
    }

    func update(_ newSettings: LocalScreenAgentSettings) {
        settings = newSettings
        save(newSettings)
    }

    private func save(_ newSettings: LocalScreenAgentSettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(newSettings) {
            try? data.write(to: settingsURL, options: [.atomic])
        }
    }
}
