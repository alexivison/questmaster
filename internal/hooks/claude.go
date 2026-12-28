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
	{Event: "PreCompact", Action: "compacting"},
	{Event: "PostCompact", Action: "compacted"},
	{Event: "UserPromptSubmit", Action: "working"},
	{Event: "PreToolUse", Action: "tool_start"},
	{Event: "PostToolUse", Action: "tool_end"},
	{Event: "PostToolUseFailure", Action: "tool_end"},
	{Event: "MessageDisplay", Action: "say", Async: true},
	{Event: "Stop", Action: "done"},
	{Event: "StopFailure", Action: "failed"},
	{Event: "Interrupt", Action: "interrupted", Since: claudeInterruptSince},
	{Event: "SubagentStart", Action: "subagent_start"},
	{Event: "SubagentStop", Action: "subagent_stop"},
	{Event: "Notification", Action: "blocked"},
	{Event: "SessionEnd", Action: "stopped"},
}

type claudeEntry struct {
	Event  string
	Action string
	Async  bool
	// Since is the first Claude version that knows the event, set only where an
	// older one is still in use. Claude opens a "Settings Warning" dialog at every
	// interactive start for an event name it does not know, so the entry is written
	// only for a version that has it (claudeEntrySupport).
	Since claudeVersion
}

// claudeInterruptSince is checked against 2.1.334, which opens the dialog.
var claudeInterruptSince = claudeVersion{2, 1, 335}

// claudeScriptCommandPath is the literal command path written into each
// hook entry's `command` field. Tilde-prefixed so the entry is portable
// across users. Claude Code expands the tilde at hook-fire time.
const claudeScriptCommandPath = "~/.claude/hooks/questmaster-state.sh"

// claudeScriptCommandToken is the substring used to identify questmaster
// entries when merging or removing them. Independent of the leading
// path so it also matches legacy absolute-path entries written by
// earlier installer versions, which install then rewrites.
const claudeScriptCommandToken = "questmaster-state.sh"

// The worker guard is a second PreToolUse block next to the state hook's: its
// own script, scoped by matcher to the tools it checks. The token identifies it
// the way claudeScriptCommandToken identifies the state hook.
const (
	claudeGuardScriptName  = "questmaster-guard.sh"
	claudeGuardCommandPath = "~/.claude/hooks/" + claudeGuardScriptName
	claudeGuardToken       = claudeGuardScriptName
	claudeGuardMatcher     = "Bash|Read|Grep"
)

// claudeHookTimeoutSec is the timeout written into each hook entry. The
// hook bounds itself well under it.
const claudeHookTimeoutSec = 5

// The prompt hook offers a master's blocking prompt to the app. It runs as long
// as the dialog it is for is open, so its timeout is a day: past that the
// prompt is answered in the terminal only.
const (
	claudePromptScriptName  = "questmaster-prompt.sh"
	claudePromptCommandPath = "~/.claude/hooks/" + claudePromptScriptName
	claudePromptMatcher     = "AskUserQuestion|ExitPlanMode"
	claudePromptTimeoutSec  = 24 * 60 * 60
)

// claudeBlock is a hook with a script of its own, in a matcher-scoped block of
// one event next to the state hook's. The script's name identifies it.
type claudeBlock struct {
	Event, Matcher, Script, Command string
	TimeoutSec                      int
}

var claudeBlocks = []claudeBlock{
	{Event: "PreToolUse", Matcher: claudeGuardMatcher, Script: claudeGuardScriptName, Command: claudeGuardCommandPath, TimeoutSec: claudeHookTimeoutSec},
	{Event: "PermissionRequest", Matcher: claudePromptMatcher, Script: claudePromptScriptName, Command: claudePromptCommandPath, TimeoutSec: claudePromptTimeoutSec},
}

// ClaudeInstaller manages the Claude Code hook surface. Writes the
// scripts to ~/.claude/hooks (questmaster-state.sh, questmaster-guard.sh and
// questmaster-prompt.sh) and
// merges hook entries into ~/.claude/settings.json — Claude Code does not load hooks from
// settings.local.json, so writing there is a no-op.
type ClaudeInstaller struct {
	// Home is the resolved Claude config directory (~/.claude or
	// $CLAUDE_CONFIG_DIR). Override only in tests.
	Home string
	// Version returns the output of "claude --version" for the Claude that
	// Questmaster launches, or "" when it is unknown. Nil is unknown.
	Version func() string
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

func (c *ClaudeInstaller) guardScriptPath() string {
	return filepath.Join(c.Home, "hooks", claudeGuardScriptName)
}

func (c *ClaudeInstaller) promptScriptPath() string {
	return filepath.Join(c.Home, "hooks", claudePromptScriptName)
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
	for _, path := range []string{c.scriptPath(), c.guardScriptPath(), c.promptScriptPath()} {
		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("remove claude script: %w", err)
		}
	}
	return nil
}

// Status implements Installer.
func (c *ClaudeInstaller) Status() Report {
	if c.Home == "" {
		return Report{Agent: "claude", Status: StatusNotInstalled, Detail: "home dir not resolved"}
	}
	scriptOK := fileHasBody(c.scriptPath(), RenderScript("claude")) &&
		fileHasBody(c.guardScriptPath(), RenderGuardScript("claude")) &&
		fileHasBody(c.promptScriptPath(), RenderPromptScript("claude"))
	settings, err := c.loadSettings()
	if err != nil {
		return Report{Agent: "claude", Status: StatusOutdated, Detail: fmt.Sprintf("settings unreadable: %v", err)}
	}
	hooks, _ := settings["hooks"].(map[string]interface{})
	present, current, want := 0, 0, len(claudeBlocks)
	version := c.version()
	for _, e := range claudeEvents {
		arr, _ := hooks[e.Event].([]interface{})
		found, ok := claudeEntryState(arr, e)
		switch e.support(version) {
		case claudeEventUnknown:
			continue // present or not, install leaves it as it is
		case claudeEventUnsupported:
			ok = !found
		}
		want++
		if found {
			present++
		}
		if ok {
			current++
		}
	}
	for _, b := range claudeBlocks {
		arr, _ := hooks[b.Event].([]interface{})
		if found, ok := claudeBlockState(arr, b); found {
			present++
			if ok {
				current++
			}
		}
	}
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
	for _, script := range []struct{ path, body string }{
		{c.scriptPath(), RenderScript("claude")},
		{c.guardScriptPath(), RenderGuardScript("claude")},
		{c.promptScriptPath(), RenderPromptScript("claude")},
	} {
		if err := writeHookScript(opts, "Claude", script.path, script.body); err != nil {
			return err
		}
	}
	return nil
}

// writeHookScript installs one executable hook script for the named harness.
func writeHookScript(opts InstallOptions, harness, path, body string) error {
	agent := strings.ToLower(harness)
	if opts.DryRun {
		if !fileHasBody(path, body) {
			logf(opts, "questmaster: dry-run: would write %s hook script %s", harness, path)
		}
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return fmt.Errorf("mkdir %s hooks: %w", agent, err)
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(body), 0o755); err != nil {
		return fmt.Errorf("write %s script: %w", agent, err)
	}
	if err := os.Chmod(tmp, 0o755); err != nil {
		return fmt.Errorf("chmod %s script: %w", agent, err)
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("rename %s script: %w", agent, err)
	}
	return nil
}

func fileHasBody(path, body string) bool {
	data, err := os.ReadFile(path)
	return err == nil && string(data) == body
}

// backupIfNeeded copies src to backup once, before the first change to it. what
// names src in the dry-run log.
func backupIfNeeded(opts InstallOptions, what, src, backup string) error {
	if _, err := os.Stat(src); err != nil {
		// Nothing to back up.
		return nil
	}
	if _, err := os.Stat(backup); err == nil {
		return nil
	}
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would back up %s %s to %s", what, src, backup)
		return nil
	}
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	return os.WriteFile(backup, data, 0o644)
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
	if err := backupIfNeeded(opts, "Claude settings", c.settingsPath(), c.backupPath()); err != nil {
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

// mergeOurEntries makes each event hold exactly the current questmaster
// entry: an event whose questmaster hooks are missing or stale loses them
// and gets a fresh entry block. Events already current and user-managed
// hooks are left as they are. An event the installed Claude does not know loses the
// questmaster entry, and one it may not know (an unread version) is left alone. It
// reports whether settings changed.
func (c *ClaudeInstaller) mergeOurEntries(settings map[string]interface{}) bool {
	changed := false
	hooks, _ := settings["hooks"].(map[string]interface{})
	if hooks == nil {
		hooks = map[string]interface{}{}
		settings["hooks"] = hooks
		changed = true
	}
	version := c.version()
	for _, e := range claudeEvents {
		existing, _ := hooks[e.Event].([]interface{})
		present, current := claudeEntryState(existing, e)
		switch e.support(version) {
		case claudeEventUnknown:
			continue
		case claudeEventUnsupported:
			if !present {
				continue
			}
			if kept := dropEntries(existing, claudeScriptCommandToken); len(kept) > 0 {
				hooks[e.Event] = kept
			} else {
				delete(hooks, e.Event)
			}
			changed = true
			continue
		}
		if current {
			continue
		}
		hooks[e.Event] = append(dropEntries(existing, claudeScriptCommandToken), c.buildEntry(e))
		changed = true
	}
	for _, b := range claudeBlocks {
		arr, _ := hooks[b.Event].([]interface{})
		if _, current := claudeBlockState(arr, b); !current {
			hooks[b.Event] = append(dropEntries(arr, b.Script), buildBlockEntry(b))
			changed = true
		}
	}
	return changed
}

// removeFromSettings drops only questmaster inner hooks (matched by
// command path containing one of its script names). Entries whose inner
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
		filtered := dropEntries(arr, claudeScriptCommandToken, claudeGuardScriptName, claudePromptScriptName)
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

// buildBlockEntry returns a block's hook entry: synchronous, since what it
// prints decides the call.
func buildBlockEntry(b claudeBlock) map[string]interface{} {
	return map[string]interface{}{
		"matcher": b.Matcher,
		"hooks": []interface{}{
			map[string]interface{}{
				"type":    "command",
				"command": b.Command,
				"timeout": b.TimeoutSec,
			},
		},
	}
}

func claudeCommand(e claudeEntry) string {
	return claudeScriptCommandPath + " " + e.Action
}

// claudeHook is one inner hook with the entry block that holds it.
type claudeHook struct {
	block, hook map[string]interface{}
}

// hooksNamed returns the inner hooks of arr whose command contains token.
func hooksNamed(arr []interface{}, token string) []claudeHook {
	var out []claudeHook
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
			if cmd, _ := hook["command"].(string); strings.Contains(cmd, token) {
				out = append(out, claudeHook{block: obj, hook: hook})
			}
		}
	}
	return out
}

// claudeEntryState reports whether arr, one event's hook entries, holds any
// questmaster state hook, and whether it holds exactly the one buildEntry
// writes: the same command path, timeout and async flag. Any other questmaster
// hook there, a legacy absolute path or a duplicate included, makes it stale.
func claudeEntryState(arr []interface{}, e claudeEntry) (present, current bool) {
	ours := hooksNamed(arr, claudeScriptCommandToken)
	if len(ours) != 1 {
		return len(ours) > 0, false
	}
	hook := ours[0].hook
	typ, _ := hook["type"].(string)
	cmd, _ := hook["command"].(string)
	async, _ := hook["async"].(bool)
	return true, typ == "command" && cmd == claudeCommand(e) &&
		numericEqual(hook["timeout"], claudeHookTimeoutSec) && async == e.Async
}

// claudeBlockState is claudeEntryState for a block's hook in its event's
// entries: exactly one, with the current matcher, command and timeout, and
// synchronous.
func claudeBlockState(arr []interface{}, b claudeBlock) (present, current bool) {
	ours := hooksNamed(arr, b.Script)
	if len(ours) != 1 {
		return len(ours) > 0, false
	}
	block, hook := ours[0].block, ours[0].hook
	matcher, _ := block["matcher"].(string)
	typ, _ := hook["type"].(string)
	cmd, _ := hook["command"].(string)
	async, _ := hook["async"].(bool)
	return true, matcher == b.Matcher && typ == "command" && cmd == b.Command &&
		numericEqual(hook["timeout"], b.TimeoutSec) && !async
}

// dropEntries returns arr with the inner hooks whose command contains any of
// tokens removed. An entry whose inner-hooks array becomes empty is dropped
// entirely; entries with surviving inner hooks are kept with their `matcher`
// field intact.
func dropEntries(arr []interface{}, tokens ...string) []interface{} {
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
			if containsAny(cmd, tokens) {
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

func containsAny(s string, tokens []string) bool {
	for _, t := range tokens {
		if strings.Contains(s, t) {
			return true
		}
	}
	return false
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
