// Package tuiscreen says from a harness TUI's visible screen whether the TUI is at
// rest: at its idle input box, with no dialog up and no typed text. A switch back to
// headless asks it before stopping the TUI, and a keystroke send asks it before typing
// into the pane.
package tuiscreen

import (
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Refusal reads a TUI pane's visible screen (with its escape sequences,
// see tmux.Client.CaptureScreen) and says why it is not safe to take the TUI away or to type into it:
// a dialog is up, text is typed in the input line, or the screen is not one this check
// knows. It returns "" only when it positively recognises the idle input box of
// harness and finds it empty. When in doubt it refuses: a switch back to headless
// stops the TUI, which would lose typed text and strand a dialog, and a send would
// mix its text with what is typed or answer a dialog.
//
// The layouts are what the harnesses draw, taken from live panes: Claude's input
// box is one line, "❯ ", between two full-width rules (the upper one carries the
// session's name), with status lines below; Pi's
// is an empty editor between two rules; Codex draws a "› " composer line with a
// footer under it and no rules. A dialog replaces the input box (Claude's permission
// and /model pickers, Pi's selectors and extension dialogs), so a screen without the
// box is a refusal by itself, and the hint lines the dialogs print are checked as well.
// Codex's layout is from its source and one idle pane; no live Codex session has
// confirmed how its dialogs look.
func Refusal(harness, screen string) string {
	return refusal(harness, screen, false)
}

// UserRefusal is Refusal for typing the user's own words into the pane. A working
// Claude TUI keeps its empty input box, queues what is typed there, and prints
// "esc to interrupt" in the status line under the box, so a screen whose only sign
// of work is that hint is not refused. A dialog replaces the input box or fills it,
// and the hint in the box is still refused. The other harnesses are checked as by
// Refusal: how Pi and Codex draw and queue while working has not been observed.
func UserRefusal(harness, screen string) string {
	return refusal(harness, screen, true)
}

func refusal(harness, screen string, whileWorking bool) string {
	lines := screenLines(screen)
	switch harness {
	case "claude":
		return boxedInputRefusal(lines, "❯", true, whileWorking)
	case "pi":
		return boxedInputRefusal(lines, "", false, false)
	case "codex":
		return composerRefusal(lines, "›")
	}
	return "there is no screen check for the " + harness + " TUI"
}

// typedRefusal is the refusal for an input box that holds typed text.
const typedRefusal = "text is typed in the input line"

// Turn is what a Claude TUI's screen says about its turn, for a pause that stops
// it with one Escape.
type Turn int

const (
	// TurnUnknown is a dialog, or a screen this check does not know.
	TurnUnknown Turn = iota
	// TurnRunning is an empty input box with "esc to interrupt" under it.
	TurnRunning
	// TurnIdle is an empty input box with no such hint.
	TurnIdle
	// TurnDraft is typed text in the input box, under which Claude does not say
	// whether a turn runs.
	TurnDraft
)

// ClaudeTurn reads a Claude TUI pane's visible screen (tmux.Client.CaptureScreen)
// for its turn. why says what is up for TurnUnknown. Escape stops a turn only on
// TurnRunning: at an idle box a second one opens the rewind menu, and in a dialog
// it answers it.
func ClaudeTurn(screen string) (turn Turn, why string) {
	lines := screenLines(screen)
	switch refusal := boxedInputRefusal(lines, "❯", false, true); refusal {
	case "":
	case typedRefusal:
		return TurnDraft, ""
	default:
		return TurnUnknown, refusal
	}
	var rules []int
	for i, line := range lines {
		if isRule(line) {
			rules = append(rules, i)
		}
	}
	running := false
	for _, line := range lines[rules[len(rules)-1]+1:] {
		// In vim insert mode the first Escape only leaves that mode.
		if strings.Contains(line.plain, "-- INSERT --") {
			return TurnUnknown, "it is in vim insert mode"
		}
		running = running || strings.Contains(strings.ToLower(line.plain), workingHint)
	}
	if running {
		return TurnRunning, ""
	}
	return TurnIdle, ""
}

// maxStatusLines bounds the lines under an input box. Claude draws two, Pi two.
const maxStatusLines = 4

// codexFooterLines is how far from the bottom Codex's composer line sits: the line
// itself, a blank, and the footer's lines.
const codexFooterLines = 5

// dialogHints are phrases the harnesses' dialogs and busy screens print. Any of
// them in the input area means something other than an empty box is up.
var dialogHints = []string{
	"esc to cancel", "escape to cancel", "escape/ctrl+c to cancel", "esc to exit",
	"enter to confirm", "enter to select", "press enter to continue", "do you want to",
	"(y/n)", "esc to interrupt", "esc to go back",
}

// workingHint is the phrase a working Claude prints in its status line.
const workingHint = "esc to interrupt"

// numberedChoice matches a selection marker in front of a numbered option, the
// shape of a dialog's choices ("❯ 1. Yes", "› 2. No").
var numberedChoice = regexp.MustCompile(`^\s*[❯›>]\s*\d+[.)]\s`)

// ansiSGR matches a select-graphic-rendition escape: the colours and intensities that
// capture-pane -e writes.
var ansiSGR = regexp.MustCompile("\x1b\\[([0-9;:]*)m")

// ansiOSC matches an operating-system command: ESC ] up to its terminator, BEL or ST
// (ESC \), or to the end of the line when the line cuts it short. capture-pane -e
// writes OSC 8 around a hyperlink's text. The text is what the screen shows, so the
// command is dropped.
var ansiOSC = regexp.MustCompile("\x1b\\][^\x07\x1b]*(?:\x07|\x1b\\\\|$)")

type screenLine struct {
	raw   string // with SGR escapes; OSC commands are dropped
	plain string // with neither
}

func screenLines(screen string) []screenLine {
	raw := strings.Split(strings.ReplaceAll(screen, "\r\n", "\n"), "\n")
	lines := make([]screenLine, len(raw))
	for i, line := range raw {
		line = ansiOSC.ReplaceAllString(line, "")
		lines[i] = screenLine{raw: line, plain: strings.ReplaceAll(ansiSGR.ReplaceAllString(line, ""), " ", " ")}
	}
	for len(lines) > 0 && strings.TrimSpace(lines[len(lines)-1].plain) == "" {
		lines = lines[:len(lines)-1]
	}
	return lines
}

// maxRuleLabel bounds the label a rule may carry.
const maxRuleLabel = 62

// isRule reports whether a line is a full-width horizontal rule. Claude breaks the
// rule above its input box with the session's name near the right end
// ("──────── name ─"), so one label of at most maxRuleLabel characters, set off by
// spaces, may stand in it.
func isRule(line screenLine) bool {
	runes := []rune(strings.TrimSpace(line.plain))
	n := len(runes)
	if n < 20 || runes[0] != '─' || runes[n-1] != '─' {
		return false
	}
	lead := 0
	for lead < n && runes[lead] == '─' {
		lead++
	}
	if lead == n {
		return true
	}
	trail := 0
	for runes[n-1-trail] == '─' {
		trail++
	}
	label := string(runes[lead : n-trail])
	return lead >= 10 && strings.HasPrefix(label, " ") && strings.HasSuffix(label, " ") &&
		utf8.RuneCountInString(label) <= maxRuleLabel && !strings.ContainsRune(label, '─')
}

// boxedInputRefusal checks a screen whose input box sits between its last two
// rules. marker is the prompt glyph that opens the input line, "" for a box with no
// glyph; oneLine requires the box to be that single line.
//
// whileWorking leaves the "esc to interrupt" hint alone in the status lines under the box.
func boxedInputRefusal(lines []screenLine, marker string, oneLine, whileWorking bool) string {
	var rules []int
	for i, line := range lines {
		if isRule(line) {
			rules = append(rules, i)
		}
	}
	if len(rules) < 2 {
		return "no input box is on the screen, so a dialog may be up"
	}
	top, bottom := rules[len(rules)-2], rules[len(rules)-1]
	if bottom == top+1 {
		return "the input box is empty of lines, so the screen is not one this check knows"
	}
	status := lines[bottom+1:]
	if len(status) > maxStatusLines {
		return "the screen has more under its input box than a status line, so a dialog may be up"
	}
	if hint := dialogHint(lines[top : bottom+1]); hint != "" {
		return "the screen shows " + strconv.Quote(hint)
	}
	skip := ""
	if whileWorking {
		skip = workingHint
	}
	if hint := dialogHintExcept(status, skip); hint != "" {
		return "the screen shows " + strconv.Quote(hint)
	}
	box := lines[top+1 : bottom]
	if oneLine && len(box) != 1 {
		return "the input box has " + strconv.Itoa(len(box)) + " lines, so it holds typed text or a dialog"
	}
	for _, line := range box {
		if numberedChoice.MatchString(line.plain) {
			return "the input box holds a dialog's numbered choices"
		}
		if !inputEmpty(line, marker) {
			return typedRefusal
		}
	}
	return ""
}

// composerRefusal checks Codex's screen: the composer is the last line that opens
// with marker, near the bottom, with a footer under it and no rules.
func composerRefusal(lines []screenLine, marker string) string {
	if len(lines) == 0 {
		return "the screen is empty"
	}
	tail := lines
	if len(tail) > codexFooterLines+3 {
		tail = tail[len(tail)-(codexFooterLines+3):]
	}
	if hint := dialogHint(tail); hint != "" {
		return "the screen shows " + strconv.Quote(hint)
	}
	composer := -1
	for i, line := range tail {
		if strings.HasPrefix(strings.TrimSpace(line.plain), marker) {
			composer = i
		}
	}
	if composer < 0 || len(tail)-composer > codexFooterLines {
		return "no composer line is near the bottom of the screen, so a dialog may be up"
	}
	for _, line := range tail[composer:] {
		if numberedChoice.MatchString(line.plain) {
			return "the screen shows a dialog's numbered choices"
		}
	}
	if !inputEmpty(tail[composer], marker) {
		return "text is typed in the input line"
	}
	return ""
}

// dialogHint returns the first dialog phrase one of the lines contains.
func dialogHint(lines []screenLine) string {
	return dialogHintExcept(lines, "")
}

// dialogHintExcept is dialogHint without the phrase skip.
func dialogHintExcept(lines []screenLine, skip string) string {
	for _, line := range lines {
		lower := strings.ToLower(line.plain)
		for _, hint := range dialogHints {
			if hint != skip && strings.Contains(lower, hint) {
				return hint
			}
		}
		if numberedChoice.MatchString(line.plain) {
			return strings.TrimSpace(line.plain)
		}
	}
	return ""
}

// inputEmpty reports whether the input line holds no typed text: nothing after the
// prompt marker, or only dim text, which is how the harnesses draw a placeholder
// ("Try ...") and a suggestion. Typed text is drawn in the normal intensity.
func inputEmpty(line screenLine, marker string) bool {
	raw := line.raw
	if marker != "" {
		start := indexOfMarker(raw, marker)
		if start < 0 {
			return false // not the input line
		}
		raw = raw[start+len(marker):]
	}
	dim := false
	// A marker's own colour can leave the intensity set; start from what the
	// escapes before the text say.
	if marker != "" {
		dim = dimBefore(line.raw, marker)
	}
	for len(raw) > 0 {
		if loc := ansiSGR.FindStringSubmatchIndex(raw); loc != nil && loc[0] == 0 {
			dim = applySGR(dim, raw[loc[2]:loc[3]])
			raw = raw[loc[1]:]
			continue
		}
		r, size := utf8.DecodeRuneInString(raw)
		raw = raw[size:]
		if r == ' ' || r == ' ' || r == '\t' {
			continue
		}
		if !dim {
			return false
		}
	}
	return true
}

// indexOfMarker finds the marker that opens the input line: the first one on the
// line, since typed text may repeat it.
func indexOfMarker(raw, marker string) int { return strings.Index(raw, marker) }

// dimBefore returns the intensity in force at the first marker on the line.
func dimBefore(raw, marker string) bool {
	end := strings.Index(raw, marker)
	if end < 0 {
		return false
	}
	dim := false
	for _, m := range ansiSGR.FindAllStringSubmatch(raw[:end], -1) {
		dim = applySGR(dim, m[1])
	}
	return dim
}

// applySGR returns the dim state after an SGR sequence with params: 2 turns dim
// on, 0 and 22 turn it off.
func applySGR(dim bool, params string) bool {
	if params == "" {
		return false
	}
	parts := strings.FieldsFunc(params, func(r rune) bool { return r == ';' || r == ':' })
	for i := 0; i < len(parts); i++ {
		n, err := strconv.Atoi(parts[i])
		if err != nil {
			continue
		}
		switch n {
		case 0, 22:
			dim = false
		case 2:
			dim = true
		case 38, 48: // a colour: its operands are not intensities
			if i+1 < len(parts) {
				if mode, _ := strconv.Atoi(parts[i+1]); mode == 5 {
					i += 2
				} else if mode == 2 {
					i += 4
				}
			}
		}
	}
	return dim
}
