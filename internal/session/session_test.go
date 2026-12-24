//go:build linux || darwin

package session

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// ---------------------------------------------------------------------------
// Mock tmux runner — records all tmux commands
// ---------------------------------------------------------------------------

// splitBatchArgs splits args on ";" separators into individual command slices.
func splitBatchArgs(args []string) [][]string {
	var cmds [][]string
	var cur []string
	for _, a := range args {
		if a == ";" {
			if len(cur) > 0 {
				cmds = append(cmds, cur)
				cur = nil
			}
			continue
		}
		cur = append(cur, a)
	}
	if len(cur) > 0 {
		cmds = append(cmds, cur)
	}
	return cmds
}

type callRecord struct {
	// args is the call as tests read it: a staged launch script's command
	// stands in for the short command tmux received, as the shell it starts
	// would run it.
	args []string
	// sent is the call exactly as tmux receives it.
	sent []string
}

// stagedLaunchCommand matches the command stageLaunchCommand hands to tmux.
var stagedLaunchCommand = regexp.MustCompile(`exec /bin/sh '([^']+)'$`)

// expandStagedLaunch returns args with the launch script a respawn-pane
// command runs read in. The script is never run in tests, so its unlink never
// happens and it stays on disk.
func expandStagedLaunch(args []string) []string {
	if len(args) == 0 || args[0] != "respawn-pane" {
		return args
	}
	cmd := args[len(args)-1]
	match := stagedLaunchCommand.FindStringSubmatchIndex(cmd)
	if match == nil {
		return args
	}
	script, err := os.ReadFile(cmd[match[2]:match[3]])
	if err != nil {
		return args
	}
	_, body, _ := strings.Cut(string(script), "2>/dev/null\n")
	expanded := append([]string(nil), args...)
	expanded[len(expanded)-1] = cmd[:match[0]] + strings.TrimSuffix(body, "\n")
	return expanded
}

type mockRunner struct {
	ownerMarker string
	calls       []callRecord
	fn          func(ctx context.Context, args ...string) (string, error)
	sessions    map[string]bool
	paneRoles   map[string]string // target → role
	paneTitles  map[string]string // target → title
	envVars     map[string]string // session:key → value
	windowNames map[string]string // target → name
	paneIDs     map[string]string // pane ID → "session:W.P"
	deadPanes   map[string]string // pane ID → exit status of its dead process
	// paneIdentity, when set, answers a pane identity query: "<pid>\t<canonical pane>".
	paneIdentity string
	nextPane     int
}

func newMockRunner() *mockRunner {
	r := &mockRunner{
		sessions:    make(map[string]bool),
		paneRoles:   make(map[string]string),
		paneTitles:  make(map[string]string),
		envVars:     make(map[string]string),
		windowNames: make(map[string]string),
		paneIDs:     make(map[string]string),
		deadPanes:   make(map[string]string),
	}
	r.fn = r.defaultHandler
	return r
}

func (m *mockRunner) Run(ctx context.Context, args ...string) (string, error) {
	m.calls = append(m.calls, callRecord{args: expandStagedLaunch(args), sent: args})
	return m.fn(ctx, args...)
}

func (m *mockRunner) defaultHandler(ctx context.Context, args ...string) (string, error) {
	if len(args) == 0 {
		return "", nil
	}
	// Handle batched commands separated by ";".
	if cmds := splitBatchArgs(args); len(cmds) > 1 {
		for _, cmd := range cmds {
			if _, err := m.defaultHandler(ctx, cmd...); err != nil {
				return "", err
			}
		}
		return "", nil
	}
	switch args[0] {
	case "show-options":
		return m.ownerMarker, nil
	case "has-session":
		session := m.targetKey(flagVal(args, "-t"))
		if m.sessions[session] {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}

	case "new-session":
		session := flagVal(args, "-s")
		return m.addSession(session), nil

	case "respawn-pane":
		delete(m.deadPanes, flagVal(args, "-t"))
		return "", nil

	case "kill-session":
		session := m.targetKey(flagVal(args, "-t"))
		delete(m.sessions, session)
		for pane, key := range m.paneIDs {
			if strings.HasPrefix(key, session+":") {
				delete(m.paneIDs, pane)
			}
		}
		return "", nil

	case "rename-window":
		target := m.targetKey(flagVal(args, "-t"))
		if len(args) > 0 {
			m.windowNames[target] = args[len(args)-1]
		}
		return "", nil

	case "kill-window":
		target := m.targetKey(flagVal(args, "-t"))
		// Remove paneRoles whose target starts with this window prefix.
		for k := range m.paneRoles {
			if len(k) > len(target) && k[:len(target)] == target && k[len(target)] == '.' {
				delete(m.paneRoles, k)
			}
		}
		return "", nil

	case "list-sessions":
		var names []string
		for s := range m.sessions {
			names = append(names, s)
		}
		if len(names) == 0 {
			return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
		}
		return strings.Join(names, "\n"), nil

	case "set-option":
		target := m.targetKey(flagVal(args, "-t"))
		// Find key and value after flags
		key, val := extractSetOption(args)
		if key == "@party_role" {
			m.paneRoles[target] = val
		}
		return "", nil

	case "set-environment":
		target := m.targetKey(flagVal(args, "-t"))
		if len(args) >= 4 {
			key := args[len(args)-2]
			val := args[len(args)-1]
			// Check for -u (unset)
			for _, a := range args {
				if a == "-u" {
					delete(m.envVars, target+":"+args[len(args)-1])
					return "", nil
				}
			}
			m.envVars[target+":"+key] = val
		}
		return "", nil

	case "show-environment":
		target := m.targetKey(flagVal(args, "-t"))
		key := args[len(args)-1]
		val, ok := m.envVars[target+":"+key]
		if !ok {
			return "", &tmux.ExitError{Code: 1}
		}
		return key + "=" + val, nil

	case "display-message":
		if len(args) > 0 && args[len(args)-1] == "#{pane_in_mode}" {
			return "0", nil
		}
		if len(args) > 0 && strings.HasPrefix(args[len(args)-1], "#{pane_pid}") && m.paneIdentity != "" {
			return m.paneIdentity, nil
		}
		if len(args) > 0 && args[len(args)-1] == "#{pane_id}\t#{pane_dead}" {
			target := m.targetKey(flagVal(args, "-t"))
			for pane, key := range m.paneIDs {
				if key == target {
					return pane + "\t0", nil
				}
			}
		}
		return "", nil

	case "select-pane":
		target := m.targetKey(flagVal(args, "-t"))
		for i, arg := range args {
			if arg == "-T" && i+1 < len(args) {
				m.paneTitles[target] = args[i+1]
				break
			}
		}
		return "", nil

	case "list-panes":
		session := m.targetKey(flagVal(args, "-t"))
		if strings.Contains(flagVal(args, "-F"), "#{pane_dead}") {
			if flagVal(args, "-F") == "#{pane_dead}" {
				var dead []string
				for pane, key := range m.paneIDs {
					if strings.HasPrefix(key, session+":") {
						if _, ok := m.deadPanes[pane]; ok {
							dead = append(dead, "1")
						} else {
							dead = append(dead, "0")
						}
					}
				}
				return strings.Join(dead, "\n"), nil
			}
			var lines []string
			for pane, key := range m.paneIDs {
				if strings.HasPrefix(key, session+":") {
					dead := "0"
					status, ok := m.deadPanes[pane]
					if ok {
						dead = "1"
					}
					lines = append(lines, pane+"\t"+dead+"\t"+status+"\t\t"+m.paneRoles[key])
				}
			}
			return strings.Join(lines, "\n"), nil
		}
		var lines []string
		for target, role := range m.paneRoles {
			if strings.HasPrefix(target, session+":") {
				// Parse "session:W.P"
				rest := target[len(session)+1:]
				parts := strings.SplitN(rest, ".", 2)
				if len(parts) == 2 {
					lines = append(lines, parts[0]+" "+parts[1]+" "+role)
				}
			}
		}
		if len(lines) == 0 {
			return "", &tmux.ExitError{Code: 1}
		}
		return strings.Join(lines, "\n"), nil

	default:
		// All other commands succeed silently
		return "", nil
	}
}

// targetKey maps a pane ID the mock handed out to its "session:W.P" key, and
// any other target as the free function does.
func (m *mockRunner) targetKey(target string) string {
	if key, ok := m.paneIDs[target]; ok {
		return key
	}
	return targetKey(target)
}

// addSession makes session live with one pane, as new-session would, and
// returns that pane's ID.
func (m *mockRunner) addSession(session string) string {
	m.sessions[session] = true
	m.nextPane++
	pane := fmt.Sprintf("%%%d", m.nextPane)
	m.paneIDs[pane] = session + ":0.0"
	return pane
}

// sessionPane returns the pane ID new-session reported for session.
func (m *mockRunner) sessionPane(session string) string {
	for pane, key := range m.paneIDs {
		if key == session+":0.0" {
			return pane
		}
	}
	return ""
}

// targetKey maps an exact tmux target to the mock's key: "=qm-x:" is session
// "qm-x" and "=qm-x:0.0" pane "qm-x:0.0". A bare name would match by prefix in
// real tmux, so it maps to no key the mock holds.
func targetKey(target string) string {
	name, ok := strings.CutPrefix(target, "=")
	if !ok {
		return "bare:" + target
	}
	return strings.TrimSuffix(name, ":")
}

// flagVal extracts the value following a flag.
func flagVal(args []string, flag string) string {
	for i, a := range args {
		if a == flag && i+1 < len(args) {
			return args[i+1]
		}
	}
	return ""
}

// extractSetOption extracts key and value from set-option args.
func extractSetOption(args []string) (string, string) {
	// set-option [-p] [-w] [-t target] key value
	nonFlag := make([]string, 0)
	skip := false
	for _, a := range args[1:] {
		if skip {
			skip = false
			continue
		}
		if a == "-t" {
			skip = true
			continue
		}
		if strings.HasPrefix(a, "-") {
			continue
		}
		nonFlag = append(nonFlag, a)
	}
	if len(nonFlag) >= 2 {
		return nonFlag[0], nonFlag[1]
	}
	if len(nonFlag) == 1 {
		return nonFlag[0], ""
	}
	return "", ""
}

// hasCall checks if any tmux call matches the prefix args.
func (m *mockRunner) hasCall(prefix ...string) bool {
	for _, c := range m.calls {
		if len(c.args) >= len(prefix) {
			match := true
			for i, p := range prefix {
				if c.args[i] != p {
					match = false
					break
				}
			}
			if match {
				return true
			}
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Test helpers
// ---------------------------------------------------------------------------

// shortTempDir is a temporary state root short enough for a Pi messaging
// socket in its runtime directories; t.TempDir carries the test name and can
// push the socket path past the 103-byte limit.
func shortTempDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "qms")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

func setupService(t *testing.T) (*Service, *mockRunner) {
	t.Helper()
	store, err := state.NewStore(shortTempDir(t))
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	runner := newMockRunner()
	runner.ownerMarker = tmuxconfig.RootMarker(store.Root(), "questmaster")
	client := tmux.NewClient(runner)
	svc := NewService(store, client)
	registry, err := agent.NewRegistry(&agent.Config{
		Agents: map[string]agent.AgentConfig{
			"claude": {CLI: "/bin/sh"},
			"codex":  {CLI: "/bin/sh"},
		},
		Agent: "claude",
	})
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}
	svc.Registry = registry
	return svc, runner
}

func uniqueRuntimeSessionID(t *testing.T, prefix string) string {
	t.Helper()
	return filepath.Base(statetest.ShortDir(t, prefix+"-"))
}

func findLaunchArgContaining(runner *mockRunner, needle string) string {
	for _, call := range runner.calls {
		for _, arg := range call.args {
			if strings.Contains(arg, needle) {
				return arg
			}
		}
	}
	return ""
}

func createTestManifest(t *testing.T, store *state.Store, id, title, cwd, sessionType string) {
	t.Helper()
	m := state.Manifest{
		SessionID:   id,
		TmuxServer:  "questmaster",
		Title:       title,
		Cwd:         cwd,
		SessionType: sessionType,
		AgentPath:   "/usr/bin",
		Agents: []state.AgentManifest{
			{Name: "claude", Role: "agent", CLI: "/usr/bin/claude", Window: 1, ResumeID: "resume-1"},
		},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create manifest %s: %v", id, err)
	}
}

func makeGitDir(t *testing.T, root string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(root, ".git"), 0o755); err != nil {
		t.Fatalf("mkdir .git: %v", err)
	}
}

func manifestAgentResumeID(agents []state.AgentManifest, role string) string {
	for _, spec := range agents {
		if spec.Role == role {
			return spec.ResumeID
		}
	}
	return ""
}

func manifestAgentModel(agents []state.AgentManifest, role string) string {
	for _, spec := range agents {
		if spec.Role == role {
			return spec.Model
		}
	}
	return ""
}

func writePiResumeState(t *testing.T, store *state.Store, sessionID, resumeID string) {
	t.Helper()
	setTestStateRoot(t, store.Root())
	lastEvent := time.UnixMilli(1).UTC()
	sessionsDir := filepath.Join(t.TempDir(), ".pi", "agent", "sessions", "project")
	if err := state.SaveSessionState(sessionID, &state.SessionState{
		SessionID: sessionID,
		Version:   state.SchemaVersion,
		SeenAt:    lastEvent,
		Panes: map[string]state.PaneState{
			"agent": {
				Role:        "agent",
				Agent:       "pi",
				State:       "idle",
				LastEvent:   lastEvent,
				SessionFile: filepath.Join(sessionsDir, "2026-05-03T15-16-13-988Z_"+resumeID+".jsonl"),
			},
		},
	}); err != nil {
		t.Fatalf("save Pi state: %v", err)
	}
}

func TestLaunchSessionPropagatesAppOwnedEnvironment(t *testing.T) {
	setTestStateRoot(t, t.TempDir())
	bin := filepath.Join(t.TempDir(), "qm")
	prefix := filepath.Join(t.TempDir(), "qm-shim")
	t.Setenv("QUESTMASTER_BIN", bin)
	t.Setenv("QUESTMASTER_PATH_PREFIX", prefix)
	t.Setenv("QUESTMASTER_APP", "1")

	svc, runner := setupService(t)
	result, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir()})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	wants := map[string]string{
		"QUESTMASTER_BIN":         bin,
		"QUESTMASTER_PATH_PREFIX": prefix,
		"QUESTMASTER_APP":         "1",
	}
	for key, want := range wants {
		if got := runner.envVars[result.SessionID+":"+key]; got != want {
			t.Fatalf("tmux env %s = %q, want %q", key, got, want)
		}
	}
	if !runner.hasCall("set-environment", "-t", tmux.SessionTarget(result.SessionID), "-u", "QUESTMASTER_HOME") {
		t.Fatal("legacy QUESTMASTER_HOME must be cleared")
	}
}

// ---------------------------------------------------------------------------
// Delete tests
// ---------------------------------------------------------------------------

func TestDelete_RunningSession(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)

	runner.sessions["qm-del"] = true
	createTestManifest(t, svc.Store, "qm-del", "deleteme", t.TempDir(), "")

	if _, err := svc.Delete(t.Context(), "qm-del"); err != nil {
		t.Fatalf("delete: %v", err)
	}
	if runner.sessions["qm-del"] {
		t.Fatal("session still exists after delete")
	}
	if _, err := svc.Store.Read("qm-del"); err == nil {
		t.Fatal("manifest still exists after delete")
	}
}

func TestDelete_MasterCascadesWorkers(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Router = tmuxroute.New(svc.Store, map[string]*tmux.Client{"questmaster": svc.Client, "default": tmux.NewClient(tmuxtest.RunnerFunc(func(context.Context, ...string) (string, error) { return "", nil }))}, func() string { return "questmaster" }, nil)

	masterID := "qm-delmaster"
	runningWorkerID := "qm-delmaster-w1"
	stoppedWorkerID := "qm-delmaster-w2"
	ghostWorkerID := "qm-delmaster-ghost"

	createTestManifest(t, svc.Store, masterID, "master", t.TempDir(), "master")
	for _, workerID := range []string{runningWorkerID, stoppedWorkerID} {
		createTestManifest(t, svc.Store, workerID, "worker", t.TempDir(), "")
		if err := svc.Store.Update(workerID, func(m *state.Manifest) {
			m.SetExtra("parent_session", masterID)
		}); err != nil {
			t.Fatalf("set parent %s: %v", workerID, err)
		}
	}
	for _, workerID := range []string{runningWorkerID, stoppedWorkerID, ghostWorkerID} {
		if err := svc.Store.AddWorker(masterID, workerID); err != nil {
			t.Fatalf("add worker %s: %v", workerID, err)
		}
	}

	runner.sessions[masterID] = true
	runner.sessions[runningWorkerID] = true

	if _, err := svc.Delete(t.Context(), masterID); err != nil {
		t.Fatalf("delete master: %v", err)
	}

	for _, sessionID := range []string{masterID, runningWorkerID, stoppedWorkerID} {
		if runner.sessions[sessionID] {
			t.Fatalf("tmux session %s still exists after delete", sessionID)
		}
		if _, err := svc.Store.Read(sessionID); err == nil {
			t.Fatalf("manifest %s still exists after delete", sessionID)
		}
	}
}

func TestDelete_InvalidName(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)

	if _, err := svc.Delete(t.Context(), "invalid"); err == nil {
		t.Fatal("expected error for invalid session name")
	}
}

// ---------------------------------------------------------------------------
// Service helper tests
// ---------------------------------------------------------------------------

func TestManifest_SetExtra_NewMap(t *testing.T) {
	t.Parallel()

	m := state.Manifest{TmuxServer: "questmaster"}
	m.SetExtra("key", "value")

	if m.Extra == nil {
		t.Fatal("Extra should be initialized")
	}
	got := m.ExtraString("key")
	if got != "value" {
		t.Errorf("ExtraString: got %q, want %q", got, "value")
	}
}

func TestManifest_ExtraString_Missing(t *testing.T) {
	t.Parallel()

	m := state.Manifest{TmuxServer: "questmaster"}
	got := m.ExtraString("nonexistent")
	if got != "" {
		t.Errorf("expected empty, got %q", got)
	}
}

func TestManifest_ExtraString_InvalidJSON(t *testing.T) {
	t.Parallel()

	m := state.Manifest{TmuxServer: "questmaster",
		Extra: map[string]json.RawMessage{
			"bad": json.RawMessage(`not-json`),
		},
	}
	got := m.ExtraString("bad")
	if got != "" {
		t.Errorf("expected empty for invalid JSON, got %q", got)
	}
}

func TestEnsureRuntimeDir(t *testing.T) {
	t.Parallel()
	dir := state.NewRuntimeDir(t.TempDir(), "qm-test-runtime")

	if err := ensureRuntimeDir(dir, "qm-test-runtime"); err != nil {
		t.Fatalf("ensureRuntimeDir: %v", err)
	}

	data, err := os.ReadFile(filepath.Join(dir, "session-name"))
	if err != nil {
		t.Fatalf("read session-name: %v", err)
	}
	if strings.TrimSpace(string(data)) != "qm-test-runtime" {
		t.Errorf("session-name: got %q", string(data))
	}
}

func TestRemoveRuntimeDir(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	dir := state.NewRuntimeDir(svc.Store.Root(), "qm-test-rm")
	if err := svc.Store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: "qm-test-rm", RuntimeDir: dir}); err != nil {
		t.Fatal(err)
	}
	if err := ensureRuntimeDir(dir, "qm-test-rm"); err != nil {
		t.Fatalf("ensureRuntimeDir: %v", err)
	}

	svc.removeRuntimeDir("qm-test-rm")

	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Error("runtime dir should be removed")
	}
}

// ---------------------------------------------------------------------------
// Delete with parent deregistration
// ---------------------------------------------------------------------------

func TestDelete_DeregistersFromParent(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)

	// Create master and worker
	createTestManifest(t, svc.Store, "qm-parent", "master", t.TempDir(), "master")
	createTestManifest(t, svc.Store, "qm-child", "worker", t.TempDir(), "")

	// Set parent reference and register worker
	if err := svc.Store.Update("qm-child", func(m *state.Manifest) {
		m.SetExtra("parent_session", "qm-parent")
	}); err != nil {
		t.Fatalf("set parent: %v", err)
	}
	if err := svc.Store.AddWorker("qm-parent", "qm-child"); err != nil {
		t.Fatalf("add worker: %v", err)
	}

	runner.sessions["qm-child"] = true

	if _, err := svc.Delete(t.Context(), "qm-child"); err != nil {
		t.Fatalf("delete: %v", err)
	}

	// Verify worker was deregistered from parent
	workers, err := svc.Store.GetWorkers("qm-parent")
	if err != nil {
		t.Fatalf("get workers: %v", err)
	}
	if len(workers) != 0 {
		t.Errorf("expected 0 workers, got %v", workers)
	}
}

// ---------------------------------------------------------------------------
// claimSessionID
// ---------------------------------------------------------------------------

func TestClaimSessionID_Unique(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 42 }

	id, err := claimForTest(svc, t)
	if err != nil {
		t.Fatalf("claimSessionID: %v", err)
	}
	if id != "qm-42" {
		t.Errorf("expected qm-42, got %s", id)
	}
}

func TestClaimSessionID_Collision(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 42 }
	svc.RandSuffix = func() int64 { return 99 }

	// Pre-create manifest for base ID to force collision
	if err := svc.Store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: "qm-42"}); err != nil {
		t.Fatalf("create collision manifest: %v", err)
	}

	id, err := claimForTest(svc, t)
	if err != nil {
		t.Fatalf("claimSessionID: %v", err)
	}
	if id != "qm-42-99" {
		t.Errorf("expected qm-42-99, got %s", id)
	}
}

// claimForTest claims a session ID and returns it, launching nothing.
func claimForTest(svc *Service, t *testing.T) (string, error) {
	t.Helper()
	var claimed string
	err := svc.claimSessionID(t.Context(), state.Manifest{TmuxServer: "questmaster", Title: "test", Cwd: "/tmp"}, func(_ context.Context, id string) error {
		claimed = id
		return nil
	})
	return claimed, err
}

// ---------------------------------------------------------------------------
// persistResumeIDs
// ---------------------------------------------------------------------------

func TestPersistResumeIDs(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)

	dir := t.TempDir()
	resume := resumeInfo{
		provider: agent.NewClaude(agent.AgentConfig{}),
		resumeID: "claude-id",
	}
	if err := svc.persistResumeIDs(dir, resume); err != nil {
		t.Fatalf("persistResumeIDs: %v", err)
	}

	data, err := os.ReadFile(dir + "/claude-session-id")
	if err != nil {
		t.Fatalf("read claude-session-id: %v", err)
	}
	if strings.TrimSpace(string(data)) != "claude-id" {
		t.Errorf("claude-session-id: got %q", string(data))
	}

	if _, err := os.Stat(dir + "/codex-thread-id"); !os.IsNotExist(err) {
		t.Error("codex-thread-id should not exist without a codex agent")
	}
}

func TestPersistResumeIDs_Empty(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)

	dir := t.TempDir()
	if err := svc.persistResumeIDs(dir, resumeInfo{}); err != nil {
		t.Fatalf("persistResumeIDs: %v", err)
	}

	// Should not create files for empty IDs
	if _, err := os.Stat(dir + "/claude-session-id"); !os.IsNotExist(err) {
		t.Error("claude-session-id should not exist for empty ID")
	}
	if _, err := os.Stat(dir + "/codex-thread-id"); !os.IsNotExist(err) {
		t.Error("codex-thread-id should not exist for empty ID")
	}
}

// ---------------------------------------------------------------------------
// Delete non-running session
// ---------------------------------------------------------------------------

func TestDelete_NotRunning(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	sessionID := uniqueRuntimeSessionID(t, "qm-stopped")

	createTestManifest(t, svc.Store, sessionID, "stopped", t.TempDir(), "")

	// Should succeed (KillSession returns nil for absent sessions)
	if _, err := svc.Delete(t.Context(), sessionID); err != nil {
		t.Fatalf("delete stopped: %v", err)
	}

	// Manifest should be gone
	if _, err := svc.Store.Read(sessionID); err == nil {
		t.Error("manifest should be deleted")
	}
}

// Test NowUTC returns a timestamp
func TestNowUTC(t *testing.T) {
	t.Parallel()
	ts := state.NowUTC()
	if len(ts) < 20 {
		t.Errorf("nowUTC too short: %q", ts)
	}
	if !strings.Contains(ts, "T") || !strings.HasSuffix(ts, "Z") {
		t.Errorf("nowUTC bad format: %q", ts)
	}
}

// Test Start creates unique IDs on collision
func TestStart_IDCollision(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)

	// Pre-create manifest for base ID to force collision via Store.Create.
	if err := svc.Store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: "qm-42"}); err != nil {
		t.Fatalf("create collision manifest: %v", err)
	}
	svc.Now = func() int64 { return 42 }
	svc.RandSuffix = func() int64 { return 7 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "collision-test",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start with collision: %v", err)
	}
	if result.SessionID == "qm-42" {
		t.Error("should not reuse existing ID")
	}
}

// Test NewService uses production defaults
func TestNewService_Defaults(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	store, err := state.NewStore(dir)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	runner := newMockRunner()
	runner.ownerMarker = tmuxconfig.RootMarker(store.Root(), "questmaster")
	client := tmux.NewClient(runner)
	svc := NewService(store, client)

	if svc.Store != store {
		t.Error("Store not set")
	}
	if svc.Client != client {
		t.Error("Client not set")
	}
	if svc.Now == nil {
		t.Error("Now should have default")
	}
	if svc.RandSuffix == nil {
		t.Error("RandSuffix should have default")
	}
}

// Test launch workspace successful path directly.
func TestLaunchWorkspace_Success(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	pane := runner.addSession("qm-lw")

	if err := svc.launchAppWorkspace(t.Context(), pane, "/tmp", false, false, "echo claude"); err != nil {
		t.Fatalf("launch workspace: %v", err)
	}
	assertAgentOnlyLayout(t, runner, "qm-lw")
}

func TestLaunchWorkspace_AgentStartsAfterRoleAssignment(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	pane := runner.addSession("qm-lw3")

	agentCmd := "echo claude"
	if err := svc.launchAppWorkspace(t.Context(), pane, "/tmp", false, false, agentCmd); err != nil {
		t.Fatalf("launch workspace: %v", err)
	}

	roleOptionIdx := -1
	agentRespawnIdx := -1

	for i, call := range runner.calls {
		if len(call.args) == 0 {
			continue
		}
		switch call.args[0] {
		case "set-option":
			if flagVal(call.args, "-t") == pane && call.args[len(call.args)-2] == tmux.PaneRoleOption {
				roleOptionIdx = i
			}
		case "respawn-pane":
			if flagVal(call.args, "-t") == pane {
				agentRespawnIdx = i
				if !strings.Contains(strings.Join(call.args, " "), agentCmd) {
					t.Fatalf("expected agent command launched via respawn-pane: %v", call.args)
				}
			}
		}
	}

	if roleOptionIdx == -1 {
		t.Fatalf("expected agent role assignment, calls=%v", runner.calls)
	}
	if agentRespawnIdx == -1 {
		t.Fatalf("expected respawn-pane launch for agent pane, calls=%v", runner.calls)
	}
	if agentRespawnIdx <= roleOptionIdx {
		t.Fatalf("agent launched before role assignment completed: role=%d respawn=%d calls=%v", roleOptionIdx, agentRespawnIdx, runner.calls)
	}
}

// ---------------------------------------------------------------------------
// setResumeEnv
// ---------------------------------------------------------------------------

func TestSetResumeEnv(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)

	runner.sessions["qm-env"] = true

	resume := resumeInfo{
		provider: agent.NewClaude(agent.AgentConfig{}),
		resumeID: "claude-1",
	}
	if err := svc.setResumeEnv(t.Context(), "qm-env", resume); err != nil {
		t.Fatalf("setResumeEnv: %v", err)
	}

	if runner.envVars["qm-env:CLAUDE_SESSION_ID"] != "claude-1" {
		t.Errorf("CLAUDE_SESSION_ID: got %q", runner.envVars["qm-env:CLAUDE_SESSION_ID"])
	}
}

func TestSetResumeEnv_Empty(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)

	runner.sessions["qm-env2"] = true

	if err := svc.setResumeEnv(t.Context(), "qm-env2", resumeInfo{}); err != nil {
		t.Fatalf("setResumeEnv: %v", err)
	}

	// Should not set vars for empty IDs
	if _, ok := runner.envVars["qm-env2:CLAUDE_SESSION_ID"]; ok {
		t.Error("CLAUDE_SESSION_ID should not be set for empty ID")
	}
}

// ---------------------------------------------------------------------------
// Layout launch error paths
// ---------------------------------------------------------------------------

func TestLaunchWorkspace_ErrorOnRespawn(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)

	runner.fn = func(_ context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == "respawn-pane" {
			return "", &tmux.ExitError{Code: 1}
		}
		return runner.defaultHandler(t.Context(), args...)
	}

	pane := runner.addSession("qm-werr")

	err := svc.launchAppWorkspace(t.Context(), pane, "/tmp", false, false, "claude")
	if err == nil {
		t.Fatal("expected error from launch workspace")
	}
}

func TestLaunchWorkspace_ErrorOnAgentRespawn(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)

	pane := runner.addSession("qm-wresp")
	runner.fn = func(ctx context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == "respawn-pane" && flagVal(args, "-t") == pane {
			return "", &tmux.ExitError{Code: 1}
		}
		return runner.defaultHandler(ctx, args...)
	}

	err := svc.launchAppWorkspace(t.Context(), pane, "/tmp", false, false, "claude")
	if err == nil {
		t.Fatal("expected error from launch workspace agent respawn")
	}
	if !strings.Contains(err.Error(), "session agent pane") {
		t.Fatalf("expected agent pane context in error, got %v", err)
	}
}

// ---------------------------------------------------------------------------
// savedAgent
// ---------------------------------------------------------------------------

func TestSavedAgent_RejectsLegacyOnlyManifest(t *testing.T) {
	t.Parallel()

	// A pre-agent-agnostic-rename manifest: bash wrote only the per-provider
	// keys into Extra, never populated the canonical Agents array. Pass 2
	// removed the UnmarshalJSON migration that used to synthesize Agents
	// entries from these fields, so continuing such a session must fail
	// loudly rather than silently launching with no agent.
	raw := `{"session_id":"qm-legacy","claude_bin":"/usr/bin/claude","codex_bin":"/usr/bin/codex","claude_session_id":"abc","codex_thread_id":"xyz"}`

	var m state.Manifest
	if err := json.Unmarshal([]byte(raw), &m); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(m.Agents) != 0 {
		t.Fatalf("expected empty Agents after Pass 2 migration removal, got %+v", m.Agents)
	}

	_, err := savedAgent(m)
	if err == nil {
		t.Fatal("expected error for manifest missing an agent, got nil")
	}
	if !strings.Contains(err.Error(), "missing an agent") {
		t.Fatalf("unexpected error: %v", err)
	}
}
