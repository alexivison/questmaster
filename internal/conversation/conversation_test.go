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
		{"pasted text", "<pasted_content id=\"c7f2\">\nfix it\n</pasted_content id=\"c7f2\">", User, ""},
		{"pasted text beside typed text", "look at\n<pasted_content id=\"a1\">\nx\n</pasted_content id=\"a1\">", User, ""},
		{"pasted worker report", "<pasted_content id=\"c7f2\">\n[WORKER:qm-1] done\n</pasted_content id=\"c7f2\">", Automated, ""},
		{"pasted user pointer", "<pasted_content id=\"c7f2\">\n" + UserPointer("/tmp/qm-relay-9.md") + "\n</pasted_content id=\"c7f2\">", UserFile, "/tmp/qm-relay-9.md"},
		{"pasted empty", "<pasted_content id=\"c7f2\">\n\n</pasted_content id=\"c7f2\">", Automated, ""},
		{"cross-session worker report", "<cross-session-message from-name=\"Questmaster\">\n[WORKER:qm-1] done\n</cross-session-message>", Automated, ""},
		{"cross-session peer", "<cross-session-message from-name=\"x\">\n[FROM:qm-2] hi\n</cross-session-message>", Automated, ""},
		{"cross-session pr alert", "<cross-session-message from-name=\"Questmaster\">\n[PR o/r#1] CI\n</cross-session-message>", Automated, ""},
		{"cross-session without a tag", "<cross-session-message from-name=\"someone\">\nplease look\n</cross-session-message>", Automated, ""},
		{"cross-session without attributes", "<cross-session-message>\nhi\n</cross-session-message>", Automated, ""},
		{"cross-session after space", "  <cross-session-message from-name=\"x\">\nhi", Automated, ""},
		{"pasted cross-session message", "<pasted_content id=\"c7f2\">\n<cross-session-message from-name=\"x\">\nhi\n</cross-session-message>\n</pasted_content id=\"c7f2\">", User, ""},
		{"text that only starts like the tag", "<cross-session-messages are a thing", User, ""},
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

func TestUnwrapPaste(t *testing.T) {
	t.Parallel()
	tests := []struct{ name, in, want string }{
		{"no wrapper", "plain text", "plain text"},
		{"empty", "", ""},
		{"whole text", "<pasted_content id=\"c7f2\">\nline one\n\nline two\n</pasted_content id=\"c7f2\">", "line one\n\nline two"},
		{"crlf padding", "<pasted_content id=\"c7f2\">\r\nx\r\n</pasted_content id=\"c7f2\">", "x"},
		{"no padding", "<pasted_content id=\"c7f2\">x</pasted_content id=\"c7f2\">", "x"},
		{"inner spaces kept", "<pasted_content id=\"c7f2\">\n  indented\n</pasted_content id=\"c7f2\">", "  indented"},
		{"typed text before", "see this:\n<pasted_content id=\"c7f2\">\npasted\n</pasted_content id=\"c7f2\">", "see this:\npasted"},
		{"typed text after", "<pasted_content id=\"c7f2\">\npasted\n</pasted_content id=\"c7f2\"> and then this", "pasted and then this"},
		{"text on both sides", "a <pasted_content id=\"1\">\nb\n</pasted_content id=\"1\"> c", "a b c"},
		{"two pastes", "<pasted_content id=\"1\">\nA\n</pasted_content id=\"1\">\n<pasted_content id=\"2\">\nB\n</pasted_content id=\"2\">", "A\nB"},
		{"mismatched ids", "<pasted_content id=\"1\">\nA\n</pasted_content id=\"2\">", "<pasted_content id=\"1\">\nA\n</pasted_content id=\"2\">"},
		{"unclosed", "<pasted_content id=\"1\">\nA", "<pasted_content id=\"1\">\nA"},
		{"closing tag only", "A\n</pasted_content id=\"1\">", "A\n</pasted_content id=\"1\">"},
		{"no id", "<pasted_content>\nA\n</pasted_content>", "<pasted_content>\nA\n</pasted_content>"},
		{"unterminated opening tag", "<pasted_content id=\"1", "<pasted_content id=\"1"},
		{"malformed one then a good pair", "<pasted_content id=\"x\n\"> <pasted_content id=\"2\">\nB\n</pasted_content id=\"2\">", "<pasted_content id=\"x\n\"> B"},
		{"unmatched one then a good pair", "<pasted_content id=\"1\">\nA <pasted_content id=\"2\">\nB\n</pasted_content id=\"2\">", "<pasted_content id=\"1\">\nA B"},
		{"only padding inside", "<pasted_content id=\"1\">\n\n</pasted_content id=\"1\">", ""},
		{"overlong id", "<pasted_content id=\"" + strings.Repeat("a", 100) + "\">\nA\n</pasted_content id=\"" + strings.Repeat("a", 100) + "\">", "<pasted_content id=\"" + strings.Repeat("a", 100) + "\">\nA\n</pasted_content id=\"" + strings.Repeat("a", 100) + "\">"},
	}
	for _, tc := range tests {
		if got := UnwrapPaste(tc.in); got != tc.want {
			t.Errorf("%s: UnwrapPaste(%q) = %q, want %q", tc.name, tc.in, got, tc.want)
		}
	}
}
