//go:build linux || darwin

package acp

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// A listing opens a session for its settings, sends no prompt, and leaves no
// agent running.
func TestListReadsTheSettingsOfANewSession(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	binary := filepath.Join(dir, "fakeacp")
	build := exec.CommandContext(t.Context(), "go", "build", "-buildvcs=false", "-o", binary, "../../cmd/testdata/fakeacp")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build the fake agent: %v\n%s", err, out)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	home := t.TempDir()
	options, err := List(ctx, binary, []string{"acp", "--gemini_dir=" + home}, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, category := range []string{CategoryModel, CategoryThoughtLevel} {
		setting, ok := Setting(options, category)
		if !ok {
			t.Fatalf("no %s setting in %+v", category, options)
		}
		for _, choice := range setting.Choices() {
			got = append(got, choice.Value)
		}
	}
	if want := []string{"fake-model", "other-model", "low", "high"}; !slices.Equal(got, want) {
		t.Fatalf("settings = %v, want %v", got, want)
	}
	log, err := os.ReadFile(filepath.Join(dir, "fake-acp.log"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(log), "stdin closed") || strings.Contains(string(log), "prompt:") {
		t.Fatalf("fake log:\n%s", log)
	}
}
