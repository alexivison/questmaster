//go:build linux || darwin

package cmd

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/codexnative"
	"github.com/alexivison/questmaster/internal/codexnative/fakecodex"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// This test runs the real qm launcher (`qm agent codex --headless`) in a private
// tmux server, against fakecodex standing in for the codex executable (Codex is
// not available to run here; the fake's wire shapes follow openai/codex
// rust-v0.172.0 codex-rs/app-server-protocol). It is not evidence about a live
// Codex.

const userInputQuestion = `{"threadId":"thread-it-1","turnId":"turn-1","itemId":"call-1","questions":[
	{"id":"target","header":"Scope","question":"Which target?","options":[{"label":"Staging","description":"safe"},{"label":"Prod","description":"live"}]}]}`

// goBuild builds pkg from the module root. It runs before the test points HOME at
// a temporary directory, so the module cache is found, and it cannot reach the network.
func goBuild(t *testing.T, out, pkg string) {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	ctx, cancel := context.WithTimeout(t.Context(), 4*time.Minute)
	defer cancel()
	build := exec.CommandContext(ctx, "go", "build", "-buildvcs=false", "-o", out, pkg)
	build.Dir = filepath.Dir(filepath.Dir(file))
	build.Env = append(os.Environ(), "GOPROXY=off", "GOFLAGS=-mod=readonly")
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatalf("go build %s: %v\n%s", pkg, err, output)
	}
}

// fakeLogs reads what the fake app-server and TUI stand-in wrote beside the binary.
type fakeLogs struct{ dir string }

func (l fakeLogs) lines(t *testing.T, name string) [][]byte {
	t.Helper()
	f, err := os.Open(filepath.Join(l.dir, name))
	if err != nil {
		return nil
	}
	defer f.Close()
	var out [][]byte
	scanner := bufio.NewScanner(f)
	scanner.Buffer(nil, 4<<20)
	for scanner.Scan() {
		out = append(out, bytes.Clone(scanner.Bytes()))
	}
	return out
}

func (l fakeLogs) records(t *testing.T) []fakecodex.Record {
	t.Helper()
	var out []fakecodex.Record
	for _, line := range l.lines(t, "records.jsonl") {
		var r fakecodex.Record
		if err := json.Unmarshal(line, &r); err == nil {
			out = append(out, r)
		}
	}
	return out
}

type tuiStart struct {
	PID  int      `json:"pid"`
	Args []string `json:"args"`
}

func (l fakeLogs) tuis(t *testing.T) []tuiStart {
	t.Helper()
	var out []tuiStart
	for _, line := range l.lines(t, "tuis.jsonl") {
		var s tuiStart
		if err := json.Unmarshal(line, &s); err == nil {
			out = append(out, s)
		}
	}
	return out
}

func (l fakeLogs) waitRecords(t *testing.T, what string, cond func([]fakecodex.Record) bool) []fakecodex.Record {
	t.Helper()
	deadline := time.Now().Add(privateTmuxWaitTimeout)
	for {
		if records := l.records(t); cond(records) {
			return records
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s; records:\n%s", what, l.describe(t))
		}
		time.Sleep(25 * time.Millisecond)
	}
}

func (l fakeLogs) describe(t *testing.T) string {
	var out []string
	for _, r := range l.records(t) {
		out = append(out, r.Describe())
	}
	return strings.Join(out, "\n")
}

func findRecords(records []fakecodex.Record, method string) []fakecodex.Record {
	var out []fakecodex.Record
	for _, r := range records {
		if r.Method == method {
			out = append(out, r)
		}
	}
	return out
}

func textOfTurn(t *testing.T, r fakecodex.Record) string {
	t.Helper()
	var p struct {
		Input []struct {
			Text string `json:"text"`
		} `json:"input"`
	}
	if err := json.Unmarshal(r.Params, &p); err != nil || len(p.Input) == 0 {
		t.Fatalf("turn/start params %s: %v", r.Params, err)
	}
	return p.Input[0].Text
}

func TestIntegrationHeadlessCodexWorkerLifecycle(t *testing.T) {
	tmuxtest.RequireIntegration(t)

	bins := t.TempDir()
	qm, fakeCodex := filepath.Join(bins, "qm"), filepath.Join(bins, "codex")
	goBuild(t, qm, ".")
	goBuild(t, fakeCodex, "./internal/codexnative/fakecodex/cmd/fakecodex")
	scenario, _ := json.Marshal(fakecodex.Scenario{
		ThreadID: "thread-it-1", Model: "fake-model-it", Effort: "medium",
		Reasoning: []string{"Checking the build."},
		Ask:       []fakecodex.Ask{{Method: "item/tool/requestUserInput", Params: json.RawMessage(userInputQuestion)}},
	})
	if err := os.WriteFile(filepath.Join(bins, "scenario.json"), scenario, 0o600); err != nil {
		t.Fatal(err)
	}
	logs := fakeLogs{dir: bins}

	// Not t.TempDir: the runtime sockets under the state root must fit the unix
	// socket path limit.
	root, err := os.MkdirTemp("", "qmh")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	f := newRolloutFixtureAt(t, root, func() string { return "test_named" })
	t.Setenv("QUESTMASTER_BIN", qm)
	registry, err := agent.NewRegistry(&agent.Config{
		Agents: map[string]agent.AgentConfig{"codex": {CLI: fakeCodex}},
		Roles:  agent.RolesConfig{Agent: &agent.RoleConfig{Agent: "codex", Window: -1}},
	})
	if err != nil {
		t.Fatal(err)
	}
	f.svc.Registry = registry
	f.svc.CLIResolver = func(string) (string, error) { return fakeCodex, nil }
	const master = "qm-codex-master"
	f.startRecorded(t, f.named, master, "test_named", "master", "")

	worker, err := f.svc.Start(t.Context(), session.StartOpts{MasterID: master, Title: "Codex worker", Cwd: f.store.Root(), Prompt: "build the thing"})
	if err != nil {
		t.Fatal(err)
	}
	id := worker.SessionID
	t.Cleanup(func() {
		if !t.Failed() {
			return
		}
		if out, err := f.new.Capture(context.Background(), tmux.SessionTarget(id), 60); err == nil {
			t.Logf("agent pane:\n%s", out)
		}
		if m, err := f.store.Read(id); err == nil {
			if dir, err := m.RuntimeDirOrLegacy(); err == nil {
				for _, name := range []string{codexnative.HeadlessLogName, "codex-server.log"} {
					if data, err := os.ReadFile(filepath.Join(dir, name)); err == nil {
						t.Logf("%s:\n%s", name, data)
					}
				}
			}
		}
	})
	manifest := func() state.AgentManifest {
		m, err := f.store.Read(id)
		if err != nil {
			t.Fatal(err)
		}
		return m.Agents[0]
	}
	if got := manifest().Mode; got != state.ModeHeadless {
		t.Fatalf("mode = %q, want headless", got)
	}

	// The launcher started the thread and sent the prompt as the first turn.
	records := logs.waitRecords(t, "the first turn", func(r []fakecodex.Record) bool { return len(findRecords(r, "turn/start")) >= 1 })
	if got := len(findRecords(records, "thread/start")); got != 1 {
		t.Errorf("thread/start calls = %d", got)
	}
	if got := textOfTurn(t, findRecords(records, "turn/start")[0]); got != "build the thing" {
		t.Errorf("first turn = %q", got)
	}
	launcherConn := findRecords(records, "turn/start")[0].Conn
	// What Codex reported is recorded, and the reasoning summary reaches the feed.
	deadline := time.Now().Add(privateTmuxWaitTimeout)
	for a := manifest(); a.ResumeID != "thread-it-1" || a.ActualModel != "fake-model-it" || a.ActualReasoningEffort != "medium"; a = manifest() {
		if time.Now().After(deadline) {
			t.Fatalf("agent = %+v", a)
		}
		time.Sleep(25 * time.Millisecond)
	}
	for {
		page, err := workerfeed.ReadHistoryWithThinking(f.store.Root(), master, id, "", 50)
		if err == nil && len(page.Entries) > 0 && func() bool {
			for _, e := range page.Entries {
				if e.Kind == workerfeed.KindThinking && e.Text == "Checking the build." {
					return true
				}
			}
			return false
		}() {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("no thinking entry in the feed: %+v, %v", page.Entries, err)
		}
		time.Sleep(25 * time.Millisecond)
	}
	if pane, err := f.new.RolePane(t.Context(), id, tmux.RoleAgent); err != nil || pane.Dead {
		t.Fatalf("agent pane = %+v, %v", pane, err)
	}

	// The question is open; the master's plain message is its answer.
	msg := message.NewServiceWithRouter(f.store, f.router)
	if got, err := msg.RelayFrom(t.Context(), master, id, "2"); err != nil || got != message.DeliveryAccepted {
		t.Fatalf("answer delivery = %q, %v", got, err)
	}
	records = logs.waitRecords(t, "the answer", func(r []fakecodex.Record) bool {
		for _, rec := range r {
			if rec.Asked == "item/tool/requestUserInput" {
				return true
			}
		}
		return false
	})
	for _, rec := range records {
		if rec.Asked == "item/tool/requestUserInput" && string(rec.Reply) != `{"answers":{"target":{"answers":["Prod"]}}}` {
			t.Errorf("answer = %s", rec.Reply)
		}
	}
	if got := len(findRecords(records, "turn/start")); got != 1 {
		t.Errorf("the answer started a turn: turn/start calls = %d", got)
	}

	// With nothing open, a message goes to the app-server socket as a turn, and
	// the delivery label says the native socket took it.
	if got, err := msg.RelayFrom(t.Context(), master, id, "follow-up note"); err != nil || got != message.DeliveryAccepted {
		t.Fatalf("send delivery = %q, %v", got, err)
	}
	records = logs.waitRecords(t, "the follow-up turn", func(r []fakecodex.Record) bool { return len(findRecords(r, "turn/start")) >= 2 })
	second := findRecords(records, "turn/start")[1]
	if !strings.Contains(textOfTurn(t, second), "follow-up note") || second.Conn == launcherConn {
		t.Errorf("second turn = conn %d %q, want the relay's, not the launcher's (%d)", second.Conn, textOfTurn(t, second), launcherConn)
	}
	lastConn := 0
	for _, r := range records {
		lastConn = max(lastConn, r.Conn)
	}

	// The jump: same app-server and thread, same pane, now a TUI.
	result, err := f.svc.SwitchToTUI(t.Context(), id)
	if err != nil || !result.Switched || result.Mode != state.ModeTUI {
		t.Fatalf("switch = %+v, %v", result, err)
	}
	if got := manifest().Mode; got != state.ModeTUI {
		t.Errorf("mode after the jump = %q", got)
	}
	deadline = time.Now().Add(privateTmuxWaitTimeout)
	for len(logs.tuis(t)) < 1 {
		if time.Now().After(deadline) {
			t.Fatal("the TUI never started")
		}
		time.Sleep(25 * time.Millisecond)
	}
	m, err := f.store.Read(id)
	if err != nil {
		t.Fatal(err)
	}
	runtimeDir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		t.Fatal(err)
	}
	args := strings.Join(logs.tuis(t)[0].Args, " ")
	for _, want := range []string{"--remote unix://" + filepath.Join(runtimeDir, codexnative.SocketName), "resume thread-it-1"} {
		if !strings.Contains(args, want) {
			t.Errorf("TUI args %q lack %q", args, want)
		}
	}
	if strings.Contains(args, "build the thing") {
		t.Errorf("the TUI was handed the first prompt again: %q", args)
	}
	records = logs.waitRecords(t, "the TUI to attach to the thread", func(r []fakecodex.Record) bool {
		for _, rec := range findRecords(r, "thread/resume") {
			if rec.Conn > lastConn {
				return true
			}
		}
		return false
	})
	for _, rec := range findRecords(records, "thread/resume") {
		if rec.Conn > lastConn && !strings.Contains(string(rec.Params), `"thread-it-1"`) {
			t.Errorf("the TUI resumed %s", rec.Params)
		}
	}
	if pane, err := f.new.RolePane(t.Context(), id, tmux.RoleAgent); err != nil || pane.Dead {
		t.Fatalf("agent pane after the jump = %+v, %v", pane, err)
	}

	// The TUI exits; continuing the session respawns it on the same thread.
	if err := syscall.Kill(logs.tuis(t)[0].PID, syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	deadline = time.Now().Add(privateTmuxWaitTimeout)
	for {
		pane, err := f.new.RolePane(t.Context(), id, tmux.RoleAgent)
		if err == nil && pane.Dead {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("the pane never died after its TUI exited: %+v, %v", pane, err)
		}
		time.Sleep(25 * time.Millisecond)
	}
	continued, err := f.svc.Continue(t.Context(), id)
	if err != nil || !continued.Respawned {
		t.Fatalf("continue = %+v, %v", continued, err)
	}
	deadline = time.Now().Add(privateTmuxWaitTimeout)
	for len(logs.tuis(t)) < 2 {
		if time.Now().After(deadline) {
			t.Fatal("the continued session never started its TUI")
		}
		time.Sleep(25 * time.Millisecond)
	}
	if args := strings.Join(logs.tuis(t)[1].Args, " "); !strings.Contains(args, "resume thread-it-1") {
		t.Errorf("continued TUI args = %q", args)
	}
	if got := manifest().Mode; got != state.ModeTUI {
		t.Errorf("a continued worker went back to %q", got)
	}
}
