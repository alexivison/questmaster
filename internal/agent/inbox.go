//go:build linux || darwin

package agent

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"syscall"

	"github.com/alexivison/questmaster/internal/state"
)

// headlessRefusal is err as a send to harness reports it. A headless worker has
// no terminal to type into, so for it every refusal is a real failure: nothing
// falls back to the keystrokes a TUI takes, and the error says only why the
// worker is not taking messages (Runtime.Send has already waited for a harness
// that is still starting).
func headlessRefusal(msg InboxMessage, harness string, err error) error {
	if err != nil && errors.Is(err, ErrInboxUnavailable) && msg.Manifest.AgentMode() == state.ModeHeadless {
		return fmt.Errorf("headless %s is not accepting messages: %s", harness, strings.TrimPrefix(err.Error(), ErrInboxUnavailable.Error()+": "))
	}
	return err
}

// validateInboxSocket checks that path is harness's messaging socket: a Unix
// socket the current user owns, mode 0600. A missing one is ErrInboxUnavailable.
func validateInboxSocket(harness, path string) error {
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("%w: %s messaging socket missing", ErrInboxUnavailable, harness)
	}
	if err != nil {
		return fmt.Errorf("stat %s messaging socket: %w", harness, err)
	}
	if info.Mode()&os.ModeType != os.ModeSocket {
		return fmt.Errorf("%s messaging socket is not a Unix socket", harness)
	}
	if err := validateUserOwned(info); err != nil {
		return fmt.Errorf("%s messaging socket: %w", harness, err)
	}
	if info.Mode().Perm() != 0o600 {
		return fmt.Errorf("%s messaging socket permissions are %04o, want 0600", harness, info.Mode().Perm())
	}
	return nil
}

// sendInboxFrame dials harness's inbox socket at path and writes frame to it,
// calling msg.BeforeSend just before the write. readReply, when set, then reads
// the harness's answer, and ctx's deadline bounds that read as well as the write.
// Only a socket that is not there or refuses the connection is
// ErrInboxUnavailable here: a later failure may have delivered the frame.
func sendInboxFrame(ctx context.Context, msg InboxMessage, harness, path string, frame []byte, readReply func(net.Conn) error) error {
	conn, err := msg.DialContext(ctx, "unix", path)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED) {
			return fmt.Errorf("%w: %s socket: %v", ErrInboxUnavailable, harness, err)
		}
		return fmt.Errorf("dial %s socket: %w", harness, err)
	}
	defer conn.Close()
	if deadline, ok := ctx.Deadline(); ok {
		setDeadline, kind := conn.SetWriteDeadline, "write deadline"
		if readReply != nil {
			setDeadline, kind = conn.SetDeadline, "deadline"
		}
		if err := setDeadline(deadline); err != nil {
			return fmt.Errorf("set %s socket %s: %w", harness, kind, err)
		}
	}
	if msg.BeforeSend != nil {
		if err := msg.BeforeSend(); err != nil {
			return err
		}
	}
	n, err := conn.Write(frame)
	if err != nil {
		return fmt.Errorf("write %s socket: %w", harness, err)
	}
	if n != len(frame) {
		return fmt.Errorf("write %s socket: %w", harness, io.ErrShortWrite)
	}
	if readReply != nil {
		return readReply(conn)
	}
	return nil
}
