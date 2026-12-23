package state

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	AgentLaunchEnv       = "QUESTMASTER_AGENT_LAUNCH"
	MaxHandoffNotesBytes = 512 << 10
	MaxHandoffNoteBytes  = 24 << 10
	MaxHandoffMembers    = 32
)

const (
	HandoffQueued   = "queued"
	HandoffRunning  = "running"
	HandoffComplete = "complete"
	HandoffPartial  = "partial"
	HandoffFailed   = "failed"

	HandoffWaiting  = "waiting"
	HandoffStopping = "stopping"
	HandoffStarting = "starting"
	HandoffReady    = "ready"
	HandoffDeferred = "deferred"
)

// Handoff records a master and its registered workers, or only some of the
// workers when WorkersOnly is set, across daemon restarts. Only the current
// request and the latest outcome are retained.
type Handoff struct {
	ID       string    `json:"id"`
	MasterID string    `json:"master_id"`
	Status   string    `json:"status"`
	QueuedAt time.Time `json:"queued_at"`
	Error    string    `json:"error,omitempty"`
	// WorkersOnly marks a handoff of named workers: the master and the other
	// workers are not members and keep running.
	WorkersOnly bool            `json:"workers_only,omitempty"`
	Members     []HandoffMember `json:"members"`
}

type HandoffMember struct {
	SessionID      string     `json:"session_id"`
	Agent          string     `json:"agent"`
	Cwd            string     `json:"cwd,omitempty"`
	Server         TmuxServer `json:"server"`
	Pane           string     `json:"pane,omitempty"`
	PID            int        `json:"pid,omitempty"`
	Status         string     `json:"status"`
	Note           string     `json:"note,omitempty"`
	PreviousID     string     `json:"previous_conversation_id,omitempty"`
	ConversationID string     `json:"conversation_id,omitempty"`
	Deadline       time.Time  `json:"deadline,omitzero"`
	Error          string     `json:"error,omitempty"`
}

// Holds reports whether the handoff holds sessionID: a full handoff holds its
// whole group, a worker-only one just its members.
func (h Handoff) Holds(sessionID string) bool {
	if !h.WorkersOnly {
		return true
	}
	for _, member := range h.Members {
		if member.SessionID == sessionID {
			return true
		}
	}
	return false
}

// MasterLed reports whether the master is the first member, started before the
// workers that follow it.
func (h Handoff) MasterLed() bool { return !h.WorkersOnly }

func (h Handoff) Active() bool {
	return h.Status == HandoffQueued || h.Status == HandoffRunning
}

// WithoutNotes is the CLI view of a handoff.
func (h Handoff) WithoutNotes() Handoff {
	h.Members = append([]HandoffMember(nil), h.Members...)
	for i := range h.Members {
		h.Members[i].Note = ""
	}
	return h
}

// HandoffMasterID is also the namespace for the group's launch and send lock.
func (m Manifest) HandoffMasterID() string {
	if parent := m.ExtraString("parent_session"); IsValidSessionID(parent) {
		return parent
	}
	return m.SessionID
}

// WithHandoffLock excludes a cutover from hooks and message submission. Read
// holders share the lock. Lifecycle callers take the master/worker locks first.
func (s *Store) WithHandoffLock(ctx context.Context, masterID string, exclusive bool, fn func() error) error {
	if err := s.validateID(masterID); err != nil {
		return err
	}
	mode := syscall.LOCK_SH
	if exclusive {
		mode = syscall.LOCK_EX
	}
	unlock, err := lockFileMode(ctx, s.handoffLockPath(masterID), mode)
	if err != nil {
		return fmt.Errorf("lock handoff for %s: %w", masterID, err)
	}
	defer unlock()
	return fn()
}

func (s *Store) pendingHandoffPath(masterID string) string {
	return filepath.Join(s.root, "handoffs", masterID+".json")
}

var ErrHandoffInProgress = errors.New("handoff in progress")

// handoffHeld is the refusal for a session a pending handoff holds. It names the
// command that shows the record, since only a running daemon resolves it.
func handoffHeld(masterID string) error {
	return fmt.Errorf("%w for %s (qm session handoff --status shows it; a running daemon resolves it)", ErrHandoffInProgress, masterID)
}

// RequireNoHandoff refuses while any handoff is pending for the master's group.
func (s *Store) RequireNoHandoff(masterID string) error {
	if err := s.validateID(masterID); err != nil {
		return err
	}
	_, err := os.Stat(s.pendingHandoffPath(masterID))
	if err == nil {
		return handoffHeld(masterID)
	}
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// RequireNoHandoffFor refuses while a pending handoff holds sessionID. A
// worker-only handoff leaves the master and the other workers free.
func (s *Store) RequireNoHandoffFor(masterID, sessionID string) error {
	if err := s.validateID(masterID); err != nil {
		return err
	}
	if _, err := os.Stat(s.pendingHandoffPath(masterID)); errors.Is(err, os.ErrNotExist) {
		return nil
	}
	h, err := s.PendingHandoff(masterID)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if h.Holds(sessionID) {
		return handoffHeld(masterID)
	}
	return nil
}

func (s *Store) PendingHandoff(masterID string) (Handoff, error) {
	return s.readHandoff(masterID, s.pendingHandoffPath(masterID))
}

func (s *Store) LastHandoff(masterID string) (Handoff, error) {
	return s.readHandoff(masterID, filepath.Join(SessionStateDir(s.root, masterID), "handoff.json"))
}

func (s *Store) readHandoff(masterID, path string) (Handoff, error) {
	if err := s.validateID(masterID); err != nil {
		return Handoff{}, err
	}
	f, err := os.Open(path)
	if err != nil {
		return Handoff{}, err
	}
	defer f.Close()
	var h Handoff
	if err := json.NewDecoder(io.LimitReader(f, 8*MaxHandoffNotesBytes)).Decode(&h); err != nil {
		return Handoff{}, err
	}
	if h.MasterID != masterID || h.ID == "" || len(h.Members) == 0 || len(h.Members) > MaxHandoffMembers || h.MasterLed() != (h.Members[0].SessionID == masterID) {
		return Handoff{}, fmt.Errorf("invalid handoff record for %s", masterID)
	}
	for i, member := range h.Members {
		if !IsValidSessionID(member.SessionID) || i > 0 && member.SessionID == masterID {
			return Handoff{}, fmt.Errorf("invalid member in handoff for %s", masterID)
		}
	}
	return h, nil
}

// SaveHandoff writes the pending record atomically. The caller holds the
// master's lifecycle lock and the exclusive handoff lock.
func (s *Store) SaveHandoff(h Handoff) error {
	return writeHandoff(s.pendingHandoffPath(h.MasterID), h)
}

func (s *Store) FinishHandoff(h Handoff) error {
	for i := range h.Members {
		member := &h.Members[i]
		if member.Status == HandoffDeferred && member.Note != "" && (h.Status == HandoffComplete || h.Status == HandoffPartial) {
			if err := s.saveHandoffNote(member.SessionID, HandoffNote{LaunchID: h.ID, Note: member.Note}); err != nil {
				return err
			}
		}
		member.Note = ""
	}
	if err := s.SaveHandoff(h); err != nil {
		return err
	}
	if err := ensureSessionStateDir(s.root, h.MasterID); err != nil {
		return err
	}
	return os.Rename(s.pendingHandoffPath(h.MasterID), filepath.Join(SessionStateDir(s.root, h.MasterID), "handoff.json"))
}

// HandoffNoteSubmittedKey is the manifest extra that records the launch ID of the staged
// handoff note a launch has carried as its first user turn.
const HandoffNoteSubmittedKey = "handoff_note_submitted"

type HandoffNote struct {
	LaunchID string `json:"launch_id"`
	Note     string `json:"note"`
}

func (s *Store) HandoffNote(id string) (HandoffNote, error) {
	if err := s.validateID(id); err != nil {
		return HandoffNote{}, err
	}
	f, err := os.Open(filepath.Join(SessionStateDir(s.root, id), "handoff-note.json"))
	if errors.Is(err, os.ErrNotExist) {
		return HandoffNote{}, nil
	}
	if err != nil {
		return HandoffNote{}, err
	}
	defer f.Close()
	var note HandoffNote
	if err := json.NewDecoder(io.LimitReader(f, MaxHandoffNotesBytes)).Decode(&note); err != nil {
		return HandoffNote{}, err
	}
	if note.LaunchID == "" || strings.TrimSpace(note.Note) == "" || len(note.Note) > MaxHandoffNoteBytes {
		return HandoffNote{}, errors.New("invalid staged handoff note")
	}
	return note, nil
}

func (s *Store) saveHandoffNote(id string, note HandoffNote) error {
	if err := s.validateID(id); err != nil {
		return err
	}
	if err := ensureSessionStateDir(s.root, id); err != nil {
		return err
	}
	return writeHandoffFile(filepath.Join(SessionStateDir(s.root, id), "handoff-note.json"), note)
}

func (s *Store) ClearHandoffNote(id string) error {
	if err := s.validateID(id); err != nil {
		return err
	}
	err := os.Remove(filepath.Join(SessionStateDir(s.root, id), "handoff-note.json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

func writeHandoff(path string, h Handoff) error {
	if !IsValidSessionID(h.MasterID) {
		return fmt.Errorf("invalid handoff master %q", h.MasterID)
	}
	return writeHandoffFile(path, h)
}

func writeHandoffFile(path string, value any) error {
	dir := filepath.Dir(path)
	if err := ensurePrivateDir(dir); err != nil {
		return err
	}
	file, err := os.CreateTemp(dir, ".handoff-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	encoder := json.NewEncoder(file)
	encoder.SetEscapeHTML(false)
	err = encoder.Encode(value)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

// Each pass reads only pending files. File names are validated before use.
func (s *Store) PendingHandoffIDs(yield func(string) bool) error {
	dir, err := os.Open(filepath.Join(s.root, "handoffs"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer dir.Close()
	for {
		entries, err := dir.ReadDir(16)
		for _, entry := range entries {
			if entry.Type().IsRegular() && strings.HasSuffix(entry.Name(), ".json") {
				id := strings.TrimSuffix(entry.Name(), ".json")
				if IsValidSessionID(id) && !yield(id) {
					return nil
				}
			}
		}
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
	}
}

// ResetHandoffActivity clears process-local fields, retaining the session's
// message, conversation and worker-log timestamps.
func (s *Store) ResetHandoffActivity(ctx context.Context, id, agent string) error {
	return withStateLockContext(ctx, s.root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(s.root, id)
		if err != nil {
			return err
		}
		old := ss.Panes["agent"]
		now := time.Now().UTC()
		ss.HandoffTurn = ""
		ss.Panes["agent"] = PaneState{
			Role: "agent", Agent: agent, State: "starting", Activity: "started", LastEvent: now, Seq: now.UnixNano(),
			LastChatAt: old.LastChatAt, ConversationAt: old.ConversationAt, LastExchangeAt: old.LastExchangeAt, LastExchangeKind: old.LastExchangeKind,
			BriefedAt: old.BriefedAt, SilentAlertedFor: old.SilentAlertedFor,
		}
		return writeSessionStateLocked(s.root, id, ss)
	})
}
