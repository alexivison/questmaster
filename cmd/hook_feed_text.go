package cmd

import (
	"path/filepath"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// What a hook writes in words: the tracker's short activity, an action entry's
// detail and a blocked status entry's reason.

const (
	// activityRunes is how much of a command, pattern or name the activity keeps.
	activityRunes = 60
	// detailRunes is how much of it an action entry keeps.
	detailRunes = 200
)

// toolCall is what a hook payload says about one tool call, or one wait: the word
// its activity leads with and the command, pattern, path or message it names. With
// no word, text stands alone.
type toolCall struct {
	word string
	arg  string
	path bool
	text string
}

// activity is the tracker's snippet: "Word: arg" cut short, a file by its name alone.
func (c toolCall) activity() string {
	switch {
	case c.word == "":
		return c.text
	case c.path:
		return c.word + ": " + truncatePath(c.arg)
	}
	return c.word + ": " + truncatePromptLine(c.arg)
}

// line is "Word: arg" for the feed: the arg's first line, uncut and with
// credentials redacted. A path under cwd reads relative to it; anything else loses
// its leading env assignments, as in the activity. "" when there is nothing to name.
func (c toolCall) line(cwd string) string {
	if c.word == "" {
		return ""
	}
	arg, _, _ := strings.Cut(strings.TrimSpace(c.arg), "\n")
	arg = strings.TrimRight(arg, "\r")
	if c.path {
		arg = redactCredentials(relativeToDir(cwd, arg))
	} else {
		// Redacted first: stripping a quoted assignment can leave half of its value.
		arg = stripLeadingEnvAssignments(redactCredentials(arg))
	}
	if arg == "" {
		return ""
	}
	return c.word + ": " + arg
}

// detail is line cut to detailRunes of the arg: an action entry's summary.
func (c toolCall) detail(cwd string) string {
	return cutRunes(c.line(cwd), len(c.word)+len(": ")+detailRunes)
}

// relativeToDir is path relative to dir when it is under it, else path as given.
func relativeToDir(dir, path string) string {
	if dir == "" || !filepath.IsAbs(path) {
		return path
	}
	rel, err := filepath.Rel(dir, path)
	if err != nil || rel == "." || !filepath.IsLocal(rel) {
		return path
	}
	return rel
}

// cutRunes is the first limit characters of s.
func cutRunes(s string, limit int) string {
	count := 0
	for i := range s {
		if count == limit {
			return s[:i]
		}
		count++
	}
	return s
}

// addActionEntry adds a tool call's feed entry. summary is the call's detail; it is
// left out when the event's activity, which the feed falls back to, says the same.
func addActionEntry(event *state.StateEvent, pane *state.PaneState, tool, summary string, at time.Time) {
	entry := addChatEntryAt(event, pane, "action", tool, at)
	if entry != nil && summary != "" && summary != event.Activity {
		entry["chat_summary"] = summary
	}
}

func addVisibleStatus(event *state.StateEvent, pane *state.PaneState, status, reason string) {
	addVisibleStatusAt(event, pane, status, reason, time.Time{})
}

// addVisibleStatusAt adds a status entry unless the last one said the same. reason
// is what a blocked agent waits on, "" when the harness named nothing; no other
// status carries it.
func addVisibleStatusAt(event *state.StateEvent, pane *state.PaneState, status, reason string, timestamp time.Time) {
	if status != "working" && status != "done" && status != "blocked" {
		return
	}
	if pane.LastChatStatus == status {
		return
	}
	entry := addChatEntryAt(event, pane, "status", status, timestamp)
	if entry != nil && status == "blocked" && reason != "" {
		entry["chat_reason"] = workerfeed.CapText(reason)
	}
	pane.LastChatStatus = status
}
