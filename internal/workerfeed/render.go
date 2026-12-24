//go:build linux || darwin

package workerfeed

import (
	"fmt"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func RenderText(entries []Entry, expandTools bool) string {
	var out strings.Builder
	lastHeader := ""
	write := func(entry Entry, text string) {
		header := entry.Timestamp.Local().Format("15:04")
		if header != lastHeader {
			if out.Len() > 0 {
				out.WriteByte('\n')
			}
			fmt.Fprintf(&out, "[%s]\n", header)
			lastHeader = header
		}
		fmt.Fprintf(&out, "%s: %s\n", displayName(entry), text)
	}
	entries = foldTasks(entries)
	for i := 0; i < len(entries); {
		entry := entries[i]
		if entry.Kind == "action" && !expandTools {
			counts := make(map[string]int)
			order := make([]string, 0, 3)
			j := i
			for j < len(entries) && entries[j].Kind == "action" && entries[j].WorkerID == entry.WorkerID {
				tool := entries[j].Text
				if _, exists := counts[tool]; !exists {
					order = append(order, tool)
				}
				counts[tool]++
				j++
			}
			parts := make([]string, 0, len(order))
			for _, tool := range order {
				label := "[" + tool + "]"
				if counts[tool] > 1 {
					label += fmt.Sprintf("(x%d)", counts[tool])
				}
				parts = append(parts, label)
			}
			write(entry, "Cast "+strings.Join(parts, " "))
			i = j
			continue
		}
		write(entry, renderEntry(entry, expandTools))
		i++
	}
	return strings.TrimRight(out.String(), "\n")
}

func renderEntry(entry Entry, expandTools bool) string {
	switch entry.Kind {
	case "action":
		if expandTools && entry.Summary != "" {
			return "Cast [" + entry.Text + "] — " + entry.Summary
		}
		return "Cast [" + entry.Text + "]"
	case "status":
		label := map[string]string{"working": "Working", "done": "Done", "blocked": "Blocked"}[entry.Text]
		return "Received status [" + label + "]"
	case "summon":
		if entry.Summary != "" {
			return entry.Text + " — " + entry.Summary
		}
		return entry.Text
	case "report":
		return "[Report] " + entry.Text
	case "instructions":
		return "[Instructions] " + entry.Text
	case KindThinking:
		return "[Thinking] " + entry.Text
	case KindGuard:
		return guardText(entry)
	case KindMode:
		return "[Mode] " + modeText(entry)
	case KindCompact:
		return "[Compact] " + compactText(entry)
	case "message", "say":
		return entry.Text
	default:
		return entry.Text
	}
}

// foldTasks puts each task entry on its sub-agent's summon and drops it, so it
// prints no line of its own. It leaves entries as they are.
func foldTasks(entries []Entry) []Entry {
	tasks := make(map[[2]string]string)
	for _, entry := range entries {
		if entry.Kind == KindTask {
			tasks[[2]string{entry.WorkerID, entry.SubagentID}] = entry.Text
		}
	}
	folded := make([]Entry, 0, len(entries))
	for _, entry := range entries {
		switch entry.Kind {
		case KindTask:
			continue
		case "summon":
			if task := tasks[[2]string{entry.WorkerID, entry.SubagentID}]; task != "" && entry.Summary == "" {
				entry.Summary = task
			}
		}
		folded = append(folded, entry)
	}
	return folded
}

// modeText is how a mode entry reads: "Switched to TUI", "Returned to headless
// (idle)". An entry with no reason, or one a newer version wrote, reads without it.
func modeText(entry Entry) string {
	text := "Switched to TUI"
	if entry.Text == state.ModeHeadless {
		text = "Returned to headless"
	} else if entry.Text != state.ModeTUI {
		text = "Switched to " + entry.Text
	}
	if entry.Reason != "" {
		text += " (" + entry.Reason + ")"
	}
	return text
}

// compactText is how a compact entry reads: "Compacting (auto)", "Compacted (manual, 12.3s)",
// "Compaction failed (auto, 3s)", "Compaction ended (manual)". An unknown text, as a newer
// version might write, reads as it is.
func compactText(entry Entry) string {
	text := entry.Text
	switch entry.Text {
	case "compacting":
		text = "Compacting"
	case "compacted":
		text = "Compacted"
	case "failed":
		text = "Compaction failed"
	case "ended":
		text = "Compaction ended"
	}
	var notes []string
	if entry.Reason != "" {
		notes = append(notes, entry.Reason)
	}
	if entry.DurationMS > 0 {
		notes = append(notes, (time.Duration(entry.DurationMS) * time.Millisecond).Round(100*time.Millisecond).String())
	}
	if len(notes) > 0 {
		text += " (" + strings.Join(notes, ", ") + ")"
	}
	return text
}

// guardText is how a blocked call reads: the command, the rule in a parenthesised note,
// then the grant ID that approves it.
func guardText(entry Entry) string {
	text := "Blocked by [Guard]: " + entry.Text
	if entry.Reason != "" {
		text += " (" + entry.Reason + ")"
	}
	if entry.Grant != "" {
		text += " — grant " + entry.Grant
	}
	return text
}

func displayName(entry Entry) string {
	name := strings.TrimSpace(entry.WorkerTitle)
	if name == "" {
		name = entry.WorkerID
	}
	return name
}
