package tmux

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/tuiscreen"
)

// ErrSendTimeout is returned when the pane does not become idle within the send timeout.
var ErrSendTimeout = errors.New("send timeout: pane not idle")

// ErrTypedNotSent means the text is typed in the pane's input box and Enter did not
// submit it. Sending the text again would add a second copy.
var ErrTypedNotSent = errors.New("the text is typed in the input box but was not sent")

const (
	sendEnterDelay = 200 * time.Millisecond
	// boxWindow is how long a send watches the input box after an Enter. Live Claude
	// and Pi TUIs emptied it within 60 ms. boxPoll is how often it looks.
	boxWindow = 400 * time.Millisecond
	boxPoll   = 40 * time.Millisecond
	// boxReadBeforeEnter bounds the look before the first Enter, which must not eat
	// the time Enter needs.
	boxReadBeforeEnter = 100 * time.Millisecond
	// sendSubmitReserve is the part of the send deadline kept for the text, the
	// pause before Enter, two Enters and the look at the input box after each. Send
	// does not start typing with less left, so the deadline never strands typed text
	// without its Enter.
	sendSubmitReserve = sendEnterDelay + 2*boxWindow + 300*time.Millisecond
	// sendIdlePoll is how often Send rechecks a pane in copy mode.
	sendIdlePoll = 100 * time.Millisecond
	// sendLockPoll is how often Send retries a send lock another sender holds.
	sendLockPoll = 20 * time.Millisecond
	// pasteCleanupTimeout bounds the delete of a paste buffer after a failed paste.
	pasteCleanupTimeout = 2 * time.Second
)

var paneIDPattern = regexp.MustCompile(`^%[0-9]+$`)

// Send types text into a pane and presses Enter. SendTimeout bounds the whole
// send: resolving the pane, taking its send lock, waiting for it to leave copy
// mode, the text, the pause before Enter, Enter and the look at the input box.
//
// The send lock is a file per pane in lockDir. Callers pass the recorded
// server's directory (state.SendLockDirForServer). The lock is held from before
// the idle check until after Enter, so two senders to one pane, in any
// process, never interleave their text and Enter. Text and Enter go to the
// pane ID resolved first, and the pane must still be alive before Enter: keys
// sent to a dead pane vanish without an error.
func (c *Client) Send(ctx context.Context, lockDir, target, text string) SendResult {
	return c.SendWithCheck(ctx, lockDir, target, text, nil)
}

// SendWithCheck runs beforeSend with the pane lock held after all readiness
// checks. A check error aborts before any text is typed.
func (c *Client) SendWithCheck(ctx context.Context, lockDir, target, text string, beforeSend func() error) SendResult {
	return c.SendWithPaneCheck(ctx, lockDir, target, text, func(context.Context, string) error {
		if beforeSend != nil {
			return beforeSend()
		}
		return nil
	}, nil)
}

// PressWithPaneCheck presses one key in a pane, under its send lock, once the pane
// is out of copy mode and check passes. A check error presses nothing and is
// returned as it is.
func (c *Client) PressWithPaneCheck(ctx context.Context, lockDir, target, key string, check func(ctx context.Context, pane string) error) error {
	ctx, cancel := context.WithTimeout(ctx, c.SendTimeout)
	defer cancel()
	pane, err := c.livePane(ctx, target)
	if err != nil {
		return err
	}
	unlock, err := lockPane(ctx, lockDir, pane)
	if err != nil {
		return err
	}
	defer unlock()
	if err := c.waitIdle(ctx, pane); err != nil {
		return err
	}
	if err := check(ctx, pane); err != nil {
		return err
	}
	if _, err := c.runner.Run(ctx, "send-keys", "-t", pane, key); err != nil {
		return fmt.Errorf("press %s: %w", key, err)
	}
	return nil
}

// ReadBox says from a pane's visible screen whether its input box still holds the text
// a send typed (tuiscreen.InputBox).
type ReadBox func(screen string) tuiscreen.Box

// SendWithPaneCheck is SendWithCheck whose check also gets the pane ID the text goes
// to, once the pane is resolved and its lock held. A check that reads the pane must
// use that ID: target names the pane by its window and index, which can move.
//
// With read set, the send looks at the input box after Enter, the lock still held. A box
// that still holds the text gets one more Enter, never the text again; if that does not
// submit it either, the result is ErrTypedNotSent. A box the send could not see emptied
// leaves the result submitted, with the reason in Unconfirmed.
func (c *Client) SendWithPaneCheck(ctx context.Context, lockDir, target, text string, check func(ctx context.Context, pane string) error, read ReadBox) SendResult {
	return c.sendResult(ctx, lockDir, target, text, check, c.typeText, read)
}

// PasteWithPaneCheck is SendWithPaneCheck, but the text goes in as a bracketed paste
// (a tmux buffer loaded from stdin, then paste-buffer -p) before Enter, so a pane
// whose application takes bracketed paste (Claude Code) shows the text exactly, newlines
// included, as if the user had pasted it. The runner must take stdin (InputRunner).
// The buffer is deleted whether or not the paste lands.
func (c *Client) PasteWithPaneCheck(ctx context.Context, lockDir, target, text string, check func(ctx context.Context, pane string) error, read ReadBox) SendResult {
	return c.sendResult(ctx, lockDir, target, text, check, c.pasteText, read)
}

func (c *Client) sendResult(ctx context.Context, lockDir, target, text string, check func(ctx context.Context, pane string) error, put func(ctx context.Context, pane, text string) error, read ReadBox) SendResult {
	ctx, cancel := context.WithTimeout(ctx, c.SendTimeout)
	defer cancel()
	unconfirmed, err := c.send(ctx, lockDir, target, text, check, put, read)
	return SendResult{Submitted: err == nil, Unconfirmed: unconfirmed, Target: target, Err: err}
}

// typeText types text into pane literally.
func (c *Client) typeText(ctx context.Context, pane, text string) error {
	if _, err := c.runner.Run(ctx, "send-keys", "-t", pane, "-l", "--", text); err != nil {
		return fmt.Errorf("send text: %w", err)
	}
	return nil
}

// pasteText loads text into a uniquely named tmux buffer from stdin and pastes it into
// pane as a bracketed paste. -d deletes the buffer once pasted; any failure deletes it
// here, on a context that outlives a cancelled send. -r keeps the newlines as they are:
// paste-buffer would otherwise turn each into a carriage return.
func (c *Client) pasteText(ctx context.Context, pane, text string) error {
	input, ok := c.runner.(InputRunner)
	if !ok {
		return errors.New("paste text: this tmux runner cannot pass stdin")
	}
	name, err := pasteBufferName()
	if err != nil {
		return fmt.Errorf("paste text: %w", err)
	}
	if _, err := input.RunInput(ctx, text, "load-buffer", "-b", name, "-"); err != nil {
		return fmt.Errorf("load paste buffer: %w", err)
	}
	if _, err := c.runner.Run(ctx, "paste-buffer", "-p", "-r", "-d", "-b", name, "-t", pane); err != nil {
		cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), pasteCleanupTimeout)
		defer cancel()
		_, _ = c.runner.Run(cleanup, "delete-buffer", "-b", name)
		return fmt.Errorf("paste text: %w", err)
	}
	return nil
}

// pasteBufferName is a buffer name no other send shares: a concurrent send to another
// pane must not paste, or delete, this one's text.
func pasteBufferName() (string, error) {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return "qm-send-" + hex.EncodeToString(b[:]), nil
}

func (c *Client) send(ctx context.Context, lockDir, target, text string, check func(ctx context.Context, pane string) error, put func(ctx context.Context, pane, text string) error, read ReadBox) (unconfirmed string, err error) {
	deadline, _ := ctx.Deadline()
	waitCtx, cancel := context.WithDeadline(ctx, deadline.Add(-sendSubmitReserve))
	defer cancel()

	pane, err := c.livePane(waitCtx, target)
	if err != nil {
		return "", err
	}
	unlock, err := lockPane(waitCtx, lockDir, pane)
	if err != nil {
		return "", err
	}
	defer unlock()
	if err := c.waitIdle(waitCtx, pane); err != nil {
		return "", err
	}
	if check != nil {
		if err := check(waitCtx, pane); err != nil {
			return "", err
		}
	}
	// Each step above can return at once, even past waitCtx's deadline.
	if err := waitCtx.Err(); err != nil {
		return "", err
	}

	if err := put(ctx, pane, text); err != nil {
		return "", err
	}
	select {
	case <-ctx.Done():
		return "", ctx.Err()
	case <-c.after(sendEnterDelay):
	}
	seen := false
	if read != nil {
		before, cancel := context.WithTimeout(ctx, boxReadBeforeEnter)
		box, err := c.readBox(before, pane, read)
		cancel()
		seen = err == nil && box != tuiscreen.BoxEmpty
	}
	if _, err := c.livePane(ctx, pane); err != nil {
		return "", fmt.Errorf("before enter: %w", err)
	}
	if _, err := c.runner.Run(ctx, "send-keys", "-t", pane, "Enter"); err != nil {
		return "", fmt.Errorf("send enter: %w", err)
	}
	if read == nil {
		return "", nil
	}
	return c.confirmSubmit(ctx, pane, read, seen)
}

// confirmSubmit looks at the input box after a send's first Enter, and presses Enter
// once more, alone, when the box still holds the text. seen says the text was in the box
// before the first Enter. Without that an empty box proves nothing: the TUI may not have
// drawn the text yet. unconfirmed is why a submitted text could not be confirmed.
func (c *Client) confirmSubmit(ctx context.Context, pane string, read ReadBox, seen bool) (unconfirmed string, err error) {
	box, readErr := c.watchBox(ctx, pane, read, &seen)
	if box == tuiscreen.BoxHolds {
		// Enter in copy mode does not reach the agent.
		idle, err := c.IsPaneIdle(ctx, pane)
		if err != nil {
			return "", fmt.Errorf("%w: %w", ErrTypedNotSent, err)
		}
		if !idle {
			return "", ErrTypedNotSent
		}
		if _, err := c.runner.Run(ctx, "send-keys", "-t", pane, "Enter"); err != nil {
			return "", fmt.Errorf("%w: %w", ErrTypedNotSent, err)
		}
		box, readErr = c.watchBox(ctx, pane, read, &seen)
	}
	switch {
	case box == tuiscreen.BoxHolds:
		return "", ErrTypedNotSent
	case readErr != nil:
		return "the screen could not be read", nil
	case box == tuiscreen.BoxUnknown:
		return "the screen does not show whether the input box still holds the text", nil
	case !seen:
		return "the text was never seen in the input box", nil
	}
	return "", nil
}

// watchBox looks at the input box until it is empty, having held the text (seen), or
// boxWindow is over, and returns the last look.
func (c *Client) watchBox(ctx context.Context, pane string, read ReadBox, seen *bool) (box tuiscreen.Box, err error) {
	window := time.NewTimer(boxWindow)
	defer window.Stop()
	for {
		select {
		case <-ctx.Done():
			return box, err
		case <-window.C:
			return box, err
		case <-time.After(boxPoll):
		}
		now, readErr := c.readBox(ctx, pane, read)
		if ctx.Err() != nil {
			return box, err // the deadline cut this look short; the one before it stands
		}
		box, err = now, readErr
		switch {
		case box == tuiscreen.BoxHolds:
			*seen = true
		case box == tuiscreen.BoxEmpty && *seen:
			return box, nil
		}
	}
}

func (c *Client) readBox(ctx context.Context, pane string, read ReadBox) (tuiscreen.Box, error) {
	screen, err := c.CaptureScreen(ctx, pane)
	if err != nil {
		return tuiscreen.BoxUnknown, err
	}
	return read(screen), nil
}

// livePane resolves target to its pane ID and fails when the pane is gone or
// dead. display-message prints empty fields for a pane it cannot find.
func (c *Client) livePane(ctx context.Context, target string) (string, error) {
	out, err := c.runner.Run(ctx, "display-message", "-t", target, "-p", "#{pane_id}\t#{pane_dead}")
	if err != nil {
		return "", fmt.Errorf("find pane %s: %w", target, err)
	}
	pane, dead, _ := strings.Cut(out, "\t")
	if !paneIDPattern.MatchString(pane) {
		return "", fmt.Errorf("pane %s not found", target)
	}
	if dead == "1" {
		return "", fmt.Errorf("pane %s is dead", target)
	}
	return pane, nil
}

// waitIdle waits until the pane leaves copy or choice mode.
func (c *Client) waitIdle(ctx context.Context, pane string) error {
	for {
		idle, err := c.IsPaneIdle(ctx, pane)
		if err != nil {
			return fmt.Errorf("check idle: %w", err)
		}
		if idle {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("%w: %w", ErrSendTimeout, ctx.Err())
		case <-time.After(sendIdlePoll):
		}
	}
}

// IsPaneIdle checks whether the pane is NOT in copy/choice mode.
func (c *Client) IsPaneIdle(ctx context.Context, target string) (bool, error) {
	out, err := c.runner.Run(ctx, "display-message", "-t", target, "-p", "#{pane_in_mode}")
	if err != nil {
		return false, fmt.Errorf("display-message: %w", err)
	}
	return out == "0", nil
}

// lockPane takes a pane's send lock and returns its release. The lock is a file
// in dir, locked with flock and never removed: a sender blocked on a removed
// file and a newcomer on a fresh one would both hold it. flock is tried without
// blocking and retried until ctx ends.
func lockPane(ctx context.Context, dir, pane string) (func(), error) {
	if dir == "" {
		return nil, errors.New("send lock directory is not set")
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create send lock directory: %w", err)
	}
	path := filepath.Join(dir, "pane-"+strings.TrimPrefix(pane, "%")+".lock")
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, fmt.Errorf("open send lock: %w", err)
	}
	for {
		err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() {
				_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
				_ = f.Close()
			}, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) && !errors.Is(err, syscall.EINTR) {
			_ = f.Close()
			return nil, fmt.Errorf("lock %s: %w", path, err)
		}
		select {
		case <-ctx.Done():
			_ = f.Close()
			return nil, fmt.Errorf("wait for the send lock on pane %s: %w", pane, ctx.Err())
		case <-time.After(sendLockPoll):
		}
	}
}
