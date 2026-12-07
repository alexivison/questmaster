import Foundation

public enum DestructiveConfirmationAction: Equatable {
    case deleteSession
    case deleteArtifact
    case deleteArtifacts
    case deleteQuests
    case removeQuestAttachment
    case deleteProject
    case clearInstructions
    case resetInstructions
}

public struct DestructiveConfirmation: Equatable {
    public let action: DestructiveConfirmationAction
    public let subjectID: String
    public let title: String
    public let message: String
    public let confirmLabel: String
    public let cancelLabel: String

    public static func deleteSession(sessionID: String) -> DestructiveConfirmation {
        let cleanID = cleaned(sessionID)
        return DestructiveConfirmation(
            action: .deleteSession,
            subjectID: cleanID,
            title: "Delete session \(cleanID)?",
            message: "\(cleanID) will be lost to the void. This can't be undone.",
            confirmLabel: "Banish",
            cancelLabel: "Cancel"
        )
    }

    public static func deleteArtifact(_ artifact: ArtifactReference) -> DestructiveConfirmation {
        let path = cleaned(artifact.path)
        let label = cleaned(artifact.label)
        let subject = label.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : label
        return DestructiveConfirmation(
            action: .deleteArtifact,
            subjectID: path,
            title: "Delete artifact \(subject)?",
            message: "\(path)\nThis permanently deletes the file and removes it from every session. This can't be undone.",
            confirmLabel: "Delete",
            cancelLabel: "Cancel"
        )
    }

    public static func deleteArtifacts(_ artifacts: [ArtifactReference]) -> DestructiveConfirmation {
        let count = max(1, artifacts.count)
        let paths = artifacts.map { "• \(cleaned($0.path))" }.joined(separator: "\n")
        return DestructiveConfirmation(
            action: .deleteArtifacts,
            subjectID: String(count),
            title: "Delete \(count) artifacts?",
            message: "Files to delete:\n\(paths)\n\nThis permanently deletes the files and removes them from every session. This can't be undone.",
            confirmLabel: "Delete",
            cancelLabel: "Cancel"
        )
    }

    public static func removeQuestAttachment(_ attachment: QuestAttachment) -> DestructiveConfirmation {
        DestructiveConfirmation(action: .removeQuestAttachment, subjectID: attachment.id,
                                title: "Remove attachment?",
                                message: "\(attachment.name)\nThis permanently removes the quest's stored copy. The original file is left alone.",
                                confirmLabel: "Remove", cancelLabel: "Cancel")
    }

    public static func deleteQuests(count: Int) -> DestructiveConfirmation {
        let count = max(1, count)
        let subject = count == 1 ? "quest" : "\(count) quests"
        return DestructiveConfirmation(
            action: .deleteQuests,
            subjectID: String(count),
            title: "Delete \(subject)?",
            message: "This can't be undone.",
            confirmLabel: "Delete",
            cancelLabel: "Cancel"
        )
    }

    /// Deleting a project hides it from the list and the tracker. The copy says what is forgotten and what is kept, and that
    /// adding the folder again shows the project.
    public static func deleteProject(name: String, projectID: String) -> DestructiveConfirmation {
        let name = cleaned(name)
        return DestructiveConfirmation(
            action: .deleteProject,
            subjectID: cleaned(projectID),
            title: "Delete project \(name)?",
            message: "Its name, color and order are forgotten. Its sessions, quests, artifacts and instructions are kept. Adding the folder again shows the project.",
            confirmLabel: "Delete",
            cancelLabel: "Cancel"
        )
    }

    /// Clearing or resetting a slot removes its saved file. The copy names the slot and what is left: an empty slot, or the
    /// built-in default for a general master or worker slot. `projectName` is nil for the general instructions.
    public static func removeInstructions(row: InstructionsSlotRow, projectName: String?) -> DestructiveConfirmation {
        let slot = row.audience.rawValue
        let isReset = row.removeLabel == "Reset"
        let subject = projectName.map { "\(cleaned($0))'s" } ?? "the general"
        let left = isReset ? "The built-in default is used again." : "The slot is empty afterwards."
        return DestructiveConfirmation(
            action: isReset ? .resetInstructions : .clearInstructions,
            subjectID: slot,
            title: "\(row.removeLabel) \(subject) \(slot) instructions?",
            message: "The saved text is removed. \(left) This can't be undone.",
            confirmLabel: row.removeLabel,
            cancelLabel: "Cancel"
        )
    }

    private static func cleaned(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
