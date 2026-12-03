package guard

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// A grant lets one worker run one blocked call once. The worker's block makes
// a pending grant; the worker's master (or the user) approves it; the worker's
// retry of the same call uses it up. Grants live in the worker's session
// directory, so deleting the session removes them. This is a guardrail against
// mistakes, not a security boundary: a worker runs as the same user and can
// read the file.
const (
	// PendingTTL is how long a blocked call stays waiting for approval.
	PendingTTL = time.Hour
	// ApprovedTTL is how long an approved grant can be used, from approval.
	ApprovedTTL = 10 * time.Minute

	maxGrants     = 32
	maxGrantsFile = 256 << 10
	grantsFile    = "guard-grants.json"
	grantsLock    = "guard-grants.lock"
)

// Grant is one blocked call and what became of it.
type Grant struct {
	ID         string     `json:"id"`
	Worker     string     `json:"worker"`
	Rule       string     `json:"rule"`
	Reason     string     `json:"reason"`
	Tool       string     `json:"tool"`
	Command    string     `json:"command"`
	Cwd        string     `json:"cwd"`
	CreatedAt  time.Time  `json:"created_at"`
	ApprovedAt *time.Time `json:"approved_at,omitempty"`
	ApprovedBy string     `json:"approved_by,omitempty"`
	ExpiresAt  time.Time  `json:"expires_at"`
}

// Approved reports whether the grant has been approved.
func (g Grant) Approved() bool { return g.ApprovedAt != nil }

type grantList struct {
	Grants []Grant `json:"grants"`
}

// Errors the grant commands report.
var (
	ErrNoGrant      = errors.New("no such grant (it may have expired or been used)")
	ErrGrantUsed    = errors.New("grant is already approved")
	ErrGrantPending = errors.New("grant is not approved")
)

// Grants is the grant store under one state root.
type Grants struct {
	Root string
	Now  func() time.Time
}

func (g *Grants) now() time.Time {
	if g.Now != nil {
		return g.Now()
	}
	return time.Now()
}

func (g *Grants) dir(worker string) string { return state.SessionStateDir(g.Root, worker) }

// key identifies a call: the worker, the tool, the directory and the
// normalised command.
func grantKey(worker, tool, cwd, command string) string {
	sum := sha256.Sum256([]byte(worker + "\x00" + tool + "\x00" + cwd + "\x00" + command))
	return hex.EncodeToString(sum[:])
}

func sameCall(g Grant, worker, tool, cwd, command string) bool {
	return g.Worker == worker && g.Tool == tool && g.Cwd == cwd && g.Command == command
}

// idFor derives a short ID from the call, lengthened if another grant of this
// worker already holds it.
func idFor(key string, grants []Grant, worker, tool, cwd, command string) string {
	for n := 6; n <= len(key); n += 2 {
		id := key[:n]
		clash := false
		for _, existing := range grants {
			if existing.ID == id && !sameCall(existing, worker, tool, cwd, command) {
				clash = true
			}
		}
		if !clash {
			return id
		}
	}
	return key
}

// Call is a blocked tool call.
type Call struct {
	Worker  string
	Tool    string
	Cwd     string
	Command string // normalised
	Rule    string
	Reason  string
}

// Outcome is what Decide did.
type Outcome int

const (
	// Blocked: no approved grant matched; Grant is the pending request.
	Blocked Outcome = iota
	// Used: an approved grant matched and is now used up.
	Used
)

// Decide looks for an approved grant for call and uses it up, or else records
// the call as a pending request (once: a retry of the same call finds it).
// created says a new pending request was written.
func (g *Grants) Decide(call Call) (outcome Outcome, grant Grant, created bool, err error) {
	err = g.update(call.Worker, func(list *[]Grant) error {
		now := g.now()
		for i, existing := range *list {
			if !sameCall(existing, call.Worker, call.Tool, call.Cwd, call.Command) {
				continue
			}
			if existing.Approved() {
				outcome, grant = Used, existing
				*list = append((*list)[:i:i], (*list)[i+1:]...)
				return nil
			}
			outcome, grant = Blocked, existing
			return nil
		}
		key := grantKey(call.Worker, call.Tool, call.Cwd, call.Command)
		grant = Grant{
			ID: idFor(key, *list, call.Worker, call.Tool, call.Cwd, call.Command), Worker: call.Worker,
			Rule: call.Rule, Reason: call.Reason, Tool: call.Tool, Command: call.Command, Cwd: call.Cwd,
			CreatedAt: now, ExpiresAt: now.Add(PendingTTL),
		}
		outcome, created = Blocked, true
		*list = append(*list, grant)
		if len(*list) > maxGrants {
			*list = (*list)[len(*list)-maxGrants:]
		}
		return nil
	})
	return outcome, grant, created, err
}

// Approve marks a pending grant approved by approver, for ApprovedTTL.
func (g *Grants) Approve(worker, id, approver string) (Grant, error) {
	var out Grant
	err := g.update(worker, func(list *[]Grant) error {
		for i := range *list {
			if (*list)[i].ID != id {
				continue
			}
			if (*list)[i].Approved() {
				return ErrGrantUsed
			}
			now := g.now()
			(*list)[i].ApprovedAt = &now
			(*list)[i].ApprovedBy = approver
			(*list)[i].ExpiresAt = now.Add(ApprovedTTL)
			out = (*list)[i]
			return nil
		}
		return ErrNoGrant
	})
	return out, err
}

// Deny drops a grant, pending or approved and not yet used.
func (g *Grants) Deny(worker, id string) (Grant, error) {
	var out Grant
	err := g.update(worker, func(list *[]Grant) error {
		for i := range *list {
			if (*list)[i].ID == id {
				out = (*list)[i]
				*list = append((*list)[:i:i], (*list)[i+1:]...)
				return nil
			}
		}
		return ErrNoGrant
	})
	return out, err
}

// List returns the worker's live grants.
func (g *Grants) List(worker string) ([]Grant, error) {
	var out []Grant
	err := g.update(worker, func(list *[]Grant) error {
		out = append(out, *list...)
		return nil
	})
	return out, err
}

// update runs fn on the worker's grants under a lock, after dropping the
// expired ones, and writes the result back when it changed.
func (g *Grants) update(worker string, fn func(*[]Grant) error) error {
	if !state.IsValidSessionID(worker) {
		return fmt.Errorf("invalid session ID %q", worker)
	}
	dir := g.dir(worker)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	lock, err := os.OpenFile(filepath.Join(dir, grantsLock), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN) //nolint:errcheck

	path := filepath.Join(dir, grantsFile)
	before := g.read(path)
	live := make([]Grant, 0, len(before))
	now := g.now()
	for _, grant := range before {
		if now.Before(grant.ExpiresAt) {
			live = append(live, grant)
		}
	}
	work := append([]Grant(nil), live...)
	ferr := fn(&work)
	if sameGrants(before, work) {
		return ferr
	}
	if err := writeGrants(path, work); err != nil {
		return err
	}
	return ferr
}

func sameGrants(a, b []Grant) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i].ID != b[i].ID || a[i].ApprovedAt != b[i].ApprovedAt || !a[i].ExpiresAt.Equal(b[i].ExpiresAt) {
			return false
		}
	}
	return true
}

// read loads the grants file; a missing, oversized or corrupt file is empty.
func (g *Grants) read(path string) []Grant {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxGrantsFile+1))
	if err != nil || len(data) > maxGrantsFile {
		return nil
	}
	var list grantList
	if json.Unmarshal(data, &list) != nil {
		return nil
	}
	return list.Grants
}

func writeGrants(path string, grants []Grant) error {
	data, err := json.MarshalIndent(grantList{Grants: grants}, "", "  ")
	if err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.tmp-%d", path, os.Getpid())
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := f.Write(append(data, '\n')); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
		return err
	}
	return nil
}

// NormalizeCommand trims a command and collapses runs of blanks outside
// quotes, so a retry that differs only in spacing still matches its grant.
func NormalizeCommand(s string) string {
	var b strings.Builder
	var quote byte
	space := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case quote != 0:
			b.WriteByte(c)
			if c == '\\' && quote == '"' && i+1 < len(s) {
				i++
				b.WriteByte(s[i])
			} else if c == quote {
				quote = 0
			}
		case c == '\\' && i+1 < len(s):
			space = false
			b.WriteByte(c)
			i++
			b.WriteByte(s[i])
		case c == '\'' || c == '"':
			space = false
			quote = c
			b.WriteByte(c)
		case c == ' ' || c == '\t':
			space = b.Len() > 0
		default:
			if space {
				b.WriteByte(' ')
				space = false
			}
			b.WriteByte(c)
		}
	}
	return strings.TrimRight(b.String(), " \t\r\n")
}
