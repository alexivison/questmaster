//go:build linux || darwin

// Package antigravity is what the Antigravity CLI (agy) adds to the generic ACP
// launcher: its arguments, its private configuration with the guard's hook, the
// field that carries the system prompt, and the names of its tools.
//
// Each session has its own gemini directory (agy acp --gemini_dir), which holds
// the hook and agy's conversation store, so a worker takes no configuration from
// the user's ~/.gemini and keeps nothing of the conversation there. agy still
// makes scratch sandbox directories under ~/.gemini/sandbox, which the flag does
// not move. Sign-in comes from the system keychain.
package antigravity

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/alexivison/questmaster/internal/acp"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/hooks"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	guardScript = "questmaster-guard.sh"
	// hookPrefix starts the guard hook's name; the rest is random.
	hookPrefix = "questmaster-guard-"
	// hookTimeout is how long agy waits for the guard, in seconds.
	hookTimeout = 20
)

// Profile is the Antigravity CLI as an ACP agent.
func Profile() *acp.Profile {
	return &acp.Profile{
		Args:        args,
		Prepare:     prepare,
		SessionMeta: sessionMeta,
		Tool:        tool,
	}
}

func args(home string) []string { return []string{"acp", "--gemini_dir=" + home} }

// sessionMeta appends the system prompt to agy's own. A custom agent
// (--agent) is not used: one that declares no tools loses the shell tool.
func sessionMeta(systemPrompt string) map[string]any {
	if systemPrompt == "" {
		return nil
	}
	return map[string]any{"antigravity": map[string]any{
		"systemPrompt": map[string]any{"append": systemPrompt},
	}}
}

// prepare writes the session's one hook: the guard, before every tool call. It
// is a guardrail, not a boundary: a workspace's .agents/hooks.json can switch a
// hook off by name, so the name is random at each launch, which stops only a
// generic or accidental disable.
func prepare(l acp.Launch) error {
	dir := filepath.Join(l.Home, "config")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create the agy config directory: %w", err)
	}
	// The script sets what it reads itself, so nothing depends on what agy's
	// hook processes inherit.
	var script strings.Builder
	for _, v := range []struct{ name, value string }{
		{state.SessionEnv, l.SessionID},
		{state.StateRootEnv, l.StateRoot},
		{"QUESTMASTER_BIN", l.Questmaster},
	} {
		fmt.Fprintf(&script, "export %s=%s\n", v.name, config.ShellQuote(v.value))
	}
	script.WriteString(hooks.RenderGuardScript("antigravity"))
	if err := state.WriteRuntimeFile(dir, guardScript, []byte(script.String())); err != nil {
		return fmt.Errorf("write the guard script: %w", err)
	}

	var random [8]byte
	if _, err := rand.Read(random[:]); err != nil {
		return err
	}
	data, err := json.MarshalIndent(map[string]any{
		hookPrefix + hex.EncodeToString(random[:]): map[string]any{
			"PreToolUse": []any{map[string]any{
				"matcher": "*",
				"hooks": []any{map[string]any{
					"type":    "command",
					"command": "/bin/sh " + config.ShellQuote(filepath.Join(dir, guardScript)),
					"timeout": hookTimeout,
				}},
			}},
		},
	}, "", "  ")
	if err != nil {
		return err
	}
	if err := state.WriteRuntimeFile(dir, "hooks.json", data); err != nil {
		return fmt.Errorf("write hooks.json: %w", err)
	}
	return nil
}

// tool puts an agy tool call into Pi's words. Only the arguments the Worker Log
// shows are kept, so a file's content never travels with the call.
func tool(name string, a map[string]any) acp.ToolCall {
	str := func(key string) string {
		s, _ := a[key].(string)
		return s
	}
	call := func(name, key, value string) acp.ToolCall {
		return acp.ToolCall{Name: name, Args: map[string]any{key: value}}
	}
	switch name {
	case "run_command":
		return call("bash", "command", str("CommandLine"))
	case "read_file":
		return call("read", "path", str("Path"))
	case "edit_file":
		return call("edit", "path", str("Path"))
	case "write_file":
		return call("write", "path", str("Path"))
	case "search_web":
		return call("search", "query", str("query"))
	case "manage_task":
		return call(name, "command", str("Input"))
	case "call_mcp_tool":
		return acp.ToolCall{Name: strings.TrimPrefix(str("ServerName")+"/"+str("ToolName"), "/")}
	case "invoke_subagent":
		kind := str("TypeName")
		if kind == "" {
			kind = str("Role")
		}
		if kind == "" {
			kind = "subagent"
		}
		c := call("Agent", "description", kind)
		c.Subagent = &acp.Subagent{Type: kind, Task: str("Prompt")}
		return c
	}
	return acp.ToolCall{Name: name}
}
