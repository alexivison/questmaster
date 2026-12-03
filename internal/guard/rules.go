package guard

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"
)

// The rule IDs a block names and guard.json turns off.
const (
	RuleForcePush          = "git-force-push"
	RuleHardReset          = "git-hard-reset"
	RuleBranchDelete       = "git-branch-delete"
	RuleRewriteDefault     = "git-rewrite-default"
	RuleMainWorktreeBranch = "git-main-worktree-branch"
	RuleDeleteOutside      = "delete-outside-worktree"
	RuleProcessKill        = "process-kill"
	RuleSecretRead         = "secret-read"
)

// RuleIDs lists every rule, in the order the docs give them.
var RuleIDs = []string{
	RuleForcePush, RuleHardReset, RuleBranchDelete, RuleRewriteDefault,
	RuleMainWorktreeBranch, RuleDeleteOutside, RuleProcessKill, RuleSecretRead,
}

// settingsFile is the override file under the state root.
const settingsFile = "guard.json"

// maxSettingsBytes bounds the read of guard.json.
const maxSettingsBytes = 64 << 10

// Rules says which rules are on. The zero value has every rule on.
type Rules struct {
	off map[string]bool
}

// On reports whether the rule is on.
func (r Rules) On(id string) bool { return !r.off[id] }

// Off returns Rules with the given rules turned off.
func Off(ids ...string) Rules {
	r := Rules{off: map[string]bool{}}
	for _, id := range ids {
		r.off[id] = true
	}
	return r
}

// settings is the shape of guard.json:
//
//	{"rules": {"process-kill": {"enabled": false}}}
//
// A missing file, rule or "enabled" key means the rule is on.
type settings struct {
	Rules map[string]struct {
		Enabled *bool `json:"enabled"`
	} `json:"rules"`
}

// LoadRules reads <root>/guard.json. A file that is missing, unreadable, too
// large or not valid JSON leaves every rule on.
func LoadRules(root string) Rules {
	if root == "" {
		return Rules{}
	}
	f, err := os.Open(filepath.Join(root, settingsFile))
	if err != nil {
		return Rules{}
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxSettingsBytes+1))
	if err != nil || len(data) > maxSettingsBytes {
		return Rules{}
	}
	var s settings
	if err := json.Unmarshal(data, &s); err != nil {
		return Rules{}
	}
	out := Rules{}
	for id, rule := range s.Rules {
		if rule.Enabled != nil && !*rule.Enabled {
			if out.off == nil {
				out.off = map[string]bool{}
			}
			out.off[id] = true
		}
	}
	return out
}
