package hooks

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
)

var codexEvents = []codexEntry{
	{Event: "SessionStart", HookKey: "session_start", Action: "starting"},
	{Event: "PreCompact", HookKey: "pre_compact", Action: "compacting"},
	{Event: "PostCompact", HookKey: "post_compact", Action: "compacted"},
	{Event: "UserPromptSubmit", HookKey: "user_prompt_submit", Action: "working"},
	{Event: "PreToolUse", HookKey: "pre_tool_use", Action: "tool_start", Guard: true},
	{Event: "PostToolUse", HookKey: "post_tool_use", Action: "tool_end"},
	{Event: "Stop", HookKey: "stop", Action: "done"},
	{Event: "Interrupt", HookKey: "interrupt", Action: "interrupted"},
	{Event: "SubagentStart", HookKey: "subagent_start", Action: "subagent_start"},
	{Event: "SubagentStop", HookKey: "subagent_stop", Action: "subagent_stop"},
	{Event: "PermissionRequest", HookKey: "permission_request", Action: "permission"},
}

type codexEntry struct {
	Event   string
	HookKey string
	Action  string
	// Guard adds the worker guard as a second handler in the event's group.
	// Codex trusts each handler by its own hash and position, so the guard's
	// handler has the hash of the single-handler shape the state hook has.
	Guard bool
}

const (
	codexHookTimeoutSec = 5
	codexTrustBegin     = "# BEGIN questmaster codex hook trust"
	codexTrustEnd       = "# END questmaster codex hook trust"
)

// CodexInstaller manages the Codex hook surface. Writes the scripts to
// ~/.codex/hooks/questmaster-state.sh and questmaster-guard.sh, merges tagged entries into
// ~/.codex/hooks.json, and records Codex's required trusted_hash state in
// ~/.codex/config.toml.
type CodexInstaller struct {
	Home string
}

// NewCodexInstaller resolves $CODEX_HOME / $HOME. Pass an explicit home
// for tests; pass "" to honour $CODEX_HOME / $HOME.
func NewCodexInstaller(home string) *CodexInstaller {
	if home == "" {
		home = os.Getenv("CODEX_HOME")
	}
	if home == "" {
		if h := os.Getenv("HOME"); h != "" {
			home = filepath.Join(h, ".codex")
		}
	}
	return &CodexInstaller{Home: home}
}

// Name implements Installer.
func (c *CodexInstaller) Name() string { return "codex" }

func (c *CodexInstaller) scriptPath() string {
	return filepath.Join(c.Home, "hooks", "questmaster-state.sh")
}

func (c *CodexInstaller) guardScriptPath() string {
	return filepath.Join(c.Home, "hooks", claudeGuardScriptName)
}

func (c *CodexInstaller) hooksPath() string {
	return filepath.Join(c.Home, "hooks.json")
}

func (c *CodexInstaller) backupPath() string {
	return c.hooksPath() + ".questmaster.bak"
}

// Install implements Installer.
func (c *CodexInstaller) Install() error {
	return c.InstallWithOptions(InstallOptions{})
}

// InstallWithOptions installs Codex hooks with optional dry-run logging.
func (c *CodexInstaller) InstallWithOptions(opts InstallOptions) error {
	opts = opts.normalized()
	if c.Home == "" {
		return fmt.Errorf("codex home not resolved (set $CODEX_HOME or $HOME)")
	}
	if err := writeHookScript(opts, "Codex", c.scriptPath(), RenderScript("codex")); err != nil {
		return err
	}
	if err := writeHookScript(opts, "Codex", c.guardScriptPath(), RenderGuardScript("codex")); err != nil {
		return err
	}
	if err := c.mergeHooksWithOptions(opts); err != nil {
		return err
	}
	return c.mergeTrustStateWithOptions(opts)
}

// Uninstall implements Installer. Removes tagged entries from hooks.json,
// removes questmaster's managed trust block from config.toml, and deletes the
// installed script. Untagged user hooks and config keys are left alone.
func (c *CodexInstaller) Uninstall() error {
	if c.Home == "" {
		return fmt.Errorf("codex home not resolved")
	}
	if err := c.removeFromHooks(); err != nil {
		return err
	}
	if err := c.removeTrustState(); err != nil {
		return err
	}
	for _, path := range []string{c.scriptPath(), c.guardScriptPath()} {
		if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
			return fmt.Errorf("remove codex script: %w", err)
		}
	}
	return nil
}

// Status implements Installer.
func (c *CodexInstaller) Status() Report {
	if c.Home == "" {
		return Report{Agent: "codex", Status: StatusNotInstalled, Detail: "home dir not resolved"}
	}
	doc, err := c.loadHooks()
	if err != nil {
		return Report{Agent: "codex", Status: StatusOutdated, Detail: fmt.Sprintf("hooks.json unreadable: %v", err)}
	}
	entries := c.taggedEntries(doc)
	tagged := len(entries)

	stateBody, stateErr := os.ReadFile(c.scriptPath())
	guardBody, guardErr := os.ReadFile(c.guardScriptPath())
	scriptExists := stateErr == nil || guardErr == nil
	if !scriptExists && tagged == 0 {
		return Report{Agent: "codex", Status: StatusNotInstalled}
	}

	scriptDiffers := (stateErr == nil && string(stateBody) != RenderScript("codex")) ||
		(guardErr == nil && string(guardBody) != RenderGuardScript("codex"))
	scriptOK := stateErr == nil && guardErr == nil && !scriptDiffers
	entriesOK := c.codexHooksCurrent(doc)
	hooksFeatureOK := c.hooksFeatureEnabled()
	trustOK, trustModified, trustDetail := c.trustStateCurrent()
	switch {
	case scriptDiffers:
		return Report{Agent: "codex", Status: StatusModified, Detail: "script body differs from rendered hook"}
	case scriptOK && entriesOK && hooksFeatureOK && trustOK:
		return Report{Agent: "codex", Status: StatusCurrent}
	case entriesOK && !trustOK && trustModified:
		return Report{Agent: "codex", Status: StatusModified, Detail: trustDetail}
	case entriesOK && !trustOK:
		return Report{Agent: "codex", Status: StatusUntrusted, Detail: trustDetail}
	default:
		return Report{
			Agent:  "codex",
			Status: StatusOutdated,
			Detail: fmt.Sprintf("script_ok=%v tagged_entries=%d/%d entries_ok=%v hooks_feature=%v trust_ok=%v", scriptOK, tagged, len(codexEvents), entriesOK, hooksFeatureOK, trustOK),
		}
	}
}

func (c *CodexInstaller) loadHooks() (map[string]interface{}, error) {
	data, err := os.ReadFile(c.hooksPath())
	if err != nil {
		if os.IsNotExist(err) {
			return map[string]interface{}{
				"hooks": map[string]interface{}{},
			}, nil
		}
		return nil, err
	}
	if len(data) == 0 {
		return map[string]interface{}{
			"hooks": map[string]interface{}{},
		}, nil
	}
	var doc map[string]interface{}
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, fmt.Errorf("parse hooks.json: %w", err)
	}
	if doc == nil {
		doc = map[string]interface{}{}
	}
	rawHooks, ok := doc["hooks"]
	if !ok || rawHooks == nil {
		doc["hooks"] = map[string]interface{}{}
		return doc, nil
	}
	switch rawHooks.(type) {
	case map[string]interface{}:
	case []interface{}:
		// Migrate the invalid legacy array shape to Codex v0.130's event map.
		doc["hooks"] = map[string]interface{}{}
	default:
		return nil, fmt.Errorf("hooks.json hooks must be an object")
	}
	return doc, nil
}

func (c *CodexInstaller) mergeHooksWithOptions(opts InstallOptions) error {
	doc, err := c.loadHooks()
	if err != nil {
		return err
	}
	if c.codexHooksCurrent(doc) {
		return nil
	}
	if err := backupIfNeeded(opts, "Codex hooks", c.hooksPath(), c.backupPath()); err != nil {
		return err
	}
	hooks, _ := doc["hooks"].(map[string]interface{})
	if hooks == nil {
		hooks = map[string]interface{}{}
		doc["hooks"] = hooks
	}
	for _, event := range codexEvents {
		existing, _ := hooks[event.Event].([]interface{})
		filtered := dropTaggedEntries(existing)
		filtered = append(filtered, c.buildEntry(event))
		hooks[event.Event] = filtered
	}
	return c.writeHooksWithOptions(doc, opts)
}

// dropTaggedEntries keeps entries whose `_questmaster` tag does not equal
// AssetTag, which is how the Codex installer knows its own.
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

func (c *CodexInstaller) removeFromHooks() error {
	data, err := os.ReadFile(c.hooksPath())
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	var doc map[string]interface{}
	if err := json.Unmarshal(data, &doc); err != nil {
		return fmt.Errorf("parse hooks.json: %w", err)
	}
	hooks, ok := doc["hooks"].(map[string]interface{})
	if !ok {
		return nil
	}
	for event, raw := range hooks {
		arr, ok := raw.([]interface{})
		if !ok {
			continue
		}
		filtered := dropTaggedEntries(arr)
		if len(filtered) == 0 {
			delete(hooks, event)
		} else {
			hooks[event] = filtered
		}
	}
	if len(hooks) == 0 {
		delete(doc, "hooks")
	}
	return c.writeHooks(doc)
}

func (c *CodexInstaller) writeHooks(doc map[string]interface{}) error {
	return c.writeHooksWithOptions(doc, InstallOptions{})
}

func (c *CodexInstaller) writeHooksWithOptions(doc map[string]interface{}, opts InstallOptions) error {
	updated, err := json.MarshalIndent(doc, "", "  ")
	if err != nil {
		return fmt.Errorf("encode hooks.json: %w", err)
	}
	updated = append(updated, '\n')
	if existing, err := os.ReadFile(c.hooksPath()); err == nil && string(existing) == string(updated) {
		return nil
	}
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would write Codex hooks %s", c.hooksPath())
		return nil
	}
	return atomicWrite(c.hooksPath(), updated)
}

func (c *CodexInstaller) buildEntry(e codexEntry) map[string]interface{} {
	handlers := []interface{}{}
	for _, command := range c.handlerCommands(e) {
		handlers = append(handlers, map[string]interface{}{
			"type":    "command",
			"command": command,
			"timeout": float64(codexHookTimeoutSec),
		})
	}
	return map[string]interface{}{
		"_questmaster": AssetTag,
		"hooks":        handlers,
	}
}

// handlerCommands are the commands of the handlers in e's group, in order: the
// state hook, then the guard where the event has one.
func (c *CodexInstaller) handlerCommands(e codexEntry) []string {
	commands := []string{c.commandString(e)}
	if e.Guard {
		commands = append(commands, c.guardCommandString())
	}
	return commands
}

func (c *CodexInstaller) taggedEntries(doc map[string]interface{}) []map[string]interface{} {
	hooks, _ := doc["hooks"].(map[string]interface{})
	out := make([]map[string]interface{}, 0, len(codexEvents))
	for _, raw := range hooks {
		arr, ok := raw.([]interface{})
		if !ok {
			continue
		}
		for _, rawEntry := range arr {
			obj, ok := rawEntry.(map[string]interface{})
			if !ok {
				continue
			}
			if tag, _ := obj["_questmaster"].(string); tag == AssetTag {
				out = append(out, obj)
			}
		}
	}
	return out
}

func (c *CodexInstaller) codexHooksCurrent(doc map[string]interface{}) bool {
	if len(c.taggedEntries(doc)) != len(codexEvents) {
		return false
	}
	hooks, _ := doc["hooks"].(map[string]interface{})
	for _, e := range codexEvents {
		if !c.eventEntryCurrent(hooks[e.Event], e) {
			return false
		}
	}
	return true
}

func (c *CodexInstaller) eventEntryCurrent(raw interface{}, e codexEntry) bool {
	arr, ok := raw.([]interface{})
	if !ok {
		return false
	}
	found := 0
	for _, item := range arr {
		entry, ok := item.(map[string]interface{})
		if !ok {
			continue
		}
		if tag, _ := entry["_questmaster"].(string); tag != AssetTag {
			continue
		}
		found++
		hooks, ok := entry["hooks"].([]interface{})
		want := c.handlerCommands(e)
		if !ok || len(hooks) != len(want) {
			return false
		}
		for i, raw := range hooks {
			handler, ok := raw.(map[string]interface{})
			if !ok {
				return false
			}
			if typ, _ := handler["type"].(string); typ != "command" {
				return false
			}
			if command, _ := handler["command"].(string); command != want[i] {
				return false
			}
			if !numericEqual(handler["timeout"], codexHookTimeoutSec) {
				return false
			}
		}
	}
	return found == 1
}

func (c *CodexInstaller) commandString(e codexEntry) string {
	return fmt.Sprintf("%s %s", c.scriptPath(), e.Action)
}

func (c *CodexInstaller) guardCommandString() string {
	return c.guardScriptPath()
}

func numericEqual(value interface{}, want int) bool {
	switch got := value.(type) {
	case float64:
		return got == float64(want)
	case int:
		return got == want
	default:
		return false
	}
}
