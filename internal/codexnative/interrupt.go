//go:build linux || darwin

package codexnative

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
)

// steeredName is the runtime file holding the ID of the newest turn a message was
// steered into.
const steeredName = "codex-steered"

// SteeredReason is what a pause says about the turn it stopped when Questmaster
// delivered a message into it: Codex drops steered input the model has not read
// when the turn is interrupted. It is "" for any other turn.
func SteeredReason(dir, turn string) string {
	data, err := os.ReadFile(filepath.Join(dir, steeredName))
	if err != nil || turn == "" || string(data) != turn {
		return ""
	}
	return "A message sent to it during that turn may not have been read."
}

// interruptAttempts bounds the turns one interrupt stops: a submission queued
// behind a compaction starts a turn of its own.
const interruptAttempts = 3

// foundTurn is how turn/interrupt names the running turn when given another.
const foundTurn = "but found "

// Interrupt stops the running turn of a Codex TUI's thread over the session's
// app-server, as a second client beside the TUI. turn is the running turn's ID as
// the hooks last recorded it; Codex names the right one if it has moved on. It
// returns a launcher outcome and its reason; an error means nothing was sent.
func Interrupt(ctx context.Context, dir, threadID, turn string) (outcome, reason string, err error) {
	if threadID == "" {
		return "", "", errors.New("Codex thread identity is not ready")
	}
	path, err := resolveSocket(dir)
	if err != nil {
		return "", "", fmt.Errorf("Codex app-server is unavailable: %w", err)
	}
	rpc, closeConn, err := connect(ctx, path)
	if err != nil {
		return "", "", err
	}
	defer closeConn()
	status, err := rpc.threadStatus(ctx, threadID)
	if err != nil {
		return "", "", err
	}
	if status == "idle" {
		return launcher.OutcomeIdle, "", nil
	}
	if status != "active" {
		return "", "", errNotLoaded
	}
	// Subscribed, so the reply to turn/interrupt comes once the turn has ended.
	if err := rpc.call(ctx, "thread/resume", map[string]any{"threadId": threadID, "excludeTurns": true}, nil); err != nil {
		return "", "", err
	}
	const unconfirmed = "The interrupt was sent, but Codex did not report that it stopped."
	sent, steered := false, ""
	for range interruptAttempts {
		err := rpc.call(ctx, "turn/interrupt", map[string]any{"threadId": threadID, "turnId": turn}, nil)
		if err != nil {
			var rejection *rpcRejection
			if !errors.As(err, &rejection) {
				return launcher.OutcomeRequested, unconfirmed, nil
			}
			if _, found, ok := strings.Cut(rejection.message, foundTurn); ok {
				turn = strings.TrimSpace(found)
				continue
			}
			// No turn to interrupt: it ended meanwhile.
			if status, statusErr := rpc.threadStatus(ctx, threadID); statusErr == nil && status == "idle" {
				if sent {
					return launcher.OutcomeInterrupted, steered, nil
				}
				return launcher.OutcomeIdle, "", nil
			}
			if sent {
				return launcher.OutcomeRequested, unconfirmed, nil
			}
			return "", "", err
		}
		sent = true
		if steered == "" {
			steered = SteeredReason(dir, turn)
		}
		if rpc.waitIdle(ctx, threadID) {
			return launcher.OutcomeInterrupted, steered, nil
		}
	}
	if !sent {
		return "", "", errors.New("Codex did not name its running turn")
	}
	return launcher.OutcomeRequested, unconfirmed, nil
}

// idleWait bounds the wait, after an interrupt's reply, for the thread to read
// idle; idlePoll is how often it looks.
var idleWait, idlePoll = time.Second, 50 * time.Millisecond

func (c *rpcClient) waitIdle(ctx context.Context, threadID string) bool {
	deadline := time.Now().Add(idleWait)
	for {
		status, err := c.threadStatus(ctx, threadID)
		if err != nil {
			return false
		}
		if status != "active" {
			return true
		}
		if time.Now().After(deadline) {
			return false
		}
		select {
		case <-ctx.Done():
			return false
		case <-time.After(idlePoll):
		}
	}
}
