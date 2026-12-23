//go:build linux || darwin

package workeralert

import (
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
)

// An alert is typed into the master as a user turn; it is not the user's words.
func TestAlertTextsAreNotTheUsersWords(t *testing.T) {
	t.Parallel()
	worker := state.Manifest{SessionID: "qm-w", Title: "worker", TmuxServer: "srv"}
	headless := worker
	headless.SetExtra("mode", state.ModeHeadless)
	for name, text := range map[string]string{
		"inactive":         alertText(worker, state.PaneState{}, alertEpisode{kind: alertInactive}),
		"blocked":          alertText(worker, state.PaneState{Activity: "Question: ok?"}, alertEpisode{kind: alertBlocked, since: time.Now()}),
		"blocked headless": alertText(headless, state.PaneState{Activity: "Question: ok?"}, alertEpisode{kind: alertBlocked, since: time.Now()}),
		"silent":           alertText(worker, state.PaneState{}, alertEpisode{kind: alertSilent}),
		"stopped":          alertText(worker, state.PaneState{Activity: "signal 9"}, alertEpisode{kind: alertStopped}),
	} {
		if got := conversation.Classify(text); got.Kind != conversation.Automated {
			t.Errorf("%s alert classified as %+v: %q", name, got, text)
		}
	}
}
