package tuiscreen

import (
	"regexp"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Box is what a TUI's screen says about its input box once a send has typed its text.
type Box int

const (
	// BoxUnknown means the screen shows no input box this check knows, or one that
	// holds something other than the sent text: a dialog, a draft, a part of the text.
	BoxUnknown Box = iota
	// BoxEmpty means the input box is there and holds no typed text.
	BoxEmpty
	// BoxHolds means the input box holds the sent text and nothing else.
	BoxHolds
)

// InputBox reads a TUI pane's visible screen (tmux.Client.CaptureScreen) for whether
// the input box still holds text, which a send has just typed. A send presses Enter
// again on BoxHolds, and Enter in a dialog picks an option, so BoxHolds needs the whole
// box to be the text and no dialog hint near it; anything else is BoxUnknown.
//
// White space is not compared: the TUIs wrap a long text and indent its further lines.
// Claude shows a long or many-lined paste as a chip, which counts when it names as many
// line breaks as text has. A slash command never counts as held: it opens a menu while
// it is typed, and may open a picker when it is sent.
//
// A working TUI is read too. Claude's and Pi's boxes were seen live, idle and working;
// Codex's is from its source and one idle pane.
func InputBox(harness, screen, text string) Box {
	lines := screenLines(screen)
	switch harness {
	case "claude":
		return ruledBox(lines, "❯", text)
	case "pi":
		return ruledBox(lines, "", text)
	case "codex":
		return composerBox(lines, "›", text)
	}
	return BoxUnknown
}

// ruledBox reads an input box drawn between the screen's last two rules.
func ruledBox(lines []screenLine, marker, text string) Box {
	var rules []int
	for i, line := range lines {
		if isRule(line) || marker == "" && isWorkingRule(line) {
			rules = append(rules, i)
		}
	}
	if len(rules) < 2 {
		return BoxUnknown
	}
	top, bottom := rules[len(rules)-2], rules[len(rules)-1]
	box, status := lines[top+1:bottom], lines[bottom+1:]
	if len(box) == 0 || len(status) > maxStatusLines ||
		dialogHint(box) != "" || dialogHintExcept(status, workingHint) != "" {
		return BoxUnknown
	}
	return boxState(box, marker, text)
}

// composerBox reads Codex's composer: the last line that opens with marker and the
// lines its text wraps to, with a blank line and an indented footer below. The
// transcript opens the user's messages with the same marker, but what follows one
// starts at the left edge.
func composerBox(lines []screenLine, marker, text string) Box {
	top := -1
	for i, line := range lines {
		if strings.HasPrefix(strings.TrimSpace(line.plain), marker) {
			top = i
		}
	}
	if top < 0 {
		return BoxUnknown
	}
	end := top + 1
	for end < len(lines) && strings.TrimSpace(lines[end].plain) != "" {
		end++
	}
	footer := lines[end:]
	if len(footer) >= codexFooterLines {
		return BoxUnknown
	}
	for _, line := range footer {
		if line.plain != "" && !strings.HasPrefix(line.plain, " ") {
			return BoxUnknown
		}
	}
	// A working Codex prints its hint above the composer.
	above := lines[max(0, top-3):top]
	if dialogHintExcept(above, workingHint) != "" || dialogHint(lines[top:]) != "" {
		return BoxUnknown
	}
	return boxState(lines[top:end], marker, text)
}

// boxState compares the lines of an input box with text.
func boxState(box []screenLine, marker, text string) Box {
	empty := inputEmpty(box[0], marker)
	for _, line := range box[1:] {
		empty = empty && inputEmpty(line, "")
	}
	if empty {
		return BoxEmpty
	}
	var typed strings.Builder
	for _, line := range box {
		typed.WriteString(line.plain)
		typed.WriteByte('\n')
	}
	held, ok := strings.CutPrefix(strings.TrimSpace(typed.String()), marker)
	if !ok || strings.HasPrefix(text, "/") {
		return BoxUnknown
	}
	if held = compact(held); held == compact(text) || isPasteChip(held, text) {
		return BoxHolds
	}
	return BoxUnknown
}

// compact drops all white space.
func compact(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, s)
}

// pasteChip is what Claude shows for a long paste, with its white space dropped:
// "[Pasted text #1 +4 lines]", or "[Pasted text #1]" for one with no line break.
var pasteChip = regexp.MustCompile(`^\[Pastedtext#\d+(?:\+(\d+)lines?)?\]$`)

// minChipText is the shortest one-line text taken to be shown as a chip.
const minChipText = 200

func isPasteChip(held, text string) bool {
	m := pasteChip.FindStringSubmatch(held)
	if m == nil {
		return false
	}
	breaks := strings.Count(text, "\n")
	if m[1] == "" {
		return breaks == 0 && utf8.RuneCountInString(text) >= minChipText
	}
	return m[1] == strconv.Itoa(breaks)
}

// isWorkingRule reports whether a line is the rule above a working Pi's input box,
// which carries a label near its left end ("── ⠦ Working ────────").
func isWorkingRule(line screenLine) bool {
	plain := strings.TrimSpace(line.plain)
	label := strings.Trim(plain, "─")
	lead, trail, _ := strings.Cut(plain, label)
	return label != "" && strings.HasPrefix(label, " ") && strings.HasSuffix(label, " ") &&
		utf8.RuneCountInString(lead) >= 2 && utf8.RuneCountInString(trail) >= 20 &&
		utf8.RuneCountInString(label) <= maxRuleLabel && !strings.ContainsRune(label, '─')
}
