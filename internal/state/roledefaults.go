//go:build linux || darwin

package state

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// RoleDefaultsFile is the basename of the role-defaults store under the state root.
const RoleDefaultsFile = "role-defaults.json"

// RoleDefault is a persisted default model and reasoning effort for one
// agent+role pair, and when it last changed.
type RoleDefault struct {
	Model           string `json:"model"`
	ReasoningEffort string `json:"reasoning_effort"`
	UpdatedAt       string `json:"updated_at"`
}

func (d RoleDefault) isEmpty() bool {
	return strings.TrimSpace(d.Model) == "" && strings.TrimSpace(d.ReasoningEffort) == ""
}

// RoleDefaultsStore persists per-agent, per-role default model and reasoning
// effort overrides in a single JSON file under the state root, so a
// configured default survives a restart. It mirrors RepoColorStore's
// atomic-write + flock discipline so concurrent writers cannot clobber each
// other. It is deliberately agnostic of what "agent" and "role" strings mean
// — validating those is the caller's job.
type RoleDefaultsStore struct {
	path string
}

// NewRoleDefaultsStore returns a store backed by <root>/role-defaults.json.
func NewRoleDefaultsStore(root string) *RoleDefaultsStore {
	return &RoleDefaultsStore{path: filepath.Join(root, RoleDefaultsFile)}
}

// Load reads every persisted role default. A missing file is not an error —
// it returns an empty map so callers degrade to "no defaults configured".
func (s *RoleDefaultsStore) Load() (map[string]RoleDefault, error) {
	return s.loadFrom()
}

func (s *RoleDefaultsStore) loadFrom() (map[string]RoleDefault, error) {
	data, err := os.ReadFile(s.path)
	if err != nil {
		if os.IsNotExist(err) {
			return map[string]RoleDefault{}, nil
		}
		return nil, fmt.Errorf("read role defaults: %w", err)
	}
	var m map[string]RoleDefault
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("parse role defaults: %w", err)
	}
	if m == nil {
		m = map[string]RoleDefault{}
	}
	return m, nil
}

// Get returns the persisted default for agent+role and whether one is set.
func (s *RoleDefaultsStore) Get(agent, role string) (RoleDefault, bool, error) {
	m, err := s.Load()
	if err != nil {
		return RoleDefault{}, false, err
	}
	d, ok := m[roleDefaultsKey(agent, role)]
	return d, ok, nil
}

// Set records agent+role's default, stamping the change time. There is no
// implicit clear: a def with both fields empty is rejected rather than
// deleting a persisted entry — Settings is the only source of a default, so
// once configured, an agent+role's entry is replaced with a new concrete
// value or left untouched, never removed through this call. An empty agent
// or role is a no-op.
func (s *RoleDefaultsStore) Set(agent, role string, def RoleDefault) error {
	agent = strings.TrimSpace(agent)
	role = strings.TrimSpace(role)
	if agent == "" || role == "" {
		return nil
	}
	if def.isEmpty() {
		return fmt.Errorf("role default requires a model or reasoning effort")
	}
	return withStoreLock(s.path, 0o644, "role defaults", func() error {
		m, err := s.loadFrom()
		if err != nil {
			if !isJSONDecodeError(err) {
				return err
			}
			m = map[string]RoleDefault{}
		}
		def.Model = strings.TrimSpace(def.Model)
		def.ReasoningEffort = strings.TrimSpace(def.ReasoningEffort)
		def.UpdatedAt = NowColorStamp()
		m[roleDefaultsKey(agent, role)] = def
		return s.writeLocked(m)
	})
}

func roleDefaultsKey(agent, role string) string {
	return agent + ":" + role
}

func (s *RoleDefaultsStore) writeLocked(m map[string]RoleDefault) error {
	data, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return fmt.Errorf("marshal role defaults: %w", err)
	}
	data = append(data, '\n')
	return replaceFile(s.path, data, 0o644, "write temp role defaults", "rename role defaults")
}
