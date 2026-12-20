import Foundation

struct VoiceChoice: Codable, Equatable, Sendable {
    let model: String
    var voice: String
    var speed: Double

    init?(catalog: VoiceCatalog, saved: VoiceChoice? = nil) {
        guard !catalog.model.isEmpty, catalog.minSpeed > 0, catalog.speedStep > 0,
              catalog.minSpeed <= catalog.defaultSpeed, catalog.defaultSpeed <= catalog.maxSpeed,
              catalog.voices.contains(where: { $0.id == catalog.defaultVoice }) else { return nil }
        model = catalog.model
        voice = catalog.defaultVoice
        speed = catalog.defaultSpeed
        if let saved, saved.model == model, catalog.voices.contains(where: { $0.id == saved.voice }) {
            voice = saved.voice
            if (catalog.minSpeed...catalog.maxSpeed).contains(saved.speed) { speed = saved.speed }
        }
    }

    static func selected(in catalog: VoiceCatalog, defaults: UserDefaults = .standard) -> VoiceChoice? {
        let saved = defaults.data(forKey: Constants.Voice.selectionKey).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
        return Self(catalog: catalog, saved: saved)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Constants.Voice.selectionKey)
        }
    }
}
