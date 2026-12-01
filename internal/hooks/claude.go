package hooks

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// claudeEvents maps each Claude hook event we install to the action arg
// passed to `questmaster hook claude <action>`.
//
// SubagentStart and SubagentStop report a child agent's lifecycle.
var claudeEvents = []claudeEntry{
	{Event: "SessionStart", Action: "starting"},
	{Event: "PostCompact", Action: "compacted"},
	{Event: "UserPromptSubmit", Action: "working"},
	{Event: "PreToolUse", Action: "tool_start"},
	{Event: "PostToolUse", Action: "tool_end"},
	{Event: "PostToolUseFailure", Action: "tool_end"},
	{Event: "MessageDisplay", Action: "say", Async: true},
	{Event: "Stop", Action: "done"},
	{Event: "SubagentStart", Action: "subagent_start"},
	{Event: "SubagentStop", Action: "subagent_stop"},
	{Event: "Notification", Action: "blocked"},
	{Event: "SessionEnd", Action: "stopped"},
}

type claudeEntry struct {
	Event  string
	Action string
	Async  bool
}

// claudeScriptCommandPath is the literal command path written into each
// hook entry's `command` field. Tilde-prefixed so the entry is portable
// across users. Claude Code expands the tilde at hook-fire time.
const claudeScriptCommandPath = "~/.claude/hooks/questmaster-state.sh"

// claudeScriptCommandToken is the substring used to identify questmaster
// entries when merging or removing them. Independent of the leading
// path so it also matches legacy absolute-path entries written by
// earlier installer versions, which install then rewrites.
const claudeScriptCommandToken = "questmaster-state.sh"

// claudeHookTimeoutSec is the timeout written into each hook entry. The
// hook bounds itself well under it.
const claudeHookTimeoutSec = 5

// ClaudeInstaller manages the Claude Code hook surface. Writes the
// script to ~/.claude/hooks/questmaster-state.sh and merges hook entries
// into ~/.claude/settings.json — Claude Code does not load hooks from
// settings.local.json, so writing there is a no-op.
type ClaudeInstaller struct {
	// Home is the resolved Claude config directory (~/.claude or
	// $CLAUDE_CONFIG_DIR). Override only in tests.
	Home string
}

// NewClaudeInstaller resolves the Claude config directory. Pass an
// explicit home for tests; pass "" to honour $CLAUDE_CONFIG_DIR / $HOME.
func NewClaudeInstaller(home string) *ClaudeInstaller {
	if home == "" {
		home = os.Getenv("CLAUDE_CONFIG_DIR")
	}
	if home == "" {
		if h := os.Getenv("HOME"); h != "" {
			home = filepath.Join(h, ".claude")
		}
	}
	return &ClaudeInstaller{Home: home}
}

// Name implements Installer.
func (c *ClaudeInstaller) Name() string { return "claude" }

func (c *ClaudeInstaller) scriptPath() string {
	return filepath.Join(c.Home, "hooks", "questmaster-state.sh")
}

func (c *ClaudeInstaller) settingsPath() string {
	return filepath.Join(c.Home, "settings.json")
}

func (c *ClaudeInstaller) backupPath() string {
	return c.settingsPath() + ".questmaster.bak"
}

// Install implements Installer.
func (c *ClaudeInstaller) Install() error {
	return c.InstallWithOptions(InstallOptions{})
}

// InstallWithOptions installs Claude hooks with optional dry-run logging.
func (c *ClaudeInstaller) InstallWithOptions(opts InstallOptions) error {
	opts = opts.normalized()
	if c.Home == "" {
		return errors.New("claude home not resolved (set $CLAUDE_CONFIG_DIR or $HOME)")
	}
	if err := c.writeScriptWithOptions(opts); err != nil {
		return err
	}
	return c.mergeSettingsWithOptions(opts)
}

// Uninstall implements Installer. Removes questmaster hook entries from
// settings.json (identified by command path) and deletes the installed
// script. Other user-managed hooks are left alone.
func (c *ClaudeInstaller) Uninstall() error {
	if c.Home == "" {
		return errors.New("claude home not resolved")
	}
	if err := c.removeFromSettings(); err != nil {
		return err
	}
	scriptPath := c.scriptPath()
	if err := os.Remove(scriptPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove claude script: %w", err)
	}
	return nil
}

// Status implements Installer.
func (c *ClaudeInstaller) Status() Report {
	if c.Home == "" {
		return Report{Agent: "claude", Status: StatusNotInstalled, Detail: "home dir not resolved"}
	}
	scriptPath := c.scriptPath()
	scriptOK := false
	if data, err := os.ReadFile(scriptPath); err == nil {
		scriptOK = string(data) == RenderScript("claude")
	}
	settings, err := c.loadSettings()
	if err != nil {
		return Report{Agent: "claude", Status: StatusOutdated, Detail: fmt.Sprintf("settings unreadable: %v", err)}
	}
	hooks, _ := settings["hooks"].(map[string]interface{})
	present, current := 0, 0
	for _, e := range claudeEvents {
		arr, _ := hooks[e.Event].([]interface{})
		found, ok := claudeEntryState(arr, e)
		if found {
			present++
		}
		if ok {
			current++
		}
	}
	want := len(claudeEvents)
	switch {
	case !scriptOK && present == 0:
		return Report{Agent: "claude", Status: StatusNotInstalled}
	case scriptOK && current == want:
		return Report{Agent: "claude", Status: StatusCurrent}
	default:
		return Report{
			Agent:  "claude",
			Status: StatusOutdated,
			Detail: fmt.Sprintf("script_ok=%v current_entries=%d/%d", scriptOK, current, want),
		}
	}
}

func (c *ClaudeInstaller) writeScriptWithOptions(opts InstallOptions) error {
	body := []byte(RenderScript("claude"))
	if opts.DryRun {
		if existing, err := os.ReadFile(c.scriptPath()); err == nil && string(existing) == string(body) {
			return nil
		}
		logf(opts, "questmaster: dry-run: would write Claude hook script %s", c.scriptPath())
		return nil
	}
	dir := filepath.Join(c.Home, "hooks")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return fmt.Errorf("mkdir claude hooks: %w", err)
	}
	tmp := c.scriptPath() + ".tmp"
	if err := os.WriteFile(tmp, body, 0o755); err != nil {
		return fmt.Errorf("write claude script: %w", err)
	}
	if err := os.Chmod(tmp, 0o755); err != nil {
		return fmt.Errorf("chmod claude script: %w", err)
	}
	if err := os.Rename(tmp, c.scriptPath()); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("rename claude script: %w", err)
	}
	return nil
}

func (c *ClaudeInstaller) loadSettings() (map[string]interface{}, error) {
	data, err := os.ReadFile(c.settingsPath())
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return map[string]interface{}{}, nil
		}
		return nil, err
	}
	if len(data) == 0 {
		return map[string]interface{}{}, nil
	}
	var settings map[string]interface{}
	if err := json.Unmarshal(data, &settings); err != nil {
		return nil, fmt.Errorf("parse settings.json: %w", err)
	}
	if settings == nil {
		settings = map[string]interface{}{}
	}
	return settings, nil
}

func (c *ClaudeInstaller) mergeSettingsWithOptions(opts InstallOptions) error {
	settings, err := c.loadSettings()
	if err != nil {
		return err
	}
	if !c.mergeOurEntries(settings) {
		return nil
	}
	if err := c.backupIfNeededWithOptions(opts); err != nil {
		return err
	}
	updated, err := json.MarshalIndent(settings, "", "  ")
	if err != nil {
		return fmt.Errorf("encode settings: %w", err)
	}
	updated = append(updated, '\n')
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would write Claude settings %s", c.settingsPath())
		return nil
	}
	return atomicWrite(c.settingsPath(), updated)
}

func (c *ClaudeInstaller) backupIfNeededWithOptions(opts InstallOptions) error {
	src := c.settingsPath()
	if _, err := os.Stat(src); err != nil {
		// Nothing to back up.
		return nil
	}
	if _, err := os.Stat(c.backupPath()); err == nil {
		return nil
	}
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would back up Claude settings %s to %s", src, c.backupPath())
		return nil
	}
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	return os.WriteFile(c.backupPath(), data, 0o644)
}

// mergeOurEntries makes each event hold exactly the current questmaster
// entry: an event whose questmaster hooks are missing or stale loses them
// and gets a fresh entry block. Events already current and user-managed
// hooks are left as they are. It reports whether settings changed.
func (c *ClaudeInstaller) mergeOurEntries(settings map[string]interface{}) bool {
	changed := false
	hooks, _ := settings["hooks"].(map[string]interface{})
	if hooks == nil {
		hooks = map[string]interface{}{}
		settings["hooks"] = hooks
		changed = true
	}
	for _, e := range claudeEvents {
		existing, _ := hooks[e.Event].([]interface{})
		if _, current := claudeEntryState(existing, e); current {
			continue
		}
		hooks[e.Event] = append(dropQuestmasterEntries(existing), c.buildEntry(e))
		changed = true
	}
	return changed
}

// removeFromSettings drops only questmaster inner hooks (matched by
// command path containing questmaster-state.sh). Entries whose inner
// hooks array becomes empty are dropped; empty event arrays and an
// empty `hooks` map are pruned.
func (c *ClaudeInstaller) removeFromSettings() error {
	data, err := os.ReadFile(c.settingsPath())
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return err
	}
	var settings map[string]interface{}
	if err := json.Unmarshal(data, &settings); err != nil {
		return fmt.Errorf("parse settings.json: %w", err)
	}
	hooks, _ := settings["hooks"].(map[string]interface{})
	if hooks == nil {
		return nil
	}
	for ev, raw := range hooks {
		arr, ok := raw.([]interface{})
		if !ok {
			continue
		}
		filtered := dropQuestmasterEntries(arr)
		if len(filtered) == 0 {
			delete(hooks, ev)
		} else {
			hooks[ev] = filtered
		}
	}
	if len(hooks) == 0 {
		delete(settings, "hooks")
	}
	updated, err := json.MarshalIndent(settings, "", "  ")
	if err != nil {
		return err
	}
	updated = append(updated, '\n')
	return atomicWrite(c.settingsPath(), updated)
}

// buildEntry returns a new no-matcher entry block for this event/action,
// sitting alongside any user-managed matcher-scoped blocks already in place.
func (c *ClaudeInstaller) buildEntry(e claudeEntry) map[string]interface{} {
	inner := map[string]interface{}{
		"type":    "command",
		"command": claudeCommand(e),
		"timeout": claudeHookTimeoutSec,
	}
	if e.Async {
		inner["async"] = true
	}
	return map[string]interface{}{
		"hooks": []interface{}{
			inner,
		},
	}
}

func claudeCommand(e claudeEntry) string {
	return claudeScriptCommandPath + " " + e.Action
}

// claudeEntryState reports whether arr, one event's hook entries, holds any
// questmaster hook, and whether it holds exactly the one buildEntry writes:
// the same command path, timeout and async flag. Any other questmaster hook
// there, a legacy absolute path or a duplicate included, makes it stale.
func claudeEntryState(arr []interface{}, e claudeEntry) (present, current bool) {
	var ours []map[string]interface{}
	for _, item := range arr {
		obj, ok := item.(map[string]interface{})
		if !ok {
			continue
		}
		innerHooks, _ := obj["hooks"].([]interface{})
		for _, ih := range innerHooks {
			hook, ok := ih.(map[string]interface{})
			if !ok {
				continue
			}
			if cmd, _ := hook["command"].(string); strings.Contains(cmd, claudeScriptCommandToken) {
				ours = append(ours, hook)
			}
		}
	}
	if len(ours) != 1 {
		return len(ours) > 0, false
	}
	hook := ours[0]
	typ, _ := hook["type"].(string)
	cmd, _ := hook["command"].(string)
	async, _ := hook["async"].(bool)
	return true, typ == "command" && cmd == claudeCommand(e) &&
		numericEqual(hook["timeout"], claudeHookTimeoutSec) && async == e.Async
}

// dropQuestmasterEntries returns arr with questmaster inner hooks removed. An
// entry whose inner-hooks array becomes empty is dropped entirely;
// entries with surviving non-questmaster inner hooks are kept with their
// `matcher` field intact.
func dropQuestmasterEntries(arr []interface{}) []interface{} {
	out := make([]interface{}, 0, len(arr))
	for _, item := range arr {
		obj, ok := item.(map[string]interface{})
		if !ok {
			out = append(out, item)
			continue
		}
		innerHooks, ok := obj["hooks"].([]interface{})
		if !ok {
			out = append(out, item)
			continue
		}
		kept := make([]interface{}, 0, len(innerHooks))
		for _, ih := range innerHooks {
			ihObj, ok := ih.(map[string]interface{})
			if !ok {
				kept = append(kept, ih)
				continue
			}
			cmd, _ := ihObj["command"].(string)
			if strings.Contains(cmd, claudeScriptCommandToken) {
				continue
			}
			kept = append(kept, ih)
		}
		if len(kept) == 0 {
			continue
		}
		obj["hooks"] = kept
		out = append(out, obj)
	}
	return out
}

// dropTaggedEntries keeps entries whose `_questmaster` tag does not equal
// AssetTag. Still used by the Codex installer (which retains the tag
// based identification model). The Claude installer no longer uses it.
func dropTaggedEntries(arr []interface{}) []interface{} {
	out := make([]interface{}, 0, len(arr))
	for _, item := range arr {
		obj, ok := item.(map[string]interface{})
		if !ok {
			out = append(out, item)
			continue
		}
		if tag, _ := obj["_questmaster"].(string); tag == AssetTag {
			continue
		}
		out = append(out, item)
	}
	return out
}

// atomicWrite writes bytes via a tmp file + rename in the same dir as
// the target.
func atomicWrite(path string, data []byte) error {
	return atomicWriteMode(path, data, 0o644)
}

// atomicWriteMode is atomicWrite with the file's permission bits set. The temp
// name is unique to this writer, so concurrent launches never share one file.
func atomicWriteMode(path string, data []byte, perm fs.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.tmp-%d-%d", path, os.Getpid(), time.Now().UnixNano())
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, perm)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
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
