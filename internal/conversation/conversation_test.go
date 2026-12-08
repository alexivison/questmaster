package conversation

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestClassify(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name   string
		prompt string
		want   Kind
		path   string
	}{
		{"plain text", "fix the flaky test", User, ""},
		{"multi-line text", "first line\n\nsecond line", User, ""},
		{"slash command", "/review the diff", User, ""},
		{"bracket that is not a tag", "[PROJECT] notes for tomorrow", User, ""},
		{"bracket later in text", "see [WORKER:qm-1] above", User, ""},
		{"text that mentions a pointer", "the message is in /tmp/x.md", User, ""},
		{"empty", "", Automated, ""},
		{"blank", " \n\t ", Automated, ""},
		{"worker report", "[WORKER:qm-1] done", Automated, ""},
		{"worker blocked", "[WORKER BLOCKED:qm-1] Worker \"w\" needs attention.", Automated, ""},
		{"worker inactive", "[WORKER INACTIVE:qm-1] Worker \"w\" is still marked working", Automated, ""},
		{"peer", "[FROM:qm-2] hello", Automated, ""},
		{"external", "[FROM:external] hello", Automated, ""},
		{"master", "[MASTER:qm-3] go", Automated, ""},
		{"pr alert", "[PR owner/repo#12] 1 comment; run: questmaster pr events", Automated, ""},
		{"pr activity", "[PR activity] ref too long", Automated, ""},
		{"pr alert with a host ref", "[PR https://ghe.example.com/o/r/pull/3] CI: success", Automated, ""},
		{"leading space before tag", "  [WORKER:qm-1] done", Automated, ""},
		{"peer pointer", "Message available at /tmp/qm-relay-1.md. Read it if relevant.", Automated, ""},
		{"tagged peer pointer", "[FROM:qm-2] Message available at /tmp/qm-relay-1.md. Read it if relevant.", Automated, ""},
		{"report pointer", "[WORKER:qm-1] Worker report available at /tmp/qm-relay-1.md. Read it to see the results.", Automated, ""},
		{"relay pointer", "Read and follow the instructions in /tmp/qm-relay-1.md. Act on them now, then report back with results.", Automated, ""},
		{"task notification", "<task-notification>\n<task-id>1</task-id>\n</task-notification>", Automated, ""},
		{"task notification after space", "  <task-notification>x", Automated, ""},
		{"user pointer", UserPointer("/var/folders/ab/T/qm-relay-123.md"), UserFile, "/var/folders/ab/T/qm-relay-123.md"},
		{"user pointer with a space in the path", UserPointer("/tmp/my dir/qm-relay-123.md"), UserFile, "/tmp/my dir/qm-relay-123.md"},
		{"user pointer to another file", UserPointer("/etc/passwd"), Automated, ""},
		{"user pointer to a relative path", UserPointer("qm-relay-1.md"), Automated, ""},
	}
	for _, tc := range tests {
		got := Classify(tc.prompt)
		if got.Kind != tc.want || got.Path != tc.path {
			t.Errorf("%s: Classify(%q) = %+v, want kind %d path %q", tc.name, tc.prompt, got, tc.want, tc.path)
		}
	}
}

func TestReadPointerFile(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	good := filepath.Join(dir, "qm-relay-1.md")
	if err := os.WriteFile(good, []byte("line one\nline two\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, err := ReadPointerFile(good); err != nil || got != "line one\nline two" {
		t.Fatalf("ReadPointerFile = %q, %v", got, err)
	}

	other := filepath.Join(dir, "notes.md")
	if err := os.WriteFile(other, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadPointerFile(other); err == nil {
		t.Fatal("a file that is not named like a relay file was read")
	}
	link := filepath.Join(dir, "qm-relay-2.md")
	if err := os.Symlink(other, link); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadPointerFile(link); err == nil {
		t.Fatal("a symlink was read")
	}
	if _, err := ReadPointerFile(filepath.Join(dir, "qm-relay-3.md")); err == nil {
		t.Fatal("a missing file was read")
	}
	if _, err := ReadPointerFile("qm-relay-1.md"); err == nil {
		t.Fatal("a relative path was read")
	}

	big := filepath.Join(dir, "qm-relay-4.md")
	if err := os.WriteFile(big, []byte(strings.Repeat("a", maxPointerFileBytes*2)), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, err := ReadPointerFile(big); err != nil || len(got) != maxPointerFileBytes {
		t.Fatalf("big file read %d bytes, %v; want %d", len(got), err, maxPointerFileBytes)
	}
}
