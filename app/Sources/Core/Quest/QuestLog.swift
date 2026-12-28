import Foundation
import Observation

/// What the Quest Log's page shows for a quest: the content's first line is the title and the rest is the
/// description, kept verbatim (blank lines and typed "- " bullets included). The footer reads
/// "Created: YYYY/MM/DD ◆ Updated: YYYY/MM/DD".
public struct QuestLogPage: Equatable {
    /// A quest with a description gets the bold title over it; a quest that is only its first line
    /// shows that line as plain text.
    public enum Layout: Equatable {
        case titled
        case plain
    }

    public var title: String
    public var body: String
    /// "YYYY/MM/DD", or "" when the timestamp is missing or unreadable.
    public var created: String
    public var updated: String
    public var attachments: [QuestAttachment] = []

    public var layout: Layout {
        body.isEmpty ? .plain : .titled
    }

    /// The footer's dates, a diamond between them (even when equal). A missing date is left out.
    public var footerParts: [String] {
        [created.isEmpty ? "" : "Created: \(created)", updated.isEmpty ? "" : "Updated: \(updated)"]
            .filter { !$0.isEmpty }
    }

    public init(title: String, body: String, created: String, updated: String) {
        self.title = title
        self.body = body
        self.created = created
        self.updated = updated
    }

    public init(quest: QuestItem) {
        let lines = quest.content.components(separatedBy: "\n")
        let firstLine = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? 0
        let title = (lines.indices.contains(firstLine) ? lines[firstLine] : "")
            .trimmingCharacters(in: .whitespaces)
            .drop { $0 == "#" }
            .trimmingCharacters(in: .whitespaces)
        let rest = lines.dropFirst(firstLine + 1).drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        let body = rest.joined(separator: "\n").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        self.init(title: title, body: body, created: Self.day(quest.createdAt), updated: Self.day(quest.updatedAt))
        attachments = quest.attachments
    }

    /// The footer's parts set greedily on lines of `columns` characters, a separator (the diamond and its
    /// gaps) counting `separatorColumns`. Parts break only between parts; a part longer than a line wraps
    /// like the description.
    public func footerLines(columns: Int, separatorColumns: Int) -> [[String]] {
        var lines: [[String]] = []
        var current: [String] = []
        var used = 0
        for part in footerParts {
            let needed = current.isEmpty ? part.count : used + separatorColumns + part.count
            if needed <= columns || columns <= 0 {
                current.append(part)
                used = needed
                continue
            }
            if !current.isEmpty {
                lines.append(current)
            }
            let pieces = Self.wrapped(part, columns: columns).components(separatedBy: "\n")
            lines.append(contentsOf: pieces.dropLast().map { [$0] })
            current = [pieces.last ?? ""]
            used = current[0].count
        }
        if !current.isEmpty {
            lines.append(current)
        }
        return lines
    }

    /// Breaks monospaced text greedily at spaces so no line passes `columns` characters, the way the design
    /// sets it. AppKit's own wrapping pushes a lone last word's neighbour down with it; this doesn't.
    /// Typed line breaks are kept, and a word longer than a line is split.
    public static func wrapped(_ text: String, columns: Int) -> String {
        guard columns > 0 else {
            return text
        }
        return text.components(separatedBy: "\n").map { line in
            var lines: [String] = []
            var current = ""
            for word in line.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
                let candidate = current.isEmpty ? word : current + " " + word
                if candidate.count <= columns {
                    current = candidate
                    continue
                }
                if !current.isEmpty {
                    lines.append(current)
                }
                var rest = word
                while rest.count > columns {
                    lines.append(String(rest.prefix(columns)))
                    rest = String(rest.dropFirst(columns))
                }
                current = rest
            }
            lines.append(current)
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// "2026-09-08T10:00:00Z" → "2026/09/08"; anything else → "".
    private static func day(_ timestamp: String) -> String {
        let day = String(timestamp.prefix(10))
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            return ""
        }
        return day.replacingOccurrences(of: "-", with: "/")
    }
}

/// Work the app carries out for a command: the quests are the marked ones, or the selected one.
public enum QuestLogEffect: Equatable {
    case start([QuestItem])
    case edit(QuestItem)
    case openAttachment(QuestAttachment)
    case removeAttachment(QuestItem, QuestAttachment)
    case delete([QuestItem])
    case copy([QuestItem])
    case focusFilter
    /// Scroll the page by this many of its visible heights (negative is up).
    case scrollPage(Double)
    case close
}

public enum QuestLogCopyText {
    public static func text(for quests: [QuestItem]) -> String {
        quests.map { argument(for: $0.id) }.joined(separator: " ")
    }

    static func argument(for value: String) -> String {
        let safeCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ safeCharacters.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// The part of the Quest Log that has the keys, left to right.
public enum QuestLogArea: Equatable {
    case projects
    case list
    /// The selected quest's files on the page.
    case files
}

/// The Quest Log modal's state: whether it is open, the list of quests the projects and the filter keep, the project
/// filter, the area with the keys, the selection and the quests marked with space.
@Observable
public final class QuestLogStore {
    /// TrackerRepo also carries live sessions; the Quest Log only depends on these display fields.
    private struct ProjectDisplayInput: Equatable {
        var id: String
        var name: String
        var color: String
    }

    public private(set) var isOpen = false
    /// Counts openings, so the view can play its opening once per open and not on later changes.
    public private(set) var openGeneration = 0
    /// The quests the project filter and the text filter keep, newest created first.
    public private(set) var visibleQuests: [QuestItem] = []
    /// The projects with quests, in the user's project order.
    public private(set) var projectRows: [QuestLogProject] = []
    /// The projects the list is filtered to, empty for every quest, as the Dashboard's project filter. It survives closing
    /// the log; a project with no quests left drops out.
    public private(set) var projectFilter: Set<String> = []
    /// The project row the keys are on. It shows only while the project column has the keys.
    public private(set) var projectCursorID: String?
    public private(set) var area = QuestLogArea.list
    public private(set) var selectedID: String?
    public private(set) var focusedAttachmentID: String?
    public var attachmentsFocused: Bool { area == .files }
    public private(set) var markedIDs: Set<String> = []
    /// Bumped when a jump asks the list to scroll to the selection even if it didn't change (`gg` / `G`).
    public private(set) var scrollNonce = 0
    @ObservationIgnored private var keys = ListKeyResolver()
    @ObservationIgnored private var allQuests: [QuestItem] = []
    @ObservationIgnored private var repoDisplayInputs: [ProjectDisplayInput] = []
    @ObservationIgnored private var projectDisplayInputs: [ProjectDisplayInput] = []
    private var projectColors: [String: String] = [:]
    @ObservationIgnored private var filter = QuestListFilter()

    /// A page step keeps a line of overlap; a half page is vim's.
    static let pageStep = 0.9
    static let halfPageStep = 0.5

    public init() {}

    /// The command a press asks of the Quest Log. The list keys (`ListCapabilities.questLog`) come first, so a press
    /// still cancels a pending `g`; then the rows move with the modal keys: j and k, while Tab, ⌃J, ⌃K and ↑/↓ take nothing.
    public func command(for press: Keymap.KeyPress) -> ListCommand? {
        if area == .projects {
            return projectCommand(for: press)
        }
        if let step = ModalKeys.cycleStep(press) {
            moveAttachment(step)
            keys.reset()
            return nil
        }
        if attachmentsFocused {
            if Keymap.matches(press, .open) || Keymap.matches(press, .openExternal) { keys.reset(); return .open }
            if Keymap.matches(press, .backspace) { keys.reset(); return .delete }
        }
        return keys.command(for: press, in: .questLog) ?? modalMove(for: press, count: visibleQuests.count)
    }

    /// The project column's keys, the Dashboard sidebar's: j and k move its cursor, wrapping, `gg` and `G` jump, and Space
    /// ticks a project in or out of the filter. h, l, Return and the quest keys do nothing. Esc clears the filter, or with
    /// none goes back to the list.
    private func projectCommand(for press: Keymap.KeyPress) -> ListCommand? {
        switch keys.command(for: press, in: .questLogProjects) ?? modalMove(for: press, count: projectRows.count) {
        case .move(let delta)?:
            let index = projectRows.firstIndex { $0.id == projectCursorID } ?? 0
            projectCursorID = projectRows[wrappedToEnds(index + delta, count: projectRows.count)].id
        case .jumpToTop?:
            projectCursorID = projectRows.first?.id
        case .jumpToBottom?:
            projectCursorID = projectRows.last?.id
        case .toggleMark?:
            projectCursorID.map(toggleProject)
        case .focusFilter?:
            return .focusFilter
        case .close?:
            if projectFilter.isEmpty {
                focusList()
            } else {
                filterProjects([])
            }
        default:
            break
        }
        return nil
    }

    /// The project column or the list as a modal with no text field: one field per row.
    private func modalMove(for press: Keymap.KeyPress, count: Int) -> ListCommand? {
        let context = ModalKeyContext(
            focus: nil,
            fieldCount: count,
            hasTextFields: false,
            submitting: false,
            submits: false
        )
        switch ModalKeys.command(for: press, in: context) {
        case .nextField?:
            return .move(1)
        case .previousField?:
            return .move(-1)
        case .submit?, .cancel?, .cycle?, .consume?, nil:
            return nil
        }
    }

    public var focusedAttachment: QuestAttachment? {
        selectedQuest?.attachments.first { $0.id == focusedAttachmentID }
    }

    private var selectedQuest: QuestItem? {
        visibleQuests.first { $0.id == selectedID }
    }

    /// l enters the file row; h past its first file returns to the quest list.
    public func moveAttachment(_ delta: Int) {
        keys.reset()
        let attachments = selectedQuest?.attachments ?? []
        guard !attachments.isEmpty else {
            if delta < 0 { focusList() }
            return
        }
        let current = attachments.firstIndex { $0.id == focusedAttachmentID } ?? -1
        let next = current + delta
        area = next >= 0 ? .files : .list
        focusedAttachmentID = next < 0 ? nil : attachments[min(next, attachments.count - 1)].id
    }

    /// ⇧⌘H and ⇧⌘L: the keys go one area left or right, as on the Dashboard, without wrapping. An area with no rows or
    /// files is no stop. False when the keys stay where they were.
    @discardableResult
    public func moveArea(by delta: Int) -> Bool {
        keys.reset()
        let previous = area
        switch (area, delta < 0) {
        case (.projects, false), (.files, true):
            focusList()
        case (.list, true):
            focusProjects()
        case (.list, false):
            moveAttachment(1)
        case (.projects, true), (.files, false):
            break
        }
        return area != previous
    }

    /// The keys go to the list.
    public func focusList() {
        area = .list
        focusedAttachmentID = nil
    }

    /// The cursor stays on its row while that is listed, else it lands on the first ticked project, else on the first.
    private func focusProjects() {
        guard !projectRows.isEmpty else {
            return
        }
        if !projectRows.contains(where: { $0.id == projectCursorID }) {
            projectCursorID = (projectRows.first { projectFilter.contains($0.id) } ?? projectRows[0]).id
        }
        area = .projects
        focusedAttachmentID = nil
    }

    private func leaveFiles() {
        if area == .files {
            focusList()
        }
    }

    public func open() {
        guard !isOpen else {
            return
        }
        isOpen = true
        openGeneration += 1
    }

    public func close() {
        isOpen = false
        focusList()
        markedIDs = []
    }

    /// A click on a project's row: ticks it as Space does, and the project column takes the keys with its cursor there.
    public func clickProject(_ id: String) {
        guard projectRows.contains(where: { $0.id == id }) else {
            return
        }
        keys.reset()
        projectCursorID = id
        focusProjects()
        toggleProject(id)
    }

    /// Ticks a project in or out of the filter: the list shows the ticked projects' quests, every quest while none is
    /// ticked. An ID with no row does nothing.
    public func toggleProject(_ id: String) {
        guard projectRows.contains(where: { $0.id == id }) else {
            return
        }
        filterProjects(projectFilter.symmetricDifference([id]))
    }

    private func filterProjects(_ ids: Set<String>) {
        projectFilter = ids
        regroup()
    }

    /// Takes the snapshot's quests and regroups them under the project filter and the text filter, recovering the selection.
    public func sync(
        quests: [QuestItem],
        repos: [TrackerRepo],
        projects: [TrackerProject] = [],
        filter: QuestListFilter = QuestListFilter()
    ) {
        // Tracker updates include unrelated session changes, so avoid repeating the list search and sort when the
        // Quest Log's content, filter and project display inputs are stable.
        let questsChanged = allQuests != quests
        let filterChanged = self.filter != filter
        let nextRepoInputs = repos.map { ProjectDisplayInput(id: $0.id, name: $0.name, color: $0.color) }
        let nextProjectInputs = projects.map { ProjectDisplayInput(id: $0.id, name: $0.name, color: $0.color) }
        let projectInputsChanged = questsChanged || nextRepoInputs != repoDisplayInputs || nextProjectInputs != projectDisplayInputs
        let previousProjectFilter = projectFilter

        if questsChanged {
            allQuests = quests
        }
        if filterChanged {
            self.filter = filter
        }
        if projectInputsChanged {
            repoDisplayInputs = nextRepoInputs
            projectDisplayInputs = nextProjectInputs

            let colors = QuestDisplayState.projectColors(repos: repos, projects: projects)
            if colors != projectColors {
                projectColors = colors
            }
            let rows = QuestDisplayState.projectRows(quests: quests, repos: repos, projects: projects)
            if rows != projectRows {
                projectRows = rows
            }
        }
        if projectInputsChanged {
            dropMissingProjects()
        }
        if questsChanged || filterChanged || projectFilter != previousProjectFilter {
            regroup()
        }
    }

    /// A project whose row went leaves the filter; the cursor on it lands on the first row, or the keys go back to the list
    /// when no row is left.
    private func dropMissingProjects() {
        let ids = projectRows.map(\.id)
        if !projectFilter.isSubset(of: ids) {
            projectFilter.formIntersection(ids)
        }
        if let cursor = projectCursorID, !ids.contains(cursor) {
            projectCursorID = ids.first
        }
        if ids.isEmpty, area == .projects {
            focusList()
        }
    }

    private func regroup() {
        let next = QuestDisplayState.visibleQuests(quests: allQuests, filter: filter, projectIDs: projectFilter)
        guard next != visibleQuests else {
            return
        }
        let previous = visibleQuests
        let previousSelectedID = selectedID
        let previousFileIndex = selectedQuest?.attachments.firstIndex { $0.id == focusedAttachmentID } ?? 0
        visibleQuests = next
        selectedID = QuestDisplayState.recoveredSelection(current: selectedID, in: next, previouslyDisplayedQuests: previous)
        if previousSelectedID != selectedID {
            leaveFiles()
        } else if attachmentsFocused, focusedAttachment == nil {
            let files = selectedQuest?.attachments ?? []
            focusedAttachmentID = files.isEmpty ? nil : files[min(previousFileIndex, files.count - 1)].id
        }
        markedIDs.formIntersection(next.map(\.id))
    }

    /// Why the list shows nothing: no quests at all, or a search or filter that hid every one.
    public var emptyReason: ListEmptyReason {
        ListEmptyReason.of(total: allQuests.count, shown: visibleQuests.count)
    }

    public func select(_ id: String) {
        guard visibleQuests.contains(where: { $0.id == id }) else {
            return
        }
        selectedID = id
        focusList()
    }

    public var selectedPage: QuestLogPage? {
        guard let quest = visibleQuests.first(where: { $0.id == selectedID }) else {
            return nil
        }
        return QuestLogPage(quest: quest)
    }

    public func projectColor(for quest: QuestItem) -> String {
        guard let projectID = QuestDisplayState.projectKey(of: quest) else {
            return ""
        }
        return projectColors[projectID] ?? ""
    }

    /// The marked quests in list order, or the selected one when nothing is marked.
    public var targets: [QuestItem] {
        let ids = markedIDs.isEmpty ? Set([selectedID].compactMap { $0 }) : markedIDs
        return visibleQuests.filter { ids.contains($0.id) }
    }

    /// Commands act on the focused file, or the quest selection while the list has focus.
    /// Attachment deletion stays in the file area even when a refresh removes its final file.
    public func handle(_ command: ListCommand) -> QuestLogEffect? {
        switch command {
        case .move(let delta):
            leaveFiles()
            selectedID = QuestDisplayState.movedSelection(current: selectedID, delta: delta, in: visibleQuests)
            return nil
        case .jumpToTop:
            jump(atStart: true)
            return nil
        case .jumpToBottom:
            jump(atStart: false)
            return nil
        case .toggleMark:
            if let selectedID, !markedIDs.insert(selectedID).inserted {
                markedIDs.remove(selectedID)
            }
            return nil
        case .close:
            if attachmentsFocused { focusList(); return nil }
            return .close
        case .focusFilter:
            focusList()
            return .focusFilter
        case .page(let direction):
            return scrollPage(direction, step: Self.pageStep)
        case .halfPage(let direction):
            return scrollPage(direction, step: Self.halfPageStep)
        case .start:
            return targets.isEmpty ? nil : .start(targets)
        case .edit:
            return visibleQuests.first { $0.id == selectedID }.map(QuestLogEffect.edit)
        case .delete:
            if attachmentsFocused {
                guard let quest = selectedQuest, let attachment = focusedAttachment else { return nil }
                return .removeAttachment(quest, attachment)
            }
            return targets.isEmpty ? nil : .delete(targets)
        case .open, .openExternal:
            return focusedAttachment.map(QuestLogEffect.openAttachment)
        case .copyID:
            return targets.isEmpty ? nil : .copy(targets)
        case .copyURL, .copyPath, .jumpToTopPrefix, .openDiff, .refresh, .editRepo, .previousTab, .nextTab:
            return nil
        }
    }

    /// How many quests the menu of the row `id` acts on.
    public func menuCount(for id: String) -> Int { RowMenuTargets.ids(for: id, marked: markedIDs).count }

    /// An item of a quest row's context menu. The row is selected as a click selects it, then the item does what its key does, on the
    /// marked quests when the row is one of them, else on the row's own (`RowMenuTargets`).
    public func runMenu(_ action: QuestMenuAction, on id: String) -> QuestLogEffect? {
        guard let quest = visibleQuests.first(where: { $0.id == id }) else {
            return nil
        }
        select(id)
        let ids = RowMenuTargets.ids(for: id, marked: markedIDs)
        let quests = visibleQuests.filter { ids.contains($0.id) }
        switch action {
        case .start: return .start(quests)
        case .edit: return .edit(quest)
        case .copyID: return .copy(quests)
        case .toggleMark: return handle(.toggleMark)
        case .delete: return .delete(quests)
        }
    }

    /// An item of the context menu of a file on the selected quest's page.
    public func runMenu(_ action: QuestAttachmentMenuAction, onAttachment id: String) -> QuestLogEffect? {
        guard let quest = selectedQuest, let attachment = quest.attachments.first(where: { $0.id == id }) else {
            return nil
        }
        switch action {
        case .open: return .openAttachment(attachment)
        case .remove: return .removeAttachment(quest, attachment)
        }
    }

    private func scrollPage(_ direction: Int, step: Double) -> QuestLogEffect? {
        guard selectedID != nil else {
            return nil
        }
        return .scrollPage(Double(direction) * step)
    }

    private func jump(atStart: Bool) {
        guard let id = QuestDisplayState.edgeSelection(atStart: atStart, in: visibleQuests) else {
            return
        }
        selectedID = id
        focusList()
        scrollNonce &+= 1
    }
}
