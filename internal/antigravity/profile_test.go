//go:build linux || darwin

package antigravity

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/acp"
)

func TestToolCallsSpeakPi(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name string
		args map[string]any
		want acp.ToolCall
	}{
		{"run_command", map[string]any{"CommandLine": "go test ./..."}, acp.ToolCall{Name: "bash", Args: map[string]any{"command": "go test ./..."}}},
		{"read_file", map[string]any{"Path": "/work/a.go"}, acp.ToolCall{Name: "read", Args: map[string]any{"path": "/work/a.go"}}},
		{"edit_file", map[string]any{"Path": "/work/a.go", "Replacement": "x"}, acp.ToolCall{Name: "edit", Args: map[string]any{"path": "/work/a.go"}}},
		{"write_file", map[string]any{"Path": "/work/b.go", "Content": "x"}, acp.ToolCall{Name: "write", Args: map[string]any{"path": "/work/b.go"}}},
		{"search_web", map[string]any{"query": "example"}, acp.ToolCall{Name: "search", Args: map[string]any{"query": "example"}}},
		{"call_mcp_tool", map[string]any{"ServerName": "docs", "ToolName": "find"}, acp.ToolCall{Name: "docs/find"}},
		{"update_steps", nil, acp.ToolCall{Name: "update_steps"}},
		{"invoke_subagent", map[string]any{"TypeName": "research", "Role": "Reader", "Prompt": "Read it."}, acp.ToolCall{
			Name: "Agent", Args: map[string]any{"description": "research"}, Subagent: &acp.Subagent{Type: "research", Task: "Read it."},
		}},
	} {
		if got := tool(test.name, test.args); !reflect.DeepEqual(got, test.want) {
			t.Errorf("tool(%q) = %+v, want %+v", test.name, got, test.want)
		}
	}
}

func TestPrepareWritesOneGuardHookUnderANewName(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	launch := acp.Launch{Home: home, SessionID: "qm-1700000000", StateRoot: "/tmp/qm state", Questmaster: "/opt/qm/questmaster"}
	var names []string
	for range 2 {
		if err := prepare(launch); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(filepath.Join(home, "config", "hooks.json"))
		if err != nil {
			t.Fatal(err)
		}
		var hooks map[string]map[string][]struct {
			Matcher string `json:"matcher"`
			Hooks   []struct {
				Command string `json:"command"`
			} `json:"hooks"`
		}
		if err := json.Unmarshal(data, &hooks); err != nil {
			t.Fatal(err)
		}
		if len(hooks) != 1 {
			t.Fatalf("hooks = %s", data)
		}
		for name, events := range hooks {
			entries := events["PreToolUse"]
			if len(events) != 1 || len(entries) != 1 || entries[0].Matcher != "*" || len(entries[0].Hooks) != 1 ||
				!strings.HasSuffix(entries[0].Hooks[0].Command, "/config/questmaster-guard.sh'") {
				t.Fatalf("hook = %s", data)
			}
			if !regexp.MustCompile(`^questmaster-guard-[0-9a-f]{16}$`).MatchString(name) {
				t.Fatalf("hook name = %q", name)
			}
			names = append(names, name)
		}
	}
	if names[0] == names[1] {
		t.Fatalf("two launches used the hook name %q", names[0])
	}
	script, err := os.ReadFile(filepath.Join(home, "config", guardScript))
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"export QUESTMASTER_SESSION='qm-1700000000'\n",
		"export QUESTMASTER_STATE_ROOT='/tmp/qm state'\n",
		"export QUESTMASTER_BIN='/opt/qm/questmaster'\n",
		"guard check --agent antigravity --session",
	} {
		if !strings.Contains(string(script), want) {
			t.Errorf("guard script lacks %q", want)
		}
	}
}

func TestSystemPromptIsAppended(t *testing.T) {
	t.Parallel()
	data, err := json.Marshal(sessionMeta("Be brief."))
	if err != nil {
		t.Fatal(err)
	}
	if want := `{"antigravity":{"systemPrompt":{"append":"Be brief."}}}`; string(data) != want {
		t.Fatalf("meta = %s, want %s", data, want)
	}
	if sessionMeta("") != nil {
		t.Fatal("an empty prompt has no meta")
	}
}
