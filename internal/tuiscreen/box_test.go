package tuiscreen

import (
	"strings"
	"testing"
)

// The idle, wrapped, pasted, queued and working screens below follow live Claude
// 2.1.356 and Pi 1.6.1 panes, with invented text. Codex's follow its documented layout.
func TestInputBox(t *testing.T) {
	const (
		dim   = "\x1b[2m"
		reset = "\x1b[0m"
		long  = "[FROM:external] this is a long message with some-hyphenated-words and a path /tmp/example.md that wraps"
	)
	claude := func(status string, box ...string) string {
		return screen(append(append([]string{"● Done.", "", testRule}, box...), testRule, "  "+status)...)
	}
	pi := func(top string, box ...string) string {
		return screen(append(append([]string{" Done.", "", top}, box...), testRule, " Example 1 @ 99%", " thinking off")...)
	}
	piWorking := "── ⠦ Working " + testRule
	cases := []struct {
		name    string
		harness string
		text    string
		screen  string
		want    Box
	}{
		{"claude emptied", "claude", "say ok", claude("? for shortcuts", "❯\u00a0"), BoxEmpty},
		{"claude emptied to a placeholder", "claude", "say ok", claude("? for shortcuts", "❯\u00a0"+dim+`Try "say ok"`+reset), BoxEmpty},
		{"claude suggests the very text", "claude", "say ok", claude("? for shortcuts", "❯\u00a0"+dim+"say ok"+reset), BoxEmpty},
		{"claude working, text queued", "claude", "say ok",
			screen("❯ say ok", "  ⎿  Queued · ctrl+x ctrl+s to send now", "", "✻ Musing… (3s)", testRule, "❯\u00a0"+dim+"Press up to edit queued messages"+reset, testRule, "  auto mode on · esc to interrupt"), BoxEmpty},
		{"claude holds a short text", "claude", "say ok", claude("? for shortcuts", "❯\u00a0say ok"), BoxHolds},
		{"claude holds it while working", "claude", "say ok", claude("auto mode on · esc to interrupt", "❯\u00a0say ok"), BoxHolds},
		{"claude holds a wrapped text", "claude", long,
			claude("auto mode on", "❯\u00a0[FROM:external] this is a long message with some-hyphenated-", "  words and a path /tmp/example.md that wraps"), BoxHolds},
		{"claude holds several lines", "claude", "line one\n\n\tline two", claude("auto mode on", "❯\u00a0line one", "", "    line two"), BoxHolds},
		{"claude took the Enter as a new line", "claude", "line one\nline two", claude("auto mode on", "❯\u00a0line one", "  line two", ""), BoxHolds},
		{"claude shows a paste as a chip", "claude", "a\nb\nc\nd\ne", claude("paste again to expand", "❯\u00a0[Pasted text #1 +4 lines]"), BoxHolds},
		{"claude shows one long line as a chip", "claude", strings.Repeat("long request ", 90), claude("paste again to expand", "❯\u00a0[Pasted text #12]"), BoxHolds},
		{"claude shows a chip of another size", "claude", "a\nb\nc\nd\ne", claude("paste again to expand", "❯\u00a0[Pasted text #1 +9 lines]"), BoxUnknown},
		{"claude shows a chip for a short text", "claude", "say ok", claude("paste again to expand", "❯\u00a0[Pasted text #1]"), BoxUnknown},
		{"claude holds other text", "claude", "say ok", claude("? for shortcuts", "❯\u00a0say okay"), BoxUnknown},
		{"claude holds a draft before the text", "claude", "say ok", claude("? for shortcuts", "❯\u00a0wait say ok"), BoxUnknown},
		{"claude holds a slash command with its menu", "claude", "/help", claude("❯ /help   Show help", "❯\u00a0/help"), BoxUnknown},
		{"claude permission dialog", "claude", "1. Yes", screen(testRule, " Do you want to proceed?", " ❯ 1. Yes", "   2. No", testRule, "  Esc to cancel"), BoxUnknown},
		{"claude dialog that is only the text", "claude", "1. Yes", claude("? for shortcuts", "❯ 1. Yes"), BoxUnknown},
		{"claude dialog hint under the box", "claude", "say ok", claude("Enter to confirm", "❯\u00a0say ok"), BoxUnknown},
		{"claude dialog with no box", "claude", "say ok", screen("Select model", " ❯ 1. One", "   2. Two"), BoxUnknown},
		{"claude bash mode", "claude", "!ls", claude("! for bash mode", "!\u00a0ls"), BoxUnknown},
		{"claude more under the box than a status line", "claude", "say ok", screen(testRule, "❯ say ok", testRule, "a", "b", "c", "d", "e"), BoxUnknown},
		{"claude blank screen", "claude", "say ok", "", BoxUnknown},

		{"pi emptied", "pi", "say ok", pi(testRule, "\x1b[7m "+reset), BoxEmpty},
		{"pi emptied while working", "pi", "say ok", pi(piWorking, "\x1b[7m "+reset), BoxEmpty},
		{"pi holds the text", "pi", "say ok", pi(testRule, "say ok\x1b[7m "+reset), BoxHolds},
		{"pi holds it while working", "pi", "say ok", pi(piWorking, "say ok\x1b[7m "+reset), BoxHolds},
		{"pi holds a wrapped text", "pi", long,
			pi(testRule, "[FROM:external] this is a long message with some-hyphenated-words and a path", "/tmp/example.md that wraps\x1b[7m "+reset), BoxHolds},
		{"pi holds several lines", "pi", "line one\nline two", pi(testRule, "line one", "line two"), BoxHolds},
		{"pi holds the end of a scrolled text", "pi", "line one\nline two", pi("── ↑ 1 more "+testRule, "line two"), BoxUnknown},
		{"pi holds a draft before the text", "pi", "say ok", pi(testRule, "wait say ok"), BoxUnknown},
		{"pi selector", "pi", "say ok", pi(testRule, " Pick one", " › 1. one", " Esc to cancel"), BoxUnknown},

		{"codex emptied", "codex", "say ok", screen("› say ok", "", "• Done.", "", "› ", "", "  example  100% left"), BoxEmpty},
		{"codex emptied while working", "codex", "say ok",
			screen("› say ok", "", "• Working (1s • esc to interrupt)", "", "› "+dim+"Summarize recent commits"+reset, "", "  example  100% left"), BoxEmpty},
		{"codex holds the text", "codex", "say ok", screen("• Done.", "", "› say ok", "", "  example  100% left"), BoxHolds},
		{"codex holds a wrapped text", "codex", "a message that wraps in the composer", screen("• Done.", "", "› a message that wraps", "  in the composer", "", "  example  100% left"), BoxHolds},
		{"codex transcript with no composer", "codex", "say ok", screen("› say ok", "", "• Ran a command"), BoxUnknown},
		{"codex holds other text", "codex", "say ok", screen("• Done.", "", "› say", "", "  example  100% left"), BoxUnknown},
		{"codex approval dialog", "codex", "say ok", screen("› say ok", "", "Allow this command?", "› 1. Yes", "  2. No", "", "  Press enter to continue"), BoxUnknown},

		{"a harness with no screen check", "opencode", "say ok", screen("anything"), BoxUnknown},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if got := InputBox(tc.harness, tc.screen, tc.text); got != tc.want {
				t.Fatalf("InputBox = %d, want %d", got, tc.want)
			}
		})
	}
}
