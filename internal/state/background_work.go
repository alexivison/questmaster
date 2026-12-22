package state

import "slices"

// maxBackgroundIDs bounds each ID list. Callers only ask whether a list is empty,
// so what is past the cap loses nothing.
const maxBackgroundIDs = 32

// WorkRunning reports whether something the agent started is still running after its
// turn ended: a sub-agent or a background task. The state is "done" all the same, so
// that the session still gets its alerts. A scheduled wakeup is not running work: a
// recurring one never ends (SessionCrons).
func (p PaneState) WorkRunning() bool {
	return len(p.ActiveSubagents) > 0 || len(p.BackgroundTasks) > 0
}

// AddBackgroundID returns ids with id added, unless it is empty, already there or
// past the cap.
func AddBackgroundID(ids []string, id string) []string {
	if id == "" || len(ids) >= maxBackgroundIDs || slices.Contains(ids, id) {
		return ids
	}
	return append(slices.Clone(ids), id)
}
