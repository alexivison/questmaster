package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestResolveQuestmasterCmd_UsesInstalledBinary(t *testing.T) {
	binDir := t.TempDir()
	binPath := filepath.Join(binDir, "questmaster")
	if err := os.WriteFile(binPath, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatalf("write questmaster stub: %v", err)
	}
	t.Setenv("PATH", binDir)

	cmd, err := ResolveQuestmasterCmd()
	if err != nil {
		t.Fatalf("resolve: %v", err)
	}
	// The prefix is part of the generated tmux hook line, so its text is fixed.
	if want := "PARTY_REPO_ROOT='' " + ShellQuote(binPath); cmd != want {
		t.Fatalf("command = %q, want %q", cmd, want)
	}
	if strings.Contains(cmd, "go run") {
		t.Fatalf("standalone resolver must not use go run fallback: %s", cmd)
	}
}

func TestResolveQuestmasterCmd_NoPath(t *testing.T) {
	t.Setenv("PATH", t.TempDir())

	_, err := ResolveQuestmasterCmd()
	if err == nil {
		t.Fatal("expected error when binary is unavailable")
	}
	if !strings.Contains(err.Error(), "questmaster: not found on PATH") {
		t.Fatalf("unexpected error: %v", err)
	}
}
