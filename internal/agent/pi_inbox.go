//go:build linux || darwin

package agent

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	piNativeTimeout = time.Second
	piMaxFrameBytes = 1 << 20
	piMaxAckBytes   = 64 << 10
)

// Pi's acknowledgment statuses. "accepted" and "queued" mean the extension took the
// frame, "queued" while Pi compacts. "rejected" means it did not take the frame.
// "unconfirmed" is what sidecars before this set sent after handing the frame to Pi.
const (
	piAckAccepted    = "accepted"
	piAckQueued      = "queued"
	piAckRejected    = "rejected"
	piAckUnconfirmed = "unconfirmed"
)

type piMessageRequest struct {
	ID      string `json:"id"`
	Message string `json:"message"`
}

type piMessageAck struct {
	ID     string `json:"id"`
	Status string `json:"status"`
}

// sendPi delivers through the Pi extension's messaging socket. A headless worker
// has no terminal to type into, so for it every refusal is a real failure:
// nothing falls back to the keystrokes a TUI takes, and the error says only why
// the worker is not taking messages (Runtime.Send has already waited for a Pi
// that is still starting).
func sendPi(ctx context.Context, msg InboxMessage) error {
	err := sendPiSocket(ctx, msg)
	if err != nil && errors.Is(err, ErrInboxUnavailable) && msg.Manifest.AgentMode() == state.ModeHeadless {
		return fmt.Errorf("headless Pi is not accepting messages: %s", strings.TrimPrefix(err.Error(), ErrInboxUnavailable.Error()+": "))
	}
	return err
}

// piInboxReady reports whether the Pi extension in the pane has opened its
// messaging socket, which a Pi TUI does a moment after it starts. A socket that
// is missing or refuses the connection means Pi is still starting (or left a
// stale file); any other result is one a send reports itself. It connects and
// closes without sending a frame, so the extension takes nothing from it.
func piInboxReady(ctx context.Context, msg InboxMessage) bool {
	path, err := piSocketPath(msg.Manifest)
	if err != nil {
		return !errors.Is(err, ErrInboxUnavailable)
	}
	if err := validatePiSocket(path); err != nil {
		return !errors.Is(err, ErrInboxUnavailable)
	}
	ctx, cancel := context.WithTimeout(ctx, piNativeTimeout)
	defer cancel()
	dial := msg.DialContext
	if dial == nil {
		dial = (&net.Dialer{}).DialContext
	}
	conn, err := dial(ctx, "unix", path)
	if err != nil {
		return !(errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED))
	}
	_ = conn.Close()
	return true
}

func sendPiSocket(ctx context.Context, msg InboxMessage) error {
	frame, id, err := piFrame(msg.Text)
	if err != nil {
		return err
	}
	path, err := piSocketPath(msg.Manifest)
	if err != nil {
		return err
	}
	if err := validatePiSocket(path); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, piNativeTimeout)
	defer cancel()
	conn, err := msg.DialContext(ctx, "unix", path)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED) {
			return fmt.Errorf("%w: Pi socket: %v", ErrInboxUnavailable, err)
		}
		return fmt.Errorf("dial Pi socket: %w", err)
	}
	defer conn.Close()
	if deadline, ok := ctx.Deadline(); ok {
		if err := conn.SetDeadline(deadline); err != nil {
			return fmt.Errorf("set Pi socket deadline: %w", err)
		}
	}
	if msg.BeforeSend != nil {
		if err := msg.BeforeSend(); err != nil {
			return err
		}
	}
	n, err := conn.Write(frame)
	if err != nil {
		return fmt.Errorf("write Pi socket: %w", err)
	}
	if n != len(frame) {
		return fmt.Errorf("write Pi socket: %w", io.ErrShortWrite)
	}
	if err := readPiAck(conn, id); err != nil {
		return err
	}
	return nil
}

// piSocketPath returns the socket the Pi extension listens on, in the
// session's runtime directory.
func piSocketPath(m state.Manifest) (string, error) {
	dir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrInboxUnavailable, err)
	}
	path, err := state.PiSocketPath(dir)
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrInboxUnavailable, err)
	}
	return path, nil
}

func validatePiSocket(path string) error {
	runtime, err := os.Lstat(filepath.Dir(path))
	if errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("%w: Pi runtime directory missing", ErrInboxUnavailable)
	}
	if err != nil {
		return fmt.Errorf("stat Pi runtime directory: %w", err)
	}
	if !runtime.IsDir() {
		return errors.New("Pi runtime path is not a directory")
	}
	if err := validateUserOwned(runtime); err != nil {
		return fmt.Errorf("Pi runtime directory: %w", err)
	}
	if runtime.Mode().Perm()&0o022 != 0 {
		return fmt.Errorf("Pi runtime directory permissions are %04o, must not be group or world writable", runtime.Mode().Perm())
	}
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("%w: Pi messaging socket missing", ErrInboxUnavailable)
	}
	if err != nil {
		return fmt.Errorf("stat Pi messaging socket: %w", err)
	}
	if info.Mode()&os.ModeType != os.ModeSocket {
		return errors.New("Pi messaging socket is not a Unix socket")
	}
	if err := validateUserOwned(info); err != nil {
		return fmt.Errorf("Pi messaging socket: %w", err)
	}
	if info.Mode().Perm() != 0o600 {
		return fmt.Errorf("Pi messaging socket permissions are %04o, want 0600", info.Mode().Perm())
	}
	return nil
}

func piFrame(message string) ([]byte, string, error) {
	if len(message) > piMaxFrameBytes {
		return nil, "", fmt.Errorf("%w: Pi message exceeds %d byte limit", ErrInboxUnavailable, piMaxFrameBytes)
	}
	id, err := newPiMessageID()
	if err != nil {
		return nil, "", fmt.Errorf("%w: generate Pi message id: %v", ErrInboxUnavailable, err)
	}
	frame, err := json.Marshal(piMessageRequest{ID: id, Message: message})
	if err != nil {
		return nil, "", fmt.Errorf("%w: encode Pi message: %v", ErrInboxUnavailable, err)
	}
	frame = append(frame, '\n')
	if len(frame) > piMaxFrameBytes {
		return nil, "", fmt.Errorf("%w: Pi message exceeds %d byte limit", ErrInboxUnavailable, piMaxFrameBytes)
	}
	return frame, id, nil
}

func readPiAck(conn net.Conn, id string) error {
	data, err := io.ReadAll(io.LimitReader(conn, piMaxAckBytes+1))
	if err != nil {
		return fmt.Errorf("read Pi acknowledgment: %w", err)
	}
	if len(data) > piMaxAckBytes {
		return fmt.Errorf("Pi acknowledgment exceeds %d bytes", piMaxAckBytes)
	}
	if !bytes.HasSuffix(data, []byte{'\n'}) || bytes.Count(data, []byte{'\n'}) != 1 {
		return errors.New("Pi acknowledgment is not one newline-delimited record")
	}
	line := data[:len(data)-1]
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(line, &fields); err != nil {
		return fmt.Errorf("decode Pi acknowledgment: %w", err)
	}
	if len(fields) != 2 || fields["id"] == nil || fields["status"] == nil {
		return errors.New("Pi acknowledgment does not match request")
	}
	var ack piMessageAck
	if err := json.Unmarshal(line, &ack); err != nil {
		return fmt.Errorf("decode Pi acknowledgment: %w", err)
	}
	if ack.ID != id {
		return errors.New("Pi acknowledgment does not match request")
	}
	switch ack.Status {
	case piAckAccepted, piAckQueued, piAckUnconfirmed:
		return nil
	case piAckRejected:
		// Pi took nothing, so typing the text another way cannot duplicate it.
		return fmt.Errorf("%w: Pi refused the message", ErrInboxUnavailable)
	default:
		// The frame was written, so Pi may have taken it. Typing it again could
		// duplicate it, so this stays an error instead of a fallback.
		return fmt.Errorf("Pi acknowledgment has unknown status %q", ack.Status)
	}
}

func newPiMessageID() (string, error) {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	raw[6] = raw[6]&0x0f | 0x40
	raw[8] = raw[8]&0x3f | 0x80
	encoded := hex.EncodeToString(raw[:])
	return encoded[:8] + "-" + encoded[8:12] + "-" + encoded[12:16] + "-" + encoded[16:20] + "-" + encoded[20:], nil
}
