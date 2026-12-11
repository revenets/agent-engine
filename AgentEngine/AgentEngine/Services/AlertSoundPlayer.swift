import AppKit

@MainActor
final class AlertSoundPlayer {
    static let codexApprovalsEnabledKey = "sounds.codexApprovalsEnabled"
    static let enabledKey = "sounds.enabled"
    static let volumeKey = "sounds.volume"
    static let defaultVolume = 1.0

    enum Sound: String, CaseIterable {
        case error, warning, success

        init?(for state: AgentSessionState) {
            switch state {
            case .failed: self = .error
            case .waiting, .approvalRequired: self = .warning
            case .completed: self = .success
            default: return nil
            }
        }
    }

    private let sounds: [Sound: NSSound]

    init() {
        UserDefaults.standard.register(defaults: [Self.enabledKey: true, Self.volumeKey: Self.defaultVolume])
        sounds = Dictionary(uniqueKeysWithValues: Sound.allCases.compactMap { sound in
            Bundle.main.url(forResource: sound.rawValue, withExtension: "mp3")
                .flatMap { NSSound(contentsOf: $0, byReference: true) }
                .map { (sound, $0) }
        })
    }

    func play(for state: AgentSessionState) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.enabledKey),
              let sound = Sound(for: state).flatMap({ sounds[$0] }) else { return }
        let volume = defaults.double(forKey: Self.volumeKey)
        guard volume.isFinite, volume > 0 else { return }
        // Several agents finishing together play the sound once instead of stacking it.
        guard !sound.isPlaying else { return }
        sound.volume = Float(min(volume, 1))
        sound.play()
    }
}
