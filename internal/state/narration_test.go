package state

import (
	"strings"
	"testing"
)

func TestCapNarrationJoinsWordsAndCutsLongLines(t *testing.T) {
	t.Parallel()
	if got := CapNarration("  one\n two\tthree "); got != "one two three" {
		t.Errorf("CapNarration = %q, want the words joined by single spaces", got)
	}
	long := strings.Repeat("word ", 60) // 299 runes once joined
	got := CapNarration(long)
	if n := len([]rune(got)); n != narrationRunes || !strings.HasSuffix(got, "...") {
		t.Errorf("CapNarration kept %d runes (%q), want %d ending in an ellipsis", n, got, narrationRunes)
	}
}
