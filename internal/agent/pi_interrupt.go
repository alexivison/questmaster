//go:build linux || darwin

package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
)

// piInterruptTimeout covers the extension's wait for the aborted run to end.
const piInterruptTimeout = 8 * time.Second

// InterruptPi asks the messaging extension of a Pi TUI to stop the run in flight.
// It returns a launcher outcome and its reason; an error means Pi was asked
// nothing.
func InterruptPi(ctx context.Context, msg InboxMessage) (outcome, reason string, err error) {
	path, err := piSocketPath(msg.Manifest)
	if err != nil {
		return "", "", err
	}
	if err := validatePiSocket(path); err != nil {
		return "", "", err
	}
	if msg.DialContext == nil {
		msg.DialContext = (&net.Dialer{}).DialContext
	}
	id := launcher.NewUUID()
	frame, err := json.Marshal(struct {
		ID        string `json:"id"`
		Interrupt bool   `json:"interrupt"`
	}{id, true})
	if err != nil {
		return "", "", err
	}
	ctx, cancel := context.WithTimeout(ctx, piInterruptTimeout)
	defer cancel()
	var reply struct {
		ID     string `json:"id"`
		Status string `json:"status"`
		Reason string `json:"reason"`
	}
	sent := false
	err = sendInboxFrame(ctx, msg, "Pi", path, append(frame, '\n'), func(conn net.Conn) error {
		sent = true
		data, err := io.ReadAll(io.LimitReader(conn, piMaxAckBytes))
		if err != nil {
			return err
		}
		// An extension from before this request closes without a word.
		if len(data) == 0 {
			sent = false
			return ErrPiNoInterrupt
		}
		if err := json.Unmarshal(data, &reply); err != nil {
			return fmt.Errorf("decode Pi interrupt reply: %w", err)
		}
		if reply.ID != id {
			return errors.New("Pi interrupt reply does not match request")
		}
		return nil
	})
	switch {
	case err != nil && !sent:
		return "", "", err
	case err != nil:
		return launcher.OutcomeRequested, "The abort was sent, but Pi did not confirm that it stopped.", nil
	}
	switch reply.Status {
	case launcher.OutcomeInterrupted, launcher.OutcomeRequested, launcher.OutcomeIdle, launcher.OutcomeRefused:
		return reply.Status, reply.Reason, nil
	}
	return launcher.OutcomeRequested, "Pi gave an answer Questmaster does not know.", nil
}

// ErrPiNoInterrupt means the session's extension is older than this request.
var ErrPiNoInterrupt = errors.New("the Pi extension takes no interrupt request")
