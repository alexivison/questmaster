//go:build linux || darwin

package pendingprompt

import "cmp"

// Spawn is the start of the process the harness spawned for a prompt, as the
// kernel recorded it: what orders a session's prompts. A harness queues its
// dialogs in the order it spawns these, while processes spawned together reach
// Publish in any order.
type Spawn struct {
	// Started is comparable only between processes of one boot, in the unit
	// the kernel counts in.
	Started int64 `json:"started,omitempty"`
	PID     int   `json:"pid,omitempty"`
}

func (s Spawn) compare(other Spawn) int {
	return cmp.Or(cmp.Compare(s.Started, other.Started), cmp.Compare(s.PID, other.PID))
}
