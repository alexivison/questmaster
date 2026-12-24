package config

import (
	"fmt"
	"os/exec"
	"strings"
)

// ResolveQuestmasterCmd returns the shell command string to launch questmaster.
// Standalone builds resolve only the installed binary; the former development
// go-run fallback is intentionally not part of the public module.
// Nothing reads the empty PARTY_REPO_ROOT prefix; it stays so the generated tmux
// session-closed hook line does not change.
func ResolveQuestmasterCmd() (string, error) {
	if bin, err := exec.LookPath("questmaster"); err == nil {
		return fmt.Sprintf("PARTY_REPO_ROOT='' %s", ShellQuote(bin)), nil
	}
	return "", fmt.Errorf("questmaster: not found on PATH")
}

// ShellQuote wraps a string in single quotes, escaping embedded single quotes.
func ShellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "'\"'\"'") + "'"
}
