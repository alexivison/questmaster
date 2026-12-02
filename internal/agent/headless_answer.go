//go:build linux || darwin

package agent

import (
	"context"
	"regexp"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

// answerTimeout bounds the wait on a launcher's answer.
const answerTimeout = 5 * time.Second

// senderTag is the provenance prefix every delivered message carries:
// [MASTER:qm-1], [FROM:qm-2], [FROM:external], [WORKER:qm-3]. Group 1 is the
// kind, group 2 the sender.
var senderTag = regexp.MustCompile(`^\[(MASTER|FROM|WORKER):([^\]\s]*)\]\s*`)

// offerToOpenQuestion gives a message to the question a headless harness is
// waiting on, through its launcher. A plain `questmaster send <worker> "<answer>"`
// from the master is how a question gets answered, so the message is the answer
// when one is open and an ordinary message when not. handled reports that the
// launcher took it; the caller must then deliver nothing more. A launcher that
// refuses the answer (it does not fit the question) is an error and the question
// stays open. A harness that holds no question, or a session with no launcher
// (a TUI, or one still starting), simply is not handled.
//
// Only the worker's own master and the user answer: a message tagged [MASTER:id]
// for the worker's parent (a send or a broadcast from that master) or
// [FROM:external] (no sender, as from the app). A message from another worker, a
// peer master, or an automatic alert is an ordinary message and the question
// stays open.
func offerToOpenQuestion(ctx context.Context, msg InboxMessage) (handled bool, err error) {
	if msg.Manifest.AgentMode() != state.ModeHeadless {
		return false, nil
	}
	if !mayAnswer(msg.Manifest, msg.Text) {
		return false, nil
	}
	text := strings.TrimSpace(senderTag.ReplaceAllString(msg.Text, ""))
	if text == "" || len(text) > launcher.MaxTextBytes {
		return false, nil
	}
	dir, err := msg.Manifest.RuntimeDirOrLegacy()
	if err != nil {
		return false, nil
	}
	ctx, cancel := context.WithTimeout(ctx, answerTimeout)
	defer cancel()
	return launcher.Answer(ctx, dir, text)
}

// mayAnswer reports whether the sender tag on text names the worker's master or
// the user.
func mayAnswer(worker state.Manifest, text string) bool {
	tag := senderTag.FindStringSubmatch(text)
	if tag == nil {
		return false
	}
	switch tag[1] {
	case "MASTER":
		parent := worker.ExtraString("parent_session")
		return parent != "" && tag[2] == parent
	case "FROM":
		return tag[2] == "external"
	}
	return false
}
