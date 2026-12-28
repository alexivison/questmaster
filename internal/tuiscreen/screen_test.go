package tuiscreen

import (
	"os"
	"strings"
	"testing"
)

// The screens are invented, drawn to the layouts Refusal documents: a rule
// above and below the input box, status lines under it.
var testRule = strings.Repeat("─", 40)

func screen(lines ...string) string { return strings.Join(lines, "\n") }

func TestRefusal(t *testing.T) {
	const (
		dim   = "\x1b[2m"
		reset = "\x1b[0m"
	)
	// link is an OSC 8 hyperlink around text, as capture-pane -e writes one.
	link := func(text string) string {
		return "\x1b]8;id=ex;https://example.com/docs\x1b\\" + text + "\x1b]8;;\x1b\\"
	}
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
			name: "claude with a hyperlink in the status line", harness: "claude",
			screen: screen("● Done.", testRule, "❯ ", testRule, "  ? for "+link("shortcuts")),
		},
		{
			name: "claude with a hyperlink around a dim placeholder", harness: "claude",
			screen: screen("● Done.", testRule, "❯ "+link(dim+`Try "add a test"`+reset), testRule, "  ? for shortcuts"),
		},
		{
			name: "claude with typed text inside a hyperlink", harness: "claude",
			screen:  screen("● Done.", testRule, "❯ "+link("fix the parser"), testRule, "  ? for shortcuts"),
			refused: "text is typed in the input line",
		},
		{
			name: "claude trust dialog with a hyperlink", harness: "claude",
			screen: screen(testRule, " Accessing workspace:", "", " /tmp/untrusted-folder", "", " "+link("Security guide"), "",
				" ❯ No, exit", "   Yes, I trust this folder", "", " Enter to confirm · Esc to cancel"),
			refused: "no input box",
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
			got := Refusal(tc.harness, tc.screen)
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

// TestLiveTrustDialogIsHeld reads the trust dialog as capture-pane -e wrote it from a
// live pane: SGR colours, and an OSC 8 hyperlink on "Security guide".
func TestLiveTrustDialogIsHeld(t *testing.T) {
	screen, err := os.ReadFile("testdata/trust-dialog-live.ansi")
	if err != nil {
		t.Fatal(err)
	}
	if got := Refusal("claude", string(screen)); got == "" {
		t.Fatal("accepted the live trust dialog")
	}
}

func TestScreenLinesStripEscapes(t *testing.T) {
	cases := []struct {
		name  string
		row   string
		raw   string // with the SGR escapes
		plain string
	}{
		{"sgr is kept in raw", "\x1b[2mdim\x1b[0m", "\x1b[2mdim\x1b[0m", "dim"},
		{"osc 8 ended by st", "see \x1b]8;id=x;https://example.com\x1b\\the docs\x1b]8;;\x1b\\ now", "see the docs now", "see the docs now"},
		{"osc ended by bel", "\x1b]0;a title\x07text", "text", "text"},
		{"osc cut at the line end", "text \x1b]8;;https://example.com", "text ", "text "},
		{"sgr inside a link", "\x1b]8;;u\x1b\\\x1b[1mbold\x1b[22m\x1b]8;;\x1b\\", "\x1b[1mbold\x1b[22m", "bold"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			lines := screenLines(tc.row)
			if len(lines) != 1 {
				t.Fatalf("got %d lines, want 1", len(lines))
			}
			if lines[0].raw != tc.raw || lines[0].plain != tc.plain {
				t.Fatalf("raw %q, plain %q; want raw %q, plain %q", lines[0].raw, lines[0].plain, tc.raw, tc.plain)
			}
		})
	}
}

// A working Claude keeps its empty input box and prints "esc to interrupt" in the
// status line under it (seen on a live Haiku pane). UserRefusal lets a user's message
// be typed there, where it queues; Refusal, which a switch back to headless asks, does not.
func TestUserRefusalLetsAWorkingClaudeQueueTheUsersMessage(t *testing.T) {
	const dim = "\x1b[2m"
	const reset = "\x1b[0m"
	working := screen("  The tide rose.", "", testRule+" example ─", "❯ ", testRule, "  Haiku 5.5 medium", "  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt")
	cases := []struct {
		name    string
		harness string
		screen  string
		user    string // a substring of UserRefusal's reason, "" when the message may be typed
	}{
		{"working claude", "claude", working, ""},
		{"working claude with a message queued", "claude",
			screen("  ⎿  Queued · ctrl+x ctrl+s to send now", "", testRule, "❯ "+dim+"Press up to edit queued messages"+reset, testRule, "  ⏵⏵ bypass permissions on · esc to interrupt"), ""},
		{"working claude with typed text", "claude",
			screen("  The tide rose.", testRule, "❯ half a thought", testRule, "  ⏵⏵ bypass permissions on · esc to interrupt"), "text is typed in the input line"},
		{"hint inside the box", "claude",
			screen("  The tide rose.", testRule, "❯ ", "  esc to interrupt", testRule, "  ? for shortcuts"), "the screen shows"},
		{"another dialog hint beside the working hint", "claude",
			screen("  The tide rose.", testRule, "❯ ", testRule, "  esc to interrupt · esc to cancel"), "the screen shows"},
		{"permission dialog while working", "claude",
			screen(testRule, " Do you want to proceed?", " ❯ 1. Yes", "   2. No", testRule, "  Esc to cancel · esc to interrupt"), "the screen shows"},
		{"dialog in place of the box while working", "claude",
			screen("  The tide rose.", " Do you want to run this command?", " ❯ 1. Yes", "   2. No", "  esc to interrupt"), "no input box"},
		{"working pi stays refused", "pi",
			screen("working", testRule, "", testRule, "  esc to interrupt"), "esc to interrupt"},
		{"working codex stays refused", "codex",
			screen("• Working", "", "› ", "", "  esc to interrupt · gpt-model"), "esc to interrupt"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got := UserRefusal(tc.harness, tc.screen)
			if tc.user == "" && got != "" {
				t.Fatalf("UserRefusal = %q, want the message typed", got)
			}
			if tc.user != "" && !strings.Contains(got, tc.user) {
				t.Fatalf("UserRefusal = %q, want a reason containing %q", got, tc.user)
			}
			// The strict check never lets a working screen through.
			if strict := Refusal(tc.harness, tc.screen); strict == "" {
				t.Fatalf("Refusal passed a working screen")
			}
		})
	}
}

func TestClaudeTurn(t *testing.T) {
	const working = "  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt"
	cases := []struct {
		name   string
		screen string
		want   Turn
		why    string // a substring of the reason for TurnUnknown
	}{
		{"working", screen("  The tide rose.", testRule, "❯ ", testRule, working), TurnRunning, ""},
		{"idle", screen("● Done.", testRule, "❯ ", testRule, "  ? for shortcuts"), TurnIdle, ""},
		{"the hint only in the transcript", screen("  press esc to interrupt", testRule, "❯ ", testRule, "  ? for shortcuts"), TurnIdle, ""},
		{"typed text", screen("● Done.", testRule, "❯ half a thought", testRule, "  ? for shortcuts"), TurnDraft, ""},
		{"dialog", screen(testRule, " Do you want to proceed?", " ❯ 1. Yes", "   2. No", testRule, "  Esc to cancel · esc to interrupt"), TurnUnknown, "the screen shows"},
		{"no input box", screen("  The tide rose.", "  esc to interrupt"), TurnUnknown, "no input box"},
		{"vim insert mode", screen(testRule, "❯ ", testRule, "  -- INSERT -- ⏵⏵ bypass permissions on · esc to interrupt"), TurnUnknown, "vim insert mode"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got, why := ClaudeTurn(tc.screen)
			if got != tc.want || !strings.Contains(why, tc.why) || (tc.want != TurnUnknown && why != "") {
				t.Fatalf("ClaudeTurn = %v %q, want %v %q", got, why, tc.want, tc.why)
			}
		})
	}
}
