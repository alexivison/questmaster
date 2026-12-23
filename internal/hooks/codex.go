package hooks

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/BurntSushi/toml"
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

func (c *CodexInstaller) configPath() string {
	return filepath.Join(c.Home, "config.toml")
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
	if err := c.writeScriptWithOptions(c.scriptPath(), []byte(RenderScript("codex")), opts); err != nil {
		return err
	}
	if err := c.writeScriptWithOptions(c.guardScriptPath(), []byte(RenderGuardScript("codex")), opts); err != nil {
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

func (c *CodexInstaller) writeScriptWithOptions(path string, body []byte, opts InstallOptions) error {
	if opts.DryRun {
		if existing, err := os.ReadFile(path); err == nil && string(existing) == string(body) {
			return nil
		}
		logf(opts, "questmaster: dry-run: would write Codex hook script %s", path)
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return fmt.Errorf("mkdir codex hooks: %w", err)
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, body, 0o755); err != nil {
		return fmt.Errorf("write codex script: %w", err)
	}
	if err := os.Chmod(tmp, 0o755); err != nil {
		return fmt.Errorf("chmod codex script: %w", err)
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("rename codex script: %w", err)
	}
	return nil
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
	if err := c.backupIfNeededWithOptions(opts); err != nil {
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

func (c *CodexInstaller) backupIfNeededWithOptions(opts InstallOptions) error {
	if _, err := os.Stat(c.hooksPath()); err != nil {
		return nil
	}
	if _, err := os.Stat(c.backupPath()); err == nil {
		return nil
	}
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would back up Codex hooks %s to %s", c.hooksPath(), c.backupPath())
		return nil
	}
	data, err := os.ReadFile(c.hooksPath())
	if err != nil {
		return err
	}
	return os.WriteFile(c.backupPath(), data, 0o644)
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

func (c *CodexInstaller) hooksFeatureEnabled() bool {
	data, err := os.ReadFile(c.configPath())
	if err != nil {
		return true
	}
	var cfg struct {
		Features struct {
			Hooks      *bool `toml:"hooks"`
			CodexHooks *bool `toml:"codex_hooks"`
		} `toml:"features"`
	}
	if _, err := toml.Decode(string(data), &cfg); err != nil {
		return false
	}
	if cfg.Features.Hooks != nil {
		return *cfg.Features.Hooks
	}
	if cfg.Features.CodexHooks != nil {
		return *cfg.Features.CodexHooks
	}
	return true
}

func (c *CodexInstaller) mergeTrustStateWithOptions(opts InstallOptions) error {
	trust, err := c.trustEntries()
	if err != nil {
		return err
	}
	body := ""
	if data, err := os.ReadFile(c.configPath()); err == nil {
		body = string(data)
	} else if !os.IsNotExist(err) {
		return err
	}
	body = strings.TrimRight(removeCodexManagedTrustState(body, trust), "\n")
	if body != "" {
		body += "\n\n"
	}
	body += c.renderTrustBlock(trust)
	if existing, err := os.ReadFile(c.configPath()); err == nil && string(existing) == body {
		return nil
	}
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would write Codex trust config %s", c.configPath())
		return nil
	}
	return atomicWrite(c.configPath(), []byte(body))
}

func (c *CodexInstaller) removeTrustState() error {
	data, err := os.ReadFile(c.configPath())
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	updated := stripCodexTrustBlock(string(data))
	if updated == string(data) {
		return nil
	}
	return atomicWrite(c.configPath(), []byte(updated))
}

func (c *CodexInstaller) renderTrustBlock(entries []codexTrustEntry) string {
	var b strings.Builder
	b.WriteString(codexTrustBegin)
	b.WriteByte('\n')
	for i, entry := range entries {
		if i > 0 {
			b.WriteByte('\n')
		}
		fmt.Fprintf(&b, "[hooks.state.%s]\n", strconv.Quote(entry.Key))
		fmt.Fprintf(&b, "trusted_hash = %q\n", entry.Hash)
	}
	b.WriteString(codexTrustEnd)
	b.WriteByte('\n')
	return b.String()
}

func removeCodexManagedTrustState(body string, entries []codexTrustEntry) string {
	managed := make(map[string]struct{}, len(entries))
	for _, entry := range entries {
		managed[entry.Key] = struct{}{}
	}

	var out strings.Builder
	skip := false
	for _, line := range splitLines(body) {
		trimmed := strings.TrimSpace(line)
		if trimmed == codexTrustBegin || trimmed == codexTrustEnd {
			continue
		}

		if key, ok := codexTrustStateHeaderKey(line); ok {
			_, skip = managed[key]
		} else if _, _, ok := tomlTableHeader(line); ok {
			skip = false
		}
		if skip {
			continue
		}
		out.WriteString(line)
	}
	return out.String()
}

func splitLines(body string) []string {
	if body == "" {
		return nil
	}
	lines := make([]string, 0, strings.Count(body, "\n")+1)
	for len(body) > 0 {
		idx := strings.IndexByte(body, '\n')
		if idx == -1 {
			lines = append(lines, body)
			break
		}
		lines = append(lines, body[:idx+1])
		body = body[idx+1:]
	}
	return lines
}

func codexTrustStateHeaderKey(line string) (string, bool) {
	name, isArray, ok := tomlTableHeader(line)
	if !ok || isArray {
		return "", false
	}
	const prefix = "hooks.state."
	if !strings.HasPrefix(name, prefix) {
		return "", false
	}
	key, err := strconv.Unquote(strings.TrimSpace(name[len(prefix):]))
	if err != nil {
		return "", false
	}
	return key, true
}

func tomlTableHeader(line string) (name string, isArray bool, ok bool) {
	trimmed := strings.TrimSpace(line)
	if trimmed == "" || strings.HasPrefix(trimmed, "#") || !strings.HasPrefix(trimmed, "[") {
		return "", false, false
	}

	start := 1
	endToken := "]"
	if strings.HasPrefix(trimmed, "[[") {
		start = 2
		endToken = "]]"
		isArray = true
	}

	inBasicString := false
	inLiteralString := false
	escaped := false
	for i := start; i < len(trimmed); i++ {
		ch := trimmed[i]
		switch {
		case inBasicString:
			if escaped {
				escaped = false
				continue
			}
			if ch == '\\' {
				escaped = true
				continue
			}
			if ch == '"' {
				inBasicString = false
			}
		case inLiteralString:
			if ch == '\'' {
				inLiteralString = false
			}
		default:
			if ch == '"' {
				inBasicString = true
				continue
			}
			if ch == '\'' {
				inLiteralString = true
				continue
			}
			if strings.HasPrefix(trimmed[i:], endToken) {
				rest := strings.TrimSpace(trimmed[i+len(endToken):])
				if rest != "" && !strings.HasPrefix(rest, "#") {
					return "", false, false
				}
				return strings.TrimSpace(trimmed[start:i]), isArray, true
			}
		}
	}
	return "", false, false
}

func stripCodexTrustBlock(body string) string {
	for {
		start := strings.Index(body, codexTrustBegin)
		if start == -1 {
			return body
		}
		relEnd := strings.Index(body[start:], codexTrustEnd)
		if relEnd == -1 {
			return strings.TrimRight(body[:start], "\n")
		}
		end := start + relEnd + len(codexTrustEnd)
		for end < len(body) && (body[end] == '\n' || body[end] == '\r') {
			end++
		}
		removeStart := start
		if removeStart >= 2 && body[removeStart-1] == '\n' && body[removeStart-2] == '\n' {
			removeStart--
		}
		body = body[:removeStart] + body[end:]
	}
}

func (c *CodexInstaller) trustStateCurrent() (ok bool, modified bool, detail string) {
	trust, err := c.trustEntries()
	if err != nil {
		return false, false, err.Error()
	}
	data, err := os.ReadFile(c.configPath())
	if err != nil {
		return false, false, "config.toml missing trusted hook state"
	}
	var cfg struct {
		Hooks struct {
			State map[string]struct {
				TrustedHash string `toml:"trusted_hash"`
			} `toml:"state"`
		} `toml:"hooks"`
	}
	if _, err := toml.Decode(string(data), &cfg); err != nil {
		return false, false, fmt.Sprintf("parse config.toml: %v", err)
	}
	for _, entry := range trust {
		state, exists := cfg.Hooks.State[entry.Key]
		if !exists || state.TrustedHash == "" {
			return false, false, "trusted hook state missing"
		}
		if state.TrustedHash != entry.Hash {
			return false, true, "trusted hook hash differs from current hook identity"
		}
	}
	return true, false, ""
}

type codexTrustEntry struct {
	Key  string
	Hash string
}

func (c *CodexInstaller) trustEntries() ([]codexTrustEntry, error) {
	sourcePath, err := c.codexSourcePath()
	if err != nil {
		return nil, err
	}
	doc, err := c.loadHooks()
	if err != nil {
		return nil, err
	}
	hooks, _ := doc["hooks"].(map[string]interface{})
	out := make([]codexTrustEntry, 0, len(codexEvents)+1)
	for _, event := range codexEvents {
		group := c.groupIndex(hooks[event.Event])
		for handler, command := range c.handlerCommands(event) {
			out = append(out, codexTrustEntry{
				Key:  fmt.Sprintf("%s:%s:%d:%d", sourcePath, event.HookKey, group, handler),
				Hash: c.commandHookHash(event, command),
			})
		}
	}
	return out, nil
}

// groupIndex is the position of questmaster's group in an event's entries.
// Codex keys a hook's trust by it, so a user's own group ahead of ours moves
// our key. It is 0 for an event we have not written yet, where our group will
// come first or the hooks are not current anyway.
func (c *CodexInstaller) groupIndex(raw interface{}) int {
	arr, _ := raw.([]interface{})
	for i, item := range arr {
		if entry, ok := item.(map[string]interface{}); ok {
			if tag, _ := entry["_questmaster"].(string); tag == AssetTag {
				return i
			}
		}
	}
	return 0
}

func (c *CodexInstaller) codexSourcePath() (string, error) {
	path := c.hooksPath()
	if resolved, err := filepath.EvalSymlinks(path); err == nil {
		return resolved, nil
	}
	abs, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	return abs, nil
}

func (c *CodexInstaller) commandString(e codexEntry) string {
	return fmt.Sprintf("%s %s", c.scriptPath(), e.Action)
}

func (c *CodexInstaller) guardCommandString() string {
	return c.guardScriptPath()
}

func (c *CodexInstaller) commandHookHash(e codexEntry, command string) string {
	identity := map[string]interface{}{
		"event_name": e.HookKey,
		"hooks": []interface{}{
			map[string]interface{}{
				"async":   false,
				"command": command,
				"timeout": codexHookTimeoutSec,
				"type":    "command",
			},
		},
	}
	serialized, _ := json.Marshal(identity)
	sum := sha256.Sum256(serialized)
	return "sha256:" + hex.EncodeToString(sum[:])
}

func numericEqual(value interface{}, want int) bool {
	switch got := value.(type) {
	case float64:
		return got == float64(want)
	case int:
		return got == want
	case json.Number:
		i, err := got.Int64()
		return err == nil && i == int64(want)
	default:
		return false
	}
}
