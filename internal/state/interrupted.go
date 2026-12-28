//go:build linux || darwin

package state

import (
	"fmt"
	"time"
)

// InterruptedActivity is the activity of a row whose turn was stopped.
const InterruptedActivity = "Interrupted"

// MarkInterruptedAt ends the row of a turn that was stopped at sentAt and seen to
// end, for a harness whose interrupt hook did not say so (an install without it).
// A row the hook already ended is left, and so is one that began working after
// sentAt. It reports whether it wrote.
func MarkInterruptedAt(root, id string, sentAt, now time.Time) (bool, error) {
	if !IsValidSessionID(id) {
		return false, fmt.Errorf("invalid session id: %q", id)
	}
	now = now.UTC()
	marked := false
	err := withStateLock(root, id, func() error {
		ss, err := loadSessionStateAt(root, id)
		if err != nil || ss == nil {
			return err
		}
		pane, ok := ss.Panes["agent"]
		if !ok {
			return nil
		}
		working := pane.State == "working" && pane.WorkingSince.Before(sentAt)
		starting := pane.State == "starting" && pane.LastEvent.Before(sentAt)
		if !working && !starting {
			return nil
		}
		ClearRunningTools(&pane)
		pane.State, pane.Activity, pane.Tool, pane.PiProgress = "idle", InterruptedActivity, "", ""
		pane.WorkingSince, pane.LastWorkActivity, pane.InactivityAlerted = time.Time{}, time.Time{}, false
		pane.BlockedSince, pane.BlockedAlerted = time.Time{}, false
		pane.TurnEndedAt, pane.TurnInterrupted = now, true
		pane.LastEvent, pane.Seq = now, now.UnixNano()
		pane.ClearEndedThinking()
		ss.Panes["agent"] = pane
		ss.SeenAt = now
		ev := StateEvent{
			Ts: now, Agent: pane.Agent, Role: "agent", Action: "interrupted",
			State: "idle", Activity: InterruptedActivity, Kind: "Interrupt",
		}
		if err := appendSessionEvent(root, id, ev); err != nil {
			return err
		}
		marked = true
		return writeSessionStateLocked(root, id, ss)
	})
	return marked, err
}
