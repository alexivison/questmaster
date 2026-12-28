package cmd

import (
	"bufio"
	"context"
	"io"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/state"
)

const piQuestion = `{"question":"Which?","options":[{"label":"a"},{"label":"b"}],"allowOther":true}` + "\n"

func piManifest() state.Manifest {
	return state.Manifest{SessionID: promptSession, Agents: []state.AgentManifest{{Name: "pi", Role: "agent"}}}
}

// piRun is a waiter started as the extension starts it: stdin open, one line of
// output.
type piRun struct {
	promptRun
	stdin  *io.PipeWriter
	output chan string
}

func startPiPrompt(t *testing.T, hook promptHook) *piRun {
	t.Helper()
	stdin, write := io.Pipe()
	read, stdout := io.Pipe()
	r := &piRun{promptRun: promptRun{done: make(chan struct{})}, stdin: write, output: make(chan string, 1)}
	go func() {
		line, _ := bufio.NewReader(read).ReadString('\n')
		r.output <- line
	}()
	go func() {
		defer close(r.done)
		defer stdout.Close()
		hook.runPi(context.Background(), promptSession, stdin, stdout, &r.stderr)
	}()
	t.Cleanup(func() { write.Close() })
	go func() { _, _ = io.WriteString(write, piQuestion) }()
	return r
}

func sendPi(root, id string) <-chan string {
	reply := make(chan string, 1)
	go func() {
		reason, err := pendingprompt.Send(context.Background(), root, promptSession, id,
			pendingprompt.Answer{Answers: []pendingprompt.QuestionAnswer{{Selected: []string{"b"}}}})
		if err != nil {
			reason = err.Error()
		}
		reply <- reason
	}()
	return reply
}

func TestPiPromptHookAnswered(t *testing.T) {
	for name, tc := range map[string]struct {
		confirm bool
		want    string
	}{
		"used":     {confirm: true, want: ""},
		"not used": {want: pendingprompt.ReasonClosed},
	} {
		t.Run(name, func(t *testing.T) {
			root, store := promptStore(t, piManifest())
			run := startPiPrompt(t, testPromptHook(root, store))
			prompt := run.published(t, root)
			if len(prompt.Questions) != 1 || prompt.Questions[0].Text != "Which?" || !prompt.Questions[0].FreeText {
				t.Fatalf("published %+v", prompt)
			}
			reply := sendPi(root, prompt.ID)
			select {
			case line := <-run.output:
				if line != `{"selected":1}`+"\n" {
					t.Fatalf("output = %q", line)
				}
			case <-time.After(10 * time.Second):
				t.Fatal("no output")
			}
			if tc.confirm {
				_, _ = io.WriteString(run.stdin, "taken\n")
			}
			run.stdin.Close()
			run.wait(t)
			if got := <-reply; got != tc.want {
				t.Fatalf("Send() = %q, want %q", got, tc.want)
			}
			if left := leftPromptFiles(t, root); len(left) != 0 {
				t.Fatalf("left %v", left)
			}
		})
	}
}

// Pi gone, however it went: its end of the pipe closes and the prompt goes.
func TestPiPromptHookEndOfInput(t *testing.T) {
	root, store := promptStore(t, piManifest())
	run := startPiPrompt(t, testPromptHook(root, store))
	run.published(t, root)
	run.stdin.Close()
	run.wait(t)
	if line := <-run.output; line != "" {
		t.Fatalf("output = %q", line)
	}
	if left := leftPromptFiles(t, root); len(left) != 0 {
		t.Fatalf("left %v", left)
	}
}

func TestPiPromptHookPassesThrough(t *testing.T) {
	worker := piManifest()
	worker.SetExtra("parent_session", "qm-parent")
	headless := piManifest()
	headless.Agents[0].Mode = state.ModeHeadless
	for name, manifest := range map[string]state.Manifest{"worker": worker, "claude master": masterManifest(), "headless": headless} {
		t.Run(name, func(t *testing.T) {
			root, store := promptStore(t, manifest)
			var out, stderr strings.Builder
			testPromptHook(root, store).runPi(context.Background(), promptSession, strings.NewReader(piQuestion), &out, &stderr)
			if out.Len() != 0 || len(leftPromptFiles(t, root)) != 0 {
				t.Fatalf("output %q, left %v", out.String(), leftPromptFiles(t, root))
			}
		})
	}
}

// Pi still there but silent may yet read the line and use the answer.
func TestPiPromptHookNoConfirmation(t *testing.T) {
	root, store := promptStore(t, piManifest())
	run := startPiPrompt(t, testPromptHook(root, store))
	reply := sendPi(root, run.published(t, root).ID)
	run.wait(t)
	if got := <-reply; got != pendingprompt.ReasonUnconfirmed {
		t.Fatalf("Send() = %q, want %q", got, pendingprompt.ReasonUnconfirmed)
	}
}
