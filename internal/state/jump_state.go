//go:build linux || darwin

package state

import (
	"errors"
	"fmt"
	"time"
)

// LastKindTUIDialogWait is the LastKind of the blocked row a jump leaves when the
// TUI never opened its inbox (MarkTUIWaitingOnDialogAt). The next SessionStart
// hook clears it, which a worker blocked on anything else does not get (a hook
// that says "starting" is dropped for a working or blocked pane).
const LastKindTUIDialogWait = "TUIDialogWait"

// tuiSwitchingExtra is the manifest extra a launcher sets while it stops its
// headless harness for a jump to the TUI. It holds the time the stop began.
const tuiSwitchingExtra = "tui_switching_since"

// tuiSwitchingMaxAge bounds how long the flag counts: a launcher that died
// mid-switch must not leave the real exit unrecorded for good. A stop takes at
// most about 14 s.
const tuiSwitchingMaxAge = 30 * time.Second

// MarkTUISwitching records that the launcher is stopping its harness to jump to
// the TUI. Until the launcher records the mode (or fails the switch), the harness's
// exit hook (SessionEnd) leaves the row alone: the worker is not stopping, it is
// changing mode, and the launcher seeds the row itself.
func MarkTUISwitching(store *Store, id string, now time.Time) error {
	return store.Update(id, func(m *Manifest) { SetTUISwitching(m, now) })
}

// SetTUISwitching sets the switching flag, for use inside a manifest update.
func SetTUISwitching(m *Manifest, now time.Time) {
	m.SetExtra(tuiSwitchingExtra, now.UTC().Format(time.RFC3339Nano))
}

// ClearTUISwitching drops the switching flag, for use inside a manifest update.
func ClearTUISwitching(m *Manifest) {
	delete(m.Extra, tuiSwitchingExtra)
}

// TUISwitching reports whether the manifest carries a switching flag younger
// than the bound.
func TUISwitching(m Manifest, now time.Time) bool {
	since, err := time.Parse(time.RFC3339Nano, m.ExtraString(tuiSwitchingExtra))
	if err != nil {
		return false
	}
	age := now.Sub(since)
	return age >= -tuiSwitchingMaxAge && age <= tuiSwitchingMaxAge
}

// SeedAgentStartingAt moves the agent pane to the state a fresh launch seeds
// ("starting", which folds to idle once nothing follows), whatever the headless
// run's exit left there. A jump to the TUI stops the headless harness, whose
// SessionEnd hook marks the row stopped, and the TUI's own SessionStart hook is
// a second or so away: seeding before the exec keeps a row that is switching from
// reading as a worker that died. The hook that ended the headless run is older
// than the seed, so it cannot overwrite it.
func SeedAgentStartingAt(root, id, agentName string, now time.Time) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if now.IsZero() {
		now = time.Now()
	}
	now = now.UTC()
	return withStateLock(root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane := ss.Panes["agent"]
		ClearRunningTools(&pane)
		pane.Role, pane.Agent = "agent", agentName
		pane.State, pane.Activity, pane.Tool, pane.LastKind = "starting", "started", "", "SessionStart"
		pane.BlockedSince, pane.BlockedAlerted = time.Time{}, false
		pane.WorkingSince, pane.LastWorkActivity, pane.InactivityAlerted = time.Time{}, time.Time{}, false
		pane.ActiveSubagents, pane.ActiveSubagentStartedAt = nil, nil
		pane.BackgroundTasks, pane.SessionCrons = nil, nil
		pane.DiedAt = time.Time{}
		pane.CompactingSince, pane.CompactingTrigger = time.Time{}, ""
		pane.LastEvent, pane.Seq = now, now.UnixNano()
		// The next turn's own status entry must not be skipped as a repeat.
		pane.LastChatStatus = ""
		ss.Panes["agent"] = pane
		ss.SeenAt = now
		return writeSessionStateLocked(root, id, ss)
	})
}

// LastKindRelaunchFailed is the LastKind of the stopped row MarkAgentStoppedAt
// leaves when a relaunch failed after the old process had been stopped.
const LastKindRelaunchFailed = "RelaunchFailed"

// LastKindPaneDied is the LastKind of the stopped row MarkAgentPaneDiedAt leaves
// for an agent whose process died with no exit hook to say so.
const LastKindPaneDied = "PaneDied"

// MarkAgentStoppedAt marks the agent pane stopped, with activity (the reason) as
// its text, for a worker whose process a relaunch stopped and could not replace.
// Hooks cannot say it: the switching flag kept the old process's exit hook from
// marking the row, and the new process never started, so a row left alone would
// read as an idle worker whose pane is dead. It clears the working and blocked
// bookkeeping, as a stop does, and logs one "stopped" event. The next hook from a
// process that does start (a Continue) overwrites it.
func MarkAgentStoppedAt(root, id, agentName, activity string, now time.Time) error {
	return markAgentStoppedAt(root, id, agentName, activity, LastKindRelaunchFailed, now, now)
}

// MarkAgentPaneDiedAt is MarkAgentStoppedAt for an agent whose pane is dead and
// whose row no hook marked stopped (a SIGKILL, a crash, a Codex TUI that quit:
// none has an exit hook). activity says how the process ended. diedAt is when the
// pane died, or zero for a process that left cleanly, as a TUI the user quit does:
// its master is not told.
func MarkAgentPaneDiedAt(root, id, agentName, activity string, diedAt, now time.Time) error {
	return markAgentStoppedAt(root, id, agentName, activity, LastKindPaneDied, diedAt, now)
}

func markAgentStoppedAt(root, id, agentName, activity, kind string, diedAt, now time.Time) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if now.IsZero() {
		now = time.Now()
	}
	now = now.UTC()
	return withStateLock(root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane := ss.Panes["agent"]
		ClearRunningTools(&pane)
		pane.Role, pane.Agent = "agent", agentName
		pane.State, pane.Activity, pane.Tool, pane.LastKind = "stopped", activity, "", kind
		pane.DiedAt = diedAt.UTC()
		pane.BlockedSince, pane.BlockedAlerted = time.Time{}, false
		pane.WorkingSince, pane.LastWorkActivity, pane.InactivityAlerted = time.Time{}, time.Time{}, false
		pane.ActiveSubagents, pane.ActiveSubagentStartedAt = nil, nil
		pane.BackgroundTasks, pane.SessionCrons = nil, nil
		pane.LastEvent, pane.Seq = now, now.UnixNano()
		// The next turn's own status entry must not be skipped as a repeat.
		pane.LastChatStatus = ""
		ss.Panes["agent"] = pane
		ss.SeenAt = now
		ev := StateEvent{
			Ts: now, Agent: agentName, Role: "agent", Action: "stopped",
			State: "stopped", Activity: activity, Kind: kind,
		}
		appendErr := appendSessionEvent(root, id, ev)
		writeErr := writeSessionStateLocked(root, id, ss)
		return errors.Join(appendErr, writeErr)
	})
}

// MarkTUIWaitingOnDialogAt marks a jumped worker's row blocked, with activity as
// its text, because its TUI did not open its inbox in the time a jump waits: the
// usual cause is a dialog in its pane (Claude's workspace-trust prompt for a
// folder it has not seen), which no hook reports and nothing in Questmaster
// answers. A blocked row is what raises the master's attention alert.
//
// It applies only while the TUI has said nothing: a row that a hook has touched
// since notBefore belongs to a TUI that is up (SessionStart only fires once any
// trust dialog is answered), and a row that is already working or blocked is left.
// It reports whether it marked the row. The next SessionStart hook clears the mark
// (LastKindTUIDialogWait), and so does any other hook event.
func MarkTUIWaitingOnDialogAt(root, id, agentName, activity string, notBefore, now time.Time) (bool, error) {
	if !IsValidSessionID(id) {
		return false, fmt.Errorf("invalid session id: %q", id)
	}
	if now.IsZero() {
		now = time.Now()
	}
	now = now.UTC()
	marked := false
	err := withStateLock(root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane := ss.Panes["agent"]
		if pane.State == "working" || pane.State == "blocked" || pane.LastEvent.After(notBefore) {
			return nil
		}
		ClearRunningTools(&pane)
		pane.Role, pane.Agent = "agent", agentName
		pane.State, pane.Activity, pane.Tool, pane.LastKind = "blocked", activity, "", LastKindTUIDialogWait
		pane.BlockedSince, pane.BlockedAlerted = now, false
		pane.WorkingSince, pane.LastWorkActivity, pane.InactivityAlerted = time.Time{}, time.Time{}, false
		pane.LastEvent, pane.Seq = now, now.UnixNano()
		// The caller records the blocked status entry for the Worker Log.
		pane.LastChatStatus = "blocked"
		ss.Panes["agent"] = pane
		ss.SeenAt = now
		ev := StateEvent{
			Ts: now, Agent: agentName, Role: "agent", Action: "blocked",
			State: "blocked", Activity: activity, Kind: LastKindTUIDialogWait,
		}
		appendErr := appendSessionEvent(root, id, ev)
		writeErr := writeSessionStateLocked(root, id, ss)
		marked = writeErr == nil
		return errors.Join(appendErr, writeErr)
	})
	return marked, err
}
