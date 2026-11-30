import Foundation

public enum PullRequestReviewerPreference {
    public static let defaultCommand = "tuicr pr"
    private static let defaultsKey = "Questmaster.PullRequestReviewerCommand"

    public static func command(in defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: defaultsKey) ?? defaultCommand
    }

    public static func save(_ command: String, in defaults: UserDefaults = .standard) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if command.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else {
            defaults.set(command, forKey: defaultsKey)
        }
    }
}
