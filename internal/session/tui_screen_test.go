package session

import (
	"strings"
	"testing"
)

// The screens are invented, drawn to the layouts tuiScreenRefusal documents: a rule
// above and below the input box, status lines under it.
var testRule = strings.Repeat("─", 40)

func screen(lines ...string) string { return strings.Join(lines, "\n") }

func TestTUIScreenRefusal(t *testing.T) {
	const (
		dim   = "\x1b[2m"
		reset = "\x1b[0m"
	)
	cases := []struct {
		name    string
		harness string
		screen  string
		refused string // a substring of the reason, "" when the TUI is at rest
	}{
		{
			name: "claude with an empty input line", harness: "claude",
			screen: screen("● Renamed the helper.", "", testRule, "❯ ", testRule, "  ? for shortcuts"),
		},
		{
			name: "claude with a dim placeholder", harness: "claude",
			screen: screen("● Done.", testRule, "❯ "+dim+`Try "add a test"`+reset, testRule, "  ? for shortcuts"),
		},
		{
			name: "claude with a coloured marker and a dim suggestion", harness: "claude",
			screen: screen("● Done.", testRule, "\x1b[38;5;5m❯"+reset+" "+dim+"run the tests"+reset, testRule, "  ? for shortcuts"),
		},
		{
			name: "claude with the session's name in the rule above the box", harness: "claude",
			screen: screen("● Done.", "", testRule+" example-worker ─", "❯ ", testRule, "  ? for shortcuts"),
		},
		{
			name: "claude with a named rule and typed text", harness: "claude",
			screen:  screen("● Done.", "", testRule+" example-worker ─", "❯ draft", testRule, "  ? for shortcuts"),
			refused: "text is typed in the input line",
		},
		{
			name: "claude with prose between dashes is no rule", harness: "claude",
			screen:  screen("● Done.", "── a short heading ──", "❯ ", testRule, "  ? for shortcuts"),
			refused: "no input box",
		},
		{
			name: "claude with typed text", harness: "claude",
			screen:  screen("● Done.", testRule, "❯ fix the parser", testRule, "  ? for shortcuts"),
			refused: "text is typed in the input line",
		},
		{
			name: "claude with typed text after a dim prefix", harness: "claude",
			screen:  screen("● Done.", testRule, "❯ "+dim+"hint"+reset+" and more", testRule, "  ? for shortcuts"),
			refused: "text is typed in the input line",
		},
		{
			name: "claude with a multi-line input", harness: "claude",
			screen:  screen("● Done.", testRule, "❯ first line", "  second line", testRule, "  ? for shortcuts"),
			refused: "input box has 2 lines",
		},
		{
			name: "claude permission dialog", harness: "claude",
			screen: screen("● Bash(rm -rf build)", testRule, " Do you want to proceed?", " ❯ 1. Yes", "   2. No", testRule,
				"  Esc to cancel"),
			refused: "shows",
		},
		{
			name: "claude model picker without an input box", harness: "claude",
			screen:  screen("Select model", " ❯ 1. Haiku", "   2. Sonnet", "", "Enter to confirm · Esc to exit"),
			refused: "no input box",
		},
		{
			name: "claude with a busy hint under the box", harness: "claude",
			screen:  screen("✻ Working…", testRule, "❯ ", testRule, "  esc to interrupt"),
			refused: "esc to interrupt",
		},
		{
			name: "claude with a screen of text under the box", harness: "claude",
			screen:  screen(testRule, "❯ ", testRule, "a", "b", "c", "d", "e"),
			refused: "more under its input box",
		},
		{
			name: "claude with no rules at all", harness: "claude",
			screen:  screen("hello", "❯ "),
			refused: "no input box",
		},
		{
			name: "claude with an empty box of no lines", harness: "claude",
			screen:  screen(testRule, testRule, "status"),
			refused: "empty of lines",
		},
		{
			name: "claude with a blank screen", harness: "claude",
			screen:  "",
			refused: "no input box",
		},
		{
			name: "pi with an empty editor", harness: "pi",
			screen: screen("assistant text", testRule, " ", testRule, "  ~/work  main", "  model"),
		},
		{
			name: "pi with typed text", harness: "pi",
			screen:  screen("assistant text", testRule, " hello there", testRule, "  ~/work  main"),
			refused: "text is typed in the input line",
		},
		{
			name: "pi with a selector", harness: "pi",
			screen:  screen(testRule, " Select a model", " › 1. one", " › 2. two", " Esc to cancel", testRule),
			refused: "shows",
		},
		{
			name: "codex with an empty composer", harness: "codex",
			screen: screen("• Done.", "", "› ", "", "  gpt  100% left"),
		},
		{
			name: "codex with a dim suggestion", harness: "codex",
			screen: screen("• Done.", "", "› "+dim+"Summarize recent commits"+reset, "", "  gpt  100% left"),
		},
		{
			name: "codex with typed text", harness: "codex",
			screen:  screen("• Done.", "", "› fix the build", "", "  gpt  100% left"),
			refused: "text is typed in the input line",
		},
		{
			name: "codex with numbered choices", harness: "codex",
			screen:  screen("Allow this command?", "› 1. Yes", "  2. No", "", "  Press enter to continue"),
			refused: "shows",
		},
		{
			name: "codex with no composer", harness: "codex",
			screen:  screen("• Working", "", "  gpt"),
			refused: "no composer line",
		},
		{
			name: "a harness with no screen check", harness: "opencode",
			screen:  screen("anything"),
			refused: "no screen check",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := tuiScreenRefusal(tc.harness, tc.screen)
			if tc.refused == "" {
				if got != "" {
					t.Fatalf("refused an idle TUI: %s", got)
				}
				return
			}
			if got == "" {
				t.Fatalf("accepted a screen that should be refused (%s)", tc.refused)
			}
			if !strings.Contains(got, tc.refused) {
				t.Fatalf("reason = %q, want it to mention %q", got, tc.refused)
			}
		})
	}
}

func TestApplySGRTracksDim(t *testing.T) {
	cases := []struct {
		name   string
		start  bool
		params string
		want   bool
	}{
		{"dim on", false, "2", true},
		{"reset", true, "0", false},
		{"empty reset", true, "", false},
		{"normal intensity", true, "22", false},
		{"colour operands are not intensities", false, "38;5;2", false},
		{"truecolour operands are not intensities", false, "38;2;2;2;2", false},
		{"dim with a colour", false, "2;38;5;240", true},
		{"bold keeps dim", true, "1", true},
	}
	for _, tc := range cases {
		if got := applySGR(tc.start, tc.params); got != tc.want {
			t.Errorf("%s: applySGR(%v, %q) = %v, want %v", tc.name, tc.start, tc.params, got, tc.want)
		}
	}
}
