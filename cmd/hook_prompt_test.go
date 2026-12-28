package cmd

import (
	"bytes"
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/state"
)

const promptSession = "qm-prompt-master"

const promptPayload = `{"session_id":"conv-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion",` +
	`"tool_input":{"questions":[{"question":"Which?","header":"Pick","options":[{"label":"a","description":""},{"label":"b","description":""}],"multiSelect":false}]}}`

func promptStore(t *testing.T, m state.Manifest) (string, *state.Store) {
	t.Helper()
	root := setTestStateRoot(t)
	t.Setenv(state.AgentLaunchEnv, "")
	store := state.OpenStore(root)
	m.TmuxServer = "dev_previous"
	storeManifest(t, store, m)
	return root, store
}

func masterManifest() state.Manifest {
	return state.Manifest{SessionID: promptSession, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}}
}

func testPromptHook(root string, store *state.Store) promptHook {
	return promptHook{
		store:    store,
		root:     root,
		harness:  func(context.Context) (int, bool, error) { return 1, true, nil },
		closed:   func(int, string, time.Time) func() bool { return func() bool { return false } },
		parent:   os.Getppid,
		poll:     time.Millisecond,
		logError: func(string, string) error { return nil },
	}
}

type promptRun struct {
	out, stderr bytes.Buffer
	done        chan struct{}
}

func startPrompt(ctx context.Context, hook promptHook, payload string) *promptRun {
	r := &promptRun{done: make(chan struct{})}
	go func() {
		defer close(r.done)
		hook.run(ctx, promptSession, strings.NewReader(payload), &r.out, &r.stderr)
	}()
	return r
}

func (r *promptRun) wait(t *testing.T) {
	t.Helper()
	select {
	case <-r.done:
	case <-time.After(10 * time.Second):
		t.Fatal("the hook did not return")
	}
}

func (r *promptRun) published(t *testing.T, root string) pendingprompt.Prompt {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(time.Millisecond) {
		if open := pendingprompt.Open(root, promptSession); len(open) == 1 {
			return open[0]
		}
		select {
		case <-r.done:
			t.Fatalf("the hook returned without publishing: %s", r.stderr.String())
		default:
		}
	}
	t.Fatal("no prompt published")
	return pendingprompt.Prompt{}
}

func leftPromptFiles(t *testing.T, root string) []string {
	t.Helper()
	left, err := filepath.Glob(filepath.Join(root, promptSession, "prompt-*"))
	if err != nil {
		t.Fatal(err)
	}
	return left
}

func TestPromptHookAnswered(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	run := startPrompt(context.Background(), testPromptHook(root, store), promptPayload)
	prompt := run.published(t, root)

	reason, err := pendingprompt.Send(context.Background(), root, promptSession, prompt.ID,
		pendingprompt.Answer{Answers: []pendingprompt.QuestionAnswer{{Selected: []string{"b"}}}})
	if err != nil || reason != "" {
		t.Fatalf("Send() = %q, %v", reason, err)
	}
	run.wait(t)
	if !strings.Contains(run.out.String(), `"answers":{"Which?":"b"}`) || !strings.Contains(run.out.String(), `"behavior":"allow"`) {
		t.Fatalf("output = %s", run.out.String())
	}
	if left := leftPromptFiles(t, root); len(left) != 0 {
		t.Fatalf("left %v", left)
	}
}

// The terminal answers first: Claude leaves the hook running, and the events it
// fires end it.
func TestPromptHookEndsOnStateHooks(t *testing.T) {
	tests := []struct{ name, action, payload string }{
		{name: "answered in the terminal", action: "tool_end", payload: `{"session_id":"conv-1","prompt_id":"turn-1","tool_name":"AskUserQuestion","tool_use_id":"call-1","tool_input":{"answers":{"Which?":"a"},"annotations":{},"questions":[{"question":"Which?","header":"Pick","options":[{"label":"a","description":""},{"label":"b","description":""}],"multiSelect":false}]}}`},
		{name: "interrupted", action: "interrupted", payload: `{"session_id":"conv-1","prompt_id":"turn-1"}`},
		{name: "session ended", action: "stopped", payload: `{"session_id":"conv-1"}`},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			root, store := promptStore(t, masterManifest())
			run := startPrompt(context.Background(), testPromptHook(root, store), promptPayload)
			run.published(t, root)

			var stderr bytes.Buffer
			runHook(productionHookRunner(t, root), hookOptions{agent: "claude", action: tc.action, session: promptSession, stdin: []byte(tc.payload)}, &stderr)
			run.wait(t)
			if run.out.Len() != 0 {
				t.Fatalf("output = %s", run.out.String())
			}
			if left := leftPromptFiles(t, root); len(left) != 0 {
				t.Fatalf("left %v (%s)", left, stderr.String())
			}
		})
	}
}

// A message typed while the dialog is open fires UserPromptSubmit and leaves the
// dialog alone.
func TestPromptHookOutlivesQueuedPrompt(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	run := startPrompt(ctx, testPromptHook(root, store), promptPayload)
	run.published(t, root)

	var stderr bytes.Buffer
	runner := productionHookRunner(t, root)
	for _, hook := range []struct{ action, payload string }{
		{"tool_start", `{"session_id":"conv-1","prompt_id":"turn-1","tool_name":"AskUserQuestion","tool_use_id":"call-1","tool_input":{}}`},
		{"working", `{"session_id":"conv-1","prompt_id":"turn-2","prompt":"and this"}`},
		{"tool_end", `{"session_id":"conv-1","prompt_id":"turn-1","agent_id":"sub-1","tool_name":"Read","tool_input":{}}`},
		{"done", `{"session_id":"nested-run"}`},
	} {
		runHook(runner, hookOptions{agent: "claude", action: hook.action, session: promptSession, stdin: []byte(hook.payload)}, &stderr)
	}
	if open := pendingprompt.Open(root, promptSession); len(open) != 1 {
		t.Fatalf("open = %d, want the prompt still there (%s)", len(open), stderr.String())
	}

	cancel() // the signal Claude sends the hook
	run.wait(t)
	if run.out.Len() != 0 || len(leftPromptFiles(t, root)) != 0 {
		t.Fatalf("output %q, left %v", run.out.String(), leftPromptFiles(t, root))
	}
}

func TestPromptHookPassesThrough(t *testing.T) {
	worker := masterManifest()
	worker.SetExtra("parent_session", "qm-parent")
	shell := state.Manifest{SessionID: promptSession}
	codex := state.Manifest{SessionID: promptSession, Agents: []state.AgentManifest{{Name: "codex", Role: "agent"}}}
	staleLaunch := masterManifest()
	staleLaunch.AgentLaunchID = "launch-2"

	tests := []struct {
		name       string
		manifest   state.Manifest
		payload    string
		foreground bool
	}{
		{name: "worker", manifest: worker, payload: promptPayload, foreground: true},
		{name: "shell", manifest: shell, payload: promptPayload, foreground: true},
		{name: "another harness's session", manifest: codex, payload: promptPayload, foreground: true},
		{name: "stale launch", manifest: staleLaunch, payload: promptPayload, foreground: true},
		{name: "sub-agent", manifest: masterManifest(), payload: `{"agent_id":"sub-1",` + promptPayload[1:], foreground: true},
		{name: "claude run by a tool", manifest: masterManifest(), payload: promptPayload},
		{name: "bad input", manifest: masterManifest(), payload: `{`, foreground: true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			root, store := promptStore(t, tc.manifest)
			hook := testPromptHook(root, store)
			hook.harness = func(context.Context) (int, bool, error) { return 1, tc.foreground, nil }
			run := startPrompt(context.Background(), hook, tc.payload)
			run.wait(t)
			if run.out.Len() != 0 || len(leftPromptFiles(t, root)) != 0 {
				t.Fatalf("output %q, left %v", run.out.String(), leftPromptFiles(t, root))
			}
		})
	}
}

// Outside a Questmaster session, and outside a master, the hook leaves nothing
// behind at all.
func TestExecutePromptHookWithoutSession(t *testing.T) {
	root := setTestStateRoot(t)
	t.Setenv("QUESTMASTER_SESSION", "")
	var out, stderr bytes.Buffer
	for _, args := range [][]string{{"claude", "prompt"}, {"--session", "qm-none", "claude", "prompt"}} {
		if !executePromptHook(args, strings.NewReader(promptPayload), &out, &stderr) {
			t.Fatalf("%v not handled", args)
		}
	}
	if executePromptHook([]string{"--session", "qm-none", "claude", "tool_end"}, io.MultiReader(), &out, &stderr) {
		t.Fatal("a state hook was taken for the prompt hook")
	}
	entries, err := os.ReadDir(root)
	if err != nil || len(entries) != 0 || out.Len() != 0 {
		t.Fatalf("entries %v, output %q, %v", entries, out.String(), err)
	}
}

func TestFindHarness(t *testing.T) {
	t.Parallel()
	table := map[int]string{
		10: "  20  10  10 ttys001  /bin/zsh",
		20: "   1  20  20 ttys001  claude",
		30: "  20  30  20 ttys001  claude",
		40: "   1  40   0 ??       2.1.358",
		50: "   1  50  -1 ?        node",
	}
	lookup := func(pid int) (processInfo, error) { return parseProcessInfo(table[pid]) }
	tests := []struct {
		name       string
		pid, want  int
		foreground bool
	}{
		{name: "through the shell", pid: 10, want: 20, foreground: true},
		{name: "direct", pid: 20, want: 20, foreground: true},
		{name: "background job", pid: 30, want: 30},
		{name: "no terminal", pid: 40, want: 40},
		{name: "no terminal on Linux", pid: 50, want: 50},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			pid, foreground, err := findHarness(tc.pid, lookup)
			if err != nil || pid != tc.want || foreground != tc.foreground {
				t.Fatalf("findHarness() = %d, %v, %v", pid, foreground, err)
			}
		})
	}
	if _, _, err := findHarness(99, lookup); err == nil {
		t.Fatal("findHarness() of an unknown pid succeeded")
	}
}

func TestPromptHookPlanDecision(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	payload := `{"session_id":"conv-1","prompt_id":"turn-1","tool_name":"ExitPlanMode","tool_input":{"plan":"1. Do it","planFilePath":"/tmp/plans/example.md"}}`
	run := startPrompt(context.Background(), testPromptHook(root, store), payload)
	prompt := run.published(t, root)
	if prompt.Kind != pendingprompt.KindPlan || prompt.Plan != "1. Do it" {
		t.Fatalf("prompt = %+v", prompt)
	}
	reason, err := pendingprompt.Send(context.Background(), root, promptSession, prompt.ID,
		pendingprompt.Answer{Decision: pendingprompt.DecisionReject, Message: "add a test"})
	if err != nil || reason != "" {
		t.Fatalf("Send() = %q, %v", reason, err)
	}
	run.wait(t)
	if !strings.Contains(run.out.String(), `"behavior":"deny","message":"add a test"`) {
		t.Fatalf("output = %s", run.out.String())
	}
}

// A process stopped while holding the prompt lock must not cost the state hooks
// their event.
func TestStateHookWritesWhileThePromptLockIsHeld(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	held, err := pendingprompt.Publish(root, promptSession, pendingprompt.Prompt{Kind: pendingprompt.KindQuestion}, pendingprompt.Match{Conversation: "conv-1"}, pendingprompt.Spawn{})
	if err != nil {
		t.Fatal(err)
	}
	defer held.Close()
	lock, err := os.OpenFile(filepath.Join(store.Root(), promptSession, "prompt.lock"), os.O_RDWR, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}

	runner := productionHookRunner(t, root)
	done := make(chan struct{})
	go func() {
		defer close(done)
		var stderr bytes.Buffer
		runHook(runner, hookOptions{agent: "claude", action: "done", session: promptSession, stdin: []byte(`{"session_id":"conv-1"}`)}, &stderr)
	}()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("the state hook is still waiting for the prompt lock")
	}
	got, err := state.LoadSessionState(promptSession)
	if err != nil || got == nil || got.Panes["agent"].State != "done" {
		t.Fatalf("state = %+v, %v; want done", got, err)
	}
}

// The state hooks blank large strings, and still end the prompt.
func TestPromptHookEndsOnALargeToolCall(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	input := `"tool_name":"Bash","tool_input":{"command":"` + strings.Repeat("x", 70<<10) + `"}`
	run := startPrompt(context.Background(), testPromptHook(root, store), `{"session_id":"conv-1","prompt_id":"turn-1",`+input+`}`)
	run.published(t, root)

	stdin, err := readStdinNonBlocking(strings.NewReader(`{"session_id":"conv-1","prompt_id":"turn-1","tool_use_id":"call-1",` + input + `}`))
	if err != nil {
		t.Fatal(err)
	}
	var stderr bytes.Buffer
	runHook(productionHookRunner(t, root), hookOptions{agent: "claude", action: "tool_end", session: promptSession, stdin: stdin}, &stderr)
	run.wait(t)
}

// A signal ends the hook before the harness has finished writing to it.
func TestPromptHookEndsWhileReading(t *testing.T) {
	for _, harness := range []string{"claude", "pi"} {
		t.Run(harness, func(t *testing.T) {
			manifest := masterManifest()
			manifest.Agents[0].Name = harness
			root, store := promptStore(t, manifest)
			hook := testPromptHook(root, store)
			in, writer := io.Pipe()
			defer writer.Close()
			ctx, cancel := context.WithCancel(context.Background())
			done := make(chan struct{})
			go func() {
				defer close(done)
				if harness == "pi" {
					hook.runPi(ctx, promptSession, in, io.Discard, io.Discard)
				} else {
					hook.run(ctx, promptSession, in, io.Discard, io.Discard)
				}
			}()
			if _, err := writer.Write([]byte(`{`)); err != nil {
				t.Fatal(err)
			}
			cancel()
			select {
			case <-done:
			case <-time.After(10 * time.Second):
				t.Fatal("the hook is still reading")
			}
		})
	}
}

// A hook that takes no part still reads its input, so Claude can finish writing.
func TestPromptHookDrainsInput(t *testing.T) {
	worker := masterManifest()
	worker.SetExtra("parent_session", "qm-parent")
	root, store := promptStore(t, worker)
	in := strings.NewReader(strings.Repeat(" ", 1<<20))
	testPromptHook(root, store).run(context.Background(), promptSession, in, io.Discard, io.Discard)
	if in.Len() != 0 {
		t.Fatalf("%d bytes left unread", in.Len())
	}
}

// The script stands between Claude and the hook, so the walk up to Claude
// starts above it.
func TestHookParent(t *testing.T) {
	t.Setenv("QUESTMASTER_HOOK_PARENT", "")
	if got := hookParent(); got != os.Getppid() {
		t.Fatalf("hookParent() = %d, want the parent", got)
	}
	t.Setenv("QUESTMASTER_HOOK_PARENT", "4242")
	if got := hookParent(); got != 4242 {
		t.Fatalf("hookParent() = %d, want 4242", got)
	}
}

// A script killed outright passes no signal on: the hook ends with its parent.
func TestPromptHookEndsWithItsScript(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	script := os.Getppid()
	t.Setenv("QUESTMASTER_HOOK_SCRIPT", strconv.Itoa(script))
	var parent atomic.Int64
	parent.Store(int64(script))
	hook := testPromptHook(root, store)
	hook.parent = func() int { return int(parent.Load()) }
	run := startPrompt(context.Background(), hook, promptPayload)
	run.published(t, root)

	parent.Store(1)
	run.wait(t)
	if run.out.Len() != 0 || len(leftPromptFiles(t, root)) != 0 {
		t.Fatalf("output %q, left %v", run.out.String(), leftPromptFiles(t, root))
	}
}

// Hooks spawned together publish in any order: the last spawned is the newest.
func TestPromptHooksOrderByWhenTheyWereSpawned(t *testing.T) {
	root, store := promptStore(t, masterManifest())
	spawn := func() int {
		cmd := exec.Command("sleep", "30")
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
		time.Sleep(50 * time.Millisecond)
		return cmd.Process.Pid
	}
	first, second := spawn(), spawn()
	ctx, cancel := context.WithCancel(context.Background())
	var runs []*promptRun
	defer func() {
		cancel()
		for _, run := range runs {
			run.wait(t)
		}
	}()
	start := func(script int, label string, open int) pendingprompt.Prompt {
		t.Setenv("QUESTMASTER_HOOK_SCRIPT", strconv.Itoa(script))
		hook := testPromptHook(root, store)
		hook.parent = func() int { return script }
		runs = append(runs, startPrompt(ctx, hook, strings.Replace(promptPayload, "Which?", label, 1)))
		for deadline := time.Now().Add(10 * time.Second); len(pendingprompt.Open(root, promptSession)) < open; time.Sleep(time.Millisecond) {
			if time.Now().After(deadline) {
				t.Fatal("no prompt published")
			}
		}
		current, _ := pendingprompt.Current(root, promptSession)
		return current
	}
	start(second, "Second?", 1)
	if got := start(first, "First?", 2); got.Questions[0].Text != "Second?" {
		t.Fatalf("newest = %q, want the one spawned last", got.Questions[0].Text)
	}
}
