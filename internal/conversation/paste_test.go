package conversation

import "testing"

func TestExactPrompt(t *testing.T) {
	t.Parallel()
	wrap := func(text string) string {
		return "\n\n<pasted_content id=\"9f\">\n" + text + "\n</pasted_content id=\"9f\">\n"
	}
	for name, tc := range map[string]struct {
		content, want string
		ok            bool
	}{
		"typed":                  {content: "  one\n\ntwo  ", want: "  one\n\ntwo  ", ok: true},
		"a paste keeps its ends": {content: wrap("\n  one\ntwo\n"), want: "\n  one\ntwo\n", ok: true},
		"typed around a paste":   {content: "look:" + wrap("one")},
		"two pastes":             {content: wrap("one") + wrap("two")},
		"an unclosed wrapper":    {content: "<pasted_content id=\"9f\">\none"},
		"blank":                  {content: " \n "},
	} {
		got, ok := ExactPrompt(tc.content)
		if ok != tc.ok || ok && got != tc.want {
			t.Errorf("%s: ExactPrompt(%q) = %q, %v; want %q, %v", name, tc.content, got, ok, tc.want, tc.ok)
		}
	}
}
