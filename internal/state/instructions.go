//go:build linux || darwin

package state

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
	"sync"
	"syscall"
	"unicode/utf8"
)

// Instructions are the user's local guidance for the agents Questmaster launches. They
// stay on this machine, outside the repository, and join the system prompt of a
// master or worker launch. There are two scopes. General instructions apply in every
// project and have three audiences: shared (every role), master and worker (that role
// only). A project has one slot, for both roles: its file is the shared one. A launch
// carries the general shared slot, the general slot for its own role, then the
// project's slot. Files live under <state root>/instructions:
//
//	instructions/<audience>.md                       general instructions
//	instructions/<project key>/shared.md             that project's instructions
//	instructions/<project key>/project.json          the project ID, so the directory maps back
//	instructions/.lock, instructions/<project key>/.lock   the flock held while a directory changes
//
// <audience> is shared, master or worker; a project has only shared. The project key is ProjectStorageKey, so
// every worktree of a repo shares one set. The general master and worker slots start
// from the built-in default text (held by the agent package) when their file is
// missing, and a saved file replaces that default entirely, even when blank. Every
// other slot is empty when its file is missing. Reset removes the file. Project
// instructions used to be the project memory note, and MigrateMemory carries an old
// note over to the project's shared slot.
const (
	// InstructionsDir is the directory under the state root that holds the instructions.
	InstructionsDir = "instructions"
	// InstructionsMetaFile records which project ID a project directory belongs to.
	InstructionsMetaFile = "project.json"
	// InstructionsLimit caps one instructions file at 8 KiB (8192 bytes). Writes over
	// the cap are rejected, and a file grown past it by hand is skipped at launch.
	InstructionsLimit = 8 << 10

	// The three audiences an instructions file can be for.
	InstructionAudienceShared = "shared"
	InstructionAudienceMaster = "master"
	InstructionAudienceWorker = "worker"

	instructionsLockFile = ".lock"
)

var (
	// ErrInstructionsTooLarge marks instructions over InstructionsLimit.
	ErrInstructionsTooLarge = errors.New("instructions are too large")
	// ErrInstructionsInvalid marks instructions that are not UTF-8 text, or hold a
	// control character other than tab, line feed or carriage return.
	ErrInstructionsInvalid = errors.New("instructions are not plain text")
	// ErrInstructionsConflict marks a checked write whose base rev no longer matches the
	// file: someone else changed or created it since it was read.
	ErrInstructionsConflict = errors.New("instructions changed since they were read")
	// ErrInstructionsProjectSlot marks an audience other than shared asked of a project: a
	// project has one slot, for both roles.
	ErrInstructionsProjectSlot = errors.New("a project has one instructions slot, for both roles")
	// ErrInstructionAudience marks an audience other than shared, master or worker.
	ErrInstructionAudience = errors.New("instructions audience must be shared, master or worker")
)

// InstructionAudiences lists the audiences, in display and prompt order.
func InstructionAudiences() []string {
	return []string{InstructionAudienceShared, InstructionAudienceMaster, InstructionAudienceWorker}
}

// ParseInstructionAudience returns audience when it is shared, master or worker.
func ParseInstructionAudience(audience string) (string, error) {
	switch audience {
	case InstructionAudienceShared, InstructionAudienceMaster, InstructionAudienceWorker:
		return audience, nil
	}
	return "", fmt.Errorf("%w, got %q", ErrInstructionAudience, audience)
}

// ParseInstructionSlot validates a slot's audience and scope: an audience that is shared,
// master or worker, and for a project (projectID not "") the shared audience only.
func ParseInstructionSlot(audience, projectID string) (string, error) {
	audience, err := ParseInstructionAudience(audience)
	if err != nil {
		return "", err
	}
	if projectID != "" && audience != InstructionAudienceShared {
		return "", fmt.Errorf("%w; use the shared audience (got %q)", ErrInstructionsProjectSlot, audience)
	}
	return audience, nil
}

// DefaultedInstructionSlot reports whether a missing file in the scope means the
// built-in default text: only the general master and worker slots have one.
func DefaultedInstructionSlot(audience, projectID string) bool {
	return projectID == "" && audience != InstructionAudienceShared
}

// ValidateInstructions reports whether text can be stored and injected: it fits
// InstructionsLimit, is UTF-8, and holds no control characters except tab, line feed
// and carriage return. Codex passes the launch prompt as a TOML string, and the Go
// quoting it applies to other control characters is not valid TOML.
func ValidateInstructions(text string) error {
	if len(text) > InstructionsLimit {
		return instructionsTooLarge(len(text))
	}
	if !utf8.ValidString(text) {
		return fmt.Errorf("%w: the text must be UTF-8", ErrInstructionsInvalid)
	}
	for _, r := range text {
		if r == '\t' || r == '\n' || r == '\r' {
			continue
		}
		if r < 0x20 || r == 0x7f {
			return fmt.Errorf("%w: control character U+%04X is not allowed; use tabs and line breaks only", ErrInstructionsInvalid, r)
		}
	}
	return nil
}

func instructionsTooLarge(size int) error {
	return fmt.Errorf("%w: %d bytes; the limit is %d bytes (8 KiB)", ErrInstructionsTooLarge, size, InstructionsLimit)
}

// instructionsMeta is the metadata file in a project's instructions directory.
type instructionsMeta struct {
	ProjectID string `json:"project_id"`
}

// InstructionsStore reads and replaces instructions under a state root. A project
// ID of "" names the general scope in every method.
type InstructionsStore struct {
	root string
}

// NewInstructionsStore returns a store for the state root.
func NewInstructionsStore(root string) *InstructionsStore {
	return &InstructionsStore{root: root}
}

func (s *InstructionsStore) base() string {
	return filepath.Join(s.root, InstructionsDir)
}

// dir returns the directory that holds the scope's files: the instructions
// directory for general, the project's folder under it otherwise.
func (s *InstructionsStore) dir(projectID string) string {
	if projectID == "" {
		return s.base()
	}
	return filepath.Join(s.base(), ProjectStorageKey(projectID))
}

// Path returns the file that holds the audience's instructions in the scope.
func (s *InstructionsStore) Path(audience, projectID string) string {
	return filepath.Join(s.dir(projectID), audience+".md")
}

// Read returns the audience's instructions in the scope and whether a file exists. A file
// larger than the limit or not plain text is an error that names the file.
func (s *InstructionsStore) Read(audience, projectID string) (string, bool, error) {
	text, exists, _, err := s.ReadWithRev(audience, projectID)
	return text, exists, err
}

// ReadWithRev is Read plus the rev of the bytes it read, so the text and its rev
// cannot come from two different versions of the file. The rev is "" without a file.
func (s *InstructionsStore) ReadWithRev(audience, projectID string) (string, bool, string, error) {
	if _, err := ParseInstructionSlot(audience, projectID); err != nil {
		return "", false, "", err
	}
	path := s.Path(audience, projectID)
	data, exists, err := readInstructionsFile(path)
	if err != nil || !exists {
		return "", false, "", err
	}
	if len(data) > InstructionsLimit {
		return "", false, "", fmt.Errorf("%s: %w: larger than %d bytes", path, ErrInstructionsTooLarge, InstructionsLimit)
	}
	text := string(data)
	if err := ValidateInstructions(text); err != nil {
		return "", false, "", fmt.Errorf("%s: %w", path, err)
	}
	return text, true, InstructionsRevOf(data), nil
}

// readInstructionsFile reads at most one byte past the limit, which is enough to
// recognise an oversized file without reading all of it.
func readInstructionsFile(path string) ([]byte, bool, error) {
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, false, nil
		}
		return nil, false, fmt.Errorf("read instructions: %w", err)
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, InstructionsLimit+1))
	if err != nil {
		return nil, false, fmt.Errorf("read instructions: %w", err)
	}
	return data, true, nil
}

// InstructionsRevOf is the rev of a file's bytes: a short content hash. A missing
// file has the rev "", which no content hashes to.
func InstructionsRevOf(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:8])
}

// instructionsRevStamp identifies one version of a file cheaply: a rewrite changes the
// size, the modification time or, for the atomic rename Write uses, the inode.
type instructionsRevStamp struct {
	size  int64
	mtime int64
	inode uint64
	rev   string
}

const instructionsRevCacheMax = 512

var (
	instructionsRevMu    sync.Mutex
	instructionsRevCache = map[string]instructionsRevStamp{}
)

// Rev returns the rev of the audience's file in the scope, or "" when there is no
// file or it cannot be read. The snapshot calls it for every slot on each rebuild,
// so a file whose size, modification time and inode are unchanged keeps its cached
// rev instead of being read again.
func (s *InstructionsStore) Rev(audience, projectID string) string {
	if _, err := ParseInstructionSlot(audience, projectID); err != nil {
		return ""
	}
	path := s.Path(audience, projectID)
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		return ""
	}
	stamp := instructionsRevStamp{size: info.Size(), mtime: info.ModTime().UnixNano()}
	if st, ok := info.Sys().(*syscall.Stat_t); ok {
		stamp.inode = st.Ino
	}
	instructionsRevMu.Lock()
	cached, ok := instructionsRevCache[path]
	instructionsRevMu.Unlock()
	if ok && cached.size == stamp.size && cached.mtime == stamp.mtime && cached.inode == stamp.inode {
		return cached.rev
	}
	data, exists, err := readInstructionsFile(path)
	if err != nil || !exists {
		return ""
	}
	stamp.rev = InstructionsRevOf(data)
	instructionsRevMu.Lock()
	if len(instructionsRevCache) >= instructionsRevCacheMax {
		clear(instructionsRevCache)
	}
	instructionsRevCache[path] = stamp
	instructionsRevMu.Unlock()
	return stamp.rev
}

// Exists reports whether a file holds the audience's instructions in the scope. It does
// not read the file, so an unreadable or oversized file still counts.
func (s *InstructionsStore) Exists(audience, projectID string) bool {
	if _, err := ParseInstructionSlot(audience, projectID); err != nil {
		return false
	}
	info, err := os.Stat(s.Path(audience, projectID))
	return err == nil && info.Mode().IsRegular()
}

// Write replaces the audience's instructions in the scope. Text that fails
// ValidateInstructions is rejected before anything on disk changes. Blank text
// (after trimming) clears a slot, as Reset does, except in a slot that has a
// built-in default: there a blank file is stored, and replaces the default with nothing.
func (s *InstructionsStore) Write(audience, projectID, text string) error {
	_, err := s.write(audience, projectID, text, nil)
	return err
}

// WriteIfRev is Write for a caller that read the slot earlier: it replaces the slot
// only while the file's rev is still baseRev ("" meaning the file did not exist), and
// otherwise returns ErrInstructionsConflict with nothing changed. The check and the
// write happen under the directory lock, so another writer cannot slip in between.
// It returns the rev now on disk, "" when blank text cleared the slot.
func (s *InstructionsStore) WriteIfRev(audience, projectID, text, baseRev string) (string, error) {
	return s.write(audience, projectID, text, &baseRev)
}

func (s *InstructionsStore) write(audience, projectID, text string, baseRev *string) (string, error) {
	if _, err := ParseInstructionSlot(audience, projectID); err != nil {
		return "", err
	}
	if len(text) > InstructionsLimit {
		return "", instructionsTooLarge(len(text))
	}
	if !DefaultedInstructionSlot(audience, projectID) && strings.TrimSpace(text) == "" {
		return "", s.reset(audience, projectID, baseRev)
	}
	if err := ValidateInstructions(text); err != nil {
		return "", err
	}
	dir := s.dir(projectID)
	if err := EnsurePrivateStateRoot(s.base()); err != nil {
		return "", fmt.Errorf("create instructions directory: %w", err)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", fmt.Errorf("create instructions directory: %w", err)
	}
	err := withFileLock(filepath.Join(dir, instructionsLockFile), func() error {
		if err := s.checkRev(audience, projectID, baseRev); err != nil {
			return err
		}
		if projectID != "" {
			meta, err := json.MarshalIndent(instructionsMeta{ProjectID: projectID}, "", "  ")
			if err != nil {
				return fmt.Errorf("marshal instructions metadata: %w", err)
			}
			if err := writeFileAtomically(filepath.Join(dir, InstructionsMetaFile), append(meta, '\n')); err != nil {
				return err
			}
		}
		return writeFileAtomically(s.Path(audience, projectID), []byte(text))
	})
	if err != nil {
		return "", err
	}
	return InstructionsRevOf([]byte(text)), nil
}

// checkRev returns ErrInstructionsConflict when baseRev is set and differs from the
// rev of the file on disk. Callers hold the directory lock.
func (s *InstructionsStore) checkRev(audience, projectID string, baseRev *string) error {
	if baseRev == nil {
		return nil
	}
	current := ""
	data, exists, err := readInstructionsFile(s.Path(audience, projectID))
	if err != nil {
		return err
	}
	if exists {
		current = InstructionsRevOf(data)
	}
	if current != *baseRev {
		return fmt.Errorf("%w: reload them and save again", ErrInstructionsConflict)
	}
	return nil
}

// Reset removes the audience's file in the scope: a general master or worker slot
// returns to its default, and every other slot becomes empty. A missing file is not an error,
// and nothing is created for it.
func (s *InstructionsStore) Reset(audience, projectID string) error {
	return s.reset(audience, projectID, nil)
}

func (s *InstructionsStore) reset(audience, projectID string, baseRev *string) error {
	if _, err := ParseInstructionSlot(audience, projectID); err != nil {
		return err
	}
	dir := s.dir(projectID)
	if _, err := os.Stat(dir); err != nil {
		if os.IsNotExist(err) {
			// No directory means no file, whose rev is "".
			if baseRev != nil && *baseRev != "" {
				return fmt.Errorf("%w: reload them and save again", ErrInstructionsConflict)
			}
			return nil
		}
		return fmt.Errorf("reset instructions: %w", err)
	}
	return withFileLock(filepath.Join(dir, instructionsLockFile), func() error {
		if err := s.checkRev(audience, projectID, baseRev); err != nil {
			return err
		}
		if err := os.Remove(s.Path(audience, projectID)); err != nil && !os.IsNotExist(err) {
			return fmt.Errorf("reset instructions: %w", err)
		}
		return nil
	})
}

// writeFileAtomically replaces path with data through replaceFile, private to
// the user and with errors that name the file.
func writeFileAtomically(path string, data []byte) error {
	name := filepath.Base(path)
	return replaceFile(path, data, 0o600, "write temp "+name, "rename "+name)
}

// replaceFile replaces path with data through path+".tmp", without an fsync. The
// temporary name is fixed, so callers hold the file's lock. writing and renaming
// prefix the error of the step that failed; an empty one leaves the error bare.
func replaceFile(path string, data []byte, perm os.FileMode, writing, renaming string) error {
	step := func(prefix string, err error) error {
		if prefix == "" {
			return err
		}
		return fmt.Errorf("%s: %w", prefix, err)
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, perm); err != nil {
		return step(writing, err)
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp) //nolint:errcheck
		return step(renaming, err)
	}
	return nil
}
