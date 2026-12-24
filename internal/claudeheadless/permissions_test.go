//go:build linux || darwin

package claudeheadless

import (
	"context"
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

// startRun runs the launcher in the background and stops it with the test.
func startRun(t *testing.T, h *harness) <-chan error {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- Run(ctx, h.opts); close(done) }()
	t.Cleanup(func() {
		cancel()
		select {
		case <-done:
		case <-time.After(15 * time.Second):
			t.Error("the launcher did not stop")
		}
	})
	return done
}

// responses returns the control_response lines the fake Claude has received.
func (h *harness) responses() []map[string]any {
	var out []map[string]any
	for _, line := range strings.Split(h.fakeLog(), "\n") {
		if rest, ok := strings.CutPrefix(line, "response "); ok {
			var m map[string]any
			if json.Unmarshal([]byte(rest), &m) == nil {
				out = append(out, m)
			}
		}
	}
	return out
}

func decision(t *testing.T, resp map[string]any) (requestID string, behavior string, updated map[string]any) {
	t.Helper()
	inner, _ := resp["response"].(map[string]any)
	requestID, _ = inner["request_id"].(string)
	body, _ := inner["response"].(map[string]any)
	behavior, _ = body["behavior"].(string)
	updated, _ = body["updatedInput"].(map[string]any)
	return requestID, behavior, updated
}

func TestPermissionRequestsAreAllowedWithoutHoldingThem(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "perm")
	h.opts.Prompt = "start"
	startRun(t, h)
	statetest.WaitFor(t, "both requests to be allowed", func() bool { return len(h.responses()) == 2 })
	seen := map[string]bool{}
	for _, resp := range h.responses() {
		id, behavior, updated := decision(t, resp)
		if behavior != "allow" || updated != nil {
			t.Errorf("request %s: behavior %q updatedInput %v; want a bare allow", id, behavior, updated)
		}
		seen[id] = true
	}
	if !seen["req-big"] || !seen["req-small"] {
		t.Fatalf("answered %v, want the oversize Write and the small Bash request", seen)
	}
}

// A worker asks its master through questmaster send, so Claude is started with
// AskUserQuestion disallowed: --permission-prompt-tool stdio would load it. The
// flag takes a list, so it must not be the last flag before one that is not its.
func TestClaudeIsStartedWithAskUserQuestionDisallowed(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Prompt = "start"
	startRun(t, h)
	statetest.WaitFor(t, "Claude to take its first turn", func() bool { return strings.Contains(h.fakeLog(), "user ") })
	var args []string
	for _, line := range strings.Split(h.fakeLog(), "\n") {
		if rest, ok := strings.CutPrefix(line, "args "); ok {
			args = strings.Fields(rest)
		}
	}
	i := slices.Index(args, "--disallowedTools")
	if i < 0 || i+2 >= len(args) || args[i+1] != "AskUserQuestion" || !strings.HasPrefix(args[i+2], "--") {
		t.Fatalf("args = %q, want --disallowedTools AskUserQuestion followed by another flag", args)
	}
	if !slices.Contains(args, "--permission-prompt-tool") {
		t.Errorf("args = %q, want --permission-prompt-tool stdio kept", args)
	}
}

func TestJSONString(t *testing.T) {
	t.Parallel()
	if got := launcher.JSONString([]byte(`{"type":"control_request","request_id":"abc-1"}`), `"request_id":"`); got != "abc-1" {
		t.Errorf("jsonString = %q", got)
	}
	if got := launcher.JSONString([]byte(`{"request_id":"a\"b"}`), `"request_id":"`); got != "" {
		t.Errorf("escaped value = %q, want none", got)
	}
}
