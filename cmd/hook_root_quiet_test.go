package cmd

import (
	"bytes"
	"os"
	"strings"
	"testing"
	"time"
)

// The daemon's file watcher watches the state root and, on macOS, re-lists it
// on every change, which costs CPU in proportion to the root's entry count. A
// turn's hooks must therefore leave the root directory alone: nothing created,
// renamed or removed in it (session directories and the tool-stats directory
// hold the per-turn writes). The first turn creates the tool-stats directory,
// so the check runs on the second.
func TestHookTurnLeavesStateRootUntouched(t *testing.T) {
	root := setTestStateRoot(t)
	const sessionID = "qm-quiet-root"
	seedHookSession(t, root, sessionID)
	t.Setenv("QUESTMASTER_SESSION", "")
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("CODEX_THREAD_ID", "")
	t.Setenv("TMUX_PANE", "")

	turn := func() {
		t.Helper()
		for _, step := range []struct{ action, payload string }{
			{"working", `{"prompt":"go"}`},
			{"tool_start", `{"tool_name":"Bash","tool_use_id":"call-1","tool_input":{"command":"ls"}}`},
			{"tool_end", `{"tool_name":"Bash","tool_use_id":"call-1"}`},
			{"done", `{}`},
		} {
			var stderr bytes.Buffer
			if handled, err := executeHookFastPath([]string{"--session", sessionID, "claude", step.action}, strings.NewReader(step.payload), &stderr); err != nil || !handled || stderr.Len() != 0 {
				t.Fatalf("%s: handled=%t err=%v stderr=%q", step.action, handled, err, stderr.String())
			}
			if step.action == "tool_start" {
				time.Sleep(5 * time.Millisecond) // a tool must run 1 ms to be recorded
			}
		}
	}
	rootNames := func() string {
		t.Helper()
		entries, err := os.ReadDir(root)
		if err != nil {
			t.Fatal(err)
		}
		names := make([]string, len(entries))
		for i, entry := range entries {
			names[i] = entry.Name()
		}
		return strings.Join(names, " ")
	}

	turn()
	before, err := os.Stat(root)
	if err != nil {
		t.Fatal(err)
	}
	namesBefore := rootNames()
	time.Sleep(20 * time.Millisecond) // beyond any coarse mtime granularity
	turn()
	after, err := os.Stat(root)
	if err != nil {
		t.Fatal(err)
	}
	if !after.ModTime().Equal(before.ModTime()) {
		t.Fatalf("a turn changed the state root directory (mtime %s -> %s); entries before: %s; after: %s",
			before.ModTime(), after.ModTime(), namesBefore, rootNames())
	}
}
