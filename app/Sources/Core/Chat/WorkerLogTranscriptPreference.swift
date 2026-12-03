import Foundation

/// Whether the Worker Log shows every line in full (its Full transcript switch). Off is the compact view. The switch is
/// app-wide and kept across launches, as the other app-wide view choices are (`DockWidthPreference`).
public enum WorkerLogTranscriptPreference {
    public static let defaultsKey = "Questmaster.WorkerLogFullTranscript"

    public static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    public static func save(_ isOn: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(isOn, forKey: defaultsKey)
    }
}
