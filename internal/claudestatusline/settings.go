//go:build linux || darwin

// Package claudestatusline is the status line Questmaster gives the Claude TUIs
// it launches. Claude passes the plan's quota only to a status line command, so
// the launch's --settings name Questmaster's, which records the quota and then
// runs the user's own line.
package claudestatusline

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/repo"
)

// maxSettingsBytes bounds one settings file read.
const maxSettingsBytes = 1 << 20

// LaunchSetting is the statusLine object for the --settings of a session that
// starts in cwd. It replaces the user's own for that session, so it keeps their
// other fields (padding, refreshInterval and so on). launcher is the
// Questmaster binary that runs the line.
func LaunchSetting(cwd, launcher string) map[string]any {
	setting := map[string]any{}
	for key, value := range userStatusLine(cwd) {
		setting[key] = value
	}
	setting["type"] = "command"
	setting["command"] = config.ShellQuote(launcher) + " agent statusline"
	return setting
}

// userCommand is the command of the user's own status line, or "" when they
// have none.
func userCommand(projectDir string) string {
	line := userStatusLine(projectDir)
	var kind, command string
	if json.Unmarshal(line["type"], &kind) != nil || kind != "command" {
		return ""
	}
	if json.Unmarshal(line["command"], &command) != nil {
		return ""
	}
	return command
}

// userStatusLine is the statusLine object Claude would use in projectDir without
// Questmaster's: the one in the highest settings file that sets the key. A
// managed one is not looked for, since it overrides --settings too and then
// Questmaster's line never runs.
func userStatusLine(projectDir string) map[string]json.RawMessage {
	for _, path := range settingsFiles(projectDir) {
		f, err := os.Open(path)
		if err != nil {
			continue
		}
		data, err := io.ReadAll(io.LimitReader(f, maxSettingsBytes))
		f.Close()
		var settings map[string]json.RawMessage
		if err != nil || json.Unmarshal(data, &settings) != nil {
			continue
		}
		raw, ok := settings["statusLine"]
		if !ok {
			continue
		}
		var line map[string]json.RawMessage
		if json.Unmarshal(raw, &line) != nil {
			return nil
		}
		return line
	}
	return nil
}

// settingsFiles lists the settings files that can hold the user's status line,
// highest precedence first: project local, project, user. In a git checkout
// Claude keeps the local file at the main checkout's root, linked worktrees
// included, unless that root is the home directory.
func settingsFiles(projectDir string) []string {
	home, _ := os.UserHomeDir()
	var files []string
	if projectDir != "" {
		if checkout, ok := repo.Resolve(projectDir); ok && checkout.Root != home {
			files = append(files, filepath.Join(checkout.Root, ".claude", "settings.local.json"))
		}
		files = append(files,
			filepath.Join(projectDir, ".claude", "settings.local.json"),
			filepath.Join(projectDir, ".claude", "settings.json"))
	}
	userDir := os.Getenv("CLAUDE_CONFIG_DIR")
	if userDir == "" && home != "" {
		userDir = filepath.Join(home, ".claude")
	}
	if userDir != "" {
		files = append(files, filepath.Join(userDir, "settings.json"))
	}
	return files
}
