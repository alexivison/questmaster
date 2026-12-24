import AppKit
import QuestmasterCore

@MainActor
final class MenuController {
    private var commandKeyMonitor: Any?

    func installMainMenu(target: AnyObject, actions: MenuActions) {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(commandMenuItem(Keymap.Command.settings, action: actions.openSettings, target: target))
        appMenu.addItem(commandMenuItem(Keymap.Command.openGhosttyConfig, action: actions.openGhosttyConfig, target: target))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(commandMenuItem(Keymap.Command.quitQuestmaster, action: #selector(NSApplication.terminate(_:))))
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let sessionItem = NSMenuItem()
        let sessionMenu = NSMenu(title: "Session")
        sessionMenu.addItem(commandMenuItem(Keymap.Command.newSession, action: actions.openNewSession, target: target))
        sessionMenu.addItem(commandMenuItem(Keymap.Command.newQuest, action: actions.openNewQuest, target: target))
        sessionMenu.addItem(commandMenuItem(Keymap.Command.newTerminal, action: actions.openNewTerminal, target: target))
        sessionMenu.addItem(commandMenuItem(Keymap.Command.newMasterSession, action: actions.openNewMasterSession, target: target))
        sessionMenu.addItem(NSMenuItem.separator())
        for (index, binding) in Keymap.Command.selectSession.enumerated() {
            let item = commandMenuItem(binding, action: actions.selectSession, target: target)
            item.tag = index + 1
            sessionMenu.addItem(item)
        }
        sessionMenu.addItem(NSMenuItem.separator())
        sessionMenu.addItem(commandMenuItem(Keymap.Command.returnToMaster, action: actions.returnToMaster, target: target))
        sessionMenu.addItem(commandMenuItem(Keymap.Command.editFocusedSession, action: actions.editFocusedSession, target: target))
        sessionMenu.addItem(commandMenuItem(Keymap.Command.editFocusedRepo, action: actions.editFocusedRepo, target: target))
        sessionMenu.addItem(commandMenuItem(Keymap.Command.deleteFocusedSession, action: actions.deleteFocusedSession, target: target))
        sessionItem.submenu = sessionMenu
        mainMenu.addItem(sessionItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleZenMode, action: actions.toggleZenMode, target: target))
        viewMenu.addItem(NSMenuItem.separator())
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleDashboard, action: actions.toggleDashboard, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleTracker, action: actions.toggleTracker, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.focusTerminal, action: actions.focusTerminal, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleDock, action: actions.toggleDock, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleRightColumn, action: actions.toggleRightColumn, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleDashboardTerminal, action: actions.toggleDashboardTerminal, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleQuestLog, action: actions.toggleQuestLog, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleWorkerChatDock, action: actions.toggleWorkerChatDock, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.previousWorkerTab, action: actions.previousWorkerTab, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.nextWorkerTab, action: actions.nextWorkerTab, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleWatcherDock, action: actions.toggleWatcherDock, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.widenDock, action: actions.widenDock, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.narrowDock, action: actions.narrowDock, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.toggleCaffeine, action: actions.toggleCaffeine, target: target))
        viewMenu.addItem(NSMenuItem.separator())
        viewMenu.addItem(commandMenuItem(Keymap.Command.focusRegionLeft, action: actions.focusRegionLeft, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.focusRegionRight, action: actions.focusRegionRight, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.focusDockTop, action: actions.focusDockTop, target: target))
        viewMenu.addItem(commandMenuItem(Keymap.Command.focusDockBottom, action: actions.focusDockBottom, target: target))
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        // The window answers both, from the focused field's own undo manager, and disables them when it has nothing to undo.
        editMenu.addItem(commandMenuItem(Keymap.Command.undo, action: NSSelectorFromString("undo:")))
        editMenu.addItem(commandMenuItem(Keymap.Command.redo, action: NSSelectorFromString("redo:")))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(commandMenuItem(Keymap.Command.cut, action: #selector(NSText.cut(_:))))
        editMenu.addItem(commandMenuItem(Keymap.Command.copy, action: #selector(NSText.copy(_:))))
        editMenu.addItem(commandMenuItem(Keymap.Command.paste, action: #selector(NSText.paste(_:))))
        editMenu.addItem(commandMenuItem(Keymap.Command.selectAll, action: #selector(NSText.selectAll(_:))))
        editMenu.addItem(commandMenuItem(Keymap.Command.copySessionID, action: actions.copySessionID, target: target))
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    /// Runs the commands whose keys the Ghostty terminal would consume as a key equivalent before the menu sees them.
    /// Their menu items stay for discoverability and the mouse; a key press the monitor handles never reaches the menu,
    /// so it can't run twice. A held key (a repeat) is swallowed without running again.
    func installCommandKeyMonitor(_ actions: CommandKeyActions) {
        guard commandKeyMonitor == nil else {
            return
        }
        commandKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: Self.commandKeyHandler(actions))
    }

    /// What the monitor does with a key press: nil when a chord of `actions` took it, the event itself otherwise. A chord
    /// that doesn't handle the press right now (`CommandKeyAction.handles`) is returned like any other key.
    static func commandKeyHandler(_ actions: CommandKeyActions) -> (NSEvent) -> NSEvent? {
        let table = actions.table
        return { event in
            let window = (event.window ?? NSApp.keyWindow) as? ShellWindow
            guard window?.modalHost?.isDrawing != true else { return event }
            guard let match = table.first(where: { matches(event, binding: $0.binding) }), match.action.handles() else {
                return event
            }
            if !event.isARepeat {
                match.action.run()
            }
            return nil
        }
    }

    func stop() {
        if let commandKeyMonitor {
            NSEvent.removeMonitor(commandKeyMonitor)
            self.commandKeyMonitor = nil
        }
    }

    private func commandMenuItem(_ binding: Keymap.CommandBinding, action: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: binding.title, action: action, keyEquivalent: binding.keyEquivalent)
        item.target = target
        item.keyEquivalentModifierMask = Self.modifierFlags(for: binding.modifiers)
        return item
    }

    private static func matches(_ event: NSEvent, binding: Keymap.CommandBinding) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Caps Lock doesn't change a chord, here or in the menu.
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        return key == binding.keyEquivalent.lowercased()
            && flags == modifierFlags(for: binding.modifiers)
    }

    private static func modifierFlags(for modifiers: [Keymap.Modifier]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for modifier in modifiers {
            switch modifier {
            case .command:
                flags.insert(.command)
            case .control:
                flags.insert(.control)
            case .option:
                flags.insert(.option)
            case .shift:
                flags.insert(.shift)
            }
        }
        return flags
    }
}

/// One chord of the key monitor. `handles` is its scope, asked on every press (a held key too) and decided in Core: a
/// chord that doesn't handle the press lets the event go on, untouched, to the focused responder.
struct CommandKeyAction {
    let handles: () -> Bool
    let run: () -> Void

    /// A chord that works from every region.
    static func anywhere(_ run: @escaping () -> Void) -> CommandKeyAction {
        CommandKeyAction(handles: { true }, run: run)
    }
}

/// What each command-key chord does while the terminal has the keys: the commands that go through
/// `MenuController.installCommandKeyMonitor`, one entry each so none can be left out.
struct CommandKeyActions {
    let focusRegionLeft: CommandKeyAction
    let focusRegionRight: CommandKeyAction
    let focusDockTop: CommandKeyAction
    let focusDockBottom: CommandKeyAction
    let toggleZenMode: CommandKeyAction
    let toggleDashboard: CommandKeyAction
    let toggleWatcherDock: CommandKeyAction
    let returnToMaster: CommandKeyAction
    let previousWorkerTab: CommandKeyAction
    let nextWorkerTab: CommandKeyAction
    let toggleDashboardTerminal: CommandKeyAction

    var table: [(binding: Keymap.CommandBinding, action: CommandKeyAction)] {
        [
            (Keymap.Command.focusRegionLeft, focusRegionLeft),
            (Keymap.Command.focusRegionRight, focusRegionRight),
            (Keymap.Command.focusDockTop, focusDockTop),
            (Keymap.Command.focusDockBottom, focusDockBottom),
            (Keymap.Command.toggleZenMode, toggleZenMode),
            (Keymap.Command.toggleDashboard, toggleDashboard),
            (Keymap.Command.toggleWatcherDock, toggleWatcherDock),
            (Keymap.Command.returnToMaster, returnToMaster),
            (Keymap.Command.previousWorkerTab, previousWorkerTab),
            (Keymap.Command.nextWorkerTab, nextWorkerTab),
            (Keymap.Command.toggleDashboardTerminal, toggleDashboardTerminal),
        ]
    }
}

struct MenuActions {
    let openNewSession: Selector
    let openNewQuest: Selector
    let openSettings: Selector
    let openGhosttyConfig: Selector
    let openNewTerminal: Selector
    let openNewMasterSession: Selector
    let editFocusedSession: Selector
    let editFocusedRepo: Selector
    let deleteFocusedSession: Selector
    let selectSession: Selector
    let returnToMaster: Selector
    let toggleZenMode: Selector
    let toggleDashboard: Selector
    let toggleTracker: Selector
    let focusTerminal: Selector
    let toggleDock: Selector
    let toggleRightColumn: Selector
    let toggleDashboardTerminal: Selector
    let toggleQuestLog: Selector
    let toggleWorkerChatDock: Selector
    let previousWorkerTab: Selector
    let nextWorkerTab: Selector
    let toggleWatcherDock: Selector
    let focusDockTop: Selector
    let focusDockBottom: Selector
    let widenDock: Selector
    let narrowDock: Selector
    let toggleCaffeine: Selector
    let copySessionID: Selector
    let focusRegionLeft: Selector
    let focusRegionRight: Selector
}
