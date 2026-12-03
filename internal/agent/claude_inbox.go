//go:build linux || darwin

package agent

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	claudeNativeTimeout  = time.Second
	claudeMaxFrameBytes  = 1 << 20
	claudeMaxRecordBytes = 64 << 10
	// claudeMaxSessionRecords bounds the scan for a parked session's job.
	claudeMaxSessionRecords = 4096
)

// errClaudeRecordMissing marks a pid that has no Claude session record.
var errClaudeRecordMissing = errors.New("no session record for pid")

type claudeSessionRecord struct {
	PID                 int    `json:"pid"`
	PeerProtocol        int    `json:"peerProtocol"`
	Tmux                string `json:"tmux"`
	MessagingSocketPath string `json:"messagingSocketPath"`
	Kind                string `json:"kind"`
	JobID               string `json:"jobId"`
	ParkedJobID         string `json:"parkedJobId"`
}

type claudeMessageFrame struct {
	MsgV    int `json:"msgV"`
	Message struct {
		Role    string `json:"role"`
		Content string `json:"content"`
	} `json:"message"`
	MessageID string `json:"msg_id"`
	Priority  string `json:"priority"`
	Type      string `json:"type"`
}

func claudeInboundRestricted(cwd string) (bool, error) {
	if cwd == "" {
		return false, nil
	}
	for dir := filepath.Clean(cwd); ; dir = filepath.Dir(dir) {
		for _, name := range []string{"settings.json", "settings.local.json"} {
			path := filepath.Join(dir, ".claude", name)
			data, err := os.ReadFile(path)
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			if err != nil {
				return false, fmt.Errorf("read Claude settings %s: %w", path, err)
			}
			var settings struct {
				CrossSessionInbound string `json:"crossSessionInbound"`
			}
			if err := json.Unmarshal(data, &settings); err != nil {
				return false, fmt.Errorf("decode Claude settings %s: %w", path, err)
			}
			if settings.CrossSessionInbound == "hold" || settings.CrossSessionInbound == "refuse" {
				return true, nil
			}
		}
		if dir == filepath.Dir(dir) {
			break
		}
	}
	return false, nil
}

// sendClaude delivers through Claude's messaging socket. A headless worker has
// no terminal to type into, so for it every refusal is a real failure: nothing
// falls back to the keystrokes a TUI takes, and the error says only why the
// worker is not taking messages (Runtime.Send has already waited for a Claude
// that is still starting).
func sendClaude(ctx context.Context, msg InboxMessage) error {
	err := sendClaudeSocket(ctx, msg)
	if err != nil && errors.Is(err, ErrInboxUnavailable) && msg.Manifest.AgentMode() == state.ModeHeadless {
		return fmt.Errorf("headless Claude is not accepting messages: %s", strings.TrimPrefix(err.Error(), ErrInboxUnavailable.Error()+": "))
	}
	return err
}

// claudeInboxReady reports whether the Claude process in the pane has written
// its session record and opened its messaging socket. A record that is missing
// or whose socket is not there yet means Claude is still starting; any other
// result is one a send reports itself.
func claudeInboxReady(ctx context.Context, msg InboxMessage) bool {
	pid, canonical, err := msg.PaneIdentity(ctx)
	if err != nil {
		return true
	}
	_, err = claudeRecordOf(msg.Manifest, pid, canonical)
	return err == nil || !errors.Is(err, ErrInboxUnavailable)
}

// claudeRecordOf finds the session record of the Claude a message is for: the
// pane's own process, or, under a launcher, the child the launcher recorded. The
// session record must still name this pane.
func claudeRecordOf(m state.Manifest, pid int, canonical string) (claudeSessionRecord, error) {
	record, err := claudeRecord(pid, canonical)
	if errors.Is(err, errClaudeRecordMissing) {
		if dir, dirErr := m.RuntimeDirOrLegacy(); dirErr == nil {
			if child := launcher.ChildPID(dir); child > 0 && child != pid {
				return claudeRecord(child, canonical)
			}
		}
	}
	return record, err
}

func sendClaudeSocket(ctx context.Context, msg InboxMessage) error {
	if restricted, err := claudeInboundRestricted(msg.Manifest.Cwd); err != nil {
		return fmt.Errorf("%w: %v", ErrInboxUnavailable, err)
	} else if restricted {
		return fmt.Errorf("%w: Claude project settings restrict inbound messages", ErrInboxUnavailable)
	}
	frame, err := claudeFrame(msg.Text)
	if err != nil {
		return err
	}
	pid, canonical, err := msg.PaneIdentity(ctx)
	if err != nil {
		return fmt.Errorf("%w: resolve Claude pane identity: %v", ErrInboxUnavailable, err)
	}
	record, err := claudeRecordOf(msg.Manifest, pid, canonical)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, claudeNativeTimeout)
	defer cancel()
	conn, err := msg.DialContext(ctx, "unix", record.MessagingSocketPath)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED) {
			return fmt.Errorf("%w: Claude socket: %v", ErrInboxUnavailable, err)
		}
		return fmt.Errorf("dial Claude socket: %w", err)
	}
	defer conn.Close()
	if deadline, ok := ctx.Deadline(); ok {
		if err := conn.SetWriteDeadline(deadline); err != nil {
			return fmt.Errorf("set Claude socket write deadline: %w", err)
		}
	}
	if msg.BeforeSend != nil {
		if err := msg.BeforeSend(); err != nil {
			return err
		}
	}
	n, err := conn.Write(frame)
	if err != nil {
		return fmt.Errorf("write Claude socket: %w", err)
	}
	if n != len(frame) {
		return fmt.Errorf("write Claude socket: %w", io.ErrShortWrite)
	}
	return nil
}

func claudeRecord(pid int, canonical string) (claudeSessionRecord, error) {
	configDir := claudeConfigDir()
	if configDir == "" {
		return claudeSessionRecord{}, fmt.Errorf("%w: Claude config directory missing", ErrInboxUnavailable)
	}
	sessionsDir := filepath.Join(configDir, "sessions")
	if err := validateClaudeSessionsDir(sessionsDir); err != nil {
		return claudeSessionRecord{}, err
	}
	record, err := readClaudeRecord(filepath.Join(sessionsDir, strconv.Itoa(pid)+".json"))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return claudeSessionRecord{}, fmt.Errorf("%w: Claude session record missing: %w", ErrInboxUnavailable, errClaudeRecordMissing)
		}
		return claudeSessionRecord{}, err
	}
	if record.PID != pid {
		return claudeSessionRecord{}, fmt.Errorf("Claude session record pid %d does not match process pid %d", record.PID, pid)
	}
	if record.PeerProtocol != 1 {
		return claudeSessionRecord{}, fmt.Errorf("%w: Claude peer protocol %d is unsupported", ErrInboxUnavailable, record.PeerProtocol)
	}
	if record.Tmux != canonical {
		return claudeSessionRecord{}, fmt.Errorf("Claude session record tmux %q does not match pane %q", record.Tmux, canonical)
	}
	if err := claudeProcessAlive(pid); err != nil {
		return claudeSessionRecord{}, err
	}
	if record.ParkedJobID != "" {
		// Claude moved this conversation into a background job. The pane's
		// client is parked: its socket still accepts frames but only queues
		// them in the old transcript, so deliver to the job instead.
		return claudeJobRecord(sessionsDir, record.ParkedJobID)
	}
	if err := validateClaudeRecordSocket(record); err != nil {
		return claudeSessionRecord{}, err
	}
	return record, nil
}

// claudeJobRecord finds the live background-job record that carries jobID.
// A missing or dead job is ErrInboxUnavailable, never a parked delivery.
func claudeJobRecord(sessionsDir, jobID string) (claudeSessionRecord, error) {
	entries, err := os.ReadDir(sessionsDir)
	if err != nil {
		return claudeSessionRecord{}, fmt.Errorf("read Claude sessions directory: %w", err)
	}
	if len(entries) > claudeMaxSessionRecords {
		return claudeSessionRecord{}, fmt.Errorf("%w: Claude sessions directory has more than %d entries", ErrInboxUnavailable, claudeMaxSessionRecords)
	}
	for _, entry := range entries {
		pidText, ok := strings.CutSuffix(entry.Name(), ".json")
		if !ok || !entry.Type().IsRegular() {
			continue
		}
		pid, err := strconv.Atoi(pidText)
		if err != nil || pid <= 0 {
			continue
		}
		record, err := readClaudeRecord(filepath.Join(sessionsDir, entry.Name()))
		if err != nil || record.Kind != "bg" || record.JobID != jobID {
			continue
		}
		if record.PID != pid {
			return claudeSessionRecord{}, fmt.Errorf("Claude job %s record pid %d does not match file pid %d", jobID, record.PID, pid)
		}
		if record.PeerProtocol != 1 {
			return claudeSessionRecord{}, fmt.Errorf("%w: Claude job %s peer protocol %d is unsupported", ErrInboxUnavailable, jobID, record.PeerProtocol)
		}
		if err := claudeProcessAlive(pid); err != nil {
			return claudeSessionRecord{}, fmt.Errorf("%w: Claude job %s: %v", ErrInboxUnavailable, jobID, err)
		}
		if err := validateClaudeRecordSocket(record); err != nil {
			return claudeSessionRecord{}, err
		}
		return record, nil
	}
	return claudeSessionRecord{}, fmt.Errorf("%w: Claude session is parked and its job %s has no session record", ErrInboxUnavailable, jobID)
}

func readClaudeRecord(path string) (claudeSessionRecord, error) {
	file, err := os.Open(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return claudeSessionRecord{}, err
		}
		return claudeSessionRecord{}, fmt.Errorf("read Claude session record: %w", err)
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return claudeSessionRecord{}, fmt.Errorf("stat Claude session record: %w", err)
	}
	if err := validateUserOwned(info); err != nil {
		return claudeSessionRecord{}, fmt.Errorf("Claude session record: %w", err)
	}
	data, err := io.ReadAll(io.LimitReader(file, claudeMaxRecordBytes+1))
	if err != nil {
		return claudeSessionRecord{}, fmt.Errorf("read Claude session record: %w", err)
	}
	if len(data) > claudeMaxRecordBytes {
		return claudeSessionRecord{}, fmt.Errorf("Claude session record exceeds %d bytes", claudeMaxRecordBytes)
	}
	var record claudeSessionRecord
	if err := json.Unmarshal(data, &record); err != nil {
		return claudeSessionRecord{}, fmt.Errorf("decode Claude session record: %w", err)
	}
	return record, nil
}

func validateClaudeRecordSocket(record claudeSessionRecord) error {
	if record.MessagingSocketPath == "" {
		return fmt.Errorf("%w: Claude messaging socket missing", ErrInboxUnavailable)
	}
	if !filepath.IsAbs(record.MessagingSocketPath) {
		return fmt.Errorf("Claude messaging socket is not an absolute path")
	}
	return validateClaudeSocket(record.MessagingSocketPath)
}

func claudeConfigDir() string {
	if dir := os.Getenv("CLAUDE_CONFIG_DIR"); dir != "" {
		return dir
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, ".claude")
}

func validateClaudeSessionsDir(path string) error {
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("%w: Claude sessions directory missing", ErrInboxUnavailable)
		}
		return fmt.Errorf("stat Claude sessions directory: %w", err)
	}
	if !info.IsDir() {
		return fmt.Errorf("Claude sessions path is not a directory")
	}
	if err := validateUserOwned(info); err != nil {
		return fmt.Errorf("Claude sessions directory: %w", err)
	}
	if info.Mode().Perm()&0o022 != 0 {
		return fmt.Errorf("Claude sessions directory is group/world writable")
	}
	return nil
}

func validateClaudeSocket(path string) error {
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("%w: Claude messaging socket missing", ErrInboxUnavailable)
		}
		return fmt.Errorf("stat Claude messaging socket: %w", err)
	}
	if info.Mode()&os.ModeType != os.ModeSocket {
		return fmt.Errorf("Claude messaging socket is not a Unix socket")
	}
	if err := validateUserOwned(info); err != nil {
		return fmt.Errorf("Claude messaging socket: %w", err)
	}
	if info.Mode().Perm() != 0o600 {
		return fmt.Errorf("Claude messaging socket permissions are %04o, want 0600", info.Mode().Perm())
	}
	return nil
}

func validateUserOwned(info os.FileInfo) error {
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok || stat.Uid != uint32(os.Getuid()) {
		return errors.New("not owned by current user")
	}
	return nil
}

// processGone reports whether no process has pid: signal 0 finds none. A process
// the caller may not signal still exists.
func processGone(pid int) bool {
	return errors.Is(syscall.Kill(pid, 0), syscall.ESRCH)
}

func claudeProcessAlive(pid int) error {
	process, err := os.FindProcess(pid)
	if err != nil {
		return fmt.Errorf("find Claude pane pid %d: %w", pid, err)
	}
	if err := process.Signal(syscall.Signal(0)); err != nil {
		if errors.Is(err, syscall.ESRCH) || errors.Is(err, os.ErrProcessDone) {
			return fmt.Errorf("%w: Claude pane pid %d is not live", ErrInboxUnavailable, pid)
		}
		return fmt.Errorf("Claude pane pid %d is not live: %w", pid, err)
	}
	return nil
}

func claudeFrame(message string) ([]byte, error) {
	if len(message) > claudeMaxFrameBytes {
		return nil, fmt.Errorf("%w: Claude message exceeds %d byte frame limit", ErrInboxUnavailable, claudeMaxFrameBytes)
	}
	id, err := newClaudeMessageID()
	if err != nil {
		return nil, fmt.Errorf("%w: generate Claude message id: %v", ErrInboxUnavailable, err)
	}
	var frame claudeMessageFrame
	frame.MsgV = 1
	frame.MessageID = id
	frame.Type = "user"
	frame.Message.Role = "user"
	frame.Message.Content = `<cross-session-message from-name="Questmaster">` + "\n" +
		strings.ReplaceAll(message, "</cross-session-message>", "&lt;/cross-session-message>") + "\n</cross-session-message>"
	frame.Priority = "next"
	data, err := json.Marshal(frame)
	if err != nil {
		return nil, fmt.Errorf("%w: encode Claude message: %v", ErrInboxUnavailable, err)
	}
	data = append(data, '\n')
	if len(data) > claudeMaxFrameBytes {
		return nil, fmt.Errorf("%w: Claude message exceeds %d byte frame limit", ErrInboxUnavailable, claudeMaxFrameBytes)
	}
	return data, nil
}

func newClaudeMessageID() (string, error) {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	return "cc-msg-" + hex.EncodeToString(raw[:]), nil
}
