package prstatus

import (
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
)

// An alert is typed into the master as a user turn; it is not the user's words.
func TestAlertTextsAreNotTheUsersWords(t *testing.T) {
	t.Parallel()
	events := []state.PullRequestEvent{{Kind: "comment"}, {Kind: "ci", Result: "failure"}}
	enterprise := state.PullRequest{Host: "ghe.example.com", Owner: "o", Repo: "r", Number: 3}
	github, _ := state.ParsePullRequestRef("owner/repo#12")
	tooLong := state.PullRequest{Host: strings.Repeat("h", 180) + ".example", Owner: strings.Repeat("o", 39), Repo: strings.Repeat("r", 100), Number: 12}
	for name, pr := range map[string]state.PullRequest{"github": github, "enterprise": enterprise, "ref too long": tooLong} {
		text := alertText(pr, events)
		if got := conversation.Classify(text); got.Kind != conversation.Automated {
			t.Errorf("%s alert classified as %+v: %q", name, got, text)
		}
	}
}
