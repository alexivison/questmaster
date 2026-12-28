//go:build linux || darwin

package pendingprompt

import (
	"cmp"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// An open prompt is a few files in its session's state directory, all 0600 and
// removed when the prompt ends:
//
//	prompt-<id>.json    the prompt; its waiting process holds a flock on it
//	prompt-<id>.answer  an answer not yet taken
//	prompt-<id>.taken   the answer the waiter is delivering
//	prompt-<id>.result  what became of an answer, for whoever sent it
//
// prompt.lock serializes the changes between them.
const (
	filePrefix = "prompt-"
	recordExt  = ".json"
	answerExt  = ".answer"
	takenExt   = ".taken"
	resultExt  = ".result"
	lockName   = "prompt.lock"

	// maxOpen bounds the prompts one session can have open.
	maxOpen = 8
	// resultTTL is how long an unread result is kept.
	resultTTL = time.Minute
	// lockWait bounds a wait for prompt.lock: a stopped holder must not stall
	// the agent's hooks.
	lockWait = 2 * time.Second
	lockPoll = 5 * time.Millisecond
)

// Why an answer was not delivered.
const (
	ReasonGone         = "this prompt is no longer open"
	ReasonAnswered     = "this prompt was already answered"
	ReasonNewer        = "a newer prompt is open: answer that one first"
	ReasonTerminalOnly = "this prompt can only be answered in the terminal"
	ReasonClosed       = "the prompt closed before the answer was taken"
	ReasonNotTaken     = "the harness did not take the answer"
	ReasonUnconfirmed  = "the harness took the answer but did not confirm it"
)

const (
	// takeTimeout is how long Send waits for the waiter to take an answer.
	takeTimeout = 3 * time.Second
	sendPoll    = 25 * time.Millisecond
)

var validPromptID = regexp.MustCompile(`^[0-9a-f]{16}$`)

// Match identifies the harness's own request, so that the harness's later
// events can end its prompt.
type Match struct {
	Conversation string `json:"conversation,omitempty"`
	// Turn is the harness's ID of the user prompt the request belongs to.
	Turn string `json:"turn,omitempty"`
	// Call identifies the tool call, as the adapter defines it.
	Call string `json:"call,omitempty"`
}

type record struct {
	Prompt Prompt `json:"prompt"`
	Match  Match  `json:"match"`
	Spawn  Spawn  `json:"spawn"`
}

type result struct {
	Reason string `json:"reason,omitempty"`
}

type files struct{ dir, id string }

func (f files) path(ext string) string { return filepath.Join(f.dir, filePrefix+f.id+ext) }

// Held is a published prompt and the process's claim to it: the flock that
// tells readers its waiter is alive.
type Held struct {
	files
	prompt Prompt
	lock   *os.File
	// untold is an answer handed over whose outcome could not be written.
	untold atomic.Bool
}

// Publish records p as an open prompt of the session and holds it until Close.
// It assigns the ID and the time asked. spawn places it among the others.
func Publish(root, sessionID string, p Prompt, m Match, spawn Spawn) (*Held, error) {
	if !state.IsValidSessionID(sessionID) {
		return nil, fmt.Errorf("publish prompt: invalid session ID %q", sessionID)
	}
	var random [8]byte
	if _, err := rand.Read(random[:]); err != nil {
		return nil, fmt.Errorf("publish prompt: %w", err)
	}
	p.ID = hex.EncodeToString(random[:])
	p = p.bounded()
	h := &Held{files: files{dir: state.SessionStateDir(root, sessionID), id: p.ID}}
	if err := os.MkdirAll(h.dir, 0o700); err != nil {
		return nil, fmt.Errorf("publish prompt: %w", err)
	}
	err := h.locked(func() error {
		if len(sweep(h.dir)) >= maxOpen {
			return fmt.Errorf("%d prompts already open", maxOpen)
		}
		p.AskedAt = time.Now().UTC()
		h.prompt = p
		data, err := json.Marshal(record{Prompt: p, Match: m, Spawn: spawn})
		if err != nil {
			return err
		}
		// The record appears under its name already locked, so no reader can
		// take it for a dead one.
		tmp, err := os.CreateTemp(h.dir, ".prompt-*.tmp")
		if err != nil {
			return err
		}
		defer os.Remove(tmp.Name()) //nolint:errcheck // gone after the rename
		if err := flock(tmp, syscall.LOCK_EX); err != nil {
			tmp.Close()
			return err
		}
		if _, err := tmp.Write(data); err != nil {
			tmp.Close()
			return err
		}
		if err := os.Rename(tmp.Name(), h.path(recordExt)); err != nil {
			tmp.Close()
			return err
		}
		h.lock = tmp
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("publish prompt: %w", err)
	}
	return h, nil
}

// Prompt is the published prompt.
func (h *Held) Prompt() Prompt { return h.prompt }

// locked runs fn under the session's prompt lock, waiting lockWait at most.
func (h *Held) locked(fn func() error) error {
	ctx, cancel := context.WithTimeout(context.Background(), lockWait)
	defer cancel()
	return locked(ctx, h.dir, fn)
}

// Wait returns the answer once one is sent. It gives up when ctx ends, when
// closed reports that the prompt is over, or when End removed it.
func (h *Held) Wait(ctx context.Context, poll time.Duration, closed func() bool) (Answer, bool) {
	ticker := time.NewTicker(poll)
	defer ticker.Stop()
	for {
		// The closing signals are read before the answer: an answer that
		// arrives after the terminal's is refused, not delivered.
		if ctx.Err() != nil || !exists(h.path(recordExt)) || (closed != nil && closed()) {
			return Answer{}, false
		}
		if answer, ok := h.take(); ok {
			return answer, true
		}
		select {
		case <-ctx.Done():
		case <-ticker.C:
		}
	}
}

func (h *Held) take() (Answer, bool) {
	if !exists(h.path(answerExt)) {
		return Answer{}, false
	}
	var answer Answer
	taken := false
	_ = h.locked(func() error {
		if !exists(h.path(recordExt)) {
			return nil
		}
		if err := os.Rename(h.path(answerExt), h.path(takenExt)); err != nil {
			return err
		}
		if err := readJSON(h.path(takenExt), &answer); err != nil {
			drop(h.files)
			return err
		}
		taken = true
		return nil
	})
	return answer, taken
}

// Delivered tells the sender that the harness was given the answer.
func (h *Held) Delivered() { h.handedOver("") }

// Unconfirmed tells the sender that the answer was handed to the harness, which
// did not say it used it.
func (h *Held) Unconfirmed() { h.handedOver(ReasonUnconfirmed) }

func (h *Held) handedOver(reason string) {
	err := h.locked(func() error { return writeJSON(h.path(resultExt), result{Reason: reason}) })
	h.untold.Store(err != nil)
}

// Refused tells the sender that the prompt closed before the harness used the
// answer.
func (h *Held) Refused() {
	_ = h.locked(func() error { return writeJSON(h.path(resultExt), result{Reason: ReasonClosed}) })
}

// Close ends the prompt and releases it. Without the lock, releasing it is
// enough: the next reader removes a prompt nothing holds.
func (h *Held) Close() {
	_ = h.locked(func() error {
		if h.untold.Load() {
			_ = writeJSON(h.path(resultExt), result{Reason: ReasonUnconfirmed})
		}
		end(h.files)
		return nil
	})
	h.lock.Close() //nolint:errcheck // releasing the flock
}

// Open lists the session's prompts that still take an answer, oldest first.
func Open(root, sessionID string) []Prompt {
	dir := state.SessionStateDir(root, sessionID)
	var records []record
	for _, id := range recordIDs(dir) {
		f := files{dir: dir, id: id}
		if exists(f.path(takenExt)) {
			continue
		}
		if rec, ok := load(f); ok {
			records = append(records, rec)
		}
	}
	slices.SortFunc(records, func(a, b record) int {
		return cmp.Or(a.Spawn.compare(b.Spawn), a.Prompt.AskedAt.Compare(b.Prompt.AskedAt), strings.Compare(a.Prompt.ID, b.Prompt.ID))
	})
	var prompts []Prompt
	for _, rec := range records {
		prompts = append(prompts, rec.Prompt)
	}
	return prompts
}

// Current is the session's newest open prompt, the one to show and answer.
// Claude queues its dialogs, answers them in the terminal oldest first and
// gives no sign as each one closes, so only the newest is known to be open. Pi
// stacks them, the newest on top.
func Current(root, sessionID string) (Prompt, bool) {
	open := Open(root, sessionID)
	if len(open) == 0 {
		return Prompt{}, false
	}
	return open[len(open)-1], true
}

// End ends every open prompt that ends reports, for a harness event that shows
// its dialog is closed. A prompt whose answer is being delivered is left to its
// waiter. It also removes what dead processes left.
func End(ctx context.Context, root, sessionID string, ends func(Prompt, Match) bool) error {
	dir := state.SessionStateDir(root, sessionID)
	if !hasPromptFiles(dir) {
		return nil
	}
	return locked(ctx, dir, func() error {
		for _, id := range sweep(dir) {
			f := files{dir: dir, id: id}
			var rec record
			if exists(f.path(takenExt)) || readJSON(f.path(recordExt), &rec) != nil || !ends(rec.Prompt, rec.Match) {
				continue
			}
			end(f)
		}
		return nil
	})
}

// Send gives a to the prompt's waiter. An empty reason means the waiter handed
// it to the harness; any other says why nothing was, and no other prompt is
// ever answered instead. The error is for an answer that does not fit the
// prompt, and for a failure to send it.
func Send(ctx context.Context, root, sessionID, promptID string, a Answer) (string, error) {
	if !state.IsValidSessionID(sessionID) || !validPromptID.MatchString(promptID) {
		return ReasonGone, nil
	}
	f := files{dir: state.SessionStateDir(root, sessionID), id: promptID}
	if !exists(f.path(recordExt)) {
		return ReasonGone, nil
	}
	reason := ""
	lockCtx, cancel := context.WithTimeout(ctx, lockWait)
	defer cancel()
	err := locked(lockCtx, f.dir, func() error {
		rec, ok := load(f)
		switch {
		case !ok:
			reason = ReasonGone
		case exists(f.path(answerExt)) || exists(f.path(takenExt)):
			reason = ReasonAnswered
		case !rec.Prompt.Answerable:
			reason = ReasonTerminalOnly
		case newest(root, sessionID) != promptID:
			reason = ReasonNewer
		default:
			checked, err := rec.Prompt.Check(a)
			if err != nil {
				return err
			}
			os.Remove(f.path(resultExt)) //nolint:errcheck // a withdrawn answer's
			return writeJSON(f.path(answerExt), checked)
		}
		return nil
	})
	if err != nil {
		return "", fmt.Errorf("answer prompt: %w", err)
	}
	if reason != "" {
		return reason, nil
	}
	return awaitResult(ctx, f)
}

func newest(root, sessionID string) string {
	p, _ := Current(root, sessionID)
	return p.ID
}

func awaitResult(ctx context.Context, f files) (string, error) {
	// Withdrawing an answer is still owed when the sender's context has ended.
	withdraw, stop := context.WithTimeout(context.WithoutCancel(ctx), takeTimeout+lockWait)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, takeTimeout)
	defer cancel()
	ticker := time.NewTicker(sendPoll)
	defer ticker.Stop()
	for ctx.Err() == nil {
		// The record is checked first: its waiter writes the result before it
		// removes it.
		open := exists(f.path(recordExt)) && alive(f)
		if reason, ok := readResult(f); ok {
			return reason, nil
		}
		if !open {
			break
		}
		select {
		case <-ctx.Done():
		case <-ticker.C:
		}
	}
	reason := ReasonUnconfirmed
	err := locked(withdraw, f.dir, func() error {
		if got, ok := readResult(f); ok {
			reason = got
			return nil
		}
		// Withdraw it, so it is not delivered after the sender was told no.
		if err := os.Remove(f.path(answerExt)); err == nil {
			reason = ReasonNotTaken
		}
		return nil
	})
	if err != nil {
		return "", fmt.Errorf("answer prompt: %w", err)
	}
	return reason, nil
}

func readResult(f files) (string, bool) {
	var r result
	if readJSON(f.path(resultExt), &r) != nil {
		return "", false
	}
	os.Remove(f.path(resultExt)) //nolint:errcheck // swept later if it stays
	return r.Reason, true
}

// end removes a prompt's files, telling a sender still waiting that it closed.
// Callers hold the lock.
func end(f files) {
	if (exists(f.path(answerExt)) || exists(f.path(takenExt))) && !exists(f.path(resultExt)) {
		_ = writeJSON(f.path(resultExt), result{Reason: ReasonClosed})
	}
	for _, ext := range []string{recordExt, answerExt, takenExt} {
		os.Remove(f.path(ext)) //nolint:errcheck // already gone is fine
	}
}

// drop removes an answer that cannot be read, so the prompt shows again.
// Callers hold the lock.
func drop(f files) {
	os.Remove(f.path(takenExt)) //nolint:errcheck // already gone is fine
	_ = writeJSON(f.path(resultExt), result{Reason: ReasonNotTaken})
}

// sweep removes what dead processes left and returns the IDs still open.
// Callers hold the lock.
func sweep(dir string) []string {
	var open []string
	for _, id := range recordIDs(dir) {
		f := files{dir: dir, id: id}
		if _, ok := load(f); !ok {
			continue
		}
		open = append(open, id)
		var answer Answer
		if exists(f.path(takenExt)) && readJSON(f.path(takenExt), &answer) != nil {
			drop(f)
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return open
	}
	for _, entry := range entries {
		name := entry.Name()
		// Every writer holds the lock, so a temporary file is a dead one's.
		if strings.HasPrefix(name, "."+filePrefix) && filepath.Ext(name) == ".tmp" {
			os.Remove(filepath.Join(dir, name)) //nolint:errcheck
			continue
		}
		ext := filepath.Ext(name)
		if !strings.HasPrefix(name, filePrefix) || (ext != answerExt && ext != takenExt && ext != resultExt) {
			continue
		}
		f := files{dir: dir, id: strings.TrimSuffix(strings.TrimPrefix(name, filePrefix), ext)}
		info, err := entry.Info()
		if exists(f.path(recordExt)) || err != nil || (ext == resultExt && time.Since(info.ModTime()) <= resultTTL) {
			continue
		}
		// An answer its waiter never took, which its sender may still ask about.
		if ext == answerExt && !exists(f.path(resultExt)) {
			_ = writeJSON(f.path(resultExt), result{Reason: ReasonNotTaken})
		}
		os.Remove(f.path(ext)) //nolint:errcheck
	}
	return open
}

func hasPromptFiles(dir string) bool {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false
	}
	return slices.ContainsFunc(entries, func(e os.DirEntry) bool {
		return strings.HasPrefix(strings.TrimPrefix(e.Name(), "."), filePrefix)
	})
}

// IsRecordFile reports whether name is a prompt's record, whose appearing and
// going is what a watcher of the session directory has to notice.
func IsRecordFile(name string) bool {
	id, ok := strings.CutPrefix(name, filePrefix)
	if !ok {
		return false
	}
	id, ok = strings.CutSuffix(id, recordExt)
	return ok && validPromptID.MatchString(id)
}

func recordIDs(dir string) []string {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var ids []string
	for _, entry := range entries {
		if IsRecordFile(entry.Name()) {
			ids = append(ids, strings.TrimSuffix(strings.TrimPrefix(entry.Name(), filePrefix), recordExt))
		}
	}
	return ids
}

// load reads a prompt whose waiter is alive, and removes one whose waiter is
// not.
func load(f files) (record, bool) {
	var rec record
	if !alive(f) {
		return rec, false
	}
	if readJSON(f.path(recordExt), &rec) != nil || rec.Prompt.ID != f.id {
		return rec, false
	}
	return rec, true
}

// alive reports whether a process holds the record. A dead one is removed.
func alive(f files) bool {
	file, err := os.Open(f.path(recordExt))
	if err != nil {
		return false
	}
	defer file.Close()
	// Shared, so that two readers cannot take each other for the waiter.
	if err := flock(file, syscall.LOCK_SH|syscall.LOCK_NB); err != nil {
		return errors.Is(err, syscall.EWOULDBLOCK)
	}
	// An answer not yet taken stays, to tell its sender that it never was.
	for _, ext := range []string{recordExt, takenExt} {
		os.Remove(f.path(ext)) //nolint:errcheck
	}
	return false
}

func flock(f *os.File, how int) error {
	for {
		if err := syscall.Flock(int(f.Fd()), how); !errors.Is(err, syscall.EINTR) {
			return err
		}
	}
}

// locked runs fn under the directory's prompt lock. It tries once even when ctx
// has already ended.
func locked(ctx context.Context, dir string, fn func() error) error {
	lock, err := os.OpenFile(filepath.Join(dir, lockName), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer lock.Close()
	for {
		err := flock(lock, syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return fn()
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return err
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("prompt lock: %w", ctx.Err())
		case <-time.After(lockPoll):
		}
	}
}

func exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func readJSON(path string, v any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, v)
}

// writeJSON puts v at path whole. The temporary name is one the watcher and
// readers ignore, and callers hold the lock.
func writeJSON(path string, v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	tmp := filepath.Join(filepath.Dir(path), "."+filepath.Base(path)+".tmp")
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp) //nolint:errcheck
		return err
	}
	return nil
}
