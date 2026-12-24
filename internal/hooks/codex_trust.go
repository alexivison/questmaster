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

func (c *CodexInstaller) configPath() string {
	return filepath.Join(c.Home, "config.toml")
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
