//go:build linux || darwin

package claudeheadless

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// writeTranscript writes lines to <config>/projects/<project>/<id>.jsonl.
func writeTranscript(t *testing.T, config, project, id string, lines ...string) string {
	t.Helper()
	dir := filepath.Join(config, "projects", project)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, id+".jsonl")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestConfigDirReadsTheChildEnvironment(t *testing.T) {
	t.Parallel()
	if got := configDir([]string{"A=1", "CLAUDE_CONFIG_DIR=/one", "CLAUDE_CONFIG_DIR=/two"}); got != "/two" {
		t.Errorf("configDir = %q, want the last CLAUDE_CONFIG_DIR", got)
	}
	// An empty value is not a directory.
	if got := configDir([]string{"CLAUDE_CONFIG_DIR="}); !strings.HasSuffix(got, ".claude") {
		t.Errorf("configDir = %q, want ~/.claude", got)
	}
}

func TestFindTranscriptLooksInEveryProject(t *testing.T) {
	t.Parallel()
	config := t.TempDir()
	env := []string{"CLAUDE_CONFIG_DIR=" + config}
	want := writeTranscript(t, config, "-some-project", "conv-1", `{"type":"queue-operation"}`)
	writeTranscript(t, config, "-other-project", "conv-2", `{"type":"queue-operation"}`)
	if got := findTranscript(env, "conv-1"); got != want {
		t.Errorf("findTranscript = %q, want %q", got, want)
	}
	if got := findTranscript(env, "missing"); got != "" {
		t.Errorf("findTranscript for no conversation = %q", got)
	}
	if got := findTranscript(env, ""); got != "" {
		t.Errorf("findTranscript for an empty id = %q", got)
	}
}

func TestPromptRecorded(t *testing.T) {
	t.Parallel()
	const prompt = "Write a 1500-word essay on lighthouses"
	// Lines as Claude 2.1.334 wrote them (see the jumped worker in the live run).
	queued := `{"type":"queue-operation","operation":"enqueue","content":"` + prompt + `"}`
	interruptMarker := `{"parentUuid":"a","type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}`
	userString := `{"parentUuid":"a","type":"user","message":{"role":"user","content":"` + prompt + `"}}`
	userBlocks := `{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Write a 1500-word essay "},{"type":"text","text":"on lighthouses"}]}}`
	otherPrompt := `{"type":"user","message":{"role":"user","content":"something else"}}`
	toolResult := `{"type":"user","message":{"role":"user","content":[{"tool_use_id":"x","type":"tool_result","content":"` + prompt + `"}]}}`
	huge := `{"type":"attachment","content":"` + strings.Repeat("x", maxTranscriptLineBytes+10) + `"}`

	cases := []struct {
		name  string
		lines []string
		want  bool
	}{
		{"the prompt as a string turn", []string{queued, userString}, true},
		{"the prompt as text blocks", []string{userBlocks}, true},
		{"only a queue entry and the interrupt marker", []string{queued, interruptMarker}, false},
		{"only another prompt", []string{otherPrompt}, false},
		{"a tool result that quotes the prompt", []string{toolResult}, false},
		{"after a line too long to hold", []string{huge, userString}, true},
		{"an empty transcript", []string{""}, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			config := t.TempDir()
			writeTranscript(t, config, "-p", "conv", tc.lines...)
			env := []string{"CLAUDE_CONFIG_DIR=" + config}
			if got := promptRecorded(env, "conv", prompt, transcriptMark{}); got != tc.want {
				t.Errorf("promptRecorded = %v, want %v", got, tc.want)
			}
		})
	}

	t.Run("no transcript means not recorded", func(t *testing.T) {
		t.Parallel()
		env := []string{"CLAUDE_CONFIG_DIR=" + t.TempDir()}
		if promptRecorded(env, "conv", prompt, transcriptMark{}) {
			t.Error("a conversation with no transcript reports the prompt recorded")
		}
	})
}

// A resumed conversation's earlier turns do not count: the same words may have
// been said before this launch.
func TestPromptRecordedOnlyCountsWhatTheLaunchWrote(t *testing.T) {
	t.Parallel()
	config := t.TempDir()
	env := []string{"CLAUDE_CONFIG_DIR=" + config}
	user := `{"type":"user","message":{"role":"user","content":"continue"}}`
	path := writeTranscript(t, config, "-p", "conv", user)

	mark := markTranscript(env, "conv")
	if mark.path != path || mark.size == 0 {
		t.Fatalf("markTranscript = %+v", mark)
	}
	if promptRecorded(env, "conv", "continue", mark) {
		t.Error("an earlier turn counted as this launch's prompt")
	}
	// The launch then writes it.
	f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString(user + "\n"); err != nil {
		t.Fatal(err)
	}
	f.Close()
	if !promptRecorded(env, "conv", "continue", mark) {
		t.Error("the turn this launch wrote was not found")
	}
	// A transcript that shrank below the mark (replaced) is read from its start.
	if err := os.WriteFile(path, []byte(user+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	big := transcriptMark{path: path, size: 1 << 20}
	if !promptRecorded(env, "conv", "continue", big) {
		t.Error("a transcript shorter than the mark was not read from the start")
	}
}

func TestMarkTranscriptOfNoConversationIsEmpty(t *testing.T) {
	t.Parallel()
	env := []string{"CLAUDE_CONFIG_DIR=" + t.TempDir()}
	if mark := markTranscript(env, "conv"); mark != (transcriptMark{}) {
		t.Errorf("markTranscript = %+v, want none", mark)
	}
}
