package state

import "time"

// A compaction's trigger, as a tracker row and a feed entry carry it.
const (
	CompactTriggerManual = "manual"
	CompactTriggerAuto   = "auto"
)

// CompactTrigger maps a harness's reason for a compaction to the trigger
// Questmaster records: Claude and Codex send "manual" or "auto", Pi "manual",
// "threshold" or "overflow". Everything that is not manual and not automatic
// reads as manual, the user's own /compact.
func CompactTrigger(reason string) string {
	switch reason {
	case "auto", "threshold", "overflow":
		return CompactTriggerAuto
	default:
		return CompactTriggerManual
	}
}

// Compacting says an agent is compacting its context now: the overlay a tracker
// row, `questmaster session status` and `questmaster worker ls` carry beside the pane's
// State, which a compaction leaves alone. It is omitted when the agent is not
// compacting.
type Compacting struct {
	Since   time.Time `json:"since"`
	Trigger string    `json:"trigger"`
}

// CompactingOf is the pane's compaction overlay, nil when it is not compacting.
func CompactingOf(since time.Time, trigger string) *Compacting {
	if since.IsZero() {
		return nil
	}
	return &Compacting{Since: since.UTC(), Trigger: trigger}
}
