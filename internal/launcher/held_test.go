//go:build linux || darwin

package launcher

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func heldDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "qm-held-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	return dir
}

// The marker exists only while a question is both open and reported.
func TestHeldMarkerFollowsReportedQuestions(t *testing.T) {
	t.Parallel()
	dir := heldDir(t)
	h := NewHeld(dir, t.Logf)
	if QuestionHeld(dir) {
		t.Fatal("marked with no question")
	}
	h.Open("a")
	if QuestionHeld(dir) {
		t.Fatal("marked before the report reached the master")
	}
	h.Reported("a")
	if !QuestionHeld(dir) {
		t.Fatal("not marked once the report reached the master")
	}
	h.Open("b")
	h.Close("a")
	if QuestionHeld(dir) {
		t.Fatal("marked by a question whose report has not arrived")
	}
	h.Reported("b")
	h.Reported("a") // already closed: stays closed
	if !QuestionHeld(dir) {
		t.Fatal("not marked for the second reported question")
	}
	h.Close("b")
	if QuestionHeld(dir) {
		t.Fatal("still marked after the last question closed")
	}
	if _, err := os.Lstat(filepath.Join(dir, HeldName)); !os.IsNotExist(err) {
		t.Fatalf("marker file left behind: %v", err)
	}
}

func TestHeldClearRemovesTheMarker(t *testing.T) {
	t.Parallel()
	dir := heldDir(t)
	h := NewHeld(dir, t.Logf)
	h.Open("a")
	h.Open("b")
	h.Reported("a")
	h.Clear()
	if QuestionHeld(dir) {
		t.Fatal("marked after Clear")
	}
	h.Reported("b") // Clear forgot it
	if QuestionHeld(dir) {
		t.Fatal("a cleared question came back")
	}
}

func TestHeldIgnoresAStaleMarker(t *testing.T) {
	t.Parallel()
	dir := heldDir(t)
	gone := exec.Command("true")
	if err := gone.Run(); err != nil {
		t.Fatal(err)
	}
	if err := state.WriteRuntimeFile(dir, HeldName, []byte(strconv.Itoa(gone.Process.Pid)+"\n")); err != nil {
		t.Fatal(err)
	}
	if QuestionHeld(dir) {
		t.Fatal("a marker naming a dead launcher counted")
	}
	// A live PID counts; a new launcher removes what an earlier one left.
	if err := state.WriteRuntimeFile(dir, HeldName, []byte(strconv.Itoa(os.Getpid())+"\n")); err != nil {
		t.Fatal(err)
	}
	if !QuestionHeld(dir) {
		t.Fatal("a marker naming a live launcher did not count")
	}
	NewHeld(dir, t.Logf)
	if QuestionHeld(dir) {
		t.Fatal("a new launcher kept its predecessor's marker")
	}
}

func TestQuestionHeldRefusesOddMarkers(t *testing.T) {
	t.Parallel()
	dir := heldDir(t)
	path := filepath.Join(dir, HeldName)
	for name, content := range map[string]string{
		"not a number": "abc\n",
		"pid one":      "1\n",
		"too long":     "1234567890123456789012345678901234567890\n",
	} {
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		if QuestionHeld(dir) {
			t.Errorf("%s: counted", name)
		}
	}
	os.Remove(path)
	if err := os.Symlink("/etc/hostname", path); err != nil {
		t.Fatal(err)
	}
	if QuestionHeld(dir) {
		t.Error("a symlink counted")
	}
	if QuestionHeld("") {
		t.Error("an empty directory counted")
	}
}

func TestNilHeldDoesNothing(t *testing.T) {
	t.Parallel()
	var h *Held
	h.Open("a")
	h.Reported("a")
	h.Close("a")
	h.Clear()
}
