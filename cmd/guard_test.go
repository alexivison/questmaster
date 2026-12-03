//go:build linux || darwin

package cmd

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/spf13/cobra"
)

func guardEnv(t *testing.T, store *state.Store, session string) {
	t.Helper()
	t.Setenv("QUESTMASTER_STATE_ROOT", store.Root())
	t.Setenv("QUESTMASTER_SESSION", session)
	t.Setenv("HOME", t.TempDir())
}

func guardToolInput(command string) string {
	data, _ := json.Marshal(map[string]any{"tool_name": "Bash", "tool_input": map[string]any{"command": command}, "cwd": "/tmp"})
	return string(data)
}

// runGuardFast runs a guard invocation as the binary does, and reports whether
// it fell back to the command tree.
func runGuardFast(t *testing.T, input string, args ...string) (out, errOut string, fellBack bool) {
	t.Helper()
	var stdout, stderr bytes.Buffer
	err := executeWithArgs(args, strings.NewReader(input), &stdout, &stderr, func() *cobra.Command {
		fellBack = true
		root := &cobra.Command{Use: "questmaster", SilenceUsage: true, SilenceErrors: true}
		return root
	})
	if err != nil && !fellBack {
		t.Fatalf("fast path error: %v", err)
	}
	return stdout.String(), stderr.String(), fellBack
}

func guardReason(t *testing.T, out string) string {
	t.Helper()
	var parsed struct {
		Hook struct {
			Event    string `json:"hookEventName"`
			Decision string `json:"permissionDecision"`
			Reason   string `json:"permissionDecisionReason"`
		} `json:"hookSpecificOutput"`
	}
	if err := json.Unmarshal([]byte(out), &parsed); err != nil {
		t.Fatalf("hook output %q: %v", out, err)
	}
	if parsed.Hook.Event != "PreToolUse" || parsed.Hook.Decision != "deny" || parsed.Hook.Reason == "" {
		t.Fatalf("hook output %q is not a PreToolUse deny", out)
	}
	return parsed.Hook.Reason
}

func guardGrantFromReason(t *testing.T, reason string) string {
	t.Helper()
	const marker = "questmaster guard approve qm-worker "
	i := strings.Index(reason, marker)
	if i < 0 {
		t.Fatalf("no approve instruction in %q", reason)
	}
	rest := reason[i+len(marker):]
	if j := strings.IndexAny(rest, ". "); j >= 0 {
		rest = rest[:j]
	}
	return rest
}

func TestGuardCheckFastPath(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")

	guardEnv(t, store, "qm-worker")
	out, errOut, fellBack := runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude")
	if fellBack || errOut != "" {
		t.Fatalf("fellBack = %v, stderr = %q", fellBack, errOut)
	}
	if reason := guardReason(t, out); !strings.Contains(reason, "rule: process-kill") {
		t.Fatalf("reason = %q", reason)
	}

	out, _, fellBack = runGuardFast(t, guardToolInput("ls -la"), "guard", "check", "--agent=claude")
	if fellBack || out != "{}\n" {
		t.Fatalf("allowed call: fellBack = %v, out = %q", fellBack, out)
	}

	// Another session and the flag spelling: --session overrides the environment.
	out, _, _ = runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude", "--session", "qm-master")
	if out != "{}\n" {
		t.Fatalf("a master was checked: %q", out)
	}
	guardEnv(t, store, "qm-master")
	out, _, _ = runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude", "--session=qm-worker")
	guardReason(t, out)

	// Outside any session, and with no input, nothing is checked and nothing fails.
	guardEnv(t, store, "")
	out, errOut, _ = runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude")
	if out != "{}\n" || errOut != "" {
		t.Fatalf("no session: out = %q, stderr = %q", out, errOut)
	}
	guardEnv(t, store, "qm-worker")
	out, errOut, _ = runGuardFast(t, "not json", "guard", "check", "--agent", "claude")
	if out != "{}\n" || !strings.Contains(errOut, "guard check") {
		t.Fatalf("bad input: out = %q, stderr = %q", out, errOut)
	}
}

func TestGuardCheckFastPathFallsBackOnUnknownArguments(t *testing.T) {
	store := setupStore(t)
	guardEnv(t, store, "qm-worker")
	for _, args := range [][]string{
		{"guard", "check"},
		{"guard", "check", "--agent"},
		{"guard", "check", "--agent", "claude", "--bogus"},
		{"guard", "check", "--agent", "claude", "extra"},
		{"guard", "check", "--help"},
	} {
		if _, _, fellBack := runGuardFast(t, "", args...); !fellBack {
			t.Errorf("%v did not fall back to the command tree", args)
		}
	}
}

func TestGuardCheckHarnessOutputs(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	guardEnv(t, store, "qm-worker")

	out, _, _ := runGuardFast(t, guardToolInput("killall node"), "guard", "check", "--agent", "codex")
	guardReason(t, out)

	piInput, _ := json.Marshal(map[string]any{"tool_name": "bash", "tool_input": map[string]any{"command": "killall node"}, "cwd": "/tmp"})
	out, _, _ = runGuardFast(t, string(piInput), "guard", "check", "--agent", "pi")
	var pi struct {
		Block  bool   `json:"block"`
		Reason string `json:"reason"`
	}
	if err := json.Unmarshal([]byte(out), &pi); err != nil || !pi.Block || !strings.Contains(pi.Reason, "rule: process-kill") {
		t.Fatalf("pi output %q (%v)", out, err)
	}

	if _, err := runCmdInputErr(t, store, messagingRunner(), strings.NewReader("{}"), "guard", "check", "--agent", "bogus"); err == nil || !strings.Contains(err.Error(), "--agent must be") {
		t.Fatalf("bogus agent error = %v", err)
	}
}

// blockedGrant has the worker run a blocked command and returns its grant ID.
func blockedGrant(t *testing.T, command string) string {
	t.Helper()
	t.Setenv("QUESTMASTER_SESSION", "qm-worker")
	out, _, _ := runGuardFast(t, guardToolInput(command), "guard", "check", "--agent", "claude")
	return guardGrantFromReason(t, guardReason(t, out))
}

func TestGuardApproveAuthorization(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createManifest(t, store, "qm-other-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	createWorkerManifest(t, store, "qm-sibling", "qm-master")
	createManifest(t, store, "qm-shell", "shell", "/tmp", "")
	guardEnv(t, store, "qm-worker")
	id := blockedGrant(t, "pkill node")
	runner := newSendCaptureRunner()

	for _, tc := range []struct{ name, session, want string }{
		{"the worker itself", "qm-worker", "cannot decide its own"},
		{"a sibling worker", "qm-sibling", "only qm-worker's master (qm-master)"},
		{"another master", "qm-other-master", "only qm-worker's master (qm-master)"},
		{"a shell session", "qm-shell", "only qm-worker's master (qm-master)"},
		{"a session with no manifest", "qm-ghost", "cannot tell which session"},
		{"an invalid session name", "not-a-session", "cannot tell which session"},
	} {
		t.Setenv("QUESTMASTER_SESSION", tc.session)
		for _, verb := range []string{"approve", "deny"} {
			_, err := runCmdErr(t, store, runner, "guard", verb, "qm-worker", id)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("%s %s: error = %v, want %q", tc.name, verb, err, tc.want)
			}
		}
	}
	grants := listGuardGrants(t, store, "qm-worker")
	if len(grants) != 1 || grants[0].Status != "pending" {
		t.Fatalf("a refused decision changed the grants: %+v", grants)
	}

	t.Setenv("QUESTMASTER_SESSION", "qm-master")
	out := runCmd(t, store, runner, "guard", "approve", "qm-worker", id)
	var approved struct {
		ID        string `json:"id"`
		Status    string `json:"status"`
		Rule      string `json:"rule"`
		Command   string `json:"command"`
		DecidedBy string `json:"decided_by"`
		Note      string `json:"note"`
	}
	if err := json.Unmarshal([]byte(out), &approved); err != nil {
		t.Fatal(err)
	}
	if approved.ID != id || approved.Status != "approved" || approved.Rule != "process-kill" || approved.Command != "pkill node" || approved.DecidedBy != "qm-master" || approved.Note == "" {
		t.Fatalf("approve output %s", out)
	}

	// The approved call now runs, once.
	t.Setenv("QUESTMASTER_SESSION", "qm-worker")
	if out, _, _ := runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude"); out != "{}\n" {
		t.Fatalf("an approved call was blocked: %q", out)
	}
	if out, _, _ := runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude"); out == "{}\n" {
		t.Fatal("a grant was used twice")
	}
}

func listGuardGrants(t *testing.T, store *state.Store, worker string) []guardGrantJSON {
	t.Helper()
	out := runCmd(t, store, newSendCaptureRunner(), "guard", "list", worker)
	var listed struct {
		Worker string           `json:"worker"`
		Grants []guardGrantJSON `json:"grants"`
	}
	if err := json.Unmarshal([]byte(out), &listed); err != nil || listed.Worker != worker {
		t.Fatalf("list output %q (%v)", out, err)
	}
	return listed.Grants
}

func TestGuardUserOutsideAnySessionDecides(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	guardEnv(t, store, "qm-worker")
	id := blockedGrant(t, "pkill node")

	t.Setenv("QUESTMASTER_SESSION", "")
	out := runCmd(t, store, newSendCaptureRunner(), "guard", "approve", "qm-worker", id)
	if !strings.Contains(out, `"decided_by": "user"`) || !strings.Contains(out, `"status": "approved"`) {
		t.Fatalf("user approval output %s", out)
	}

	id = blockedGrant(t, "pkill python")
	t.Setenv("QUESTMASTER_SESSION", "")
	out = runCmd(t, store, newSendCaptureRunner(), "guard", "deny", "qm-worker", id)
	if !strings.Contains(out, `"status": "denied"`) || !strings.Contains(out, `"decided_by": "user"`) {
		t.Fatalf("user denial output %s", out)
	}
	if grants := listGuardGrants(t, store, "qm-worker"); len(grants) != 1 || grants[0].ID == id {
		t.Fatalf("a denied grant is still listed: %+v", grants)
	}
}

func TestGuardDecisionsAreRecorded(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	guardEnv(t, store, "qm-worker")
	id := blockedGrant(t, "pkill node")
	t.Setenv("QUESTMASTER_SESSION", "qm-master")
	runCmd(t, store, newSendCaptureRunner(), "guard", "approve", "qm-worker", id)
	t.Setenv("QUESTMASTER_SESSION", "qm-worker")
	runGuardFast(t, guardToolInput("pkill node"), "guard", "check", "--agent", "claude") // used
	id = blockedGrant(t, "pkill node")
	t.Setenv("QUESTMASTER_SESSION", "qm-master")
	runCmd(t, store, newSendCaptureRunner(), "guard", "deny", "qm-worker", id)

	data, err := os.ReadFile(state.SessionStateLogPath(store.Root(), "qm-worker"))
	if err != nil {
		t.Fatal(err)
	}
	var actions []string
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		var ev state.StateEvent
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			t.Fatal(err)
		}
		if strings.HasPrefix(ev.Action, "guard_") {
			actions = append(actions, ev.Action)
			if ev.Fields["rule"] != "process-kill" || ev.Fields["grant"] == "" {
				t.Errorf("event %+v lacks the rule or grant", ev)
			}
			if (ev.Action == "guard_approve" || ev.Action == "guard_deny") && ev.Fields["by"] != "qm-master" {
				t.Errorf("event %+v does not name the decider", ev)
			}
		}
	}
	if got := strings.Join(actions, ","); got != "guard_block,guard_approve,guard_use,guard_block,guard_deny" {
		t.Fatalf("events = %s", got)
	}
}

func TestGuardCommandsRefuseNonWorkersAndUnknownGrants(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	guardEnv(t, store, "qm-master")
	runner := newSendCaptureRunner()

	for _, args := range [][]string{
		{"guard", "approve", "qm-master", "abc123"},
		{"guard", "list", "qm-master"},
		{"guard", "approve", "qm-nobody", "abc123"},
		{"guard", "approve", "../x", "abc123"},
	} {
		if _, err := runCmdErr(t, store, runner, args...); err == nil {
			t.Errorf("%v succeeded", args)
		}
	}
	for _, verb := range []string{"approve", "deny"} {
		if _, err := runCmdErr(t, store, runner, "guard", verb, "qm-worker", "nosuch"); err == nil || !strings.Contains(err.Error(), "no such grant") {
			t.Errorf("%s of an unknown grant: %v", verb, err)
		}
	}
	if grants := listGuardGrants(t, store, "qm-worker"); len(grants) != 0 {
		t.Fatalf("grants = %+v", grants)
	}
}
